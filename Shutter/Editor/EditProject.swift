import CoreGraphics
import Foundation

/// A kept range of the source clip, in source seconds.
struct TimeSegment: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double

    var duration: Double { end - start }
    func contains(_ t: Double) -> Bool { t >= start && t < end }
}

/// Normalized crop rectangle, origin top-left, in source frame coordinates.
struct CropRect: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = CropRect(x: 0, y: 0, width: 1, height: 1)
    var isFull: Bool { abs(x) < 0.0005 && abs(y) < 0.0005 && abs(width - 1) < 0.0005 && abs(height - 1) < 0.0005 }

    func clamped(minSize: Double = 0.05) -> CropRect {
        var r = self
        r.width = min(max(r.width, minSize), 1)
        r.height = min(max(r.height, minSize), 1)
        r.x = min(max(r.x, 0), 1 - r.width)
        r.y = min(max(r.y, 0), 1 - r.height)
        return r
    }

    /// The largest rect with pixel aspect `ratio` centred in the frame of `sourceSize`.
    static func centered(aspect ratio: Double, sourceSize: CGSize) -> CropRect {
        let sourceRatio = sourceSize.width / sourceSize.height
        if ratio > sourceRatio {
            let h = sourceRatio / ratio
            return CropRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
        } else {
            let w = ratio / sourceRatio
            return CropRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
        }
    }
}

enum CropAspect: String, CaseIterable, Identifiable, Codable, Sendable {
    case free, original, wide, square, vertical, classic, ultrawide

    var id: String { rawValue }
    var label: String {
        switch self {
        case .free: "Freeform"
        case .original: "Original"
        case .wide: "16:9"
        case .square: "1:1"
        case .vertical: "9:16"
        case .classic: "4:3"
        case .ultrawide: "21:9"
        }
    }

    func ratio(source: CGSize) -> Double? {
        switch self {
        case .free: nil
        case .original: source.width / source.height
        case .wide: 16.0 / 9
        case .square: 1
        case .vertical: 9.0 / 16
        case .classic: 4.0 / 3
        case .ultrawide: 21.0 / 9
        }
    }
}

struct RGBAColor: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    static let white = RGBAColor(red: 1, green: 1, blue: 1)
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

enum TextAlignmentOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case leading, center, trailing
    var id: String { rawValue }
}

struct TextOverlay: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var text = "Text"
    var fontName = "SF Pro"
    var fontSize: Double = 72
    var isBold = true
    var color = RGBAColor.white
    var alignment = TextAlignmentOption.center
    var hasShadow = true
    /// Centre of the text block, normalized to the output (cropped) frame, origin top-left.
    var centerX = 0.5
    var centerY = 0.85
    /// Visibility window in source seconds.
    var start: Double
    var end: Double

    var position: CGPoint {
        get { CGPoint(x: centerX, y: centerY) }
        set {
            centerX = min(max(newValue.x, 0), 1)
            centerY = min(max(newValue.y, 0), 1)
        }
    }

    /// `fontSize` is in points on a 1080-pixel-tall frame and scales with the output.
    func pixelSize(forHeight height: CGFloat) -> CGFloat {
        CGFloat(fontSize) * height / 1080
    }

    func isVisible(atSource t: Double) -> Bool { t >= start && t <= end }
}

/// Non-destructive edit state for a clip. Every time in here is in **source** seconds, so text and
/// segment edits never invalidate each other; the composition maps output time to source time.
struct EditProject: Codable, Hashable, Sendable {
    var sourceDuration: Double
    var segments: [TimeSegment]
    var crop: CropRect = .full
    var cropAspect: CropAspect = .free
    var texts: [TextOverlay] = []
    var modifiedAt = Date()
    /// Volume of game/system audio (or of all audio for clips without separate tracks), 0...2.
    var gameVolumeValue: Double?
    /// Volume of the microphone track, 0...2.
    var micVolumeValue: Double?

    var gameVolume: Double {
        get { gameVolumeValue ?? 1 }
        set { gameVolumeValue = newValue }
    }

    var micVolume: Double {
        get { micVolumeValue ?? 1 }
        set { micVolumeValue = newValue }
    }

    /// The volume a track plays at: the microphone stem follows `micVolume`, everything else `gameVolume`.
    func volume(for stem: AudioTrack?) -> Double {
        stem == .microphone ? micVolume : gameVolume
    }

    mutating func setVolume(_ v: Double, for stem: AudioTrack?) {
        let v = min(max(v, 0), 2)
        if stem == .microphone { micVolume = v } else { gameVolume = v }
    }

    static let minimumSegment = 0.1

    init(duration: Double) {
        sourceDuration = duration
        segments = [TimeSegment(start: 0, end: duration)]
    }

    var hasTimingChanges: Bool {
        segments.count != 1 || segments.first?.start ?? 0 > 0.001
            || abs((segments.first?.end ?? sourceDuration) - sourceDuration) > 0.001
    }

