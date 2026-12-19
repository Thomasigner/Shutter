import AppKit
import Observation

/// "Copy for Discord" and "Copy for X": re-encodes a clip to fit the platform, saves it in the
/// clips folder's Shared subfolder and puts the file on the clipboard, so pasting uploads it.
@MainActor
@Observable
final class ClipSharer {
    private(set) var active: SharePreset?
    private(set) var progress = 0.0

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let hud: (HUDMessage) -> Void

    static var current: ClipSharer?

    init(settings: SettingsStore, pasteboard: NSPasteboard = .general, hud: @escaping (HUDMessage) -> Void) {
        self.settings = settings
        self.pasteboard = pasteboard
        self.hud = hud
    }

    var isBusy: Bool { active != nil }

    static func destination(for clip: Clip, preset: SharePreset, clipsFolder: URL) -> URL {
        clipsFolder.appendingPathComponent("Shared", isDirectory: true)
            .appendingPathComponent("\(ClipLibrary.sanitize(clip.name)) (\(preset.name)).mp4")
    }

    /// Returns the shared file, or nil if it failed (already reported) or another share is running.
    @discardableResult
    func share(_ clip: Clip, as preset: SharePreset) async -> URL? {
        guard active == nil else { return nil }
        active = preset
        progress = 0
        defer { active = nil }

        let project = clip.project ?? EditProject(duration: clip.duration)
        let editSize = CompositionBuilder.outputSize(project: project, sourceSize: CGSize(width: clip.width, height: clip.height),
                                                     resolution: .original)
        var plan = preset.plan(duration: project.outputDuration, size: editSize, discordLimitMB: settings.app.discordLimitMB)
        let destination = Self.destination(for: clip, preset: preset, clipsFolder: settings.clipsDirectory)

        hud(HUDMessage(kind: .saving, title: "Preparing for \(preset.name)…",
                       detail: plan.sizeLimit.map { "Fitting it under \(Format.bytes($0))" } ?? "Up to \(Format.duration(SharePlan.xMaxDuration)) at 1080p",
                       clipID: nil))
        do {
            var bytes: Int64 = 0
            // The encoder can overshoot a tight budget on busy footage; one retry at a lower bitrate covers it.
            for attempt in 0..<2 {
                try await TranscodeExporter.export(source: clip.url, project: project, settings: plan.settings,
                                                   to: destination, stems: clip.audioStems) { p in
                    Task { @MainActor in self.progress = p }
                }
                bytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                guard let limit = plan.sizeLimit, bytes > limit else { break }
                if attempt == 1 {
                    try? FileManager.default.removeItem(at: destination)
                    throw ShutterError.exportFailed("couldn't fit the clip under \(Format.bytes(limit))")
                }
                let total = Double(plan.videoBitrate + plan.audioBitrate) * Double(limit) / Double(bytes) * 0.9
                plan.videoBitrate = max(200_000, Int(total) - plan.audioBitrate)
                Log.editor.info("Shared file was \(bytes) bytes, retrying at \(plan.videoBitrate / 1000) kbps")
            }

            pasteboard.clearContents()
            pasteboard.writeObjects([destination as NSURL])

            var detail = "\(Format.bytes(bytes)) · Paste it into \(preset.name)."
            if plan.trimmed { detail = "Last \(Format.duration(plan.duration)) · " + detail }
            hud(HUDMessage(kind: .saved, title: "Copied for \(preset.name)", detail: detail, clipID: nil))
            return destination
        } catch is CancellationError {
            return nil
        } catch {
            Log.editor.error("Copy for \(preset.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            hud(HUDMessage(kind: .error, title: "Couldn't Copy for \(preset.name)",
                           detail: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, clipID: nil))
            return nil
        }
    }
}

extension AppModel {
    /// One sharer for the app, made on first use (an extension can't add a stored property).
    var sharer: ClipSharer {
        if let sharer = ClipSharer.current { return sharer }
        let sharer = ClipSharer(settings: settings) { [weak self] in self?.showHUD?($0) }
        ClipSharer.current = sharer
        return sharer
    }

    func share(_ clip: Clip, as preset: SharePreset) {
        Task { await sharer.share(clip, as: preset) }
    }
}
