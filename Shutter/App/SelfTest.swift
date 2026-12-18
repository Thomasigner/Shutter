#if DEBUG
import AppKit
import AVFoundation

/// Headless check of the real capture pipeline, run with `Shutter --selftest <output dir> [seconds]`.
/// Exercises: start, rolling buffer, two back-to-back saves, a reconfiguring restart, a long soak
/// with memory sampling, and stop. Prints one line per check and exits non-zero on failure.
@MainActor
enum SelfTest {
    static func run() {
        let args = CommandLine.arguments
        let i = args.firstIndex(of: "--selftest")!
        let out = URL(fileURLWithPath: args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "shutter-selftest")
        let soak = args.count > i + 2 ? Double(args[i + 2]) ?? 0 : 0
        Task {
            let ok = await execute(out: out, soakSeconds: soak)
            print(ok ? "SELFTEST PASS" : "SELFTEST FAIL")
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ s: String) {
        print("[selftest] \(s)")
        fflush(stdout)
    }

    private static func execute(out: URL, soakSeconds: Double) async -> Bool {
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            log("can't create \(out.path): \(error)")
            return false
        }
        log("screen recording permission: \(CGPreflightScreenCaptureAccess())")
        CaptureSources.excludesOwnApp = false

        let env = ProcessInfo.processInfo.environment
        var settings = RecordingSettings()
        settings.bufferSeconds = env["SHUTTER_SOAK_BUFFER"].flatMap(Int.init) ?? 30
        settings.frameRate = .fps60
        settings.resolution = env["SHUTTER_SOAK_RES"] == "1440" ? .p1440 : .p1080
        log("buffer \(settings.bufferSeconds)s at \(settings.resolution.label) \(settings.frameRate.label)")
        settings.captureSystemAudio = true
        let status = RecorderStatus()
        let recorder = ReplayRecorder(settings: settings) { event in
            Task { @MainActor in
                status.apply(event)
                log("event: \(event)")
            }
        }

        var passed = true
        func check(_ name: String, _ condition: Bool, _ detail: String = "") {
            log("\(condition ? "PASS" : "FAIL") \(name) \(detail)")
            if !condition { passed = false }
        }

        await recorder.start()
        let started = await waitFor(seconds: 10) { await recorder.currentState == .buffering }
        check("buffer starts", started, "state=\(await recorder.currentState)")
        guard started else { return false }

        // Something to look at: a window that changes every frame so the encoder gets real motion.
        let animator = MotionWindow()
        animator.show()

        try? await Task.sleep(for: .seconds(14))
        let stats = recorder.buffer.stats
        check("buffer fills", stats.seconds > 12, String(format: "%.1fs, %d frames, %@", stats.seconds, stats.frameCount, Format.bytes(Int64(stats.bytes))))

        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if let latest = recorder.buffer.latestVideoPTS {
            check("sample clock matches host clock", abs((now - latest).seconds) < 2, String(format: "delta %.3fs", (now - latest).seconds))
        }

        async let a = save(recorder, seconds: 10, to: out.appendingPathComponent("a-10s.mp4"))
        async let b = save(recorder, seconds: 5, to: out.appendingPathComponent("b-5s.mp4"))
        let (ra, rb) = await (a, b)
        check("save 10s", ra.map { $0 >= 9.9 && $0 <= 11.5 } ?? false, "duration=\(ra.map { String($0) } ?? "nil")")
        check("consecutive save 5s", rb.map { $0 >= 4.9 && $0 <= 6.5 } ?? false, "duration=\(rb.map { String($0) } ?? "nil")")
        check("buffer kept running during save", await recorder.currentState == .buffering)

        // Requesting more than is buffered gives everything available, not an error.
        let full = await save(recorder, seconds: 120, to: out.appendingPathComponent("c-all.mp4"))
        check("save longer than buffer", full.map { $0 >= 14 && $0 <= 31 } ?? false, "duration=\(full.map { String($0) } ?? "nil")")

        // Changing the frame rate restarts the stream with a new encoder; old frames are discarded.
        settings.frameRate = .fps30
        await recorder.update(settings: settings)
        let restarted = await waitFor(seconds: 10) { await recorder.currentState == .buffering }
        check("restart after settings change", restarted)
        try? await Task.sleep(for: .seconds(5))
        let afterRestart = await save(recorder, seconds: 3, to: out.appendingPathComponent("d-after-restart.mp4"))
        check("save after restart", afterRestart.map { $0 >= 2.9 } ?? false, "duration=\(afterRestart.map { String($0) } ?? "nil")")

        // A window that no longer exists falls back to the display, with a notice, instead of failing.
        var noticeSeen = false
        settings.source = .window(id: 0x7FFF_FFF0, title: "Gone", appName: "Nothing")
        await recorder.update(settings: settings)
        check("missing window falls back to display", await waitFor(seconds: 10) { await recorder.currentState == .buffering })
        noticeSeen = status.notice?.contains("closed") ?? false
        check("fallback notice shown", noticeSeen, status.notice ?? "no notice")
        settings.source = .mainDisplay
        await recorder.update(settings: settings)
        _ = await waitFor(seconds: 10) { await recorder.currentState == .buffering }

        await recorder.systemWillSleep()
        let sleptState = await recorder.currentState
        let sleptRunning = await recorder.isRunning
        check("sleep suspends capture", sleptState == .suspended && !sleptRunning)
        await recorder.systemDidWake()
        check("wake resumes capture", await waitFor(seconds: 10) { await recorder.currentState == .buffering })

        await recorder.displaysChanged()
        check("display change keeps buffering", await waitFor(seconds: 10) { await recorder.currentState == .buffering })

        let toggles = (0..<8).map { i in
            Task.detached { if i % 2 == 0 { await recorder.start() } else { await recorder.stop() } }
        }
        for t in toggles { await t.value }
        await recorder.start()
        let toggled = await waitFor(seconds: 10) { await recorder.currentState == .buffering }
        let framesBefore = recorder.buffer.stats.frameCount
        try? await Task.sleep(for: .seconds(2))
        check("rapid start/stop settles on one running stream", toggled && recorder.buffer.stats.frameCount > framesBefore)

        if soakSeconds > 0 {
            settings.frameRate = .fps60
            await recorder.update(settings: settings)
            _ = await waitFor(seconds: 10) { await recorder.currentState == .buffering }
            log("soak for \(Int(soakSeconds))s")
            let start = Date()
            var peak: UInt64 = 0
            var n = 0
            while Date().timeIntervalSince(start) < soakSeconds {
                try? await Task.sleep(for: .seconds(15))
                let mem = residentMemory()
                peak = max(peak, mem)
                let s = recorder.buffer.stats
                log(String(format: "t=%3.0fs rss=%@ buffer=%.1fs/%@ state=%@", Date().timeIntervalSince(start),
                           Format.bytes(Int64(mem)), s.seconds, Format.bytes(Int64(s.bytes)), "\(await recorder.currentState)"))
                n += 1
                if n % 8 == 0 {
                    let d = await save(recorder, seconds: 20, to: out.appendingPathComponent("soak-\(n).mp4"))
                    check("soak save \(n)", d.map { $0 >= 19.9 } ?? false)
                }
            }
            check("soak stayed buffering", await recorder.currentState == .buffering)
            log("peak rss \(Format.bytes(Int64(peak))), estimate for this buffer \(Format.bytes(settings.estimatedBufferBytes))")
            let full = await save(recorder, seconds: settings.bufferSeconds, to: out.appendingPathComponent("soak-full.mp4"))
            check("save whole soak buffer", full.map { $0 >= Double(min(settings.bufferSeconds, Int(soakSeconds))) - 20 } ?? false,
                  "duration=\(full.map { String($0) } ?? "nil")")
        }

        // Quitting while a save is in flight must finish the file, not truncate it.
        try? await Task.sleep(for: .seconds(2))
        let quitURL = out.appendingPathComponent("e-during-quit.mp4")
        try? FileManager.default.removeItem(at: quitURL)
        async let pending = recorder.save(seconds: 3, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()), to: quitURL)
        try? await Task.sleep(for: .milliseconds(10))
        await recorder.shutdown()
        do {
            _ = try await pending
            let d = try await AVURLAsset(url: quitURL).load(.duration).seconds
            check("save in flight completes during shutdown", d > 2.5, "duration=\(d)")
        } catch {
            check("save in flight completes during shutdown", false, error.localizedDescription)
        }
        let finalState = await recorder.currentState
        let finalRunning = await recorder.isRunning
        check("stops cleanly", finalState == .idle && !finalRunning)

