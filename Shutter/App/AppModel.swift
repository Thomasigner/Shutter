import AppKit
import AVFoundation
import CoreMedia
import Observation

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, shortcuts, storage, export, discord, permissions, about

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .storage: "Storage"
        case .export: "Export"
        case .discord: "Discord"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .storage: "internaldrive"
        case .export: "square.and.arrow.up"
        case .discord: "gamecontroller"
        case .permissions: "lock.shield"
        case .about: "info.circle"
        }
    }
}

enum SidebarItem: Hashable {
    case allClips
    case favorites
    case editor
    case recording
    case settings(SettingsPane)
}

@MainActor
@Observable
final class NavigationModel {
    var selection: SidebarItem? = .allClips
    var editingClipID: UUID?
    var playingClipID: UUID?

    func edit(_ id: UUID) {
        playingClipID = nil
        editingClipID = id
        selection = .editor
    }
}

/// Composition root: owns every service and wires them together. Views get it from the environment.
@MainActor
@Observable
final class AppModel {
    let settings: SettingsStore
    let status = RecorderStatus()
    let store: ClipStore
    let library: ClipLibrary
    let storage: StorageMonitor
    let permissions = PermissionManager()
    let hotkeys = HotkeyManager()
    let navigation = NavigationModel()
    let games: GameDetector
    let discord: DiscordPresence
    @ObservationIgnored let recorder: ReplayRecorder
    @ObservationIgnored private var autoStarted = false
    @ObservationIgnored private var autoStopTask: Task<Void, Never>?

    var availableSources = AvailableSources()
    var microphones: [MicrophoneOption] = []

    @ObservationIgnored var openWindow: ((SidebarItem?) -> Void)?
    @ObservationIgnored var showHUD: ((HUDMessage) -> Void)?
    @ObservationIgnored var onDockPolicyChange: (() -> Void)?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var displayChangeTask: Task<Void, Never>?

    init(settings: SettingsStore = SettingsStore(), supportDirectory: URL = ClipLibrary.defaultSupportDirectory()) {
        self.settings = settings
        store = ClipStore(directory: supportDirectory)
        library = ClipLibrary(store: store, settings: settings, supportDirectory: supportDirectory)
        storage = StorageMonitor(store: store, settings: settings)
        games = GameDetector(settings: settings)
        discord = DiscordPresence(settings: settings, games: games)

        let status = status
        recorder = ReplayRecorder(settings: settings.recording) { event in
            Task { @MainActor in status.apply(event) }
        }
    }

    // MARK: Launch

    func launch() {
        hotkeys.onAction = { [weak self] in self?.perform($0) }
        hotkeys.apply(settings.hotkeys)

        settings.onHotkeysChange = { [weak self] in self?.hotkeys.apply($0) }
        settings.onRecordingChange = { [weak self] _, new in
            guard let self else { return }
            Task { await self.recorder.update(settings: new) }
        }
        settings.onAppChange = { [weak self] old, new in
            if old.clipsDirectoryPath != new.clipsDirectoryPath { self?.storage.refresh() }
            if old.dockIcon != new.dockIcon { self?.onDockPolicyChange?() }
            if old.autoBuffer != new.autoBuffer {
                self?.games.refresh()
                self?.gamesChanged()
            }
            if old.discord != new.discord { self?.discord.update() }
        }
        games.onChange = { [weak self] _ in self?.gamesChanged() }
        games.onCurrentChange = { [weak self] in self?.discord.update() }
        games.start()
        discord.update()
        Updater.shared.start(settings: settings) { [weak self] in
            (self?.status.isSaving ?? false) || Activity.exports.isActive
        }

        permissions.onChange = { [weak self] in
            guard let self else { return }
            Task { await self.recorder.permissionsChanged() }
            if self.permissions.screenRecording { Task { await self.refreshSources() } }
        }
        permissions.startMonitoring()

        observeSystem()
        startStatsTimer()
        storage.refresh()
        Task { await refreshSources() }

        if settings.app.hasCompletedOnboarding {
            if settings.app.autoBuffer.enabled {
                gamesChanged()
            } else if settings.recording.startOnLaunch {
                Task { await recorder.start() }
            }
        }
    }

