import CoreGraphics
import CoreMedia

enum SharePreset: String, CaseIterable, Identifiable, Sendable {
    case discord, x

    var id: String { rawValue }
    var name: String { self == .discord ? "Discord" : "X" }

    func plan(duration: Double, size: CGSize, discordLimitMB: Int) -> SharePlan {
        switch self {
        case .discord: SharePlan.discord(duration: duration, size: size, limitMB: discordLimitMB)
        case .x: SharePlan.x(duration: duration, size: size)
        }
    }
}

/// How to encode an edit for a platform. `start` and `duration` are on the edit's output timeline.
struct SharePlan: Equatable, Sendable {
    var size: CGSize
    var videoBitrate: Int
    var audioBitrate = SharePlan.audioBitrate
    var start: Double
    var duration: Double
    var sizeLimit: Int64?

    var trimmed: Bool { start > 0 }

    var settings: TranscodeSettings {
        TranscodeSettings(size: size, videoBitrate: videoBitrate, audioBitrate: audioBitrate,
                          timeRange: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                 duration: CMTime(seconds: duration, preferredTimescale: 600)))
    }

    static let audioBitrate = 128_000
    /// Below this, 720p game footage turns to mush, so long clips get trimmed instead.
    static let minimumVideoBitrate = 600_000
    static let fullHDBitrate = 5_000_000
    static let maximumVideoBitrate = 12_000_000
    static let xMaxDuration = 140.0
    static let xBitrate = 10_000_000

    static func discord(duration: Double, size: CGSize, limitMB: Int) -> SharePlan {
        let limit = Int64(limitMB) * 1_000_000
        // Leave room for the MP4 container and the encoder overshooting a little.
        let budget = Double(limit) * 8 * 0.92
        var kept = duration
        var video = budget / duration - Double(audioBitrate)
        if video < Double(minimumVideoBitrate) {
            kept = (budget / Double(minimumVideoBitrate + audioBitrate) * 10).rounded(.down) / 10
            video = budget / kept - Double(audioBitrate)
        }
        video = min(video, Double(maximumVideoBitrate))
        let out = video >= Double(fullHDBitrate) ? fit(size, long: 1920, short: 1080) : fit(size, long: 1280, short: 720)
        return SharePlan(size: out, videoBitrate: Int(video), start: duration - kept, duration: kept, sizeLimit: limit)
    }

    static func x(duration: Double, size: CGSize) -> SharePlan {
        let kept = min(duration, xMaxDuration)
        // X takes up to 1920×1200 landscape and 1200×1900 portrait.
        let out = fit(size, long: size.width >= size.height ? 1920 : 1900, short: 1080)
        let pixels = out.width * out.height / (1920 * 1080)
        let video = Double(xBitrate) * min(1, max(0.25, pixels))
        return SharePlan(size: out, videoBitrate: Int(video), start: duration - kept, duration: kept)
    }

    /// Scales down (never up) to fit the box, keeping the aspect ratio and even dimensions.
    static func fit(_ size: CGSize, long: Double, short: Double) -> CGSize {
        let scale = min(1, long / max(size.width, size.height), short / min(size.width, size.height))
        return CGSize(width: even(size.width * scale), height: even(size.height * scale))
    }

    private static func even(_ v: Double) -> Double {
        Double(max(2, Int(v + 0.001) & ~1))
    }
}
