import AppKit
import AVFoundation
import Testing
@testable import Shutter

@Suite("Share presets")
struct SharePresetTests {
    let hd = CGSize(width: 1920, height: 1080)

    func expectedBitrate(limitMB: Int, seconds: Double) -> Int {
        Int(Double(limitMB) * 8_000_000 * 0.92 / seconds) - SharePlan.audioBitrate
    }

    @Test func shortClipGetsFullHDOnFreeDiscord() {
        let plan = SharePlan.discord(duration: 10, size: hd, limitMB: 10)
        #expect(plan.size == hd)
        #expect(abs(plan.videoBitrate - expectedBitrate(limitMB: 10, seconds: 10)) < 1000)
        #expect(!plan.trimmed)
        #expect(plan.duration == 10)
        #expect(plan.sizeLimit == 10_000_000)
    }

    @Test func longerClipDropsTo720p() {
        let plan = SharePlan.discord(duration: 30, size: hd, limitMB: 10)
        #expect(plan.size == CGSize(width: 1280, height: 720))
        #expect(plan.videoBitrate < SharePlan.fullHDBitrate)
        #expect(plan.videoBitrate >= SharePlan.minimumVideoBitrate)
        #expect(!plan.trimmed)
    }

    @Test func clipTooLongForTheLimitKeepsTheEnd() {
        let plan = SharePlan.discord(duration: 300, size: hd, limitMB: 10)
        #expect(plan.trimmed)
        #expect(plan.duration > 90 && plan.duration < 110, "kept \(plan.duration)")
        #expect(abs(plan.start + plan.duration - 300) < 0.001)
        #expect(plan.videoBitrate >= SharePlan.minimumVideoBitrate)
        let bits = Double(plan.videoBitrate + plan.audioBitrate) * plan.duration
        #expect(bits / 8 <= 10_000_000 * 0.92 + 1)
        #expect(plan.size.height == 720)
    }

    @Test func nitroLimitsKeepLongClipsWhole() {
        let basic = SharePlan.discord(duration: 60, size: hd, limitMB: 50)
        #expect(!basic.trimmed)
        #expect(basic.size == hd)
        let nitro = SharePlan.discord(duration: 60, size: hd, limitMB: 500)
        #expect(nitro.videoBitrate == SharePlan.maximumVideoBitrate)
    }

    @Test func xKeepsTheLast140Seconds() {
        let long = SharePlan.x(duration: 300, size: hd)
        #expect(long.duration == 140)
        #expect(long.start == 160)
        #expect(long.trimmed)
        #expect(long.videoBitrate == SharePlan.xBitrate)
        #expect(long.sizeLimit == nil)

        let short = SharePlan.x(duration: 45, size: hd)
        #expect(short.duration == 45 && !short.trimmed)
    }

    @Test func xCapsResolution() {
        #expect(SharePlan.x(duration: 10, size: CGSize(width: 3840, height: 2160)).size == hd)
        #expect(SharePlan.x(duration: 10, size: CGSize(width: 2560, height: 1600)).size == CGSize(width: 1728, height: 1080))
        let ultrawide = SharePlan.x(duration: 10, size: CGSize(width: 3440, height: 1440)).size
        #expect(ultrawide.width == 1920 && ultrawide.height <= 1200)
        let portrait = SharePlan.x(duration: 10, size: CGSize(width: 1080, height: 1920)).size
        #expect(portrait.height <= 1900 && portrait.width <= 1080)
    }

    @Test func neverUpscales() {
        let small = CGSize(width: 640, height: 360)
        #expect(SharePlan.discord(duration: 5, size: small, limitMB: 10).size == small)
        #expect(SharePlan.x(duration: 5, size: small).size == small)
        #expect(SharePlan.x(duration: 5, size: small).videoBitrate < SharePlan.xBitrate)
    }

