import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings
    @State private var step = 0

    private let steps = 4

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: screenRecording
                case 2: microphone
                default: shortcuts
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            .padding(.top, 36)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .id(step)

            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<steps, id: \.self) { i in
                        Circle()
                            .fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 {
                    Button("Back") { withAnimation(.snappy) { step -= 1 } }
                }
                primaryButton
            }
            .padding(24)
        }
        .frame(width: 560, height: 460)
        .onAppear { model.permissions.startMonitoring() }
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case 1 where !model.permissions.screenRecording:
            Button("Skip for Now") { advance() }
        case 3:
            Button("Start Using Shutter") { model.completeOnboarding() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        default:
            Button("Continue") { advance() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func advance() {
        withAnimation(.snappy) { step = min(step + 1, steps - 1) }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Welcome to Shutter")
                .font(.largeTitle.weight(.semibold))
            Text("Shutter quietly keeps the last few minutes of your screen in memory. When something worth keeping happens, press a shortcut and it's saved as a clip.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            VStack(alignment: .leading, spacing: 10) {
                feature("lock.shield", "Nothing is written to disk until you save.")
                feature("menubar.arrow.up.rectangle", "Lives in your menu bar, out of the way.")
                feature("scissors", "Trim, crop and caption clips without leaving the app.")
            }
            .padding(.top, 8)
        }
    }

    private var screenRecording: some View {
        VStack(spacing: 16) {
            stepIcon("rectangle.dashed.badge.record", granted: model.permissions.screenRecording)
            Text("Allow Screen Recording")
                .font(.title.weight(.semibold))
            Text("macOS asks for permission before any app can see your screen or hear system audio. Shutter needs it for the replay buffer. Recordings stay on your Mac.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            if model.permissions.screenRecording {
                Label("Screen Recording is on", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
            } else {
                Button("Open System Settings…") { model.permissions.requestScreenRecording() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                Text("Turn on Shutter under Privacy & Security › Screen & System Audio Recording, then come back here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                HStack(spacing: 16) {
                    Button("Already allowed? Reset and ask again") { model.permissions.resetScreenRecording() }
                    if model.permissions.requestedScreenRecording {
                        Button("Relaunch Shutter") { model.permissions.relaunch() }
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    private var microphone: some View {
        @Bindable var settings = settings
        return VStack(spacing: 16) {
            stepIcon("mic", granted: model.permissions.microphoneGranted && settings.recording.captureMicrophone)
            Text("Microphone (Optional)")
                .font(.title.weight(.semibold))
            Text("Want your voice in clips? Shutter can mix your microphone with game audio. You can change this any time in Recording.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Toggle("Record my microphone", isOn: Binding(
                get: { settings.recording.captureMicrophone },
                set: { on in
                    settings.recording.captureMicrophone = on
                    if on { Task { await model.permissions.requestMicrophone() } }
                }
            ))
            .toggleStyle(.switch)
            if settings.recording.captureMicrophone && model.permissions.microphone == .denied {
                Button("Microphone access is off — Open System Settings") { model.permissions.open(.microphone) }
                    .buttonStyle(.link)
            }
        }
    }

    private var shortcuts: some View {
        VStack(spacing: 16) {
            stepIcon("command", granted: true)
            Text("Save with a Shortcut")
                .font(.title.weight(.semibold))
            Text("Press it anywhere, even in a fullscreen game, to save the last \(Format.bufferLength(settings.recording.effectiveClipSeconds)).")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Text(settings.hotkeys[.saveReplay]?.displayString ?? "Not set")
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
            Text("Shortcuts need no extra permissions. Change them in Settings › Shortcuts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 22)
        }
    }

    private func stepIcon(_ symbol: String, granted: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(granted ? Color.green : Color.accentColor)
            .frame(width: 84, height: 84)
            .glassEffect(.regular, in: .circle)
            .overlay(alignment: .bottomTrailing) {
                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                        .background(Circle().fill(.background))
                }
            }
    }
}
