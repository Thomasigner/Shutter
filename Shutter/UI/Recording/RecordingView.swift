import AVFoundation
import SwiftUI

struct RecordingView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings
    @Environment(RecorderStatus.self) private var status

    private enum SourceKind: String, CaseIterable, Identifiable {
        case display, application, window
        var id: String { rawValue }
        var label: String {
            switch self {
            case .display: "Display"
            case .application: "App"
            case .window: "Window"
            }
        }
    }

    var body: some View {
        @Bindable var settings = settings
        Form {
            statusSection

            Section {
                Picker("Clip length", selection: $settings.recording.clipSeconds) {
                    ForEach(RecordingSettings.clipPresets, id: \.self) { s in
                        Text("\(s) sec").tag(s)
                    }
                    if !RecordingSettings.clipPresets.contains(settings.recording.clipSeconds),
                       settings.recording.clipSeconds != RecordingSettings.bufferRange.upperBound {
                        Text(Format.bufferLength(settings.recording.clipSeconds)).tag(settings.recording.clipSeconds)
                    }
                    Text("Entire buffer").tag(RecordingSettings.bufferRange.upperBound)
                }
                .pickerStyle(.menu)

                LabeledContent {
                    HStack {
                        Slider(value: bufferBinding, in: Double(RecordingSettings.bufferRange.lowerBound)...Double(RecordingSettings.bufferRange.upperBound), step: 30)
                        Text(Format.bufferLength(settings.recording.bufferSeconds))
                            .monospacedDigit()
                            .frame(width: 80, alignment: .trailing)
                    }
                } label: {
                    Text("Buffer length")
                    Text("How far back Shutter keeps. Uses about \(Format.bytes(settings.recording.estimatedBufferBytes)) of memory.")
                }
            } header: {
                Text("Instant Replay")
            } footer: {
                Text("Pressing \(settings.hotkeys[.saveReplay]?.displayString ?? "the save shortcut") saves the last \(Format.bufferLength(settings.recording.effectiveClipSeconds)). Nothing is written to disk until you save.")
            }

            Section("Video") {
                Picker("Resolution", selection: $settings.recording.resolution) {
                    ForEach(CaptureResolution.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Frame rate", selection: $settings.recording.frameRate) {
                    ForEach(FrameRate.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Quality", selection: $settings.recording.quality) {
                    ForEach(RecordingQuality.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Codec", selection: $settings.recording.codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Bitrate", value: "\(settings.recording.videoBitrate / 1_000_000) Mbps, hardware encoded")
                Toggle("Show mouse pointer", isOn: $settings.recording.showsCursor)
            }

            sourceSection

            audioSection

            AutomaticSection()

            Section {
                Toggle("Start buffering when Shutter opens", isOn: $settings.recording.startOnLaunch)
                    .disabled(settings.app.autoBuffer.enabled)
            } footer: {
                if settings.app.autoBuffer.enabled {
                    Text("Game mode decides when the buffer runs.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Recording")
        .task { await model.refreshSources() }
    }

    private var bufferBinding: Binding<Double> {
        Binding(
            get: { Double(settings.recording.bufferSeconds) },
            set: { settings.recording.bufferSeconds = Int($0) }
        )
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(status.isBuffering ? Color.red : .secondary)
                    .frame(width: 40)
                    .symbolEffect(.pulse, isActive: status.state == .starting)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        StatusDot(state: status.state, saving: status.isSaving)
                        Text(status.headline).font(.headline)
                    }
                    if status.isBuffering {
                        Text("\(status.sourceDescription) · \(Format.resolution(width: status.outputWidth, height: status.outputHeight)) · \(settings.recording.frameRate.label) · \(Format.bytes(Int64(status.stats.bytes))) in memory")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        BufferProgress(seconds: status.stats.seconds, limit: settings.recording.bufferSeconds)
                            .frame(maxWidth: 360)
                    }
                    if let detail = status.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    if let notice = status.notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if let error = status.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if status.state == .permissionDenied {
                        Button("Open System Settings") { model.permissions.requestScreenRecording() }
                            .buttonStyle(.glassProminent)
                        Button("Reset and Ask Again") { model.permissions.resetScreenRecording() }
                            .buttonStyle(.glass)
                            .help("Use this if Shutter already shows as allowed in System Settings")
                    } else {
                        Button {
                            model.saveReplay()
                        } label: {
                            Label("Save Clip", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(!status.isBuffering)
                        Button(status.state == .idle ? "Start Buffer" : "Stop Buffer") {
                            status.state == .idle ? model.startRecording() : model.stopRecording()
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: Source

    private var sourceKind: Binding<SourceKind> {
        Binding(
            get: {
                switch settings.recording.source {
                case .display: .display
                case .application: .application
                case .window: .window
                }
            },
            set: { kind in
                switch kind {
                case .display:
                    settings.recording.source = .mainDisplay
                case .application:
                    if let app = model.availableSources.applications.first {
                        settings.recording.source = .application(bundleID: app.bundleID, name: app.name)
                    }
                case .window:
                    if let w = model.availableSources.windows.first {
                        settings.recording.source = .window(id: w.id, title: w.title, appName: w.appName)
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var sourceSection: some View {
        @Bindable var settings = settings
        Section {
            Picker("Capture", selection: sourceKind) {
                ForEach(SourceKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            switch settings.recording.source {
            case .display:
                Picker("Display", selection: $settings.recording.source) {
                    Text("Main Display").tag(CaptureSource.mainDisplay)
                    ForEach(model.availableSources.displays) { d in
                        Text("\(d.name) (\(Format.resolution(width: d.pixelWidth, height: d.pixelHeight)))").tag(CaptureSource.display(id: d.id))
                    }
                }
            case .application:
                Picker("App", selection: $settings.recording.source) {
                    if case .application(let id, let name) = settings.recording.source,
                       !model.availableSources.applications.contains(where: { $0.bundleID == id }) {
                        Text("\(name) (not running)").tag(settings.recording.source)
                    }
                    ForEach(model.availableSources.applications) { app in
                        Text(app.name).tag(CaptureSource.application(bundleID: app.bundleID, name: app.name))
                    }
                }
            case .window:
                Picker("Window", selection: $settings.recording.source) {
                    if case .window(let id, let title, let app) = settings.recording.source,
                       !model.availableSources.windows.contains(where: { $0.id == id }) {
                        Text("\(app) — \(title.isEmpty ? "Untitled" : title) (closed)").tag(settings.recording.source)
                    }
                    ForEach(model.availableSources.windows) { w in
                        Text("\(w.appName) — \(w.title.isEmpty ? "Untitled" : w.title)")
                            .tag(CaptureSource.window(id: w.id, title: w.title, appName: w.appName))
                    }
                }
            }
        } header: {
            HStack {
                Text("Capture Source")
                Spacer()
                Button {
                    Task { await model.refreshSources() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh the list of displays, apps and windows")
            }
        } footer: {
            Text(sourceFooter)
        }
    }

    private var sourceFooter: String {
        switch settings.recording.source {
        case .display: "Records everything on the display. Shutter's own windows are left out."
        case .application: "Records only this app's windows. If it quits, Shutter falls back to the main display."
        case .window: "Records a single window, even when it's covered. If it closes, Shutter falls back to the main display."
        }
    }

    // MARK: Audio

    @ViewBuilder
    private var audioSection: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.recording.captureSystemAudio) {
                Text("System audio")
                Text("Game and app sound. Shutter's own sounds are excluded.")
            }
            if settings.recording.captureSystemAudio && status.isBuffering {
                LevelMeterView(level: status.systemLevel)
            }

            Toggle(isOn: micBinding) {
                Text("Microphone")
                Text("Mixed in with system audio, and also kept on its own so you can balance the two in the editor.")
            }
            if settings.recording.captureMicrophone {
                if !model.permissions.microphoneGranted {
                    HStack {
                        Label("Microphone access is off.", systemImage: "mic.slash")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { Task { await model.permissions.requestMicrophone() } }
                    }
                }
                Picker("Input", selection: $settings.recording.microphoneID) {
                    Text("System Default").tag(String?.none)
                    ForEach(model.microphones) { mic in
                        Text(mic.name).tag(Optional(mic.id))
                    }
                }
                LabeledContent("Volume") {
                    HStack {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        Slider(value: $settings.recording.microphoneGain, in: 0...2)
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                        Text("\(Int(settings.recording.microphoneGain * 100))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                if status.isBuffering {
                    LevelMeterView(level: status.microphoneLevel)
                }
            }
        } header: {
            Text("Audio")
        }
    }

    private var micBinding: Binding<Bool> {
        Binding(
            get: { settings.recording.captureMicrophone },
            set: { on in
                settings.recording.captureMicrophone = on
                if on && model.permissions.microphone == .notDetermined {
                    Task { await model.permissions.requestMicrophone() }
                }
            }
        )
    }
}

/// Game mode: buffer only while a game is running.
private struct AutomaticSection: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        let auto = settings.app.autoBuffer
        Section {
            Toggle(isOn: $settings.app.autoBuffer.enabled) {
                Text("Only buffer while playing games")
                Text("Starts when a game opens and stops a minute after the last one quits, so nothing is recorded the rest of the time.")
            }
            if auto.enabled {
                if model.games.games.isEmpty {
                    LabeledContent("Playing now", value: "No games running")
                } else {
                    ForEach(model.games.games) { game in
                        LabeledContent {
                            if auto.extraGames[game.id] == nil {
                                Button("Not a Game") {
                                    settings.app.autoBuffer.excluded[game.id] = game.name
                                }
                                .controlSize(.small)
                            }
                        } label: {
                            Label(game.name, systemImage: "gamecontroller.fill")
                        }
                    }
                }

                ForEach(auto.extraGames.sorted { $0.value < $1.value }, id: \.key) { id, name in
                    LabeledContent {
                        Button("Remove") { settings.app.autoBuffer.extraGames[id] = nil }
                            .controlSize(.small)
                    } label: {
                        Label(name, systemImage: "plus.circle")
                    }
                }

                Menu("Add a Game…") {
                    let candidates = addableApps
                    if candidates.isEmpty {
                        Text("Open the game first, then add it here")
                    }
                    ForEach(candidates, id: \.id) { app in
                        Button(app.name) {
                            settings.app.autoBuffer.excluded[app.id] = nil
                            settings.app.autoBuffer.extraGames[app.id] = app.name
                        }
                    }
                }
                .fixedSize()

                if !auto.excluded.isEmpty {
                    DisclosureGroup("Not treated as games (\(auto.excluded.count))") {
                        ForEach(auto.excluded.sorted { $0.value < $1.value }, id: \.key) { id, name in
                            LabeledContent(name) {
                                Button("Restore") { settings.app.autoBuffer.excluded[id] = nil }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Game Mode")
        } footer: {
            if auto.enabled {
                Text("Shutter knows popular games like Roblox, Minecraft and League of Legends, and recognizes others by their App Store category or by being in a Steam, Epic or GOG library. Add anything Shutter misses.")
            }
        }
    }

    /// Running apps that aren't already treated as games.
    private var addableApps: [RunningGame] {
        let known = Set(model.games.games.map(\.id))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RunningGame? in
                guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, !known.contains(id) else { return nil }
                return RunningGame(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