    @Test func sizesStayEvenAndKeepTheCropAspect() {
        let cropped = CGSize(width: 2560 * 0.37, height: 1440 * 0.81)
        for plan in [SharePlan.discord(duration: 10, size: cropped, limitMB: 10), SharePlan.x(duration: 10, size: cropped)] {
            #expect(Int(plan.size.width) % 2 == 0 && Int(plan.size.height) % 2 == 0, "\(plan.size)")
            #expect(abs(plan.size.width / plan.size.height - cropped.width / cropped.height) < 0.01)
        }
        let square = SharePlan.discord(duration: 60, size: CGSize(width: 1440, height: 1440), limitMB: 10).size
        #expect(square == CGSize(width: 720, height: 720))
    }

    @MainActor @Test func sharedFileNameUsesTheClipAndPlatform() {
        let clip = Clip(id: UUID(), name: "Ace: round 3/4", filePath: "/tmp/a.mp4", createdAt: Date(),
                        duration: 10, width: 1920, height: 1080, frameRate: 60, fileSize: 0)
        let url = ClipSharer.destination(for: clip, preset: .discord, clipsFolder: URL(fileURLWithPath: "/Clips"))
        #expect(url.path == "/Clips/Shared/Ace- round 3-4 (Discord).mp4")
    }
}

@Suite("Share export", .serialized)
struct ShareExportTests {
    @Test func discordExportFitsATinyLimit() async throws {
        let dir = TestMedia.tempDir()
        let src = dir.appendingPathComponent("source.mp4")
        try await TestMedia.makeVideo(at: src, seconds: 20)
        let project = EditProject(duration: 20)
        let plan = SharePlan.discord(duration: 20, size: CGSize(width: 640, height: 360), limitMB: 1)
        #expect(plan.trimmed)

        let out = dir.appendingPathComponent("out.mp4")
        try await TranscodeExporter.export(source: src, project: project, settings: plan.settings, to: out) { _ in }

        let bytes = try #require(try out.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(bytes < 1_000_000, "\(bytes) bytes")
        let probe = try await TestMedia.probe(out)
        #expect(abs(probe.duration - plan.duration) < 0.15, "duration \(probe.duration), planned \(plan.duration)")
        #expect(probe.width == 640 && probe.height == 360)
        #expect(probe.decodedFrames >= Int(plan.duration * 30) - 2)
        #expect(probe.hasAudio)
        #expect(probe.audioPeak > 4000)

        // The white bar starts at the left edge and crosses the frame; halfway through it's long gone.
        let corner = try await TestMedia.meanColor(out, at: 0.1, region: CGRect(x: 0, y: 0.85, width: 0.01, height: 0.1))
        #expect(corner.r > 150 && corner.b < 100, "expected the end of the clip, got \(corner)")
    }

