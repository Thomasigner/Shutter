import AVFoundation
import Testing
@testable import Shutter

/// Exercises the real ScreenCaptureKit pipeline. Skipped when the test runner has no Screen
/// Recording permission.
@MainActor
@Suite("Recording (live capture)", .serialized, .enabled(if: CGPreflightScreenCaptureAccess()))
struct RecordingIntegrationTests {
    func makeRecorder(fps: FrameRate = .fps30) -> ReplayRecorder {
        CaptureSources.excludesOwnApp = false
        var s = RecordingSettings()
        s.frameRate = fps
        s.bufferSeconds = 30
        s.captureSystemAudio = true
        return ReplayRecorder(settings: s) { _ in }
    }

    func waitFor(_ state: RecorderState, _ recorder: ReplayRecorder, seconds: Double = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await recorder.currentState == state { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func bufferStartsSavesAndStops() async throws {
        let recorder = makeRecorder()
        await recorder.start()
        #expect(await waitFor(.buffering, recorder))
        try await Task.sleep(for: .seconds(4))
        let url = TestMedia.tempDir().appendingPathComponent("live.mp4")
        let clip = try await recorder.save(seconds: 3, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()), to: url)
        let probe = try await TestMedia.probe(clip.url)
        #expect(probe.duration >= 2.9 && probe.duration <= 4.2, "duration \(probe.duration)")
        #expect(probe.hasAudio)
        await recorder.shutdown()
        #expect(await recorder.currentState == .idle)
    }

    @Test func sleepAndWakeRestartCapture() async throws {
        let recorder = makeRecorder()
        await recorder.start()
        #expect(await waitFor(.buffering, recorder))
        await recorder.systemWillSleep()
        #expect(await recorder.currentState == .suspended)
        #expect(await !recorder.isRunning)
        await recorder.systemDidWake()
        #expect(await waitFor(.buffering, recorder))
        await recorder.shutdown()
    }

    @Test func onlyOneCaptureSessionUnderRapidToggling() async throws {
        let recorder = makeRecorder()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask { if i % 2 == 0 { await recorder.start() } else { await recorder.stop() } }
            }
        }
        await recorder.start()
        #expect(await waitFor(.buffering, recorder))
        try await Task.sleep(for: .seconds(2))
        #expect(recorder.buffer.stats.frameCount > 0)
        await recorder.shutdown()
        #expect(await !recorder.isRunning)
    }

    @Test func shutdownWaitsForInFlightSave() async throws {
        let recorder = makeRecorder()
        await recorder.start()
        #expect(await waitFor(.buffering, recorder))
        try await Task.sleep(for: .seconds(3))
        let url = TestMedia.tempDir().appendingPathComponent("during-quit.mp4")
        async let saved = recorder.save(seconds: 2, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()), to: url)
        try await Task.sleep(for: .milliseconds(20))
        await recorder.shutdown()
        let clip = try await saved
        #expect(try await TestMedia.probe(clip.url).duration > 1.9)
    }

    @Test func savingWhenStoppedFailsClearly() async throws {
        let recorder = makeRecorder()
        let url = TestMedia.tempDir().appendingPathComponent("none.mp4")
        await #expect(throws: ShutterError.notRecording) {
            _ = try await recorder.save(seconds: 5, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()), to: url)
        }
    }
}