    /// In game mode, buffering follows whether a game is running. A minute's grace after the last
    /// game quits leaves time to save what just happened; stopping by hand is respected until the
    /// next game launches.
    private func gamesChanged() {
        guard settings.app.autoBuffer.enabled, settings.app.hasCompletedOnboarding else { return }
        if let game = games.games.first {
            autoStopTask?.cancel()
            autoStopTask = nil
            guard status.state == .idle else { return }
            autoStarted = true
            Log.app.notice("Game detected (\(game.name, privacy: .public)); starting the buffer")
            Task { await recorder.start() }
            if settings.app.notifyOnSave {
                showHUD?(HUDMessage(kind: .info, title: "Buffering for \(game.name)",
                                    detail: "Press \(settings.hotkeys[.saveReplay]?.displayString ?? "your shortcut") to save a clip.", clipID: nil))
            }
        } else if autoStarted, autoStopTask == nil {
            autoStopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.games.games.isEmpty, self.autoStarted else { return }
                Log.app.notice("No games running; stopping the buffer")
                self.autoStarted = false
                self.autoStopTask = nil
                self.stopRecording()
            }
        }
    }

    /// Main-thread part of quitting; the recorder is then shut down off the main thread.
    func prepareForQuit() -> ReplayRecorder {
        statsTimer?.invalidate()
        return recorder
    }

    // MARK: Actions

    func perform(_ action: HotkeyAction) {
        switch action {
        case .saveReplay: saveReplay()
        case .toggleRecording: toggleRecording()
        case .openShutter: openWindow?(nil)
        case .openLibrary: openWindow?(.allClips)
        case .addMarker: addMarker()
        }
    }

    /// Host times of markers dropped while buffering; turned into clip-relative times on save.
    @ObservationIgnored private var markerTimes: [CMTime] = []

    func addMarker() {
        guard status.isBuffering else {
            showHUD?(HUDMessage(kind: .error, title: "Can't Add Marker", detail: "The replay buffer isn't running.", clipID: nil))
            return
        }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        pruneMarkers(before: now)
        markerTimes.append(now)
        if settings.app.playSoundOnSave { NSSound(named: "Tink")?.play() }
        if settings.app.notifyOnSave {
            showHUD?(HUDMessage(kind: .info, title: "Marker Added",
                                detail: markerTimes.count == 1 ? "It'll show on the clip's timeline." : "\(markerTimes.count) markers in the buffer",
                                clipID: nil))
        }
    }

    private func pruneMarkers(before now: CMTime) {
        let horizon = now - CMTime(seconds: Double(settings.recording.bufferSeconds) + 5, preferredTimescale: 600)
        markerTimes.removeAll { $0 < horizon }
    }

    /// Markers inside a saved clip, in seconds from its start.
    func markers(start: CMTime, duration: Double) -> [Double] {
        markerTimes.map { ($0 - start).seconds }.filter { $0 >= 0 && $0 <= duration }.sorted()
    }

    func toggleRecording() {
        if status.state != .idle {
            markerTimes.removeAll()
            autoStarted = false
            autoStopTask?.cancel()
            autoStopTask = nil
        }
        Task { await recorder.toggle() }
    }

    func startRecording() {
        Task { await recorder.start() }
    }

    func stopRecording() {
        markerTimes.removeAll()
        autoStarted = false
        autoStopTask?.cancel()
        autoStopTask = nil
        Task { await recorder.stop() }
    }

    /// Saves the last `seconds` (default: the configured clip length). The cut point is taken now,
    /// before any async work, so the clip ends exactly when the shortcut was pressed.
    func saveReplay(seconds: Int? = nil) {
        let requestedAt = CMClockGetTime(CMClockGetHostTimeClock())
        let length = min(seconds ?? settings.recording.effectiveClipSeconds, settings.recording.bufferSeconds)
        let appName = contextAppName()
        let prefix = settings.app.nameClipsAfterApp ? appName.map(ClipLibrary.sanitize).flatMap { $0.isEmpty ? nil : $0 } : nil
        let url = library.newClipURL(prefix: prefix ?? "Replay")
        let sourceName = status.sourceDescription

        guard status.isBuffering else {
            let message = status.state == .permissionDenied
                ? "Shutter needs Screen Recording access before it can save replays."
                : "The replay buffer isn't running."
            fail(message)
            return
        }

        if settings.app.notifyOnSave {
            showHUD?(HUDMessage(kind: .saving, title: "Saving Clip…",
                                detail: "Last \(Format.bufferLength(min(length, Int(status.stats.seconds.rounded(.up)))))", clipID: nil))
        }

        Task {
            do {
                let written = try await recorder.save(seconds: length, requestedAt: requestedAt, to: url)
                let clip = await library.addClip(file: written.url, duration: written.duration,
                                                 width: written.width, height: written.height,
                                                 frameRate: written.frameRate, bytes: written.bytes,
                                                 sourceName: sourceName.isEmpty ? nil : sourceName,
                                                 markers: markers(start: written.start, duration: written.duration),
                                                 audioStems: written.audioStems, appName: appName)
                status.lastSaved = Date()
                status.lastError = nil
                if settings.app.playSoundOnSave { NSSound(named: "Pop")?.play() }
                if settings.app.notifyOnSave {
                    showHUD?(HUDMessage(kind: .saved, title: "Clip Saved",
                                        detail: "\(Format.duration(clip.duration)) · \(clip.shortResolutionLabel)", clipID: clip.id))
                }
                applyCleanupPolicy()
                storage.refresh()
            } catch {
                fail((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    /// The app the clip is "of": the captured app or window, or whatever was in front on a display capture.
    private func contextAppName() -> String? {
        switch settings.recording.source {
        case .application(_, let name):
            return name
        case .window(_, _, let app):
            return app
        case .display:
            guard let app = NSWorkspace.shared.frontmostApplication,
                  let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier,
                  !Self.unnamedApps.contains(id)
            else { return nil }
            return app.localizedName
        }
    }

    private static let unnamedApps: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
    ]

    private func fail(_ message: String) {
        status.lastError = message
        Log.app.error("Save failed: \(message, privacy: .public)")
        NSSound.beep()
        showHUD?(HUDMessage(kind: .error, title: "Couldn't Save Clip", detail: message, clipID: nil))
    }

    /// Runs the user's storage limit, if enabled. Files go to the Trash and the user is told.
    func applyCleanupPolicy() {
        let victims = storage.cleanupCandidates()
        guard !victims.isEmpty else { return }
        let failed = library.delete(Set(victims.map(\.id)))
        let moved = victims.count - failed.count
        Log.library.notice("Storage limit: moved \(moved) clips to the Trash")
        if moved > 0 {
            showHUD?(HUDMessage(kind: .info, title: "Storage Limit Reached",
                                detail: "Moved \(moved) oldest \(moved == 1 ? "clip" : "clips") to the Trash.", clipID: nil))
        }
    }

    func completeOnboarding() {
        settings.app.hasCompletedOnboarding = true
        if settings.app.autoBuffer.enabled {
            gamesChanged()
        } else if settings.recording.startOnLaunch {
            startRecording()
        }
    }

    func refreshSources() async {
        guard permissions.screenRecording else { return }
        do {
            availableSources = try await CaptureSources.available()
        } catch {
            Log.capture.error("Listing sources failed: \(error.localizedDescription, privacy: .public)")
        }
        microphones = MicrophoneOption.all()
    }

    // MARK: System events

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Log.app.info("System will sleep")
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.recorder.systemWillSleep() }
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Log.app.info("System did wake")
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.recorder.systemDidWake() }
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Log.app.info("Displays did sleep")
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.recorder.displaysDidSleep() }
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Log.app.info("Displays did wake")
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.recorder.displaysDidWake() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        })
    }

    private func screensChanged() {
        // Debounced: plugging in a display fires several notifications in a row.
        displayChangeTask?.cancel()
        displayChangeTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            Log.app.info("Display configuration changed")
            await recorder.displaysChanged()
            await refreshSources()
        }
    }

    private func startStatsTimer() {
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStats() }
        }
    }

    @ObservationIgnored private var statsTick = 0

    private func updateStats() {
        guard status.isBuffering else { return }
        let levels = recorder.meters.levels
        status.systemLevel = levels.system
        status.microphoneLevel = levels.microphone
        statsTick += 1
        if statsTick % 4 == 0 {
            status.stats = recorder.buffer.stats
        }
    }
}

struct MicrophoneOption: Identifiable, Hashable {
    let id: String
    let name: String

    static func all() -> [MicrophoneOption] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { MicrophoneOption(id: $0.uniqueID, name: $0.localizedName) }
    }
}
