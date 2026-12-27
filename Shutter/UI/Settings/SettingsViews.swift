import ServiceManagement
import SwiftUI

struct SettingsDetail: View {
    let pane: SettingsPane

    var body: some View {
        Group {
            switch pane {
            case .general: GeneralSettings()
            case .shortcuts: ShortcutSettings()
            case .storage: StorageSettings()
            case .export: ExportDefaults()
            case .discord: DiscordSettingsView()
            case .permissions: PermissionSettings()
            case .about: AboutView()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(pane.title)
    }
}

private struct GeneralSettings: View {
    @Environment(SettingsStore.self) private var settings
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle(isOn: loginBinding) {
                    Text("Open Shutter at login")
                    Text("Keeps the replay buffer ready without you having to remember to start it.")
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.orange)
                }
                Toggle("Show the main window when Shutter opens", isOn: $settings.app.showWindowOnLaunch)
                Picker("Show Dock icon", selection: $settings.app.dockIcon) {
                    ForEach(DockIconPolicy.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("App")
            } footer: {
                Text("Shutter always lives in the menu bar. You can find it in Launchpad and Spotlight too.")
            }

            Section("When a Clip Is Saved") {
                Toggle("Play a sound", isOn: $settings.app.playSoundOnSave)
                Toggle("Show a confirmation", isOn: $settings.app.notifyOnSave)
                Toggle(isOn: $settings.app.nameClipsAfterApp) {
                    Text("Name clips after the app you're using")
                    Text("For example “Hollow Knight 2026-12-18 at 21.42.10” instead of “Replay …”.")
                }
            }

            UpdateSettingsSection()
        }
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    loginError = nil
                } catch {
                    loginError = "Couldn't change the login item: \(error.localizedDescription)"
                    Log.app.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
                }
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        )
    }
}

private struct ShortcutSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        Form {
            Section {
                ForEach(HotkeyAction.allCases) { action in
                    ShortcutRow(action: action)
                }
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("These work from any app, including fullscreen games, and need no extra permissions.")
            }

            Section {
                Button("Restore Default Shortcuts") {
                    settings.hotkeys = .defaults
                }
                .disabled(settings.hotkeys == .defaults)
            }

            Section("How Global Shortcuts Work on macOS") {
                Label {
                    Text("Shutter registers its shortcuts with the system, so the keystroke goes to Shutter and not to the game you're playing.")
                } icon: {
                    Image(systemName: "keyboard")
                }
                Label {
                    Text("While a password field or an app using Secure Keyboard Entry is focused, macOS doesn't deliver any shortcuts. Switch away from it and they work again.")
                } icon: {
                    Image(systemName: "lock")
                }
                Label {
                    Text("A few games read the keyboard at a low level and may react to the keys too. If that happens, pick a combination the game doesn't use.")
                } icon: {
                    Image(systemName: "gamecontroller")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutRow: View {
    let action: HotkeyAction
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings
    @State private var problem: String?

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                ShortcutRecorder(combo: settings.hotkeys[action], onRecordingChange: { model.hotkeys.setSuspended($0) }) { combo in
                    assign(combo)
                }
                Button {
                    settings.hotkeys[action] = HotkeyBindings.defaults[action]
                    problem = nil
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                }
                .buttonStyle(.borderless)
                .disabled(settings.hotkeys[action] == HotkeyBindings.defaults[action])
                .help("Reset to \(HotkeyBindings.defaults[action]?.displayString ?? "default")")
            }
        } label: {
            Label {
                Text(action.title)
                if let message = problem ?? model.hotkeys.failures[action] {
                    Text(message).foregroundStyle(.orange)
                } else {
                    Text(action.detail)
                }
            } icon: {
                Image(systemName: action.symbol)
            }
        }
    }

    private func assign(_ combo: KeyCombo?) {
        guard let combo else {
            settings.hotkeys[action] = nil
            problem = nil
            return
        }
        if let error = combo.validationError {
            problem = error
            return
        }
        if let other = settings.hotkeys.action(using: combo, except: action) {
            problem = "\(combo.displayString) is already used for “\(other.title)”."
            return
        }
        if SystemShortcuts.conflicts(with: combo) {
            problem = "\(combo.displayString) is a macOS system shortcut. Choose another, or turn it off in System Settings › Keyboard › Keyboard Shortcuts."
            return
        }
        problem = nil
        settings.hotkeys[action] = combo
    }
}

/// Click to record, then press the new combination. Esc cancels, Delete clears.
struct ShortcutRecorder: View {
    let combo: KeyCombo?
    var onRecordingChange: (Bool) -> Void = { _ in }
    let onChange: (KeyCombo?) -> Void

