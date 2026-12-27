import Foundation
import Observation

enum CaptureResolution: Int, Codable, CaseIterable, Identifiable, Sendable {
    case p1080 = 1080
    case p1440 = 1440

    var id: Int { rawValue }
    var label: String { "\(rawValue)p" }
}

enum FrameRate: Int, Codable, CaseIterable, Identifiable, Sendable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var label: String { "\(rawValue) fps" }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable, Sendable {
    case h264
    case hevc

    var id: String { rawValue }
    var label: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC (H.265)"
        }
    }
}

enum RecordingQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case high

    var id: String { rawValue }
    var label: String { self == .standard ? "Standard" : "High" }
}

enum CaptureSource: Codable, Hashable, Sendable {
    /// `nil` follows whichever display is the main one.
    case display(id: UInt32?)
    case application(bundleID: String, name: String)
    case window(id: UInt32, title: String, appName: String)

    static let mainDisplay = CaptureSource.display(id: nil)

    var summary: String {
        switch self {
        case .display(nil): "Main Display"
        case .display: "Display"
        case .application(_, let name): name
        case .window(_, let title, let app): title.isEmpty ? app : "\(app) — \(title)"
        }
    }
}

struct RecordingSettings: Codable, Equatable, Sendable {
    static let bufferRange = 30...600
    static let clipPresets = [30, 60, 90, 120]

    var resolution: CaptureResolution = .p1080
    var frameRate: FrameRate = .fps60
    var codec: VideoCodec = .h264
    var quality: RecordingQuality = .standard
    var bufferSeconds = 120
    var clipSeconds = 120
    var source: CaptureSource = .mainDisplay
    var captureSystemAudio = true
    var captureMicrophone = false
    var microphoneID: String?
    var microphoneGain = 1.0
    var showsCursor = true
    var startOnLaunch = true

    /// Clip length actually used: never longer than what the buffer can hold.
    var effectiveClipSeconds: Int { min(clipSeconds, bufferSeconds) }

    var videoBitrate: Int {
        let base: Double = switch (resolution, frameRate) {
        case (.p1080, .fps30): 8_000_000
        case (.p1080, .fps60): 12_000_000
        case (.p1440, .fps30): 12_000_000
        case (.p1440, .fps60): 18_000_000
        }
        let q = quality == .high ? 1.5 : 1.0
        let c = codec == .hevc ? 0.7 : 1.0
        return Int(base * q * c)
    }

    /// Approximate resident memory for a full buffer: video at the target bitrate plus 16-bit PCM audio.
    var estimatedBufferBytes: Int64 {
        let video = Double(videoBitrate) / 8 * Double(bufferSeconds)
        var audio = 0.0
        if captureSystemAudio { audio += 48_000 * 2 * 2 * Double(bufferSeconds) }
        if captureMicrophone { audio += 48_000 * 2 * Double(bufferSeconds) }
        return Int64((video + audio) * 1.1)
    }

    /// Settings whose change requires a new capture stream (everything but clip length and mic gain).
    func requiresRestart(comparedTo other: RecordingSettings) -> Bool {
        var a = self, b = other
        a.clipSeconds = 0; b.clipSeconds = 0
        a.microphoneGain = 0; b.microphoneGain = 0
        a.startOnLaunch = false; b.startOnLaunch = false
        a.bufferSeconds = 0; b.bufferSeconds = 0
        return a != b
    }
}

enum DockIconPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case whenWindowOpen
    case always
    case never

    var id: String { rawValue }
    var label: String {
        switch self {
        case .whenWindowOpen: "When Shutter's window is open"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

enum ExportResolution: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case p1080
    case p1440

    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: "Original"
        case .p1080: "1080p"
        case .p1440: "1440p"
        }
    }

    var shortSide: Int? {
        switch self {
        case .original: nil
        case .p1080: 1080
        case .p1440: 1440
        }
    }
}

struct ExportSettings: Codable, Equatable, Sendable {
    var resolution: ExportResolution = .original
    var codec: VideoCodec = .h264
}

struct CleanupPolicy: Codable, Equatable, Sendable {
    var enabled = false
    var maxBytes: Int64 = 50 * 1_000_000_000
    var includeEditedClips = false
}

struct AppSettings: Codable, Equatable, Sendable {
    var dockIcon: DockIconPolicy = .whenWindowOpen
    var showWindowOnLaunch = true
    var playSoundOnSave = true
    var notifyOnSave = true
    var clipsDirectoryPath: String?
    var cleanup = CleanupPolicy()
    var export = ExportSettings()
    var hasCompletedOnboarding = false
    var nameClipsAfterApp = true
    var autoBuffer = AutoBufferSettings()
    var discordLimitMB = 10
    var checkForUpdates = true
    var skippedVersion: String?
    var discord = DiscordSettings()
}

/// Buffer only while a game is running.
struct AutoBufferSettings: Codable, Equatable, Sendable {
    var enabled = false
    /// Apps the user marked as games (bundle ID -> display name).
    var extraGames: [String: String] = [:]
    /// Apps detected as games that the user said aren't.
    var excluded: [String: String] = [:]
}

@MainActor
@Observable
final class SettingsStore {
    var recording: RecordingSettings {
        didSet {
            guard recording != oldValue else { return }
            save(recording, key: Keys.recording)
            onRecordingChange?(oldValue, recording)
        }
    }
    var app: AppSettings {
        didSet {
            guard app != oldValue else { return }
            save(app, key: Keys.app)
            onAppChange?(oldValue, app)
        }
    }
    var hotkeys: HotkeyBindings {
        didSet {
            guard hotkeys != oldValue else { return }
            save(hotkeys, key: Keys.hotkeys)
            onHotkeysChange?(hotkeys)
        }
    }

    @ObservationIgnored var onRecordingChange: ((RecordingSettings, RecordingSettings) -> Void)?
    @ObservationIgnored var onAppChange: ((AppSettings, AppSettings) -> Void)?
    @ObservationIgnored var onHotkeysChange: ((HotkeyBindings) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let recording = "settings.recording"
        static let app = "settings.app"
        static let hotkeys = "settings.hotkeys"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recording = Self.load(key: Keys.recording, from: defaults, fallback: RecordingSettings())
        app = Self.load(key: Keys.app, from: defaults, fallback: AppSettings())
        // Not merged: a missing binding means the user cleared it.
        hotkeys = Self.load(key: Keys.hotkeys, from: defaults, fallback: HotkeyBindings.defaults, merging: false)
    }

    var clipsDirectory: URL {
        if let path = app.clipsDirectoryPath { return URL(fileURLWithPath: path, isDirectory: true) }
        return Self.defaultClipsDirectory
    }

    static var defaultClipsDirectory: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shutter", isDirectory: true)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            Log.app.error("Failed to save \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Stored top-level fields laid over the defaults, so settings saved by an older version
    /// (missing newer fields) keep everything the user chose instead of failing to decode.
    private static func load<T: Codable>(key: String, from defaults: UserDefaults, fallback: T, merging: Bool = true) -> T {
        guard let data = defaults.data(forKey: key) else { return fallback }
        do {
            guard merging,
                  var base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fallback)) as? [String: Any],
                  let stored = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return try JSONDecoder().decode(T.self, from: data) }
            base.merge(stored) { _, new in new }
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: base))
        } catch {
            Log.app.error("Discarding unreadable \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return fallback
        }
    }
}
