import AVFoundation
import CoreImage

/// Live edit state read by the preview's render callback, so crop and text changes show up
/// without rebuilding the player item.
final class PreviewState: @unchecked Sendable {
    private let lock = NSLock()
    private var _project: EditProject
    private var _showFullFrame = false

    init(project: EditProject) {
        _project = project
    }

    func update(project: EditProject, showFullFrame: Bool) {
        lock.lock()
        _project = project
        _showFullFrame = showFullFrame
        lock.unlock()
    }

    var snapshot: (project: EditProject, showFullFrame: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (_project, _showFullFrame)
    }
}

struct EditSource: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let videoTrack: AVAssetTrack
    let audioTracks: [AVAssetTrack]
    let naturalSize: CGSize
    let frameRate: Float
    let duration: Double

    static func load(_ url: URL) async throws -> EditSource {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ShutterError.fileMissing(url) }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw ShutterError.invalidEdit("This file has no video track.")
        }
        let (size, transform, fps) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let oriented = size.applying(transform)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        return EditSource(url: url, asset: asset, videoTrack: video, audioTracks: audio,
                          naturalSize: CGSize(width: abs(oriented.width), height: abs(oriented.height)),
                          frameRate: fps > 0 ? fps : 30, duration: duration.seconds)
    }

    /// The audio tracks to edit with, and the stem each one carries (nil for mixed audio). When the
    /// file has separate stems the mixed track 0 is left out, since it's the stems summed.
    func audioInputs(stems: [AudioTrack]?) -> [(track: AVAssetTrack, stem: AudioTrack?)] {
        if let stems, !stems.isEmpty, audioTracks.count == stems.count + 1 {
            return Array(zip(audioTracks.dropFirst(), stems.map(Optional.some)))
        }
        return audioTracks.map { ($0, nil) }
    }
}

struct BuiltComposition: @unchecked Sendable {
    let composition: AVComposition
    let videoComposition: AVVideoComposition
    /// Kept so the preview can make an identical composition to force a redraw while paused.
    let configuration: AVVideoComposition.Configuration
    /// Composition audio track IDs and the stem each carries (nil for mixed audio).
    let audioTracks: [(id: CMPersistentTrackID, stem: AudioTrack?)]
    /// Per-track volumes for the composition's audio, or nil when all tracks play at full volume.
    var audioMix: AVAudioMix?
    let renderSize: CGSize
}

/// Turns an `EditProject` into an AVComposition (kept segments back to back) plus a Core Image
/// video composition that crops, scales and draws text. The preview and the export both use this,
/// so what you see is what gets exported.
enum CompositionBuilder {
    static let timescale: CMTimeScale = 60_000

    static func outputSize(project: EditProject, sourceSize: CGSize, resolution: ExportResolution) -> CGSize {
        let crop = project.crop
        let w = sourceSize.width * crop.width, h = sourceSize.height * crop.height
        guard let target = resolution.shortSide else { return CGSize(width: even(w), height: even(h)) }
        let scale = Double(target) / min(w, h)
        return CGSize(width: even(w * scale), height: even(h * scale))
    }

    /// Preview frames are rendered at no more than 1920 px wide to keep scrubbing light.
    static func previewSize(project: EditProject, sourceSize: CGSize, fullFrame: Bool) -> CGSize {
        let base = fullFrame ? sourceSize
            : CGSize(width: sourceSize.width * project.crop.width, height: sourceSize.height * project.crop.height)
        let scale = min(1, 1920 / max(base.width, 1))
        return CGSize(width: even(base.width * scale), height: even(base.height * scale))
    }

    static func build(source: EditSource, project: EditProject, renderSize: CGSize,
                      preview: PreviewState?, stems: [AudioTrack]? = nil) async throws -> BuiltComposition {
        try project.validate()

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ShutterError.invalidEdit("Couldn't create the video track.")
        }
        let audioPairs = source.audioInputs(stems: stems).compactMap { input -> (AVAssetTrack, AVMutableCompositionTrack, AudioTrack?)? in
            guard let dst = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            return (input.track, dst, input.stem)
        }
        let videoRange = try await source.videoTrack.load(.timeRange)
        var audioRanges: [CMTimeRange] = []
        for (src, _, _) in audioPairs {
            audioRanges.append(try await src.load(.timeRange))
        }

        var cursor = CMTime.zero
        for seg in project.segments {
            let range = CMTimeRange(start: CMTime(seconds: seg.start, preferredTimescale: timescale),
                                    end: CMTime(seconds: seg.end, preferredTimescale: timescale))
            let videoPart = range.intersection(videoRange)
            if !videoPart.isEmpty {
                try videoTrack.insertTimeRange(videoPart, of: source.videoTrack, at: cursor + (videoPart.start - range.start))
            }
            for (i, (src, dst, _)) in audioPairs.enumerated() {
                let part = range.intersection(audioRanges[i])
                guard !part.isEmpty else { continue }
                try dst.insertTimeRange(part, of: src, at: cursor + (part.start - range.start))
            }
            cursor = cursor + range.duration
        }

