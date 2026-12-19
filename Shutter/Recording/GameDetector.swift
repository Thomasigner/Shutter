import AppKit
import Observation

struct RunningGame: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

/// Watches launched and quit apps and reports which running ones are games.
@MainActor
@Observable
final class GameDetector {
    private(set) var games: [RunningGame] = []

    @ObservationIgnored var onChange: (([RunningGame]) -> Void)?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Launchers and stores that are categorized as games but aren't one.
    nonisolated static let launchers: Set<String> = [
        "com.apple.games", "com.valvesoftware.steam", "com.valvesoftware.steamclean",
        "com.epicgames.EpicGamesLauncher", "net.battle.app", "net.battle.bootstrapper",
        "com.gog.galaxy", "com.ea.app", "com.ubisoft.connect", "com.riotgames.RiotGames.RiotClient",
    ]

    nonisolated private static let libraryFolders = ["/steamapps/common/", "/Epic Games/", "/GOG Games/", "/GOG Galaxy/Games/"]

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        let found = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app -> RunningGame? in
                guard let id = app.bundleIdentifier, isGame(id: id, url: app.bundleURL) else { return nil }
                return RunningGame(id: id, name: app.localizedName ?? id)
            }
        guard found != games else { return }
        games = found
        Log.app.info("Games running: \(found.map(\.name).joined(separator: ", "), privacy: .public)")
        onChange?(found)
    }

    func isGame(id: String, url: URL?) -> Bool {
        let auto = settings.app.autoBuffer
        if auto.excluded[id] != nil || id == Bundle.main.bundleIdentifier { return false }
        if auto.extraGames[id] != nil { return true }
        guard let url else { return false }
        return Self.looksLikeGame(id: id, at: url)
    }

    nonisolated static func looksLikeGame(id: String, at url: URL) -> Bool {
        if launchers.contains(id) { return false }
        if libraryFolders.contains(where: url.path.contains) { return true }
        let category = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        return category?.hasSuffix("games") ?? false
    }
}
