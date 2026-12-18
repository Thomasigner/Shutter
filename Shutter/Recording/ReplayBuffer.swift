import CoreMedia
import Foundation

struct EncodedFrame: @unchecked Sendable {
    let sample: CMSampleBuffer
    let pts: CMTime
    let isKeyframe: Bool
    let bytes: Int
}

/// An immutable slice of the buffer handed to the writer. It holds its own references, so the live
/// buffer can keep trimming and appending while the snapshot is written.
struct ReplaySnapshot: @unchecked Sendable {
    let format: CMFormatDescription
    let frames: [EncodedFrame]
    let audio: [AudioTrack: (format: AudioFormat, chunks: [PCMChunk])]
    let start: CMTime
    let end: CMTime

    var duration: Double { (end - start).seconds }
    var estimatedBytes: Int64 {
        Int64(frames.reduce(0) { $0 + $1.bytes }) + Int64(duration * 48_000 * 2 * 2 / 8)
    }
}

struct BufferStats: Sendable, Equatable {
    var seconds: Double = 0
    var bytes: Int = 0
    var frameCount = 0
}

/// Rolling buffer of encoded video and PCM audio.
///
/// Appends come from the encoder and audio threads, snapshots from save requests. Everything is
/// guarded by one lock and every critical section is O(GOP) at worst, so contention is negligible.
/// Video is trimmed a whole GOP at a time, so `frames.first` is always a keyframe and any suffix
/// starting at a keyframe can be written without re-encoding.
final class ReplayBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [EncodedFrame] = []
    private var videoBytes = 0
    private var format: CMFormatDescription?
    // Kept apart (not as a tuple per track) so appends and trims mutate the arrays in place:
    // copying a track out of the dictionary and back made every append O(buffer length).
    private var audioFormats: [AudioTrack: AudioFormat] = [:]
    private var audioChunks: [AudioTrack: [PCMChunk]] = [:]
    private var audioBytes = 0
    private var maxSeconds: Double

    init(maxSeconds: Double) {
        self.maxSeconds = maxSeconds
    }

    func setMaxSeconds(_ seconds: Double) {
        lock.lock()
        maxSeconds = seconds
        trimVideo()
        trimAudio()
        lock.unlock()
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        guard let desc = sample.formatDescription else { return }
        let frame = EncodedFrame(sample: sample, pts: sample.presentationTimeStamp,
                                 isKeyframe: sample.isKeyframe, bytes: sample.totalSampleSize)
        lock.lock()
        defer { lock.unlock() }

        if let format, !CMFormatDescriptionEqual(format, otherFormatDescription: desc) {
            // A new encoder configuration can't share a file with the old one in passthrough.
            Log.buffer.info("Video format changed, discarding \(self.frames.count) buffered frames")
            frames.removeAll(keepingCapacity: true)
            videoBytes = 0
        }
        if frames.isEmpty {
            guard frame.isKeyframe else { return }
            format = desc
        } else if let last = frames.last, frame.pts <= last.pts {
            return
        }
        frames.append(frame)
        videoBytes += frame.bytes
        trimVideo()
    }

    func appendAudio(_ chunk: PCMChunk, format: AudioFormat, track: AudioTrack) {
        lock.lock()
        defer { lock.unlock() }
        if audioFormats[track] != format {
            audioBytes -= audioChunks[track]?.reduce(0) { $0 + $1.samples.count * 2 } ?? 0
            audioChunks[track] = []
            audioFormats[track] = format
        }
        audioChunks[track, default: []].append(chunk)
        audioBytes += chunk.samples.count * 2
        trimAudio()
    }

    func reset() {
        lock.lock()
        frames.removeAll()
        audioFormats.removeAll()
        audioChunks.removeAll()
        videoBytes = 0
        audioBytes = 0
        format = nil
        lock.unlock()
    }

    var stats: BufferStats {
        lock.lock()
        defer { lock.unlock() }
        guard let first = frames.first, let last = frames.last else {
            return BufferStats(seconds: 0, bytes: audioBytes, frameCount: 0)
        }
        return BufferStats(seconds: (last.pts - first.pts).seconds, bytes: videoBytes + audioBytes, frameCount: frames.count)
    }

    var latestVideoPTS: CMTime? {
        lock.lock()
        defer { lock.unlock() }
        return frames.last?.pts
    }

    /// The last `seconds` of content ending at `end` (host time of the save request).
    ///
    /// The clip starts on the newest keyframe at or before the cut point, so it may run up to one
    /// GOP longer than asked. If that keyframe is far older than the cut (a static screen produces
    /// few frames), the start is pinned to the cut point and the writer's edit list hides the lead-in.
    func snapshot(seconds: Double, end requestedEnd: CMTime) -> ReplaySnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let format, let last = frames.last else { return nil }

        // Clamp the end to the buffered range in case the request clock and sample clock disagree.
        var end = requestedEnd
        let frameGap = CMTime(seconds: 1.0 / 30, preferredTimescale: 600)
        if !end.isValid || end < last.pts + frameGap { end = last.pts + frameGap }
        if end > last.pts + CMTime(seconds: maxSeconds, preferredTimescale: 600) { end = last.pts + frameGap }

        let cut = end - CMTime(seconds: seconds, preferredTimescale: 600)
        var startIndex = 0
        for i in stride(from: frames.count - 1, through: 0, by: -1) where frames[i].isKeyframe && frames[i].pts <= cut {
            startIndex = i
            break
        }
        var start = frames[startIndex].pts
        if (cut - start).seconds > 1.5 { start = cut }

        let slice = Array(frames[startIndex...].prefix { $0.pts <= end })
        guard !slice.isEmpty else { return nil }

        var audioSlice: [AudioTrack: (format: AudioFormat, chunks: [PCMChunk])] = [:]
        for (track, all) in audioChunks {
            guard let format = audioFormats[track] else { continue }
            let chunks = all.filter { chunk in
                let chunkEnd = chunk.pts + CMTime(value: CMTimeValue(chunk.frames), timescale: CMTimeScale(format.sampleRate))
                return chunkEnd > start && chunk.pts < end
            }
            if !chunks.isEmpty { audioSlice[track] = (format, chunks) }
        }

        return ReplaySnapshot(format: format, frames: slice, audio: audioSlice, start: start, end: end)
    }

    // MARK: - Trimming (lock held)

    private func trimVideo() {
        guard let newest = frames.last?.pts else { return }
        while true {
            guard let next = frames.indices.dropFirst().first(where: { frames[$0].isKeyframe }),
                  (newest - frames[next].pts).seconds >= maxSeconds
            else { break }
            videoBytes -= frames[..<next].reduce(0) { $0 + $1.bytes }
            frames.removeFirst(next)
        }
    }

    /// Drops audio older than the video (or the buffer length when there's no video), a second's
    /// worth at a time rather than one chunk per append.
    private func trimAudio() {
        let horizon: CMTime
        if let first = frames.first?.pts {
            horizon = first - CMTime(value: 1, timescale: 1)
        } else {
            let newest = audioChunks.values.compactMap { $0.last?.pts }.max() ?? .zero
            horizon = newest - CMTime(seconds: maxSeconds + 1, preferredTimescale: 600)
        }
        let slack = CMTime(value: 1, timescale: 1)
        for track in Array(audioChunks.keys) {
            guard let oldest = audioChunks[track]?.first?.pts, oldest < horizon - slack else { continue }
            let drop = audioChunks[track]!.prefix { $0.pts < horizon }.count
            audioBytes -= audioChunks[track]![..<drop].reduce(0) { $0 + $1.samples.count * 2 }
            audioChunks[track]!.removeFirst(drop)
        }
    }
}