        let fixed = project
        let sourceSize = source.naturalSize
        let segments = project.segments
        let instruction = EditInstruction(
            timeRange: CMTimeRange(start: .zero, duration: composition.duration),
            trackID: videoTrack.trackID,
            renderSize: renderSize
        ) { frame, time in
            let (live, fullFrame) = preview?.snapshot ?? (fixed, false)
            let sourceTime = Self.sourceTime(forOutput: time.seconds, segments: segments)
            return Self.render(frame, project: live, sourceTime: sourceTime,
                               sourceSize: sourceSize, renderSize: renderSize, fullFrame: fullFrame)
        }

        var config = AVVideoComposition.Configuration()
        config.customVideoCompositorClass = EditCompositor.self
        config.instructions = [instruction]
        config.renderSize = renderSize
        config.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, source.frameRate.rounded())))
        config.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        config.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        config.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let videoComposition = AVVideoComposition(configuration: config)
        let audioTracks = audioPairs.map { (id: $0.1.trackID, stem: $0.2) }
        return BuiltComposition(composition: composition, videoComposition: videoComposition,
                                configuration: config, audioTracks: audioTracks,
                                audioMix: audioMix(for: audioTracks, project: project), renderSize: renderSize)
    }

    /// Volumes for the composition's audio tracks: system audio (and mixed audio) follows the game
    /// volume, the microphone stem the mic volume. nil when everything is at 100%.
    static func audioMix(for tracks: [(id: CMPersistentTrackID, stem: AudioTrack?)], project: EditProject) -> AVAudioMix? {
        guard !tracks.isEmpty, project.hasAudioChanges else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let params = AVMutableAudioMixInputParameters()
            params.trackID = track.id
            params.setVolume(Float(project.volume(for: track.stem)), at: .zero)
            return params
        }
        return mix
    }

    /// Crops to the project's crop rect, scales to `renderSize`, and draws visible text.
    static func render(_ frame: CIImage, project: EditProject, sourceTime: Double, sourceSize: CGSize,
                       renderSize: CGSize, fullFrame: Bool) -> CIImage {
        let extent = frame.extent
        let w = extent.width, h = extent.height
        var region = CGRect(x: 0, y: 0, width: w, height: h)
        if !fullFrame {
            let c = project.crop
            // Crop is top-left normalized; Core Image is bottom-left.
            region = CGRect(x: c.x * w, y: (1 - c.y - c.height) * h, width: c.width * w, height: c.height * h)
        }
        var image = frame.clampedToExtent().cropped(to: region)
            .transformed(by: CGAffineTransform(translationX: -region.minX - extent.minX, y: -region.minY - extent.minY))
            .transformed(by: CGAffineTransform(scaleX: renderSize.width / region.width, y: renderSize.height / region.height))

        if !fullFrame {
            for text in project.texts where text.isVisible(atSource: sourceTime) {
                if let layer = TextRenderer.ciImage(text, canvas: renderSize) {
                    image = layer.composited(over: image)
                }
            }
        }
        return image.cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    static func sourceTime(forOutput t: Double, segments: [TimeSegment]) -> Double {
        var remaining = max(0, t)
        for seg in segments {
            if remaining < seg.duration { return seg.start + remaining }
            remaining -= seg.duration
        }
        return segments.last?.end ?? 0
    }

    private static func even(_ v: Double) -> Double {
        Double(max(2, Int(v.rounded()) & ~1))
    }
}

/// Carries the per-frame render function to `EditCompositor`.
final class EditInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let renderSize: CGSize
    let render: @Sendable (CIImage, CMTime) -> CIImage

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, renderSize: CGSize,
         render: @escaping @Sendable (CIImage, CMTime) -> CIImage) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.renderSize = renderSize
        self.render = render
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Custom compositor that renders each frame through Core Image on the GPU. Used by both the
/// editor preview (AVPlayerItem) and export (AVAssetExportSession).
final class EditCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false, .name: "Shutter.EditCompositor"])
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_32BGRA,
        ],
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EditInstruction else {
            request.finish(with: ShutterError.invalidEdit("Unexpected composition instruction."))
            return
        }
        guard let source = request.sourceFrame(byTrackID: instruction.trackID) else {
            // No frame at this time (e.g. a gap); emit black rather than failing playback.
            guard let blank = request.renderContext.newPixelBuffer() else {
                request.finish(with: ShutterError.invalidEdit("Couldn't allocate a frame."))
                return
            }
            context.render(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: instruction.renderSize)),
                           to: blank, bounds: CGRect(origin: .zero, size: instruction.renderSize), colorSpace: colorSpace)
            request.finish(withComposedVideoFrame: blank)
            return
        }
        guard let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: ShutterError.invalidEdit("Couldn't allocate a frame."))
            return
        }
        let image = instruction.render(CIImage(cvPixelBuffer: source), request.compositionTime)
        context.render(image, to: output, bounds: CGRect(origin: .zero, size: instruction.renderSize), colorSpace: colorSpace)
        request.finish(withComposedVideoFrame: output)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
