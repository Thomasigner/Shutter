import Foundation

struct Clip: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var filePath: String
    var thumbnailPath: String?
    var createdAt: Date
    var duration: Double
    var width: Int
    var height: Int
    var frameRate: Double
    var fileSize: Int64
    var isFavorite = false
    var sourceName: String?
    /// Set on clips produced by the editor's export, pointing back at the original.
    var exportedFrom: UUID?
    var project: EditProject?
    /// Seconds into the clip where markers were dropped while recording.
    var markers: [Double]?
    /// Extra audio tracks stored after the mixed track, in file order (e.g. system, microphone).
    /// nil for clips with a single mixed track.
    var audioStems: [AudioTrack]?
    /// The app that was in use when the clip was saved.
    var appName: String?

    var url: URL { URL(fileURLWithPath: filePath) }
    var thumbnailURL: URL? { thumbnailPath.map { URL(fileURLWithPath: $0) } }
    var resolutionLabel: String { Format.resolution(width: width, height: height) }
    var hasEdits: Bool { project?.hasChanges ?? false }

    var shortResolutionLabel: String {
        let short = min(width, height)
        return [2160, 1440, 1080, 720].first { abs(short - $0) <= 8 }.map { "\($0)p" } ?? "\(short)p"
    }
}

enum ClipSort: String, CaseIterable, Identifiable, Codable {
    case newest, oldest, name, duration

    var id: String { rawValue }
    var label: String {
        switch self {
        case .newest: "Newest First"
        case .oldest: "Oldest First"
        case .name: "Name"
        case .duration: "Duration"
        }
    }

    func sorted(_ clips: [Clip]) -> [Clip] {
        switch self {
        case .newest: clips.sorted { $0.createdAt > $1.createdAt }
        case .oldest: clips.sorted { $0.createdAt < $1.createdAt }
        case .name: clips.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .duration: clips.sorted { $0.duration > $1.duration }
        }
    }
}
