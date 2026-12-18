import AppKit
import SwiftUI

/// Owns the main window and keeps the Dock icon in line with the user's preference.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show(_ item: SidebarItem? = nil) {
        if let item { model.navigation.selection = item }
        let window = window ?? makeWindow()
        self.window = window
        updateActivationPolicy(windowOpen: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func updateActivationPolicy(windowOpen: Bool? = nil) {
        let open = windowOpen ?? isVisible
        let policy: NSApplication.ActivationPolicy = switch model.settings.app.dockIcon {
        case .always: .regular
        case .never: .accessory
        case .whenWindowOpen: open ? .regular : .accessory
        }
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    private func makeWindow() -> NSWindow {
        let root = MainView()
            .environment(model)
            .environment(model.navigation)
            .environment(model.settings)
            .environment(model.status)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]

        let window = NSWindow(contentViewController: controller)
        window.title = "Shutter"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1120, height: 720))
        window.minSize = NSSize(width: 860, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("ShutterMainWindow")
        if !window.setFrameUsingName("ShutterMainWindow") {
            window.center()
        }
        return window
    }

    func windowWillClose(_ notification: Notification) {
        updateActivationPolicy(windowOpen: false)
    }
}
