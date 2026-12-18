import Accelerate
import AVFoundation
import CoreMedia

struct WrittenClip: Sendable {
    let url: URL
    let duration: Double
    let width: Int
    let height: Int
    let frameRate: Double
    let bytes: Int64
}

/// Writes a `ReplaySnapshot` to an MP4: video is passed through untouched (no re-encode), audio
/// tracks are mixed to one 48 kHz stereo track and AAC-encoded.
///
/// Output goes to a hidden temporary file next to the destination and is renamed into place only
/// once the writer reports success, so the library never sees a partial file.
enum ClipWriter {
    static let outputSampleRate = 48_000.0

    static func write(_ snapshot: ReplaySnapshot, to url: URL, microphoneGain: Float, frameRate: Int) async throws -> WrittenClip {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(UUID().uuidString).partial.mp4")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) {
                do { try FileManager.default.removeItem(at: temp) }
                catch { Log.writer.error("Couldn't remove temp file: \(error.localizedDescription, privacy: .public)") }
            }
        }

        let mixed = AudioMixer.mix(snapshot.audio, start: snapshot.start, end: snapshot.end,
                                   gains: [.microphone: microphoneGain])
        try await writeFile(snapshot, audio: mixed, to: temp)

        if FileManager.default.fileExists(atPath: url.path) {
            throw ShutterError.writerFailed("\(url.lastPathComponent) already exists")
        }
        try FileManager.default.moveItem(at: temp, to: url)

        let dims = CMVideoFormatDescriptionGetDimensions(snapshot.format)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return WrittenClip(url: url, duration: snapshot.duration, width: Int(dims.width), height: Int(dims.height),
                           frameRate: Double(frameRate), bytes: size)
    }

    private static func writeFile(_ snapshot: ReplaySnapshot, audio: [Int16]?, to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: snapshot.format)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw ShutterError.writerFailed("video track rejected") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        var audioFormat: CMAudioFormatDescription?
        if let audio, !audio.isEmpty {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: outputSampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
            var desc: CMAudioFormatDescription?
            let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                                        magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                        formatDescriptionOut: &desc)
            guard status == noErr, let desc else { throw ShutterError.writerFailed("audio format (\(status))") }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: outputSampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: desc)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ShutterError.writerFailed("audio track rejected") }
            writer.add(input)
            audioInput = input
            audioFormat = desc
        }

        guard writer.startWriting() else {
            throw ShutterError.writerFailed(writer.error?.localizedDescription ?? "couldn't start writing")
        }
        writer.startSession(atSourceTime: snapshot.start)

        // Stretch the final frame to the requested end so a static screen still yields the full length.
        var frames = snapshot.frames.map(\.sample)
        if let last = frames.last {
            let lastPTS = last.presentationTimeStamp
            let duration = max(snapshot.end - lastPTS, CMTime(value: 1, timescale: 600))
            var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: lastPTS, decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1,
                                                     sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
               let copy {
                frames[frames.count - 1] = copy
            }
        }

        var audioSamples: (Int) -> CMSampleBuffer? = { _ in nil }
        if let audioFormat, let audio {
            let framesPerChunk = 4096
            let totalFrames = audio.count / 2
            let start = snapshot.start
            audioSamples = { index in
                let first = index * framesPerChunk
                guard first < totalFrames else { return nil }
                let count = min(framesPerChunk, totalFrames - first)
                let pts = start + CMTime(value: CMTimeValue(first), timescale: CMTimeScale(outputSampleRate))
                return makePCMSampleBuffer(audio, frameOffset: first, frameCount: count, pts: pts, format: audioFormat)
            }
        }

        let pump = WriterPump(writer: writer, tracks: [
            .init(input: videoInput) { $0 < frames.count ? frames[$0] : nil },
        ] + (audioInput.map { [.init(input: $0, next: audioSamples)] } ?? []))
        try await pump.run()

        if writer.status == .failed {
            throw ShutterError.writerFailed(writer.error?.localizedDescription ?? "unknown error")
        }
        writer.endSession(atSourceTime: snapshot.end)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ShutterError.writerFailed(writer.error?.localizedDescription ?? "writer ended in state \(writer.status.rawValue)")
        }
    }

    private static func makePCMSampleBuffer(_ samples: [Int16], frameOffset: Int, frameCount: Int,
                                            pts: CMTime, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let byteCount = frameCount * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: byteCount,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr,
              let block
        else { return nil }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress! + frameOffset * 4, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frameCount,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample)
        return status == noErr ? sample : nil
    }
}

/// Feeds several writer inputs from one thread, always appending the track whose next sample is
/// earliest so the file comes out interleaved. Polling (rather than `requestMediaDataWhenReady`)
/// means a failed writer can't leave a callback waiting forever.
private final class WriterPump: @unchecked Sendable {
    struct Track {
        let input: AVAssetWriterInput
        let next: (Int) -> CMSampleBuffer?
    }

    private let writer: AVAssetWriter
    private let tracks: [Track]
    private static let queue = DispatchQueue(label: "dev.shutter.writer", qos: .userInitiated, attributes: .concurrent)