    @State private var recording = false
    @State private var monitor: Any?
    @State private var liveModifiers = ""

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(label)
                .font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(recording ? Color.accentColor : combo == nil ? .secondary : .primary)
                .frame(minWidth: 110)
        }
        .buttonStyle(.bordered)
        .help(recording ? "Press a key combination. Esc cancels, Delete clears." : "Click to change")
        .onDisappear { stop() }
    }

    private var label: String {
        if recording { return liveModifiers.isEmpty ? "Type shortcut…" : liveModifiers }
        return combo?.displayString ?? "None"
    }

    private func start() {
        recording = true
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let isFlags = event.type == .flagsChanged
            let combo = KeyCombo(event: event)
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            MainActor.assumeIsolated {
                handle(isFlags: isFlags, combo: combo, flags: flags)
            }
            return nil
        }
    }

    private func handle(isFlags: Bool, combo: KeyCombo, flags: NSEvent.ModifierFlags) {
        if isFlags {
            liveModifiers = combo.modifierSymbols
            return
        }
        let plain = flags.intersection([.command, .option, .control]).isEmpty
        switch Int(combo.keyCode) {
        case 53 where flags.isEmpty:
            stop()
        case 51 where plain, 117 where plain:
            onChange(nil)
            stop()
        default:
            onChange(combo)
            stop()
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        liveModifiers = ""
        if recording {
            recording = false
            onRecordingChange(false)
        }
    }
}

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        let storage = model.storage
        Form {
            Section("Clips Folder") {
                LabeledContent("Location") {
                    Text(settings.clipsDirectory.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .truncationMode(.middle)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Choose…", action: chooseFolder)
                    Button("Show in Finder") {
                        let dir = settings.clipsDirectory
                        do {
                            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        } catch {
                            Log.library.error("Couldn't create clips folder: \(error.localizedDescription, privacy: .public)")
                        }
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                    if settings.app.clipsDirectoryPath != nil {
                        Button("Use Default") { settings.app.clipsDirectoryPath = nil }
                    }
                }
                Text("New clips are saved here. Clips you already have stay where they are.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Usage") {
                LabeledContent("Shutter clips", value: Format.bytes(storage.usedBytes))
                LabeledContent("Available on \(storage.volumeName ?? "disk")",
                               value: storage.availableBytes.map(Format.bytes) ?? "Unknown")
                if let free = storage.availableBytes, free < 5_000_000_000 {
                    Label("Disk space is low. Saving clips may fail.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Toggle("Limit how much space clips can use", isOn: $settings.app.cleanup.enabled)
                if settings.app.cleanup.enabled {
                    LabeledContent("Maximum") {
                        Picker("Maximum", selection: $settings.app.cleanup.maxBytes) {
                            ForEach([10, 25, 50, 100, 200, 500], id: \.self) { gb in
                                Text("\(gb) GB").tag(Int64(gb) * 1_000_000_000)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle("Also remove clips that have edits", isOn: $settings.app.cleanup.includeEditedClips)
                    let pending = storage.cleanupCandidates()
                    if !pending.isEmpty {
                        HStack {
                            Text("\(pending.count) \(pending.count == 1 ? "clip is" : "clips are") over the limit.")
                            Spacer()
                            Button("Move to Trash Now") { model.applyCleanupPolicy() }
                        }
                    }
                }
            } header: {
                Text("Automatic Cleanup")
            } footer: {
                Text("Off by default. When on, the oldest clips go to the Trash after a save pushes Shutter over the limit. Favorites are never removed, and you're told every time it happens.")
            }
        }
        .onAppear { storage.refresh() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = settings.clipsDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            model.showHUD?(HUDMessage(kind: .error, title: "Folder Not Writable", detail: "Shutter can't save clips to \(url.lastPathComponent).", clipID: nil))
            return
        }
        settings.app.clipsDirectoryPath = url.path
    }
}

private struct ExportDefaults: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Resolution", selection: $settings.app.export.resolution) {
                    ForEach(ExportResolution.allCases) { Text($0.label).tag($0) }
                }
                Picker("Format", selection: $settings.app.export.codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Editor Export Defaults")
            } footer: {
                Text("H.264 plays everywhere. HEVC makes smaller files at the same quality, but some websites and older devices can't play it. Both use your Mac's hardware encoder.")
            }

            ShareSettingsSection()
        }
    }
}

private struct PermissionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let p = model.permissions
        Form {
            Section {
                PermissionRow(
                    symbol: "rectangle.dashed.badge.record", title: "Screen & System Audio Recording",
                    detail: "Required. Lets Shutter keep the replay buffer of your screen and game audio.",
                    granted: p.screenRecording,
                    action: ("Open Settings", { p.requestScreenRecording() })
                )
                if !p.screenRecording {
                    HStack {
                        Text("Shows as on in System Settings but still not working? Reset Shutter's entry and allow it again, then relaunch if asked.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset and Ask Again") { p.resetScreenRecording() }.controlSize(.small)
                        Button("Relaunch") { p.relaunch() }.controlSize(.small)
                    }
                }
                PermissionRow(
                    symbol: "mic", title: "Microphone",
                    detail: "Optional. Only needed if you turn on microphone capture.",
                    granted: p.microphoneGranted,
                    action: ("Allow", { Task { await p.requestMicrophone() } })
                )
                if p.microphone == .denied {
                    HStack {
                        Text("Allowed in System Settings but still showing as off? Reset the entry and allow it again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset and Ask Again") { Task { await p.resetMicrophone() } }.controlSize(.small)
                    }
                }
                PermissionRow(
                    symbol: "command", title: "Global Shortcuts",
                    detail: "No permission needed. Shutter uses the system's hotkey registration, not keyboard monitoring.",
                    granted: true, action: nil
                )
            } footer: {
                Text("Shutter never turns on capture without Screen Recording permission, and checks again when you come back from System Settings.")
            }
        }
        .onAppear { p.refresh() }
    }
}

struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let action: (String, () -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.green)
            } else if let action {
                Button(action.0, action: action.1)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AboutView: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 96, height: 96)
                    Text("Shutter").font(.largeTitle.weight(.semibold))
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))")
                        .foregroundStyle(.secondary)
                    Text("Instant replay for your Mac. Shutter keeps the last few minutes of your screen in memory and saves them only when you ask.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            Section("Under the Hood") {
                LabeledContent("Capture", value: "ScreenCaptureKit")
                LabeledContent("Encoding", value: "VideoToolbox, hardware H.264 / HEVC")
                LabeledContent("Replay buffer", value: "In memory, written only on save")
                LabeledContent("Editing", value: "AVFoundation + Core Image, non-destructive")
            }
        }
    }
}
