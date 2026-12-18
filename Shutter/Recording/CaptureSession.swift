import AVFoundation
import ScreenCaptureKit

/// One running SCStream feeding the encoder and audio taps. Created and torn down by `ReplayRecorder`;
/// never reused after `stop()`.
final class CaptureSession: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Options: Sendable {
        var width: Int
        var height: Int
        var frameRate: Int
        var showsCursor: Bool
        var systemAudio: Bool
        var microphone: Bool
        var microphoneID: String?
    }

    let encoder: VideoEncoder
    let systemTap = AudioTap(track: .system)
    let micTap = AudioTap(track: .microphone)

    private let stream: SCStream
    private let relay = StopRelay()
    private let buffer: ReplayBuffer
    private let onStop: @Sendable (Error) -> Void
    private let videoQueue = DispatchQueue(label: "dev.shutter.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "dev.shutter.capture.audio", qos: .userInteractive)

    private let stateLock = NSLock()
    private var stopped = false
    private var _framesReceived = 0
    private var _lastFrame = Date.distantPast

    init(source: ResolvedSource, options: Options, encoder: VideoEncoder, buffer: ReplayBuffer,
         onStop: @escaping @Sendable (Error) -> Void) throws {
        self.encoder = encoder
        self.buffer = buffer
        self.onStop = onStop

        let config = SCStreamConfiguration()
        config.width = options.width
        config.height = options.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.itur_709
        config.queueDepth = 6
        config.showsCursor = options.showsCursor
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.capturesAudio = options.systemAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = options.microphone
        if options.microphone, let id = options.microphoneID {
            config.microphoneCaptureDeviceID = id
        }

        let stream = SCStream(filter: source.filter, configuration: config, delegate: relay)
        self.stream = stream
        super.init()
        relay.handler = { [weak self] error in self?.streamStopped(error) }

        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if options.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        if options.microphone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: audioQueue)
        }
    }

    func start() async throws {
        try await stream.startCapture()
        Log.capture.notice("Capture started")
    }

    func stop() async {
        guard markStopped() else { return }
        do {
            try await stream.stopCapture()
        } catch {
            // Stopping a stream the system already stopped reports an error; nothing to recover.
            Log.capture.debug("stopCapture: \(error.localizedDescription, privacy: .public)")
        }
        encoder.invalidate()
        Log.capture.notice("Capture stopped")
    }

    var framesReceived: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _framesReceived
    }

    var lastFrameDate: Date {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _lastFrame
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            handleVideo(sampleBuffer)
        case .audio:
            if let (chunk, format) = systemTap.process(sampleBuffer) {
                buffer.appendAudio(chunk, format: format, track: .system)
            }
        case .microphone:
            if let (chunk, format) = micTap.process(sampleBuffer) {
                buffer.appendAudio(chunk, format: format, track: .microphone)
            }
        @unknown default:
            break
        }
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }

        stateLock.lock()
        _framesReceived += 1
        _lastFrame = Date()
        stateLock.unlock()

        encoder.encode(pixelBuffer, pts: sampleBuffer.presentationTimeStamp)
    }

    /// Returns false if the session was already stopped.
    private func markStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped else { return false }
        stopped = true
        return true
    }

    private func streamStopped(_ error: Error) {
        let first = markStopped()
        encoder.invalidate()
        guard first else { return }
        Log.capture.error("Stream stopped: \(error.localizedDescription, privacy: .public) (\((error as NSError).code))")
        onStop(error)
    }
}

/// SCStream needs its delegate at init time, before `CaptureSession` can pass `self`.
private final class StopRelay: NSObject, SCStreamDelegate, @unchecked Sendable {
    var handler: ((Error) -> Void)?

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        handler?(error)
    }
}
