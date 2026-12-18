import AppKit
import AVFoundation
import Observation

@MainActor
@Observable
final class PermissionManager {
    enum Pane {
        case screenRecording, microphone

        var url: URL {
            switch self {
            case .screenRecording: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            case .microphone: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            }
        }
    }

    private(set) var screenRecording = CGPreflightScreenCaptureAccess()
    private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    /// True once we've asked for screen recording in this run; macOS only shows its prompt once,
    /// after that the user has to flip the switch in System Settings.
    private(set) var requestedScreenRecording = false

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var timer: Timer?

    var microphoneGranted: Bool { microphone == .authorized }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        guard screen != screenRecording || mic != microphone else { return }
        if screen != screenRecording {
            Log.permissions.info("Screen Recording permission: \(screen)")
        }
        screenRecording = screen
        microphone = mic
        onChange?()
    }

    func requestScreenRecording() {
        requestedScreenRecording = true
        // Shows the system prompt the first time; afterwards it returns false immediately.
        if !CGRequestScreenCaptureAccess() {
            open(.screenRecording)
        }
        refresh()
    }

    func requestMicrophone() async {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            Log.permissions.info("Microphone permission: \(granted)")
        case .denied, .restricted:
            open(.microphone)
        default:
            break
        }
        refresh()
    }

    func open(_ pane: Pane) {
        NSWorkspace.shared.open(pane.url)
    }

    /// Polls while something is missing so we notice the switch being flipped in System Settings.
    func startMonitoring() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    /// Screen Recording sometimes only takes effect for a fresh process.
    func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if let error {
                Log.app.error("Relaunch failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
