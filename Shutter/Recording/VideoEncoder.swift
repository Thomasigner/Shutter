import CoreMedia
import VideoToolbox

/// Hardware H.264/HEVC encoder tuned for a replay buffer: real-time, no frame reordering
/// (so decode order == presentation order and snapshots can be written as-is), and a
/// keyframe at least once a second so a clip can start within a second of any point.
final class VideoEncoder: @unchecked Sendable {
    struct Config: Equatable, Sendable {
        var width: Int
        var height: Int
        var frameRate: Int
        var codec: VideoCodec
        var bitrate: Int
    }

    let config: Config
    private(set) var usesHardware = false
    private let session: VTCompressionSession
    private let output: @Sendable (CMSampleBuffer) -> Void
    private let failure: @Sendable (OSStatus) -> Void
    private let lock = NSLock()
    private var invalidated = false

    init(config: Config,
         output: @escaping @Sendable (CMSampleBuffer) -> Void,
         failure: @escaping @Sendable (OSStatus) -> Void) throws {
        self.config = config
        self.output = output
        self.failure = failure

        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
        ]
        let sourceAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: config.width,
            kCVPixelBufferHeightKey: config.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(config.width),
            height: Int32(config.height),
            codecType: config.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: sourceAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw ShutterError.encoderFailed(status) }
        session = created

        let bytesPerSecond = config.bitrate / 8
        let props: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: config.codec == .hevc
                ? kVTProfileLevel_HEVC_Main_AutoLevel
                : kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: config.frameRate,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 1.0,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: config.frameRate,
            kVTCompressionPropertyKey_AverageBitRate: config.bitrate,
            // Caps bursts at 1.5x the average over any one second, which keeps buffer memory predictable.
            kVTCompressionPropertyKey_DataRateLimits: [bytesPerSecond * 3 / 2, 1] as CFArray,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in props {
            let s = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            if s != noErr {
                Log.encoder.warning("Encoder rejected \(key as String, privacy: .public): \(s)")
            }
        }

        let hwValue = UnsafeMutablePointer<CFTypeRef?>.allocate(capacity: 1)
        hwValue.initialize(to: nil)
        VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                              allocator: nil, valueOut: hwValue)
        let hardware = (hwValue.pointee as? Bool) ?? false
        hwValue.deinitialize(count: 1)
        hwValue.deallocate()
        usesHardware = hardware
        Log.encoder.info("Encoder \(config.width)x\(config.height)@\(config.frameRate) \(config.codec.rawValue, privacy: .public) \(config.bitrate / 1000) kbps, hardware: \(hardware)")

        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit {
        invalidate()
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        guard !invalidated else { return }

        let duration = CMTime(value: 1, timescale: CMTimeScale(config.frameRate))
        let output = output, failure = failure
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: nil,
            infoFlagsOut: nil
        ) { status, flags, sample in
            if status != noErr {
                failure(status)
                return
            }
            guard let sample, !flags.contains(.frameDropped) else { return }
            output(sample)
        }
        if status != noErr {
            failure(status)
        }
    }

    /// Flushes pending frames and tears the session down. Safe to call more than once.
    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        guard !invalidated else { return }
        invalidated = true
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
    }
}

extension CMSampleBuffer {
    var isKeyframe: Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first
        else { return true }
        return !(first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    }
}
