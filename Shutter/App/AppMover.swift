import AppKit

/// Offers to move Shutter into Applications when it's run from somewhere else, such as Downloads.
/// Apps opened straight from a download are run from a hidden, read-only copy ("App
/// Translocation"), where Shutter can't update itself and permissions get attached to a path that
/// changes from launch to launch.
@MainActor
enum AppMover {
    private static let declinedKey = "appMover.declined"

    static var isTranslocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    static var isInApplications: Bool {
        let path = Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return path == "/Applications" || path.hasPrefix("/Applications/") || path == home || path.hasPrefix(home + "/")
    }

    /// Returns true when Shutter is moving and about to relaunch, so launch should stop.
    static func offerMoveIfNeeded() -> Bool {
        #if DEBUG
        return false
        #else
        guard !isInApplications else { return false }
        if !isTranslocated && UserDefaults.standard.bool(forKey: declinedKey) { return false }

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move Shutter to your Applications folder?"
        alert.informativeText = "Shutter is running from \(isTranslocated ? "a download" : "outside Applications"). In Applications it can update itself, and macOS keeps its Screen Recording permission."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        if !isTranslocated {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't ask again"
        }
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: declinedKey)
        }
        guard response == .alertFirstButtonReturn else { return false }

        do {
            let destination = try move()
            relaunch(at: destination)
            return true
        } catch {
            Log.app.error("Move to Applications failed: \(error.localizedDescription, privacy: .public)")
            let failure = NSAlert()
            failure.messageText = "Couldn't move Shutter"
            failure.informativeText = "\(error.localizedDescription)\n\nYou can drag Shutter into Applications yourself in Finder."
            failure.runModal()
            return false
        }
        #endif
    }

    private static func move() throws -> URL {
        let fm = FileManager.default
        var folder = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if !fm.isWritableFile(atPath: folder.path) {
            folder = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let destination = folder.appendingPathComponent("Shutter.app")
        if fm.fileExists(atPath: destination.path) {
            try fm.trashItem(at: destination, resultingItemURL: nil)
        }
        // A translocated bundle can't be moved, only read, so copy it.
        try run("/usr/bin/ditto", [Bundle.main.bundlePath, destination.path])
        // The copy keeps the download's quarantine flag, which would translocate it again.
        try run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destination.path])
        Log.app.notice("Moved Shutter to \(destination.path, privacy: .public)")
        return destination
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ShutterError.writerFailed("\(URL(fileURLWithPath: tool).lastPathComponent) exited with \(process.terminationStatus)")
        }
    }

    private static func relaunch(at app: URL) {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        do {
            try helper.run()
        } catch {
            Log.app.error("Couldn't relaunch after moving: \(error.localizedDescription, privacy: .public)")
        }
        NSApp.terminate(nil)
    }
}
