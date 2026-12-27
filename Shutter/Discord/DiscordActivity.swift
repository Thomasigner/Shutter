import Foundation

/// What `SET_ACTIVITY` sends. Keys follow Discord's activity object.
struct DiscordActivity: Encodable, Equatable, Sendable {
    struct Timestamps: Encodable, Equatable, Sendable {
        var start: Int
    }

    struct Assets: Encodable, Equatable, Sendable {
        var large_image: String
        var large_text: String?
        var small_image: String?
        var small_text: String?
    }

    var type = 0
    var name: String?
    /// 2 puts the first line, normally the game, in the member list instead of the title.
    var status_display_type: Int?
    var details: String?
    var state: String?
    var timestamps: Timestamps?
    var assets: Assets

    static let shutterIcon = "https://raw.githubusercontent.com/Thomasigner/Shutter/main/docs/images/icon.png"

    init(settings: DiscordSettings, game: RunningGame, since: Date?) {
        func text(_ template: String) -> String? {
            let s = template.replacingOccurrences(of: "{game}", with: game.name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Discord rejects the whole activity over a line shorter than 2 or longer than 128.
            return s.count < 2 ? nil : String(s.prefix(128))
        }
        name = text(settings.title)
        details = text(settings.firstLine)
        state = text(settings.secondLine)
        status_display_type = details == nil ? 0 : 2
        timestamps = settings.showsElapsedTime ? since.map { Timestamps(start: Int($0.timeIntervalSince1970 * 1000)) } : nil

        let image: String = switch settings.icon {
        case .game: game.artURL ?? Self.shutterIcon
        case .shutter: Self.shutterIcon
        case .custom: Self.iconProblem(settings.customIcon) == nil
            ? settings.customIcon.trimmingCharacters(in: .whitespaces) : Self.shutterIcon
        }
        assets = Assets(large_image: image, large_text: text(game.name))
        if settings.showsBadge && image != Self.shutterIcon {
            assets.small_image = Self.shutterIcon
            assets.small_text = "Shutter"
        }
    }

    /// Why a custom icon can't be used, or nil if it looks fine.
    static func iconProblem(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "Enter an image link or asset name." }
        if s.count > 256 { return "That link is too long for Discord (256 characters at most)." }
        if s.contains("://") || s.hasPrefix("/") || s.hasPrefix("~") {
            guard let url = URL(string: s), url.scheme == "https", url.host()?.isEmpty == false else {
                return "Discord needs a public link that starts with https://. It can't use a file on your Mac."
            }
        } else if s.contains(where: \.isWhitespace) {
            return "Asset names can't contain spaces."
        }
        return nil
    }
}