    var hasAudioChanges: Bool { abs(gameVolume - 1) > 0.001 || abs(micVolume - 1) > 0.001 }

    var hasChanges: Bool { hasTimingChanges || !crop.isFull || !texts.isEmpty || hasAudioChanges }

    var outputDuration: Double { segments.reduce(0) { $0 + $1.duration } }

    func sourceTime(forOutput t: Double) -> Double {
        var remaining = max(0, t)
        for seg in segments {
            if remaining < seg.duration { return seg.start + remaining }
            remaining -= seg.duration
        }
        return segments.last?.end ?? 0
    }

    /// Output time for a source time, or nil if that moment was cut.
    func outputTime(forSource s: Double) -> Double? {
        var offset = 0.0
        for seg in segments {
            if s >= seg.start && s <= seg.end { return offset + (s - seg.start) }
            offset += seg.duration
        }
        return nil
    }

    /// Nearest kept source time to `s` (used when scrubbing into a removed range).
    func nearestKeptSource(_ s: Double) -> Double {
        if segments.contains(where: { s >= $0.start && s <= $0.end }) { return s }
        var best = segments.first?.start ?? 0
        var bestDistance = Double.infinity
        for seg in segments {
            for edge in [seg.start, seg.end] where abs(edge - s) < bestDistance {
                best = edge
                bestDistance = abs(edge - s)
            }
        }
        return best
    }

    func segmentIndex(atSource s: Double) -> Int? {
        segments.firstIndex { s >= $0.start && s < $0.end }
    }

    /// The closest marker after (or before) source time `s`, skipping markers in removed ranges.
    func marker(in markers: [Double], from s: Double, forward: Bool) -> Double? {
        let kept = markers.filter { outputTime(forSource: $0) != nil }
        return forward ? kept.filter { $0 > s + 0.05 }.min() : kept.filter { $0 < s - 0.05 }.max()
    }

    // MARK: Editing

    /// Splits the kept segment containing source time `s`. Fails if `s` is too close to an edge.
    @discardableResult
    mutating func split(atSource s: Double) -> Bool {
        guard let i = segmentIndex(atSource: s) else { return false }
        let seg = segments[i]
        guard s - seg.start >= Self.minimumSegment, seg.end - s >= Self.minimumSegment else { return false }
        segments[i].end = s
        segments.insert(TimeSegment(start: s, end: seg.end), at: i + 1)
        touch()
        return true
    }

    /// Removes a kept segment. The last remaining segment can't be removed.
    @discardableResult
    mutating func removeSegment(id: UUID) -> Bool {
        guard segments.count > 1, let i = segments.firstIndex(where: { $0.id == id }) else { return false }
        segments.remove(at: i)
        touch()
        return true
    }

    /// Keeps only the given segment, removing all others.
    mutating func keepOnly(id: UUID) {
        guard let seg = segments.first(where: { $0.id == id }) else { return }
        segments = [seg]
        touch()
    }

    /// Moves one edge of a segment, clamped so it never overlaps its neighbours or collapses.
    mutating func moveEdge(of id: UUID, leading: Bool, to s: Double) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        if leading {
            let lower = i > 0 ? segments[i - 1].end : 0
            segments[i].start = min(max(s, lower), segments[i].end - Self.minimumSegment)
        } else {
            let upper = i < segments.count - 1 ? segments[i + 1].start : sourceDuration
            segments[i].end = max(min(s, upper), segments[i].start + Self.minimumSegment)
        }
        touch()
    }

    /// Trims the whole edit: new overall start/end in source time. Segments outside are dropped.
    mutating func trim(start: Double, end: Double) throws {
        let s = max(0, start), e = min(sourceDuration, end)
        guard e - s >= Self.minimumSegment else { throw ShutterError.invalidEdit("The trimmed clip would be empty.") }
        var kept: [TimeSegment] = []
        for var seg in segments where seg.end > s && seg.start < e {
            seg.start = max(seg.start, s)
            seg.end = min(seg.end, e)
            if seg.duration >= Self.minimumSegment / 2 { kept.append(seg) }
        }
        if kept.isEmpty { kept = [TimeSegment(start: s, end: e)] }
        segments = kept
        touch()
    }

    mutating func resetTiming() {
        segments = [TimeSegment(start: 0, end: sourceDuration)]
        touch()
    }

    mutating func touch() {
        modifiedAt = Date()
    }

    func validate() throws {
        guard !segments.isEmpty, outputDuration >= Self.minimumSegment else {
            throw ShutterError.invalidEdit("There's nothing left to export.")
        }
        for (a, b) in zip(segments, segments.dropFirst()) where b.start < a.end - 0.0001 {
            throw ShutterError.invalidEdit("Segments overlap.")
        }
        for seg in segments where seg.start < -0.0001 || seg.end > sourceDuration + 0.0001 || seg.duration <= 0 {
            throw ShutterError.invalidEdit("A segment is outside the clip.")
        }
    }
}
