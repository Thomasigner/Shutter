import AVFoundation
import Testing
@testable import Shutter

@Suite("Replay buffer")
struct ReplayBufferTests {
    @Test func trimsToBufferLengthOnKeyframeBoundaries() throws {
        let buffer = ReplayBuffer(maxSeconds: 5)
        try TestMedia.encode(into: buffer, seconds: 12)
        let stats = buffer.stats
        #expect(stats.seconds >= 5 && stats.seconds < 6.2, "kept \(stats.seconds)s")
        let snap = try #require(buffer.snapshot(seconds: 600, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        #expect(snap.frames.first?.isKeyframe == true)
    }

    @Test func snapshotStartsOnKeyframeAndCoversRequest() throws {
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 10)
        let end = buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)
        let snap = try #require(buffer.snapshot(seconds: 4, end: end))
        #expect(snap.frames.first?.isKeyframe == true)
        #expect(snap.duration >= 4 && snap.duration <= 5.1, "duration \(snap.duration)")
        #expect(snap.end == end)
    }

    @Test func requestLongerThanBufferReturnsEverything() throws {
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 6)
        let snap = try #require(buffer.snapshot(seconds: 120, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        #expect(abs(snap.duration - 6) < 0.1)
    }

    @Test func formatChangeDiscardsIncompatibleFrames() throws {
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 3, width: 640, height: 360)
        try TestMedia.encode(into: buffer, seconds: 2, start: 3, width: 320, height: 180)
        #expect(buffer.stats.seconds < 2.1)
        let snap = try #require(buffer.snapshot(seconds: 30, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        #expect(CMVideoFormatDescriptionGetDimensions(snap.format).width == 320)
    }

    @Test func emptyBufferHasNoSnapshot() {
        let buffer = ReplayBuffer(maxSeconds: 30)
        #expect(buffer.snapshot(seconds: 10, end: CMTime(value: 10, timescale: 1)) == nil)
    }

    @Test func audioIsTrimmedWithVideo() throws {
        let buffer = ReplayBuffer(maxSeconds: 3)
        for chunk in TestMedia.sineChunks(seconds: 10) {
            buffer.appendAudio(chunk, format: AudioFormat(sampleRate: 48_000, channels: 2), track: .system)
        }
        try TestMedia.encode(into: buffer, seconds: 10)
        let snap = try #require(buffer.snapshot(seconds: 600, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        let audio = try #require(snap.audio[.system])
        let firstAudio = try #require(audio.chunks.first).pts.seconds
        #expect(firstAudio >= snap.start.seconds - 1.1, "audio starts at \(firstAudio), video at \(snap.start.seconds)")
    }

    @Test func writesPlayableClipWithMixedAudio() async throws {
        let dir = TestMedia.tempDir()
        let buffer = ReplayBuffer(maxSeconds: 30)
        let format = AudioFormat(sampleRate: 48_000, channels: 2)
        for chunk in TestMedia.sineChunks(seconds: 8) { buffer.appendAudio(chunk, format: format, track: .system) }
        for chunk in TestMedia.sineChunks(seconds: 8, rate: 44_100, channels: 1, frequency: 880) {
            buffer.appendAudio(chunk, format: AudioFormat(sampleRate: 44_100, channels: 1), track: .microphone)
        }
        try TestMedia.encode(into: buffer, seconds: 8)

        let end = buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)
        let snap = try #require(buffer.snapshot(seconds: 5, end: end))
        let url = dir.appendingPathComponent("clip.mp4")
        let clip = try await ClipWriter.write(snap, to: url, microphoneGain: 1, frameRate: 30)

        let probe = try await TestMedia.probe(url)
        #expect(abs(probe.duration - snap.duration) < 0.1)
        #expect(probe.width == 640 && probe.height == 360)
        #expect(probe.decodedFrames >= Int(snap.duration * 30) - 2)
        #expect(probe.hasAudio)
        #expect(probe.audioPeak > 4000, "audio peak \(probe.audioPeak)")
        #expect(clip.bytes > 0)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty, "temp files left behind: \(leftovers)")
    }

    @Test func bothSourcesAreAlsoStoredAsSeparateDisabledTracks() async throws {
        let buffer = ReplayBuffer(maxSeconds: 30)
        for chunk in TestMedia.sineChunks(seconds: 4) {
            buffer.appendAudio(chunk, format: AudioFormat(sampleRate: 48_000, channels: 2), track: .system)
        }
        for chunk in TestMedia.sineChunks(seconds: 4, rate: 44_100, channels: 1, frequency: 880) {
            buffer.appendAudio(chunk, format: AudioFormat(sampleRate: 44_100, channels: 1), track: .microphone)
        }
        try TestMedia.encode(into: buffer, seconds: 4)
        let snap = try #require(buffer.snapshot(seconds: 3, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        let url = TestMedia.tempDir().appendingPathComponent("stems.mp4")
        let clip = try await ClipWriter.write(snap, to: url, microphoneGain: 1, frameRate: 30)

        #expect(clip.audioStems == [.system, .microphone])
        #expect(clip.start == snap.start)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 3)
        var enabled: [Bool] = []
        for track in tracks { enabled.append(try await track.load(.isEnabled)) }
        #expect(enabled == [true, false, false], "only the mix should play by default")
        let probe = try await TestMedia.probe(url)
        #expect(abs(probe.duration - snap.duration) < 0.1)
    }

    @Test func singleSourceWritesOneTrack() async throws {
        let buffer = ReplayBuffer(maxSeconds: 30)
        for chunk in TestMedia.sineChunks(seconds: 4) {
            buffer.appendAudio(chunk, format: AudioFormat(sampleRate: 48_000, channels: 2), track: .system)
        }
        try TestMedia.encode(into: buffer, seconds: 4)
        let snap = try #require(buffer.snapshot(seconds: 3, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        let url = TestMedia.tempDir().appendingPathComponent("single.mp4")
        let clip = try await ClipWriter.write(snap, to: url, microphoneGain: 1, frameRate: 30)
        #expect(clip.audioStems == nil)
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func savingWhileBufferKeepsRecording() async throws {
        let dir = TestMedia.tempDir()
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 6)
        let end = buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)
        let snap = try #require(buffer.snapshot(seconds: 4, end: end))

        async let written = ClipWriter.write(snap, to: dir.appendingPathComponent("a.mp4"), microphoneGain: 1, frameRate: 30)
        // Keep appending (and trimming) the live buffer while the snapshot is being written.
        buffer.setMaxSeconds(3)
        try TestMedia.encode(into: buffer, seconds: 6, start: 6)
        let clip = try await written

        let probe = try await TestMedia.probe(clip.url)
        #expect(abs(probe.duration - snap.duration) < 0.1)
        #expect(probe.decodedFrames >= Int(snap.duration * 30) - 2)
        #expect(buffer.stats.seconds < 4.2)
    }

    @Test func consecutiveSavesProduceSeparateValidFiles() async throws {
        let dir = TestMedia.tempDir()
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 8)
        let end = buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)
        let a = try #require(buffer.snapshot(seconds: 6, end: end))
        let b = try #require(buffer.snapshot(seconds: 2, end: end))
        async let wa = ClipWriter.write(a, to: dir.appendingPathComponent("a.mp4"), microphoneGain: 1, frameRate: 30)
        async let wb = ClipWriter.write(b, to: dir.appendingPathComponent("b.mp4"), microphoneGain: 1, frameRate: 30)
        let (ca, cb) = try await (wa, wb)
        #expect(abs(try await TestMedia.probe(ca.url).duration - a.duration) < 0.1)
        #expect(abs(try await TestMedia.probe(cb.url).duration - b.duration) < 0.1)
    }

    @Test func staticScreenClipStillHasRequestedLength() async throws {
        // A static screen produces a keyframe and then almost nothing. The clip must still be the
        // requested length, starting at the cut point rather than at the old keyframe.
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 1)
        let end = CMTime(seconds: 10, preferredTimescale: 600)
        let snap = try #require(buffer.snapshot(seconds: 3, end: end))
        #expect(abs(snap.start.seconds - 7) < 0.01)
        let url = TestMedia.tempDir().appendingPathComponent("static.mp4")
        _ = try await ClipWriter.write(snap, to: url, microphoneGain: 1, frameRate: 30)
        let probe = try await TestMedia.probe(url)
        #expect(abs(probe.duration - 3) < 0.15, "duration \(probe.duration)")
    }

    @Test func refusesToOverwriteExistingFile() async throws {
        let dir = TestMedia.tempDir()
        let url = dir.appendingPathComponent("taken.mp4")
        try Data("keep me".utf8).write(to: url)
        let buffer = ReplayBuffer(maxSeconds: 30)
        try TestMedia.encode(into: buffer, seconds: 2)
        let snap = try #require(buffer.snapshot(seconds: 1, end: buffer.latestVideoPTS! + CMTime(value: 1, timescale: 30)))
        await #expect(throws: ShutterError.self) {
            _ = try await ClipWriter.write(snap, to: url, microphoneGain: 1, frameRate: 30)
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "keep me")
    }
}

