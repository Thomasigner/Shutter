import AVFoundation
import ScreenCaptureKit

enum RecorderState: Equatable, Sendable {
    case idle
    case starting
    case buffering
    case suspended
    case permissionDenied
    case failed(String)
}

enum RecorderEvent: Sendable {
    case state(RecorderState)
    case source(description: String, width: Int, height: Int)
    case notice(String?)
    case saving(Int)
}

/// Owns the one and only capture session.
///
/// Every lifecycle change (start, stop, settings, sleep, wake, display change, stream failure) is
/// funnelled through `reconcile()`, which runs strictly one at a time via a task chain. That
/// guarantees there is never more than one SCStream, and a slow start can't overlap a stop.
/// Saves don't touch the stream: they snapshot the lock-protected buffer and write on their own.
actor ReplayRecorder {
    nonisolated let buffer: ReplayBuffer
    nonisolated let meters = Meters()

    private var settings: RecordingSettings
    private let publish: @Sendable (RecorderEvent) -> Void

    private var session: CaptureSession?
    private var wantsRunning = false
    private var suspended = false
    private var displaysAsleep = false
    private var micUnavailable = false
    private var generation = 0
    private var retryAttempt = 0
    private var retryTask: Task<Void, Never>?
    private var reconcileChain: Task<Void, Never>?
    private var saveChain: Task<Void, Never>?
    private var savesInFlight = 0
    private var state = RecorderState.idle

    init(settings: RecordingSettings, publish: @escaping @Sendable (RecorderEvent) -> Void) {
        self.settings = settings
        self.publish = publish
        buffer = ReplayBuffer(maxSeconds: Double(settings.bufferSeconds))
    }

    var isRunning: Bool { session != nil }
    var currentState: RecorderState { state }

    // MARK: Intent

    func start() async {
        wantsRunning = true
        await reconcile()
    }

    /// Stopping on purpose also discards what was buffered: someone who turns the buffer off
    /// before doing something private expects that footage to be gone. Sleep and errors keep it.
    func stop() async {
        wantsRunning = false
        await reconcile()
        buffer.reset()
    }

    func toggle() async {
        if wantsRunning {
            await stop()
        } else {
            await start()
        }
    }

    func update(settings new: RecordingSettings) async {
        let old = settings
        settings = new
        buffer.setMaxSeconds(Double(new.bufferSeconds))
        if new.microphoneID != old.microphoneID || new.captureMicrophone != old.captureMicrophone {
            micUnavailable = false
        }
        if new.requiresRestart(comparedTo: old), wantsRunning {
            await reconcile()
        }
    }

    func systemWillSleep() async {
        suspended = true
        await reconcile()
    }

    func systemDidWake() async {
        suspended = false
        // Displays take a moment to come back after wake; starting immediately often fails.
        try? await Task.sleep(for: .seconds(2))
        await reconcile()
    }

    /// A sleeping display can't be captured. Pause instead of treating it as a failure, and pick
    /// up again as soon as it wakes rather than waiting out a retry backoff.
    func displaysDidSleep() async {
        guard !displaysAsleep else { return }
        displaysAsleep = true
        await reconcile()
    }

    func displaysDidWake() async {
        guard displaysAsleep else { return }
        displaysAsleep = false
        try? await Task.sleep(for: .milliseconds(500))
        await reconcile()
    }

    func displaysChanged() async {
        guard wantsRunning, !suspended else { return }
        await reconcile()
    }

    /// Called when permission may have changed (onboarding, polling). Starts capture if it was
    /// blocked only by permission.
    func permissionsChanged() async {
        if state == .permissionDenied, wantsRunning {
            await reconcile()
        }
    }

    // MARK: Saving

    /// Snapshots the last `seconds` (ending at `requestedAt`, host time) and writes them to `url`.
    /// The snapshot is taken immediately; writing waits for any earlier save so files land in order.
    func save(seconds: Int, requestedAt: CMTime, to url: URL) async throws -> WrittenClip {
        guard let snapshot = buffer.snapshot(seconds: Double(seconds), end: requestedAt) else {
            throw session == nil ? ShutterError.notRecording : ShutterError.bufferEmpty
        }
        Log.writer.notice("Snapshot \(snapshot.frames.count) frames, \(snapshot.duration, format: .fixed(precision: 2)) s (requested \(seconds) s)")

        let available = Self.availableSpace(at: url.deletingLastPathComponent())
        let needed = snapshot.estimatedBytes + 500_000_000
        if let available, available < needed {
            throw ShutterError.insufficientDiskSpace(needed: snapshot.estimatedBytes, available: available)
        }

        let previous = saveChain
        let gain = Float(settings.microphoneGain)
        let fps = settings.frameRate.rawValue
        savesInFlight += 1
        publish(.saving(savesInFlight))

        let work = Task { () -> Result<WrittenClip, Error> in
            await previous?.value
            do {
                let started = ContinuousClock.now
                let clip = try await ClipWriter.write(snapshot, to: url, microphoneGain: gain, frameRate: fps)
                Log.writer.notice("Saved \(url.lastPathComponent, privacy: .public) in \(ContinuousClock.now - started, privacy: .public)")
                return .success(clip)
            } catch {
                Log.writer.error("Save failed: \(error.localizedDescription, privacy: .public)")
                return .failure(error)
            }
        }
        saveChain = Task { _ = await work.value }
        let result = await work.value

        savesInFlight -= 1
        publish(.saving(savesInFlight))
        return try result.get()
    }

    /// Stops capture and waits (bounded) for in-flight saves. Used on quit.
    func shutdown(timeout: Duration = .seconds(15)) async {
        wantsRunning = false
        await reconcile()
        buffer.reset()
        guard let pending = saveChain else { return }
        // Not a task group: a group would wait for the save even after the timeout won.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = Once()
            Task {
                await pending.value
                if once.claim() { cont.resume() }
            }
            Task {
                try? await Task.sleep(for: timeout)
                if once.claim() {
                    Log.writer.error("Save still running at quit; not waiting any longer")
                    cont.resume()
                }
            }
        }
    }

    // MARK: Lifecycle

    private func reconcile() async {
        let previous = reconcileChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.reconcileNow()
        }
        reconcileChain = task
        await task.value
    }

    private func reconcileNow() async {
        generation += 1
        let gen = generation
        retryTask?.cancel()
        retryTask = nil

        if let running = session {
            session = nil
            meters.attach(nil)
            await running.stop()
        }

        guard wantsRunning else {
            setState(.idle)
            return
        }
        guard !suspended, !displaysAsleep else {
            setState(.suspended)
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            Log.capture.notice("Screen Recording permission missing")
            setState(.permissionDenied)
            return
        }

        setState(.starting)
        let config = settings
        do {
            let source = try await CaptureSources.resolve(config.source)
            guard gen == generation else { return }

            let size = StreamGeometry.outputSize(for: source.pixelSize, shortSide: config.resolution.rawValue)
            let encoderConfig = VideoEncoder.Config(width: size.width, height: size.height,
                                                    frameRate: config.frameRate.rawValue,
                                                    codec: config.codec, bitrate: config.videoBitrate)
            let buffer = buffer
            let encoder = try VideoEncoder(config: encoderConfig) { sample in
                buffer.appendVideo(sample)
            } failure: { [weak self] status in
                Task { await self?.encoderFailed(status, generation: gen) }
            }

            let useMic = config.captureMicrophone && !micUnavailable
                && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            let options = CaptureSession.Options(width: size.width, height: size.height,
                                                 frameRate: config.frameRate.rawValue, showsCursor: config.showsCursor,
                                                 systemAudio: config.captureSystemAudio, microphone: useMic,
                                                 microphoneID: config.microphoneID)
            let capture = try CaptureSession(source: source, options: options, encoder: encoder, buffer: buffer) { [weak self] error in
                Task { await self?.streamStopped(error, generation: gen) }
            }
            try await capture.start()

            guard gen == generation else {
                await capture.stop()
                return
            }
            session = capture
            meters.attach(capture)
            retryAttempt = 0
            publish(.source(description: source.description, width: size.width, height: size.height))
            var notice = source.fallbackReason
            if config.captureMicrophone && !useMic {
                notice = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                    ? "The microphone couldn't be started, so replays won't include it."
                    : "Microphone access hasn't been granted, so replays won't include it."
            }
            publish(.notice(notice))
            setState(.buffering)
        } catch {
            guard gen == generation else { return }
            await handleFailure(error, generation: gen)
        }
    }

    private func streamStopped(_ error: Error, generation gen: Int) async {
        guard gen == generation else { return }
        session = nil
        meters.attach(nil)
        await handleFailure(error, generation: gen)
    }

    private func encoderFailed(_ status: OSStatus, generation gen: Int) async {
        guard gen == generation, let running = session else { return }
        Log.encoder.error("Encoder error \(status), restarting capture")
        session = nil
        meters.attach(nil)
        await running.stop()
        await handleFailure(ShutterError.encoderFailed(status), generation: gen)
    }

    private func handleFailure(_ error: Error, generation gen: Int) async {
        let nsError = error as NSError
        let isStreamError = nsError.domain == SCStreamErrorDomain

        if error as? ShutterError == .screenRecordingDenied
            || (isStreamError && nsError.code == SCStreamError.Code.userDeclined.rawValue)
            || !CGPreflightScreenCaptureAccess() {
            setState(.permissionDenied)
            return
        }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            // The screen turned off (idle display sleep); the wake notification restarts capture.
            Log.capture.notice("Display asleep; pausing capture")
            displaysAsleep = true
            setState(.suspended)
            return
        }
        if isStreamError && nsError.code == SCStreamError.Code.userStopped.rawValue {
            // The user stopped sharing from the system's menu bar indicator. Respect that.
            wantsRunning = false
            publish(.notice("Recording was stopped from the macOS screen sharing menu."))
            setState(.idle)
            return
        }
        if isStreamError && nsError.code == SCStreamError.Code.failedToStartMicrophoneCapture.rawValue, !micUnavailable {
            micUnavailable = true
            Log.capture.error("Microphone failed to start; retrying without it")
            scheduleRetry(after: .milliseconds(200), generation: gen)
            return
        }

        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        setState(.failed(message))
        let delay = min(30.0, pow(2.0, Double(retryAttempt)))
        retryAttempt += 1
        Log.capture.error("Capture failed (\(message, privacy: .public)); retry \(self.retryAttempt) in \(delay) s")
        scheduleRetry(after: .seconds(delay), generation: gen)
    }

    private func scheduleRetry(after delay: Duration, generation gen: Int) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.retry(generation: gen)
        }
    }

    private func retry(generation gen: Int) async {
        guard gen == generation, wantsRunning, session == nil else { return }
        await reconcile()
    }

    private func setState(_ new: RecorderState) {
        guard new != state else { return }
        state = new
        publish(.state(new))
    }

    private static func availableSpace(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        do {
            let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values.volumeAvailableCapacityForImportantUsage
        } catch {
            Log.writer.error("Couldn't read free space: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// Lets the UI read live audio levels without hopping onto the recorder actor.
final class Meters: @unchecked Sendable {
    private let lock = NSLock()
    private weak var session: CaptureSession?

    func attach(_ session: CaptureSession?) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    var levels: (system: Float, microphone: Float) {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { return (0, 0) }
        return (session.systemTap.meter.level, session.micTap.meter.level)
    }
}
