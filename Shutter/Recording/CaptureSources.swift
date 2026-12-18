import AppKit
import ScreenCaptureKit

struct DisplayOption: Identifiable, Hashable, Sendable {
    let id: UInt32
    let name: String
    let pixelWidth: Int
    let pixelHeight: Int
    let isMain: Bool
}

struct ApplicationOption: Identifiable, Hashable, Sendable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
}

struct WindowOption: Identifiable, Hashable, Sendable {
    let id: UInt32
    let title: String
    let appName: String
}

struct AvailableSources: Sendable {
    var displays: [DisplayOption] = []
    var applications: [ApplicationOption] = []
    var windows: [WindowOption] = []
}

/// A capture target resolved against the current shareable content.
struct ResolvedSource: @unchecked Sendable {
    let filter: SCContentFilter
    let pixelSize: CGSize
    let description: String
    /// Set when the requested source was gone and we fell back to a display.
    let fallbackReason: String?
}

@MainActor
enum CaptureSources {
    /// Shutter's own windows (HUD, popover, main window) are left out of display captures.
    static var excludesOwnApp = true

    static func available() async throws -> AvailableSources {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        let mainID = CGMainDisplayID()

        let displays = content.displays.map { d in
            DisplayOption(
                id: d.displayID,
                name: displayName(for: d.displayID),
                pixelWidth: Int(CGDisplayPixelsWide(d.displayID)) * scale(for: d.displayID),
                pixelHeight: Int(CGDisplayPixelsHigh(d.displayID)) * scale(for: d.displayID),
                isMain: d.displayID == mainID
            )
        }

        let appsWithWindows = Set(content.windows.filter { $0.isOnScreen && $0.windowLayer == 0 }
            .compactMap { $0.owningApplication?.bundleIdentifier })
        let apps = content.applications
            .filter { !$0.bundleIdentifier.isEmpty && $0.bundleIdentifier != ownBundle && appsWithWindows.contains($0.bundleIdentifier) }
            .map { ApplicationOption(bundleID: $0.bundleIdentifier, name: $0.applicationName) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let windows = content.windows
            .filter { $0.windowLayer == 0 && $0.isOnScreen && $0.frame.width >= 160 && $0.frame.height >= 120 }
            .filter { $0.owningApplication?.bundleIdentifier != ownBundle }
            .compactMap { w -> WindowOption? in
                guard let app = w.owningApplication else { return nil }
                return WindowOption(id: w.windowID, title: w.title ?? "", appName: app.applicationName)
            }
            .sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }

        return AvailableSources(displays: displays, applications: apps, windows: windows)
    }

    static func resolve(_ source: CaptureSource) async throws -> ResolvedSource {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw ShutterError.screenRecordingDenied }
            throw ShutterError.captureFailed(error.localizedDescription)
        }
        let own = excludesOwnApp ? content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier } : []

        func displayFilter(_ id: UInt32?, fallback: String?) throws -> ResolvedSource {
            let wanted = id ?? CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == wanted })
                ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first
            else { throw ShutterError.noDisplay }
            var reason = fallback
            if reason == nil, let id, display.displayID != id {
                reason = "The selected display was disconnected. Recording the main display instead."
            }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            return ResolvedSource(filter: filter, pixelSize: pixelSize(of: filter),
                                  description: displayName(for: display.displayID), fallbackReason: reason)
        }

        switch source {
        case .display(let id):
            return try displayFilter(id, fallback: nil)

        case .application(let bundleID, let name):
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                return try displayFilter(nil, fallback: "\(name) isn't running. Recording the main display instead.")
            }
            let appWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == bundleID && $0.windowLayer == 0 }
            let anchor = appWindows.first(where: \.isOnScreen) ?? appWindows.first
            let display = anchor.flatMap { w in content.displays.first { $0.frame.intersects(w.frame) } }
                ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first
            guard let display else { throw ShutterError.noDisplay }
            let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            return ResolvedSource(filter: filter, pixelSize: pixelSize(of: filter), description: name, fallbackReason: nil)

        case .window(let id, let title, let appName):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                let label = title.isEmpty ? appName : title
                return try displayFilter(nil, fallback: "“\(label)” was closed. Recording the main display instead.")
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            return ResolvedSource(filter: filter, pixelSize: pixelSize(of: filter),
                                  description: title.isEmpty ? appName : title, fallbackReason: nil)
        }
    }

    private static func pixelSize(of filter: SCContentFilter) -> CGSize {
        let scale = CGFloat(filter.pointPixelScale)
        return CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
    }

    private static func scale(for displayID: UInt32) -> Int {
        guard let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 else { return 1 }
        return max(1, mode.pixelWidth / mode.width)
    }

    static func displayName(for id: UInt32) -> String {
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) {
            return screen.localizedName
        }
        return CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)"
    }
}
