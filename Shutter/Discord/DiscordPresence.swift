import Foundation
import Observation

/// Keeps Discord showing the game being played, when the user has turned that on.
@MainActor
@Observable
final class DiscordPresence {
    enum Status: Equatable {
        case off
        case needsApplicationID
        case waitingForGame
        case discordNotRunning
        case showing(String)
        case failed(String)
    }

    /// Shutter's own Discord application. While it's empty, users have to enter one.
    static let shutterApplicationID = ""

    private(set) var status = Status.off

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let games: GameDetector
    @ObservationIgnored private let client: DiscordClient
    @ObservationIgnored private var task: Task<Void, Never>?

    init(settings: SettingsStore, games: GameDetector, client: DiscordClient = DiscordClient()) {
        self.settings = settings
        self.games = games
        self.client = client
    }

    static func applicationID(for settings: DiscordSettings) -> String? {
        let own = settings.applicationID.trimmingCharacters(in: .whitespaces)
        let id = own.isEmpty ? shutterApplicationID : own
        return (17...20).contains(id.count) && id.allSatisfy { $0.isASCII && $0.isNumber } ? id : nil
    }

    /// Call when the settings or the game change. Waits a second first, because Discord ignores
    /// more than about five updates in 20 seconds and settings change with every keystroke.
    func update() {
        task?.cancel()
        let discord = settings.app.discord
        guard discord.enabled else { return stop(.off) }
        guard let id = Self.applicationID(for: discord) else { return stop(.needsApplicationID) }
        guard let game = games.current else { return stop(.waitingForGame) }

        let activity = DiscordActivity(settings: discord, game: game, since: games.currentSince)
        let previous = task
        task = Task { [weak self, client] in
            await previous?.value
            try? await Task.sleep(for: .seconds(1))
            // Repeats so the presence comes back if Discord is opened or restarted mid-game.
            while !Task.isCancelled {
                let result: Status
                do {
                    try await client.show(activity, applicationID: id)
                    result = .showing(game.name)
                } catch DiscordError.rejected(let reason) {
                    result = .failed(reason)
                } catch {
                    result = .discordNotRunning
                }
                guard !Task.isCancelled else { return }
                self?.set(result)
                if case .failed = result { return }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func stop(_ status: Status) {
        set(status)
        // Waits for a send already on its way, so it can't land after the clear.
        let previous = task
        task = Task { [client] in
            await previous?.value
            await client.clear()
        }
    }

    private func set(_ new: Status) {
        guard new != status else { return }
        status = new
        Log.app.notice("Discord: \(String(describing: new), privacy: .public)")
    }
}
