import AVFoundation
import Synchronization

struct TranscodeSettings: Equatable, Sendable {
    var size: CGSize
    var videoBitrate: Int
    var audioBitrate = 128_000
    /// Part of the edit's output timeline to keep; nil keeps all of it.
    var timeRange: CMTimeRange?
}

/// Renders an edit to H.264/AAC at an exact bitrate, which `AVAssetExportSession` presets can't do.
/// Reads the composition through the same compositor as the preview and re-encodes with AVAssetWriter.
enum TranscodeExporter {
    static func export(source url: URL, project: EditProject, settings: TranscodeSettings, to destination: URL,
                       stems: [AudioTrack]? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        Activity.exports.begin()
        defer { Activity.exports.end() }
        guard destination.standardizedFileURL.resolvingSymlinksInPath() != url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw ShutterError.exportFailed("the export can't replace the original clip")
        }

        let source = try await EditSource.load(url)
        let built = try await CompositionBuilder.build(source: source, project: project, renderSize: settings.size,
                                                       preview: nil, stems: stems)
        let composition = built.composition
        let whole = CMTimeRange(start: .zero, duration: composition.duration)
        let range = settings.timeRange.map { $0.intersection(whole) } ?? whole
        guard !range.isEmpty else { throw ShutterError.invalidEdit("Nothing to export.") }

        let reader = try AVAssetReader(asset: composition)
        reader.timeRange = range
        let videoOut = AVAssetReaderVideoCompositionOutput(
            videoTracks: try await composition.loadTracks(withMediaType: .video),
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            ])
        videoOut.videoComposition = built.videoComposition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw ShutterError.exportFailed("couldn't read the video") }
        reader.add(videoOut)

        var audioOut: AVAssetReaderAudioMixOutput?
        let audioTracks = try await composition.loadTracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            out.audioMix = built.audioMix
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw ShutterError.exportFailed("couldn't read the audio") }
            reader.add(out)
            audioOut = out
        }

        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(UUID().uuidString).transcode.mp4")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) {
                do { try FileManager.default.removeItem(at: temp) }
                catch { Log.editor.error("Couldn't remove temp export: \(error.localizedDescription, privacy: .public)") }
            }
        }

        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(settings.size.width),
            AVVideoHeightKey: Int(settings.size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.videoBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoExpectedSourceFrameRateKey: Int(source.frameRate.rounded()),
            ],
        ])
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else { throw ShutterError.exportFailed("video track rejected") }
        writer.add(videoIn)

        var tracks = [TranscodePump.Track(input: videoIn, output: videoOut)]
        if let audioOut {
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: settings.audioBitrate,
            ])
            audioIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(audioIn) else { throw ShutterError.exportFailed("audio track rejected") }
            writer.add(audioIn)
            tracks.append(.init(input: audioIn, output: audioOut))
        }

        try Task.checkCancellation()
        guard reader.startReading() else {
            throw ShutterError.exportFailed(reader.error?.localizedDescription ?? "couldn't start reading")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw ShutterError.exportFailed(writer.error?.localizedDescription ?? "couldn't start writing")
        }
        // Samples are shifted so the file starts at zero rather than relying on an edit list.
        writer.startSession(atSourceTime: .zero)

        Log.editor.info("Transcoding \(Int(settings.size.width))x\(Int(settings.size.height)) at \(settings.videoBitrate / 1000) kbps, \(range.duration.seconds, format: .fixed(precision: 1)) s")
        let started = ContinuousClock.now
        let pump = TranscodePump(reader: reader, writer: writer, tracks: tracks, offset: range.start,
                                 duration: range.duration.seconds, progress: progress)
        try await withTaskCancellationHandler {
            try await pump.run()
        } onCancel: {
            pump.cancel()
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ShutterError.exportFailed(writer.error?.localizedDescription ?? "writer ended in state \(writer.status.rawValue)")
        }
        try Task.checkCancellation()

        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        progress(1)
        Log.editor.notice("Transcode finished in \(ContinuousClock.now - started, privacy: .public)")
    }
}

/// Pulls from the reader outputs and feeds the writer from one thread, always appending the
/// track whose next sample is earliest. Same polling approach as the clip writer's pump, so a
/// failed writer or a cancel can't leave anything waiting forever.
private final class TranscodePump: @unchecked Sendable {
    struct Track {
        let input: AVAssetWriterInput
        let output: AVAssetReaderOutput
    }

    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let tracks: [Track]
    private let offset: CMTime
    private let duration: Double
    private let progress: @Sendable (Double) -> Void
    private let cancelled = Atomic(false)
    private static let queue = DispatchQueue(label: "dev.shutter.transcode", qos: .userInitiated, attributes: .concurrent)

    init(reader: AVAssetReader, writer: AVAssetWriter, tracks: [Track], offset: CMTime, duration: Double,
         progress: @escaping @Sendable (Double) -> Void) {
        self.reader = reader
        self.writer = writer
        self.tracks = tracks
        self.offset = offset
        self.duration = duration
        self.progress = progress
    }

    func cancel() {
        cancelled.store(true, ordering: .relaxed)
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            Self.queue.async { [self] in
                do {
                    try pump()
                    cont.resume()
                } catch {
                    reader.cancelReading()
                    writer.cancelWriting()
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func next(_ track: Track) throws -> CMSampleBuffer? {
        while let sample = track.output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            guard offset != .zero else { return sample }
            let timing = try sample.sampleTimingInfos().map { t in
                CMSampleTimingInfo(duration: t.duration, presentationTimeStamp: t.presentationTimeStamp - offset,
                                   decodeTimeStamp: t.decodeTimeStamp.isValid ? t.decodeTimeStamp - offset : .invalid)
            }
            return try CMSampleBuffer(copying: sample, withNewTiming: timing)
        }
        if reader.status == .failed {
            throw ShutterError.exportFailed(reader.error?.localizedDescription ?? "reading failed")
        }
        return nil
    }

    private func pump() throws {
        var pending = try tracks.map { try next($0) }
        for i in tracks.indices where pending[i] == nil { tracks[i].input.markAsFinished() }
        var reported = 0.0

        while pending.contains(where: { $0 != nil }) {
            if cancelled.load(ordering: .relaxed) { throw CancellationError() }
            guard writer.status == .writing else {
                throw ShutterError.exportFailed(writer.error?.localizedDescription ?? "writer stopped")
            }
            var progressed = false
            let order = tracks.indices.sorted { a, b in
                (pending[a]?.presentationTimeStamp ?? .positiveInfinity) < (pending[b]?.presentationTimeStamp ?? .positiveInfinity)
            }
            for i in order {
                guard let sample = pending[i], tracks[i].input.isReadyForMoreMediaData else { continue }
                guard tracks[i].input.append(sample) else {
                    throw ShutterError.exportFailed(writer.error?.localizedDescription ?? "append failed")
                }
                if i == 0, duration > 0 {
                    let fraction = min(1, sample.presentationTimeStamp.seconds / duration)
                    if fraction - reported >= 0.01 {
                        reported = fraction
                        progress(fraction)
                    }
                }
                pending[i] = try next(tracks[i])
                if pending[i] == nil { tracks[i].input.markAsFinished() }
                progressed = true
                break
            }
            if !progressed { usleep(500) }
        }
        if cancelled.load(ordering: .relaxed) { throw CancellationError() }
        if reader.status == .failed {
            throw ShutterError.exportFailed(reader.error?.localizedDescription ?? "reading failed")
        }
    }
}