        do {
            _ = try await recorder.save(seconds: 5, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()),
                                        to: out.appendingPathComponent("never.mp4"))
            check("save while stopped is refused", false)
        } catch {
            check("save while stopped is refused", (error as? ShutterError) == .notRecording, error.localizedDescription)
        }

        animator.close()
        return passed
    }

    private static func save(_ recorder: ReplayRecorder, seconds: Int, to url: URL) async -> Double? {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        do {
            let clip = try await recorder.save(seconds: seconds, requestedAt: CMClockGetTime(CMClockGetHostTimeClock()), to: url)
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let generator = AVAssetImageGenerator(asset: asset)
            _ = try await generator.image(at: .zero)
            _ = try await generator.image(at: CMTime(seconds: max(0, duration - 0.1), preferredTimescale: 600))
            log("  \(url.lastPathComponent): \(clip.width)x\(clip.height) \(String(format: "%.2f", duration))s video=\(video.count) audio=\(audio.count) \(Format.bytes(clip.bytes))")
            return duration
        } catch {
            log("  save \(url.lastPathComponent) failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func waitFor(seconds: Double, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return await condition()
    }

    private static func residentMemory() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }
}

/// A small window that repaints every frame, so a test capture always has motion.
@MainActor
private final class MotionWindow {
    private var window: NSWindow?
    private var timer: Timer?

    func show() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        view.wantsLayer = true
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Shutter self-test"
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.level = .floating
        w.center()
        w.orderFrontRegardless()
        window = w
        var hue: CGFloat = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                hue = (hue + 0.01).truncatingRemainder(dividingBy: 1)
                view.layer?.backgroundColor = NSColor(hue: hue, saturation: 0.8, brightness: 0.9, alpha: 1).cgColor
            }
        }
    }

    func close() {
        timer?.invalidate()
        window?.close()
    }
}
#endif
