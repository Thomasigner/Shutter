import AVFoundation
import CoreMedia

enum AudioTrack: String, Codable, Hashable, Sendable, CaseIterable {
    case system
    case microphone
}

struct AudioFormat: Equatable, Sendable {
    var sampleRate: Double
    var channels: Int
}

/// 16-bit interleaved PCM covering `frames` frames starting at `pts`.
struct PCMChunk: Sendable {
    let pts: CMTime
    let frames: Int
    let samples: [Int16]
}

/// Peak level of the most recent audio, read by the UI meter.
final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0
    private var updated = Date.distantPast

    func record(_ value: Float) {
        lock.lock()
        peak = value
        updated = Date()
        lock.unlock()
    }

    /// 0...1, decays to zero when no audio has arrived recently.
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(updated) > 0.5 ? 0 : peak
    }
}

/// Converts ScreenCaptureKit audio sample buffers (Float32, usually non-interleaved) into compact
/// 16-bit interleaved chunks at the source sample rate. Resampling and mixing are deferred to save
/// time, which keeps the capture path cheap.
final class AudioTap: @unchecked Sendable {
    let track: AudioTrack
    let meter = LevelMeter()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var loggedFailure = false

    init(track: AudioTrack) {
        self.track = track
    }

    /// Called on the capture audio queue only.
    func process(_ sampleBuffer: CMSampleBuffer) -> (PCMChunk, AudioFormat)? {
        guard sampleBuffer.isValid, sampleBuffer.numSamples > 0,
              let desc = sampleBuffer.formatDescription
        else { return nil }

        let inFormat = AVAudioFormat(cmAudioFormatDescription: desc)
        if inFormat != inputFormat {
            let channels = AVAudioChannelCount(min(Int(inFormat.channelCount), 2))
            guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inFormat.sampleRate,
                                                channels: channels, interleaved: true),
                  let conv = AVAudioConverter(from: inFormat, to: outFormat)
            else {
                logOnce("No converter for \(inFormat)")
                return nil
            }
            conv.downmix = inFormat.channelCount > 2
            converter = conv
            inputFormat = inFormat
            outputFormat = outFormat
            Log.capture.info("\(self.track.rawValue, privacy: .public) audio: \(inFormat.sampleRate) Hz, \(inFormat.channelCount) ch")
        }
        guard let converter, let outputFormat else { return nil }

        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frames)
        else { return nil }
        inBuffer.frameLength = frames

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: inBuffer.mutableAudioBufferList)
        guard copyStatus == noErr else {
            logOnce("PCM copy failed: \(copyStatus)")
            return nil
        }

        do {
            try converter.convert(to: outBuffer, from: inBuffer)
        } catch {
            logOnce("Conversion failed: \(error.localizedDescription)")
            return nil
        }

        let channels = Int(outputFormat.channelCount)
        let count = Int(outBuffer.frameLength) * channels
        guard count > 0, let data = outBuffer.int16ChannelData else { return nil }
        let samples = Array(UnsafeBufferPointer(start: data[0], count: count))

        var peak: Int16 = 0
        var i = 0
        while i < count {
            peak = max(peak, samples[i] == .min ? .max : abs(samples[i]))
            i += 8
        }
        meter.record(Float(peak) / Float(Int16.max))

        let chunk = PCMChunk(pts: sampleBuffer.presentationTimeStamp, frames: Int(outBuffer.frameLength), samples: samples)
        return (chunk, AudioFormat(sampleRate: outputFormat.sampleRate, channels: channels))
    }

    private func logOnce(_ message: String) {
        guard !loggedFailure else { return }
        loggedFailure = true
        Log.capture.error("\(self.track.rawValue, privacy: .public) audio: \(message, privacy: .public)")
    }
}
