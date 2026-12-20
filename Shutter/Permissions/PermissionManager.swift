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

    /// Clears Shutter's own entry and asks again. Needed when System Settings shows Shutter as
    /// allowed but macOS refuses it: the stored entry belongs to an older build's signature, and
    /// toggling the switch doesn't replace it.
    func resetScreenRecording() {
        resetEntry("ScreenCapture")
        requestedScreenRecording = true
        if !CGRequestScreenCaptureAccess() {
            open(.screenRecording)
        }
        refresh()
    }

    func resetMicrophone() async {
        resetEntry("Microphone")
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    private func resetEntry(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tool.arguments = ["reset", service, id]
        do {
            try tool.run()
            tool.waitUntilExit()
            Log.permissions.notice("Reset \(service, privacy: .public) permission (exit \(tool.terminationStatus))")
        } catch {
            Log.permissions.error("Couldn't reset \(service, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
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
    /// Quits, then reopens once this process has fully exited, so two copies never run at once.
    func relaunch() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try helper.run()
        } catch {
            Log.app.error("Relaunch failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        NSApp.terminate(nil)
    }
}