    init(writer: AVAssetWriter, tracks: [Track]) {
        self.writer = writer
        self.tracks = tracks
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            Self.queue.async { [self] in
                do {
                    try pump()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func pump() throws {
        var index = [Int](repeating: 0, count: tracks.count)
        var pending: [CMSampleBuffer?] = tracks.indices.map { tracks[$0].next(0) }
        for i in tracks.indices where pending[i] == nil { tracks[i].input.markAsFinished() }

        while pending.contains(where: { $0 != nil }) {
            guard writer.status == .writing else {
                throw ShutterError.writerFailed(writer.error?.localizedDescription ?? "writer stopped")
            }
            var progressed = false
            let order = tracks.indices.sorted { a, b in
                (pending[a]?.presentationTimeStamp ?? .positiveInfinity) < (pending[b]?.presentationTimeStamp ?? .positiveInfinity)
            }
            for i in order {
                guard let sample = pending[i], tracks[i].input.isReadyForMoreMediaData else { continue }
                guard tracks[i].input.append(sample) else {
                    throw ShutterError.writerFailed(writer.error?.localizedDescription ?? "append failed")
                }
                index[i] += 1
                pending[i] = tracks[i].next(index[i])
                if pending[i] == nil { tracks[i].input.markAsFinished() }
                progressed = true
                break
            }
            if !progressed { usleep(500) }
        }
    }
}

/// Places each audio track on a common timeline by timestamp, converts it to 48 kHz stereo, applies
/// per-track gain and sums. Gaps (e.g. after a capture restart) become silence. Uses bulk copies and
/// vDSP because a two-minute clip is over eleven million samples.
enum AudioMixer {
    static func mix(_ tracks: [AudioTrack: (format: AudioFormat, chunks: [PCMChunk])],
                    start: CMTime, end: CMTime, gains: [AudioTrack: Float]) -> [Int16]? {
        guard !tracks.isEmpty, end > start else { return nil }
        let outFrames = Int(((end - start).seconds * ClipWriter.outputSampleRate).rounded())
        guard outFrames > 0 else { return nil }
        let count = outFrames * 2
        var acc = [Float](repeating: 0, count: count)
        var scratch = [Float](repeating: 0, count: count)

        for (track, entry) in tracks {
            guard var stereo = layout(entry.chunks, format: entry.format, start: start, end: end) else { continue }
            if entry.format.sampleRate != ClipWriter.outputSampleRate {
                guard let resampled = resample(stereo, from: entry.format.sampleRate) else {
                    Log.writer.error("Dropping \(track.rawValue, privacy: .public) audio: resampling failed")
                    continue
                }
                stereo = resampled
            }
            var gain = gains[track] ?? 1
            let n = min(count, stereo.count)
            stereo.withUnsafeBufferPointer { src in
                scratch.withUnsafeMutableBufferPointer { tmp in
                    acc.withUnsafeMutableBufferPointer { dst in
                        vDSP_vflt16(src.baseAddress!, 1, tmp.baseAddress!, 1, vDSP_Length(n))
                        vDSP_vsma(tmp.baseAddress!, 1, &gain, dst.baseAddress!, 1, dst.baseAddress!, 1, vDSP_Length(n))
                    }
                }
            }
        }

        var lo: Float = -32768, hi: Float = 32767
        var out = [Int16](repeating: 0, count: count)
        acc.withUnsafeMutableBufferPointer { a in
            vDSP_vclip(a.baseAddress!, 1, &lo, &hi, a.baseAddress!, 1, vDSP_Length(count))
            out.withUnsafeMutableBufferPointer { o in
                vDSP_vfixr16(a.baseAddress!, 1, o.baseAddress!, 1, vDSP_Length(count))
            }
        }
        return out
    }

    /// Lays chunks out contiguously at the track's own rate as interleaved stereo. Chunks are placed
    /// back to back and only re-synced to their timestamps when drift exceeds 20 ms, which avoids
    /// clicks from timestamp jitter.
    static func layout(_ chunks: [PCMChunk], format: AudioFormat, start: CMTime, end: CMTime) -> [Int16]? {
        let rate = format.sampleRate
        let total = Int(((end - start).seconds * rate).rounded())
        guard total > 0 else { return nil }
        var out = [Int16](repeating: 0, count: total * 2)
        let tolerance = Int(rate * 0.02)
        var cursor: Int?

        out.withUnsafeMutableBufferPointer { dst in
            for chunk in chunks {
                let stamped = Int(((chunk.pts - start).seconds * rate).rounded())
                var pos = cursor ?? stamped
                if abs(stamped - pos) > tolerance { pos = stamped }
                cursor = pos + chunk.frames

                // Clip the chunk to [0, total).
                let first = max(0, -pos)
                let last = min(chunk.frames, total - pos)
                guard last > first else { continue }
                chunk.samples.withUnsafeBufferPointer { src in
                    if format.channels == 2 {
                        (dst.baseAddress! + (pos + first) * 2)
                            .update(from: src.baseAddress! + first * 2, count: (last - first) * 2)
                    } else {
                        let ch = format.channels
                        for f in first..<last {
                            let s = src[f * ch]
                            dst[(pos + f) * 2] = s
                            dst[(pos + f) * 2 + 1] = ch == 1 ? s : src[f * ch + 1]
                        }
                    }
                }
            }
        }
        return out
    }

    static func resample(_ stereo: [Int16], from rate: Double) -> [Int16]? {
        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: ClipWriter.outputSampleRate, channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: outFormat)
        else { return nil }
        let inFrames = AVAudioFrameCount(stereo.count / 2)
        let outCapacity = AVAudioFrameCount(Double(inFrames) * ClipWriter.outputSampleRate / rate) + 1024
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inFrames),
              let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity)
        else { return nil }
        input.frameLength = inFrames
        stereo.withUnsafeBufferPointer { src in
            input.int16ChannelData![0].update(from: src.baseAddress!, count: stereo.count)
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { return nil }
        return Array(UnsafeBufferPointer(start: output.int16ChannelData![0], count: Int(output.frameLength) * 2))
    }
}
