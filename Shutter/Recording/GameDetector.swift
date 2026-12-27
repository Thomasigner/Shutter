import AppKit
import Darwin
import Observation

struct RunningGame: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var artURL: String?
}

/// Watches launched and quit apps and reports which running ones are games.
@MainActor
@Observable
final class GameDetector {
    private(set) var games: [RunningGame] = []
    /// The game being played: the one in front, or the last one that was.
    private(set) var current: RunningGame?
    private(set) var currentSince: Date?

    @ObservationIgnored var onChange: (([RunningGame]) -> Void)?
    @ObservationIgnored var onCurrentChange: (() -> Void)?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Launchers and stores that are categorized as games but aren't one.
    nonisolated static let launchers: Set<String> = [
        "com.apple.games", "com.valvesoftware.steam", "com.valvesoftware.steamclean",
        "com.epicgames.EpicGamesLauncher", "net.battle.app", "net.battle.bootstrapper",
        "com.gog.galaxy", "com.ea.app", "com.ubisoft.connect", "com.riotgames.RiotGames.RiotClient",
        "com.epicgames.eglv2", "com.nvidia.gfnpc.mall", "com.moonsworth.client", "com.overwolf.betterstrap",
        "com.mojang.minecraftlauncher", "com.Roblox.RobloxStudio",
    ]

    nonisolated private static let libraryFolders = ["/steamapps/common/", "/Epic Games/", "/GOG Games/", "/GOG Galaxy/Games/"]

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        var found: [RunningGame] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            // A game's client and match can be separate apps; they're still one game.
            guard let game = identify(app), !found.contains(where: { $0.name == game.name }) else { continue }
            found.append(game)
        }
        updateCurrent(among: found)
        guard found != games else { return }
        games = found
        Log.app.info("Games running: \(found.map(\.name).joined(separator: ", "), privacy: .public)")
        onChange?(found)
    }

    private func updateCurrent(among found: [RunningGame]) {
        let front = NSWorkspace.shared.frontmostApplication.flatMap(identify)
        let next = found.first { $0.name == front?.name }
            ?? found.first { $0.name == current?.name }
            ?? found.first
        guard next != current else { return }
        if next?.name != current?.name { currentSince = next == nil ? nil : Date() }
        current = next
        onCurrentChange?()
    }

    private func identify(_ app: NSRunningApplication) -> RunningGame? {
        if app.executableURL?.lastPathComponent == "java" {
            let id = "minecraft-java"
            guard settings.app.autoBuffer.excluded[id] == nil,
                  GameCatalog.isMinecraft(arguments: Self.arguments(of: app.processIdentifier))
            else { return nil }
            return RunningGame(id: id, name: "Minecraft", artURL: GameCatalog.game(named: "Minecraft")?.artURL)
        }
        guard let id = app.bundleIdentifier, isGame(id: id, url: app.bundleURL) else { return nil }
        let name = Self.title(at: app.bundleURL) ?? settings.app.autoBuffer.extraGames[id] ?? app.localizedName ?? id
        return RunningGame(id: id, name: name, artURL: GameCatalog.game(named: name)?.artURL)
    }

    /// The game's real title, where the app's own name may be something like "RobloxPlayer".
    nonisolated static func title(at url: URL?) -> String? {
        guard let url else { return nil }
        return GameCatalog.game(at: url)?.name ?? GameCatalog.steamTitle(for: url.path)
    }

    private static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        // argc, then the executable path, padding, and the NUL-separated arguments and environment.
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        return buffer[4..<size].split(separator: 0).prefix(argc + 1).dropFirst()
            .map { String(decoding: $0, as: UTF8.self) }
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
        if GameCatalog.game(at: url) != nil { return true }
        if libraryFolders.contains(where: url.path.contains) { return true }
        let category = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        return category?.hasSuffix("games") ?? false
    }
}
