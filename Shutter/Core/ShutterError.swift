import Foundation

enum ShutterError: LocalizedError, Equatable {
    case screenRecordingDenied
    case microphoneDenied
    case noDisplay
    case sourceUnavailable(String)
    case notRecording
    case bufferEmpty
    case insufficientDiskSpace(needed: Int64, available: Int64)
    case encoderFailed(OSStatus)
    case writerFailed(String)
    case captureFailed(String)
    case clipNotFound
    case fileMissing(URL)
    case exportFailed(String)
    case invalidEdit(String)
    case hotkeyConflict(String)
    case hotkeyRegistrationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .screenRecordingDenied:
            "Shutter doesn't have Screen Recording permission."
        case .microphoneDenied:
            "Shutter doesn't have Microphone permission."
        case .noDisplay:
            "No display is available to capture."
        case .sourceUnavailable(let name):
            "\(name) is no longer available."
        case .notRecording:
            "The replay buffer isn't running."
        case .bufferEmpty:
            "Nothing has been buffered yet."
        case .insufficientDiskSpace(let needed, let available):
            "Not enough disk space to save the clip (needs \(Format.bytes(needed)), \(Format.bytes(available)) available)."
        case .encoderFailed(let status):
            "The video encoder failed (\(status))."
        case .writerFailed(let reason):
            "Couldn't write the clip: \(reason)"
        case .captureFailed(let reason):
            "Screen capture failed: \(reason)"
        case .clipNotFound:
            "The clip couldn't be found."
        case .fileMissing(let url):
            "\(url.lastPathComponent) is missing from disk."
        case .exportFailed(let reason):
            "Export failed: \(reason)"
        case .invalidEdit(let reason):
            reason
        case .hotkeyConflict(let reason):
            reason
        case .hotkeyRegistrationFailed(let status):
            "Couldn't register the shortcut (\(status))."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .screenRecordingDenied:
            "Open System Settings › Privacy & Security › Screen & System Audio Recording and turn on Shutter."
        case .microphoneDenied:
            "Open System Settings › Privacy & Security › Microphone and turn on Shutter."
        case .insufficientDiskSpace:
            "Free up space or choose a different clips folder in Settings › Storage."
        default:
            nil
        }
    }
}