@Suite("Audio mixer")
struct AudioMixerTests {
    @Test func monoIsSpreadToBothChannels() {
        let chunk = PCMChunk(pts: .zero, frames: 4, samples: [100, 200, 300, 400])
        let out = AudioMixer.layout([chunk], format: AudioFormat(sampleRate: 4, channels: 1), start: .zero, end: CMTime(value: 1, timescale: 1))!
        #expect(out == [100, 100, 200, 200, 300, 300, 400, 400])
    }

    @Test func gapsBecomeSilence() {
        let rate = 1000.0
        let a = PCMChunk(pts: .zero, frames: 100, samples: [Int16](repeating: 1000, count: 200))
        let b = PCMChunk(pts: CMTime(value: 500, timescale: 1000), frames: 100, samples: [Int16](repeating: 2000, count: 200))
        let out = AudioMixer.layout([a, b], format: AudioFormat(sampleRate: rate, channels: 2), start: .zero, end: CMTime(value: 1, timescale: 1))!
        #expect(out.count == 2000)
        #expect(out[0] == 1000)
        #expect(out[300 * 2] == 0)
        #expect(out[550 * 2] == 2000)
        #expect(out[800 * 2] == 0)
    }

    @Test func resamplesToOutputRate() {
        let input = [Int16](repeating: 500, count: 44_100 * 2)
        let out = AudioMixer.resample(input, from: 44_100)!
        #expect(abs(out.count / 2 - 48_000) < 600, "got \(out.count / 2) frames")
    }

