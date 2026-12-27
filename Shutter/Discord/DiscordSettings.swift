import Foundation

enum DiscordIcon: String, Codable, CaseIterable, Identifiable, Sendable {
    case game, shutter, custom

    var id: String { rawValue }
    var label: String {
        switch self {
        case .game: "Game artwork"
        case .shutter: "Shutter icon"
        case .custom: "Custom"
        }
    }
}

struct DiscordSettings: Codable, Equatable, Sendable {
    var enabled = false
    /// The user's own Discord application; empty uses Shutter's.
    var applicationID = ""
    /// Text fields may contain `{game}`.
    var title = "Shutter"
    var firstLine = "{game}"
    var secondLine = "Clipping with Shutter"
    var icon = DiscordIcon.game
    /// An https link, or the name of an image uploaded to the Discord application.
    var customIcon = ""
    var showsBadge = true
    var showsElapsedTime = true
}
