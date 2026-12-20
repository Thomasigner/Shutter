import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var windows: WindowManager?
    private var menuBar: MenuBarController?
    private let hud = MainActor.assumeIsolated { HUDController() }
    private var terminating = false

    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { launch() }
    }

    @MainActor
    private func launch() {
        guard !Self.isRunningTests else { return }
        Log.app.info("Shutter \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?", privacy: .public) launching")

        #if DEBUG
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.run()
            return
        }
        #endif

        if let existing = Self.otherRunningInstance() {
            // Already running: bring that copy's window forward instead of starting a second one.
            Log.app.notice("Shutter is already running (pid \(existing.processIdentifier)); handing over")
            if let url = existing.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            NSApp.terminate(nil)
            return
        }

        if AppMover.offerMoveIfNeeded() { return }

        let model = Self.makeModel()
        let windows = WindowManager(model: model)
        let menuBar = MenuBarController(model: model)
        self.model = model
        self.windows = windows
        self.menuBar = menuBar

        NSApp.mainMenu = MainMenu.make(target: self)
        model.openWindow = { [weak windows] item in windows?.show(item) }
        model.showHUD = { [weak hud] message in hud?.show(message) }
        menuBar.openWindow = { [weak windows] item in windows?.show(item) }
        hud.onClick = { [weak windows, weak model] message in
            guard let id = message.clipID else { return }
            model?.navigation.playingClipID = id
            windows?.show(.allClips)
        }
        model.onDockPolicyChange = { [weak windows] in windows?.updateActivationPolicy() }

        model.launch()
        windows.updateActivationPolicy(windowOpen: false)
        if !model.settings.app.hasCompletedOnboarding || model.settings.app.showWindowOnLaunch {
            windows.show()
        }
    }

    private static func otherRunningInstance() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != me && !$0.isTerminated }
    }

    @MainActor
    private static func makeModel() -> AppModel {
        #if DEBUG
        // Development runs against a throwaway library and settings: SHUTTER_SANDBOX=/some/dir
        if let path = ProcessInfo.processInfo.environment["SHUTTER_SANDBOX"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let suite = "dev.shutter.sandbox." + path.unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
            let settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
            if settings.app.clipsDirectoryPath == nil {
                settings.app.clipsDirectoryPath = root.appendingPathComponent("Clips").path
            }
            Log.app.info("Sandboxed at \(path, privacy: .public)")
            return AppModel(settings: settings, supportDirectory: root.appendingPathComponent("Support"))
        }
        #endif
        return AppModel()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { windows?.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = MainActor.assumeIsolated({ model }), !terminating else { return .terminateNow }
        terminating = true
        Log.app.info("Terminating: stopping capture and finishing saves")
        let recorder = MainActor.assumeIsolated { model.prepareForQuit() }

        // While AppKit waits for our reply it runs a nested event loop, and if terminate was called
        // from a main-queue block that loop can't run other main-queue work. So the shutdown runs off
        // the main thread, and the reply is scheduled on the run loop (which that nested loop does
        // service) rather than on the main queue. A stuck capture or save can't hold up quitting
        // for more than 20 seconds.
        let once = Once()
        let finish: @Sendable () -> Void = {
            guard once.claim() else { return }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        Task.detached {
            await recorder.shutdown()
            finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
            Log.app.error("Shutdown took too long; quitting anyway")
            finish()
        }
        return .terminateLater
    }

    // MARK: Menu actions

    @MainActor @objc func showAbout() { windows?.show(.settings(.about)) }
    @MainActor @objc func showSettings() { windows?.show(.settings(.general)) }
    @MainActor @objc func showLibrary() { windows?.show(.allClips) }
    @MainActor @objc func showEditor() { windows?.show(.editor) }
    @MainActor @objc func showRecording() { windows?.show(.recording) }
    @MainActor @objc func saveReplay() { model?.saveReplay() }
    @MainActor @objc func addMarker() { model?.addMarker() }
    @MainActor @objc func toggleRecording() { model?.toggleRecording() }
}