    @Test func appliesGainAndClips() {
        let loud = PCMChunk(pts: .zero, frames: 48, samples: [Int16](repeating: 20_000, count: 96))
        let mixed = AudioMixer.mix([.system: (AudioFormat(sampleRate: 48_000, channels: 2), [loud]),
                                    .microphone: (AudioFormat(sampleRate: 48_000, channels: 2), [loud])],
                                   start: .zero, end: CMTime(value: 1, timescale: 1000), gains: [.microphone: 0.5])!
        #expect(mixed[0] == 30_000)
        let clipped = AudioMixer.mix([.system: (AudioFormat(sampleRate: 48_000, channels: 2), [loud]),
                                      .microphone: (AudioFormat(sampleRate: 48_000, channels: 2), [loud])],
                                     start: .zero, end: CMTime(value: 1, timescale: 1000), gains: [:])!
        #expect(clipped[0] == Int16.max)
    }

    @Test func twoMinutesOfAudioMixesQuickly() {
        let system = TestMedia.sineChunks(seconds: 120)
        let mic = TestMedia.sineChunks(seconds: 120, rate: 44_100, channels: 1, frequency: 300)
        let started = ContinuousClock.now
        let out = AudioMixer.mix([.system: (AudioFormat(sampleRate: 48_000, channels: 2), system),
                                  .microphone: (AudioFormat(sampleRate: 44_100, channels: 1), mic)],
                                 start: .zero, end: CMTime(value: 120, timescale: 1), gains: [.microphone: 0.8])
        let elapsed = ContinuousClock.now - started
        #expect(out?.count == 120 * 48_000 * 2)
        // Unoptimized build, sharing the CPU with the rest of the suite; the old per-sample loop took several seconds.
        #expect(elapsed < .seconds(2), "mixing took \(elapsed)")
    }
}

@Suite("Replay buffer scaling")
struct ReplayBufferScalingTests {
    /// Ten minutes of system audio is ~28,000 chunks. Appending must stay O(1) per chunk; the old
    /// copy-out/copy-back storage made each append copy the whole track.
    @Test func appendingTenMinutesOfAudioStaysCheap() {
        let buffer = ReplayBuffer(maxSeconds: 600)
        let format = AudioFormat(sampleRate: 48_000, channels: 2)
        let chunk = [Int16](repeating: 0, count: 1024 * 2)
        let started = ContinuousClock.now
        for i in 0..<28_125 {
            buffer.appendAudio(PCMChunk(pts: CMTime(value: CMTimeValue(i * 1024), timescale: 48_000), frames: 1024, samples: chunk),
                               format: format, track: .system)
        }
        let elapsed = ContinuousClock.now - started
        #expect(elapsed < .seconds(1), "appending took \(elapsed)")
    }
}
