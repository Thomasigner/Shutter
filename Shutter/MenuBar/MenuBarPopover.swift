import SwiftUI

struct MenuBarPopover: View {
    let openWindow: (SidebarItem?) -> Void
    let quit: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings
    @Environment(RecorderStatus.self) private var status

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            stateCard
            saveButton
            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Shutter")
                .font(.headline)
            Spacer()
            HStack(spacing: 6) {
                StatusDot(state: status.state, saving: status.isSaving)
                Text(status.headline)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var stateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch status.state {
            case .buffering:
                BufferProgress(seconds: status.stats.seconds, limit: settings.recording.bufferSeconds)
                HStack {
                    Label(status.sourceDescription, systemImage: "display")
                    Spacer()
                    Text(verbatim: "\(min(status.outputWidth, status.outputHeight))p · \(settings.recording.frameRate.rawValue) fps")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            case .permissionDenied:
                Text("Shutter needs Screen Recording permission to buffer your screen.")
                    .font(.callout)
                HStack {
                    Button("Open System Settings") { model.permissions.requestScreenRecording() }
                    Button("Reset and Ask Again") { model.permissions.resetScreenRecording() }
                        .help("Use this if Shutter already shows as allowed in System Settings")
                }
                .controlSize(.small)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                Text("Retrying automatically.").font(.caption).foregroundStyle(.secondary)
            case .idle:
                Text("The replay buffer is off. Nothing is being recorded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .starting:
                ProgressView().controlSize(.small)
            case .suspended:
                Text("Paused while the screen is off. It picks up again as soon as the screen wakes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let notice = status.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            if let error = status.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 12))
    }

    private var saveButton: some View {
        HStack(spacing: 8) {
            Button {
                model.saveReplay()
            } label: {
                VStack(spacing: 2) {
                    Label("Save Last \(Format.bufferLength(settings.recording.effectiveClipSeconds))", systemImage: "arrow.counterclockwise")
                        .font(.body.weight(.semibold))
                    if let combo = settings.hotkeys[.saveReplay] {
                        Text(combo.displayString)
                            .font(.caption2)
                            .opacity(0.8)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!status.isBuffering)

            Menu {
                ForEach(RecordingSettings.clipPresets.filter { $0 <= settings.recording.bufferSeconds }, id: \.self) { s in
                    Button("Save Last \(s) Seconds") { model.saveReplay(seconds: s) }
                }
                if settings.recording.bufferSeconds > 120 {
                    Button("Save Entire Buffer (\(Format.bufferLength(settings.recording.bufferSeconds)))") {
                        model.saveReplay(seconds: settings.recording.bufferSeconds)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuIndicator(.hidden)
            .buttonStyle(.glass)
            .controlSize(.large)
            .fixedSize()
            .disabled(!status.isBuffering)
            .help("Choose how much to save")
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button {
                status.state == .idle ? model.startRecording() : model.stopRecording()
            } label: {
                Label(status.state == .idle ? "Start Buffer" : "Stop Buffer",
                      systemImage: status.state == .idle ? "record.circle" : "stop.circle")
            }
            Spacer()
            Button { model.addMarker() } label: { Image(systemName: "bookmark") }
                .disabled(!status.isBuffering)
                .help("Add Marker (\(settings.hotkeys[.addMarker]?.displayString ?? "no shortcut"))")
            Button { openWindow(.allClips) } label: { Image(systemName: "square.grid.2x2") }
                .help("Open Clip Library")
            Button { openWindow(.recording) } label: { Image(systemName: "slider.horizontal.3") }
                .help("Recording Settings")
            Button { openWindow(.settings(.general)) } label: { Image(systemName: "gearshape") }
                .help("Settings")
            Menu {
                Button("Open Shutter") { openWindow(nil) }
                Divider()
                Button("Quit Shutter", action: quit)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }
}
