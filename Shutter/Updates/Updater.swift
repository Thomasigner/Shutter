import AppKit
import Observation

/// Checks GitHub for new releases and installs them. The rest of the app talks to `Updater.shared`.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let releasesPage = URL(string: "https://github.com/Thomasigner/Shutter/releases/latest")!

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case failed(String)
    }

    enum Step: Equatable {
        case downloading(Double?)
        case verifying
        case waiting
        case installing
    }

    private(set) var status = Status.idle
    /// Set while an update is downloading or installing.
    private(set) var step: Step?
    private(set) var installError: String?
    /// Set when Shutter can't replace itself where it lives, so the user gets the release page instead.
    private(set) var manualInstallReason: String?
    private(set) var lastChecked: Date?
    let currentVersion: AppVersion

    var release: Release? {
        if case .available(let release) = status { return release }
        return nil
    }

    @ObservationIgnored private var settings: SettingsStore?
    @ObservationIgnored private var isBusy: () -> Bool = { false }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var reportCheck = false
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var window: UpdateWindowController?
    @ObservationIgnored private let feed: UpdateFeed
    @ObservationIgnored private let installer: UpdateInstaller
    @ObservationIgnored private let defaults: UserDefaults

    private static let lastCheckKey = "updates.lastCheck"
    private static let interval: TimeInterval = 24 * 60 * 60

    init(feed: UpdateFeed? = nil, installer: UpdateInstaller? = nil, defaults: UserDefaults = .standard) {
        let version = AppVersion.current ?? AppVersion("0")!
        currentVersion = version
        self.feed = feed ?? UpdateFeed(currentVersion: version)
        self.installer = installer ?? UpdateInstaller(currentVersion: version)
        self.defaults = defaults
        lastChecked = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    /// Starts the daily background check (when the setting allows it). `isBusy` should return true
    /// while a clip is being saved or exported; installing waits for it.
    func start(settings: SettingsStore, isBusy: @escaping () -> Bool) {
        self.settings = settings
        self.isBusy = isBusy
        guard timer == nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.checkIfDue()
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 5 * 60
        self.timer = timer
    }

    /// A check the user asked for: it ignores a skipped version and reports "up to date" and errors too.
    /// With `showingWindow` false the result is only reflected in `status`, unless there's an update.
    func checkNow(showingWindow: Bool = true) {
        check(manual: true)
        if showingWindow { showWindow() }
    }

    func showWindow(activate: Bool = true) {
        let window = window ?? UpdateWindowController(updater: self)
        self.window = window
        window.show(activate: activate)
    }

    func install() {
        guard let release, step == nil else { return }
        if let reason = installer.installProblem() {
            manualInstallReason = reason
            return
        }
        installError = nil
        step = .downloading(nil)
        let installer = installer
        installTask = Task {
            do {
                let download = try await installer.download(release) { fraction in
                    Task { @MainActor in
                        if case .downloading = self.step { self.step = .downloading(fraction) }
                    }
                }
                step = .verifying
                let app = try await installer.unpack(download, for: release)
                do {
                    if isBusy() {
                        step = .waiting
                        while isBusy() { try await Task.sleep(for: .seconds(1)) }
                    }
                    try Task.checkCancellation()
                } catch {
                    try? FileManager.default.removeItem(at: download.folder)
                    throw error
                }
                step = .installing
                try installer.install(app)
                Log.app.notice("Installed Shutter \(release.version, privacy: .public), relaunching")
                relaunch()
            } catch {
                // A cancelled install was already reset by cancelInstall, and a new one may have started since.
                guard !Task.isCancelled else { return }
                step = nil
                installError = Self.message(for: error)
                Log.app.error("Update failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelInstall() {
        guard step != .installing else { return }
        installTask?.cancel()
        installTask = nil
        step = nil
    }

    func later() {
        cancelInstall()
        window?.close()
    }

    func skip() {
        guard let release else { return }
        settings?.app.skippedVersion = release.version.description
        cancelInstall()
        status = .idle
        window?.close()
    }

    func openReleasePage() {
        NSWorkspace.shared.open(release?.page ?? Self.releasesPage)
        later()
    }

    func dismiss() {
        window?.close()
    }

    func windowClosed() {
        cancelInstall()
        manualInstallReason = nil
    }

    private func checkIfDue() {
        guard settings?.app.checkForUpdates == true else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < Self.interval { return }
        check(manual: false)
    }

    /// Automatic checks leave `status` alone until there's something to show.
    private func check(manual: Bool) {
        guard step == nil else { return }
        if manual {
            reportCheck = true
            status = .checking
        }
        guard !checking else { return }
        checking = true
        let feed = feed
        Task {
            defer {
                checking = false
                reportCheck = false
            }
            do {
                let release = try await feed.newerRelease()
                lastChecked = Date()
                defaults.set(lastChecked, forKey: Self.lastCheckKey)
                guard let release else {
                    status = .upToDate
                    return
                }
                if !reportCheck, let skipped = settings?.app.skippedVersion, AppVersion(skipped) == release.version {
                    return
                }
                if release != self.release {
                    installError = nil
                    manualInstallReason = nil
                }
                status = .available(release)
                showWindow(activate: reportCheck)
            } catch {
                Log.app.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if reportCheck { status = .failed(Self.message(for: error)) }
            }
        }
    }

    /// Waits for this process to exit, then opens the (new) app, the same way PermissionManager relaunches.
    private func relaunch() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "relaunch", String(ProcessInfo.processInfo.processIdentifier), installer.target.path]
        do {
            try helper.run()
        } catch {
            Log.app.error("Relaunch after update failed: \(error.localizedDescription, privacy: .public)")
            step = nil
            status = .failed("Shutter was updated but couldn't reopen itself. Quit Shutter and open it again to finish.")
            return
        }
        NSApp.terminate(nil)
    }

    private static func message(for error: Error) -> String {
        switch error {
        case let error as UpdateError: error.localizedDescription
        case is DecodingError: "GitHub sent a response Shutter couldn't read."
        default: error.localizedDescription
        }
    }
}
