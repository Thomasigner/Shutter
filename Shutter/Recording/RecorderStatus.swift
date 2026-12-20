import Foundation
import Observation

/// Main-actor mirror of the recorder's state for the UI.
@MainActor
@Observable
final class RecorderStatus {
    var state = RecorderState.idle
    var sourceDescription = ""
    var outputWidth = 0
    var outputHeight = 0
    var notice: String?
    var savesInFlight = 0
    var stats = BufferStats()
    var systemLevel: Float = 0
    var microphoneLevel: Float = 0
    var lastSaved: Date?
    var lastError: String?

    var isBuffering: Bool { state == .buffering }
    var isSaving: Bool { savesInFlight > 0 }

    func apply(_ event: RecorderEvent) {
        switch event {
        case .state(let s):
            state = s
            if s != .buffering {
                systemLevel = 0
                microphoneLevel = 0
            }
        case .source(let description, let width, let height):
            sourceDescription = description
            outputWidth = width
            outputHeight = height
        case .notice(let text):
            notice = text
        case .saving(let count):
            savesInFlight = count
        }
    }

    var headline: String {
        switch state {
        case .idle: "Replay buffer off"
        case .starting: "Starting…"
        case .buffering: isSaving ? "Saving clip…" : "Buffering"
        case .suspended: "Paused while the screen is off"
        case .permissionDenied: "Needs Screen Recording access"
        case .failed: "Capture interrupted"
        }
    }

    var detail: String? {
        switch state {
        case .failed(let message): "\(message) Retrying automatically."
        case .permissionDenied: "Turn on Shutter in System Settings › Privacy & Security › Screen & System Audio Recording. If it's already on, select it, remove it with −, and add it again."
        default: nil
        }
    }
}