    @Test func exportAppliesCropAndScales() async throws {
        let dir = TestMedia.tempDir()
        let src = dir.appendingPathComponent("source.mp4")
        try await TestMedia.makeVideo(at: src, seconds: 3)
        var project = EditProject(duration: 3)
        project.crop = CropRect(x: 0, y: 0, width: 0.5, height: 1)
        let settings = TranscodeSettings(size: CGSize(width: 160, height: 180), videoBitrate: 500_000)

        let out = dir.appendingPathComponent("out.mp4")
        try await TranscodeExporter.export(source: src, project: project, settings: settings, to: out) { _ in }

        let probe = try await TestMedia.probe(out)
        #expect(probe.width == 160 && probe.height == 180)
        #expect(abs(probe.duration - 3) < 0.15)
        let c = try await TestMedia.meanColor(out, at: 1, region: CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.3))
        #expect(c.r > 150 && c.b < 60, "expected red, got \(c)")
    }

    @Test func cancelledExportLeavesNothingBehind() async throws {
        let dir = TestMedia.tempDir()
        let src = dir.appendingPathComponent("source.mp4")
        try await TestMedia.makeVideo(at: src, seconds: 10)
        let out = dir.appendingPathComponent("out.mp4")
        let settings = TranscodeSettings(size: CGSize(width: 640, height: 360), videoBitrate: 2_000_000)

        let task = Task {
            try await TranscodeExporter.export(source: src, project: EditProject(duration: 10), settings: settings, to: out) { _ in }
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // AVFoundation can leave its own hidden staging file for a moment before removing it.
        var leftovers: [String] = []
        for _ in 0..<20 {
            leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "source.mp4" }
            if leftovers.isEmpty { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(leftovers.isEmpty, "\(leftovers)")
    }
}

@MainActor
@Suite("Clip sharer", .serialized)
struct ClipSharerTests {
    @Test func copyForXPutsTheFileOnThePasteboard() async throws {
        let dir = TestMedia.tempDir()
        let src = dir.appendingPathComponent("Replay.mp4")
        try await TestMedia.makeVideo(at: src, seconds: 4)
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "ShutterTests.\(UUID().uuidString)")!)
        settings.app.clipsDirectoryPath = dir.path
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var messages: [HUDMessage] = []
        let sharer = ClipSharer(settings: settings, pasteboard: pasteboard) { messages.append($0) }

        var clip = Clip(id: UUID(), name: "Replay", filePath: src.path, createdAt: Date(),
                        duration: 4, width: 640, height: 360, frameRate: 30, fileSize: 0)
        var project = EditProject(duration: 4)
        try project.trim(start: 1, end: 4)
        clip.project = project

        let first = Task { [clip] in await sharer.share(clip, as: .x) }
        while !sharer.isBusy { await Task.yield() }
        #expect(await sharer.share(clip, as: .discord) == nil, "a second share while busy is ignored")
        let url = try #require(await first.value)

        #expect(url.path == dir.appendingPathComponent("Shared/Replay (X).mp4").path)
        let pasted = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(pasted == [url])
        let probe = try await TestMedia.probe(url)
        #expect(abs(probe.duration - 3) < 0.15)
        #expect(messages.first?.kind == .saving)
        #expect(messages.last?.kind == .saved)
        #expect(!sharer.isBusy)

        // Sharing again replaces the earlier copy instead of piling up files.
        #expect(await sharer.share(clip, as: .x) == url)
        // replaceItemAt leaves a hidden staging file behind for a moment; only visible files matter.
        let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { !$0.hasPrefix(".") }
        #expect(files == ["Replay (X).mp4"], "\(files)")
    }

    @Test func missingFileReportsAnError() async {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "ShutterTests.\(UUID().uuidString)")!)
        settings.app.clipsDirectoryPath = TestMedia.tempDir().path
        var messages: [HUDMessage] = []
        let sharer = ClipSharer(settings: settings, pasteboard: .withUniqueName()) { messages.append($0) }
        let clip = Clip(id: UUID(), name: "Gone", filePath: "/nonexistent/Gone.mp4", createdAt: Date(),
                        duration: 4, width: 640, height: 360, frameRate: 30, fileSize: 0)
        #expect(await sharer.share(clip, as: .discord) == nil)
        #expect(messages.last?.kind == .error)
    }
}

@Suite("Sharing clips with separate audio tracks")
struct ShareStemTests {
    /// The mix track and the stems carry the same sound; using all of them would double it.
    @Test func stemsAreNotDoubledWhenSharing() async throws {
        let dir = TestMedia.tempDir()
        let src = dir.appendingPathComponent("stems.mp4")
        try await TestMedia.makeVideo(at: src, seconds: 4, stems: true)
        let out = dir.appendingPathComponent("shared.mp4")
        try await TranscodeExporter.export(source: src, project: EditProject(duration: 4),
                                           settings: TranscodeSettings(size: CGSize(width: 640, height: 360), videoBitrate: 2_000_000),
                                           to: out, stems: [.system, .microphone]) { _ in }
        let original = try await TestMedia.toneLevels(src, track: 0, frequencies: [440, 880])
        let shared = try await TestMedia.toneLevels(out, track: 0, frequencies: [440, 880])
        for (a, b) in zip(original, shared) {
            #expect(b / a > 0.7 && b / a < 1.4, "level ratio \(b / a)")
        }
    }
}
