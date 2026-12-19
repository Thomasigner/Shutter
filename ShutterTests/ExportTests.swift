import AVFoundation
import Testing
@testable import Shutter

@Suite("Editor export", .serialized)
struct ExportTests {
    func source(_ name: String = #function, stems: Bool = false) async throws -> URL {
        let url = TestMedia.tempDir(name).appendingPathComponent("source.mp4")
        try await TestMedia.makeVideo(at: url, seconds: 4, stems: stems)
        return url
    }

    func export(_ src: URL, _ project: EditProject, _ settings: ExportSettings = ExportSettings(),
                stems: [AudioTrack]? = nil) async throws -> URL {
        let out = src.deletingLastPathComponent().appendingPathComponent("out-\(UUID().uuidString.prefix(6)).mp4")
        try await VideoExporter.export(source: src, project: project, settings: settings, to: out, stems: stems) { _ in }
        return out
    }

    @Test func trimExportsOnlyTheSelection() async throws {
        let src = try await source()
        let before = try TestMedia.sha256(src)
        var p = EditProject(duration: 4)
        try p.trim(start: 1, end: 3)
        let out = try await export(src, p)
        let probe = try await TestMedia.probe(out)
        #expect(abs(probe.duration - 2) < 0.1, "duration \(probe.duration)")
        #expect(probe.hasAudio)
        #expect(try TestMedia.sha256(src) == before, "the original must not change")
    }

