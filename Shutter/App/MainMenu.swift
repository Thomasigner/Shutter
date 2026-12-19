import AppKit

/// The menu bar shown while Shutter's window is active. Built in code because there's no storyboard.
@MainActor
enum MainMenu {
    static func make(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = NSMenu(title: "Shutter")
        app.addItem(item("About Shutter", #selector(AppDelegate.showAbout), target: target))
        app.addItem(item("Check for Updates…", #selector(UpdateMenuTarget.checkForUpdates), target: UpdateMenuTarget.shared))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(AppDelegate.showSettings), key: ",", target: target))
        app.addItem(.separator())
        let services = NSMenu()
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        app.addItem(item("Hide Shutter", #selector(NSApplication.hide(_:)), key: "h"))
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(hideOthers)
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("Quit Shutter", #selector(NSApplication.terminate(_:)), key: "q"))
        add(app, to: main)

        let file = NSMenu(title: "File")
        file.addItem(item("Save Instant Replay", #selector(AppDelegate.saveReplay), target: target))
        file.addItem(item("Add Marker", #selector(AppDelegate.addMarker), target: target))
        file.addItem(item("Start or Stop Replay Buffer", #selector(AppDelegate.toggleRecording), target: target))
        file.addItem(.separator())
        file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), key: "w"))
        add(file, to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), key: "z"))
        let redo = item("Redo", Selector(("redo:")), key: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), key: "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), key: "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), key: "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), key: "a"))
        add(edit, to: main)

        let view = NSMenu(title: "View")
        let sidebar = item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), key: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        view.addItem(sidebar)
        let fullScreen = item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        view.addItem(fullScreen)
        add(view, to: main)

        let window = NSMenu(title: "Window")
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        window.addItem(item("Clip Library", #selector(AppDelegate.showLibrary), key: "1", target: target))
        window.addItem(item("Editor", #selector(AppDelegate.showEditor), key: "2", target: target))
        window.addItem(item("Recording", #selector(AppDelegate.showRecording), key: "3", target: target))
        NSApp.windowsMenu = window
        add(window, to: main)

        let help = NSMenu(title: "Help")
        NSApp.helpMenu = help
        add(help, to: main)

        return main
    }

    private static func item(_ title: String, _ action: Selector?, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }

    private static func add(_ submenu: NSMenu, to main: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        main.addItem(item)
    }
}

/// Menu items hold their target weakly, so this lives for the whole run.
@MainActor
private final class UpdateMenuTarget: NSObject {
    static let shared = UpdateMenuTarget()

    @objc func checkForUpdates() {
        Updater.shared.checkNow()
    }
}
