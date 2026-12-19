import AppKit
import Observation
import SwiftUI

/// The status item is Shutter's primary entry point. Left click opens the popover, right click
/// shows a short menu. The icon reflects the recorder state.
@MainActor
final class MenuBarController: NSObject {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private var pulse: Task<Void, Never>?

    var openWindow: ((SidebarItem?) -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init()

        popover.behavior = .transient
        popover.animates = true
        let content = MenuBarPopover(
            openWindow: { [weak self] item in
                self?.popover.performClose(nil)
                self?.openWindow?(item)
            },
            quit: { NSApp.terminate(nil) }
        )
        .environment(model)
        .environment(model.settings)
        .environment(model.status)
        popover.contentViewController = NSHostingController(rootView: content)

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Shutter")
        }
        statusItem.autosaveName = "ShutterStatusItem"
        updateIcon()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = model.status.state
            _ = model.status.savesInFlight
            _ = model.status.lastSaved
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateIcon()
                self?.observe()
            }
        }
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let status = model.status
        let (symbol, label, dimmed): (String, String, Bool) = switch status.state {
        case .buffering where status.isSaving: ("arrow.down.circle.fill", "Saving clip", false)
        case .buffering: ("camera.aperture", "Buffering", false)
        case .starting: ("camera.aperture", "Starting", true)
        case .idle: ("camera.aperture", "Replay buffer off", true)
        case .suspended: ("moon.zzz", "Paused while the screen is off", true)
        case .permissionDenied: ("exclamationmark.triangle", "Needs Screen Recording access", false)
        case .failed: ("exclamationmark.triangle", "Capture interrupted", false)
        }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = dimmed
        button.toolTip = "Shutter — \(label)"

        if let saved = status.lastSaved, Date().timeIntervalSince(saved) < 1, !status.isSaving {
            flashSaved()
        }
    }

    private func flashSaved() {
        pulse?.cancel()
        guard let button = statusItem.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let check = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Clip saved")?.withSymbolConfiguration(config)
        check?.isTemplate = true
        button.image = check
        pulse = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.updateIconWithoutFlash()
        }
    }

    private func updateIconWithoutFlash() {
        let saved = model.status.lastSaved
        model.status.lastSaved = nil
        updateIcon()
        model.status.lastSaved = saved
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            Task { await model.refreshSources() }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        let save = NSMenuItem(title: "Save Instant Replay", action: #selector(saveReplay), keyEquivalent: "")
        save.target = self
        save.isEnabled = model.status.isBuffering
        menu.addItem(save)
        let marker = NSMenuItem(title: "Add Marker", action: #selector(addMarker), keyEquivalent: "")
        marker.target = self
        marker.isEnabled = model.status.isBuffering
        menu.addItem(marker)
        let toggle = NSMenuItem(title: model.status.state == .idle ? "Start Replay Buffer" : "Stop Replay Buffer",
                                action: #selector(toggleRecording), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Shutter", action: #selector(openMain), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Shutter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func saveReplay() { model.saveReplay() }
    @objc private func addMarker() { model.addMarker() }
    @objc private func toggleRecording() { model.toggleRecording() }
    @objc private func openMain() { openWindow?(nil) }
}
