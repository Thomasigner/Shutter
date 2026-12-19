import AVFoundation

/// Renders an edit to a new file. The source is only ever read.
enum VideoExporter {
    static func preset(for codec: VideoCodec) -> String {
        codec == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
    }

    static func export(source url: URL, project: EditProject, settings: ExportSettings, to destination: URL,
                       stems: [AudioTrack]? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        Activity.exports.begin()
        defer { Activity.exports.end() }
        guard destination.standardizedFileURL.resolvingSymlinksInPath() != url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw ShutterError.exportFailed("the export can't replace the original clip")
        }

        let source = try await EditSource.load(url)
        let size = CompositionBuilder.outputSize(project: project, sourceSize: source.naturalSize, resolution: settings.resolution)
        let built = try await CompositionBuilder.build(source: source, project: project, renderSize: size, preview: nil, stems: stems)

        let presetName = preset(for: settings.codec)
        guard await AVAssetExportSession.compatibility(ofExportPreset: presetName, with: built.composition, outputFileType: .mp4) else {
            throw ShutterError.exportFailed("\(settings.codec.label) export isn't supported on this Mac")
        }
        guard let session = AVAssetExportSession(asset: built.composition, presetName: presetName) else {
            throw ShutterError.exportFailed("couldn't create an export session")
        }
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.shouldOptimizeForNetworkUse = true

        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(UUID().uuidString).export.mp4")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) {
                do { try FileManager.default.removeItem(at: temp) }
                catch { Log.editor.error("Couldn't remove temp export: \(error.localizedDescription, privacy: .public)") }
            }
        }

        Log.editor.info("Exporting \(Int(size.width))x\(Int(size.height)) \(settings.codec.rawValue, privacy: .public), \(project.segments.count) segments, \(project.texts.count) texts")
        let started = ContinuousClock.now
        let states = session.states(updateInterval: 0.1)
        let monitor = Task {
            for await state in states {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { monitor.cancel() }

        do {
            try await session.export(to: temp, as: .mp4)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ShutterError.exportFailed(error.localizedDescription)
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            // The save panel already asked the user to confirm replacing it.
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        progress(1)
        Log.editor.notice("Export finished in \(ContinuousClock.now - started, privacy: .public)")
    }
}