    @Test func splitAndRemoveJoinsRemainingSections() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        p.split(atSource: 1)
        p.split(atSource: 2.5)
        p.removeSegment(id: p.segments[1].id)
        #expect(abs(p.outputDuration - 2.5) < 0.001)
        let out = try await export(src, p)
        let probe = try await TestMedia.probe(out)
        #expect(abs(probe.duration - 2.5) < 0.1, "duration \(probe.duration)")
        #expect(probe.decodedFrames >= 70)
    }

    @Test func cropChangesFrameAndContent() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        // Left half of the source is red, right half blue: crop to the left half.
        p.crop = CropRect(x: 0, y: 0, width: 0.5, height: 1)
        let out = try await export(src, p)
        let probe = try await TestMedia.probe(out)
        #expect(probe.width == 320 && probe.height == 360)
        let c = try await TestMedia.meanColor(out, at: 1, region: CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.3))
        #expect(c.r > 150 && c.b < 60, "expected red, got \(c)")
    }

    @Test func exportScalesToRequestedResolution() async throws {
        let src = try await source()
        let out = try await export(src, EditProject(duration: 4), ExportSettings(resolution: .p1080, codec: .h264))
        let probe = try await TestMedia.probe(out)
        #expect(probe.width == 1920 && probe.height == 1080)
    }

    @Test func hevcExport() async throws {
        let src = try await source()
        let out = try await export(src, EditProject(duration: 4), ExportSettings(resolution: .original, codec: .hevc))
        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let desc = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC)
    }

    @Test func textAppearsOnlyInsideItsTimeWindow() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        var text = TextOverlay(text: "████", start: 1, end: 2)
        text.fontSize = 160
        text.centerX = 0.25
        text.centerY = 0.4
        text.color = RGBAColor(red: 0, green: 1, blue: 0)
        text.hasShadow = false
        p.texts = [text]
        let out = try await export(src, p)
        let region = CGRect(x: 0.2, y: 0.36, width: 0.1, height: 0.08)
        let during = try await TestMedia.meanColor(out, at: 1.5, region: region)
        let after = try await TestMedia.meanColor(out, at: 3, region: region)
        #expect(during.g > 150, "text should be visible at 1.5s, got \(during)")
        #expect(after.g < 60, "text should be gone at 3s, got \(after)")
    }

    @Test func textTimingFollowsSourceTimeAcrossCuts() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        try p.trim(start: 2, end: 4)
        var text = TextOverlay(text: "████", start: 2.5, end: 3)
        text.fontSize = 160
        text.centerX = 0.25
        text.centerY = 0.4
        text.color = RGBAColor(red: 0, green: 1, blue: 0)
        text.hasShadow = false
        p.texts = [text]
        let out = try await export(src, p)
        let region = CGRect(x: 0.2, y: 0.36, width: 0.1, height: 0.08)
        // Source 2.75s is output 0.75s.
        #expect(try await TestMedia.meanColor(out, at: 0.75, region: region).g > 150)
        #expect(try await TestMedia.meanColor(out, at: 1.6, region: region).g < 60)
    }

    @Test func exportRefusesToReplaceTheSource() async throws {
        let src = try await source()
        await #expect(throws: ShutterError.self) {
            try await VideoExporter.export(source: src, project: EditProject(duration: 4), settings: ExportSettings(), to: src) { _ in }
        }
        #expect(try await TestMedia.probe(src).duration > 3.9)
    }

    @Test func invalidProjectIsRejected() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        p.segments = []
        await #expect(throws: ShutterError.self) { _ = try await export(src, p) }
    }

    @Test func stemsSourceHasMixAndDisabledStems() async throws {
        let src = try await source(stems: true)
        let tracks = try await AVURLAsset(url: src).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 3)
        var enabled: [Bool] = []
        for t in tracks { enabled.append(try await t.load(.isEnabled)) }
        #expect(enabled == [true, false, false])
        let mix = try await TestMedia.toneLevels(src, track: 0, frequencies: [440, 880])
        let mic = try await TestMedia.toneLevels(src, track: 2, frequencies: [440, 880])
        #expect(mix[0] > 0.1 && mix[1] > 0.1, "\(mix)")
        #expect(mic[0] < 0.01 && mic[1] > 0.1, "\(mic)")
    }

    @Test func mutingTheMicKeepsGameAudio() async throws {
        let src = try await source(stems: true)
        var p = EditProject(duration: 4)
        p.micVolume = 0
        let out = try await export(src, p, stems: [.system, .microphone])
        #expect(try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).count == 1)
        let levels = try await TestMedia.toneLevels(out, frequencies: [440, 880])
        #expect(levels[0] > 0.1, "game tone should remain, got \(levels)")
        #expect(levels[1] < 0.01, "mic tone should be gone, got \(levels)")
    }

    @Test func stemsAreNotDoubleCounted() async throws {
        let src = try await source(stems: true)
        let original = try await TestMedia.toneLevels(src, track: 0, frequencies: [440, 880])
        var p = EditProject(duration: 4)
        p.gameVolume = 0.5
        let out = try await export(src, p, stems: [.system, .microphone])
        let levels = try await TestMedia.toneLevels(out, frequencies: [440, 880])
        // Including the mixed track as well would add another full-level copy of both tones.
        #expect(abs(levels[0] / original[0] - 0.5) < 0.15, "game at 50%: \(levels) vs \(original)")
        #expect(abs(levels[1] / original[1] - 1) < 0.15, "mic at 100%: \(levels) vs \(original)")
    }

    @Test func boostingGameAudio() async throws {
        let src = try await source(stems: true)
        let original = try await TestMedia.toneLevels(src, track: 0, frequencies: [440, 880])
        var p = EditProject(duration: 4)
        p.gameVolume = 2
        let out = try await export(src, p, stems: [.system, .microphone])
        let levels = try await TestMedia.toneLevels(out, frequencies: [440, 880])
        #expect(abs(levels[0] / original[0] - 2) < 0.3, "game at 200%: \(levels) vs \(original)")
        #expect(abs(levels[1] / original[1] - 1) < 0.15, "mic at 100%: \(levels) vs \(original)")
    }

    @Test func silencingASingleTrackClip() async throws {
        let src = try await source()
        var p = EditProject(duration: 4)
        p.gameVolume = 0
        let out = try await export(src, p)
        let probe = try await TestMedia.probe(out)
        #expect(probe.hasAudio)
        #expect(probe.audioPeak < 50, "peak \(probe.audioPeak)")
    }

    @Test func singleTrackClipIgnoresStemsThatDontMatch() async throws {
        let src = try await source()
        let out = try await export(src, EditProject(duration: 4), stems: [.system, .microphone])
        let levels = try await TestMedia.toneLevels(out, frequencies: [440])
        #expect(levels[0] > 0.1)
    }

    @Test func compositionUsesStemsInsteadOfTheMix() async throws {
        let src = try await source(stems: true)
        let source = try await EditSource.load(src)
        let size = CGSize(width: 640, height: 360)
        let withStems = try await CompositionBuilder.build(source: source, project: EditProject(duration: 4), renderSize: size,
                                                           preview: nil, stems: [.system, .microphone])
        #expect(withStems.audioTracks.map(\.stem) == [.system, .microphone])
        #expect(try await withStems.composition.loadTracks(withMediaType: .audio).count == 2)
        let plain = try await CompositionBuilder.build(source: source, project: EditProject(duration: 4), renderSize: size, preview: nil)
        #expect(plain.audioTracks.map(\.stem) == [nil, nil, nil])
    }
}
