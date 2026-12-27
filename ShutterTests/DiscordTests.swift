import Darwin
import Foundation
import Testing
@testable import Shutter

/// Speaks Discord's side of the local socket protocol.
private final class FakeDiscord: @unchecked Sendable {
    let directory: String
    private let listener: Int32
    private let lock = NSLock()
    private var _received: [[String: Any]] = []
    private var _connections = 0
    private var client: Int32 = -1
    private let reject: String?

    /// Socket paths are limited to 104 bytes, so this can't use the usual temp folder.
    init(index: Int = 0, reject: String? = nil) throws {
        self.reject = reject
        directory = "/tmp/shtr-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array("\(directory)/discord-ipc-\(index)".utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(listener, 4) == 0)
        Thread.detachNewThread { [self] in
            while true {
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { return }
                lock.withLock { client = fd; _connections += 1 }
                serve(fd)
            }
        }
    }

    var received: [[String: Any]] { lock.withLock { _received } }
    var connections: Int { lock.withLock { _connections } }
    var activities: [[String: Any]] {
        received.compactMap { ($0["args"] as? [String: Any])?["activity"] as? [String: Any] }
    }

    /// Ends the current connection, as when Discord restarts.
    func dropClient() { lock.withLock { _ = shutdown(client, SHUT_RDWR) } }

    func stop() {
        close(listener)
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        while let (op, body) = read(fd) {
            if op == 4 { continue }
            lock.withLock { _received.append(body) }
            if op == 0 {
                if let reject {
                    write(fd, 2, ["code": 4000, "message": reject])
                    return
                }
                write(fd, 1, ["cmd": "DISPATCH", "evt": "READY", "data": ["v": 1]])
            } else {
                write(fd, 3, ["hello": 1])
                write(fd, 1, ["cmd": "SET_ACTIVITY", "nonce": body["nonce"]!, "data": [String: Any]()])
            }
        }
    }

    private func read(_ fd: Int32) -> (UInt32, [String: Any])? {
        func bytes(_ n: Int) -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: n), got = 0
            while got < n {
                let r = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
                guard r > 0 else { return nil }
                got += r
            }
            return buffer
        }
        guard let h = bytes(8) else { return nil }
        let words = h.withUnsafeBytes { ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard let body = bytes(Int(words.1)),
              let json = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] else { return nil }
        return (words.0, json)
    }

    private func write(_ fd: Int32, _ op: UInt32, _ body: [String: Any]) {
        let json = try! JSONSerialization.data(withJSONObject: body)
        var packet = Data()
        for v in [op, UInt32(json.count)] { withUnsafeBytes(of: v.littleEndian) { packet.append(contentsOf: $0) } }
        packet.append(json)
        packet.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress!, $0.count) }
    }
}

@Suite("Discord activity")
struct DiscordActivityTests {
    let roblox = RunningGame(id: "com.roblox.RobloxPlayer", name: "Roblox", artURL: "https://example.com/roblox.png")

    @Test func defaultsShowTheGame() {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let a = DiscordActivity(settings: DiscordSettings(), game: roblox, since: since)
        #expect(a.name == "Shutter")
        #expect(a.details == "Roblox")
        #expect(a.status_display_type == 2)
        #expect(a.assets.large_image == roblox.artURL)
        #expect(a.assets.small_image == DiscordActivity.shutterIcon)
        #expect(a.timestamps?.start == 1_800_000_000_000)
    }

    @Test func customTitleIconAndHiddenLines() {
        var s = DiscordSettings()
        s.title = "Grinding {game}"
        s.firstLine = ""
        s.secondLine = " "
        s.icon = .custom
        s.customIcon = "https://example.com/me.png"
        s.showsBadge = false
        s.showsElapsedTime = false
        let a = DiscordActivity(settings: s, game: roblox, since: Date())
        #expect(a.name == "Grinding Roblox")
        #expect(a.details == nil && a.state == nil && a.timestamps == nil)
        #expect(a.status_display_type == 0)
        #expect(a.assets.large_image == "https://example.com/me.png")
        #expect(a.assets.small_image == nil)
    }

    @Test func longTextIsCutToDiscordsLimit() {
        var s = DiscordSettings()
        s.secondLine = String(repeating: "x", count: 300)
        #expect(DiscordActivity(settings: s, game: roblox, since: nil).state?.count == 128)
    }

    @Test func gamesWithoutArtAndBadIconsFallBackToShutters() {
        var s = DiscordSettings()
        #expect(DiscordActivity(settings: s, game: RunningGame(id: "x", name: "Indie"), since: nil).assets.large_image == DiscordActivity.shutterIcon)
        s.icon = .custom
        s.customIcon = "file:///Users/me/icon.png"
        #expect(DiscordActivity(settings: s, game: roblox, since: nil).assets.large_image == DiscordActivity.shutterIcon)
    }

    @Test(arguments: ["https://example.com/a.png", "my_asset"]) func goodIcons(_ icon: String) {
        #expect(DiscordActivity.iconProblem(icon) == nil)
    }

    @Test(arguments: ["", "http://example.com/a.png", "/Users/me/a.png", "~/a.png", "https://", "two words"]) func badIcons(_ icon: String) {
        #expect(DiscordActivity.iconProblem(icon) != nil)
    }

    @MainActor @Test func applicationIDsAreChecked() {
        #expect(DiscordPresence.applicationID(for: DiscordSettings(applicationID: " 1402418491272986635 ")) == "1402418491272986635")
        #expect(DiscordPresence.applicationID(for: DiscordSettings(applicationID: "not-an-id")) == nil)
    }
}

@Suite("Discord connection")
struct DiscordClientTests {
    let activity = DiscordActivity(settings: DiscordSettings(), game: RunningGame(id: "r", name: "Roblox"), since: nil)

    @Test func sendsTheActivityAndAnswersPings() async throws {
        let discord = try FakeDiscord(index: 3)
        defer { discord.stop() }
        let client = DiscordClient(directories: [discord.directory])
        try await client.show(activity, applicationID: "42")
        try await client.show(activity, applicationID: "42")
        #expect(discord.received.first?["client_id"] as? String == "42")
        #expect(discord.activities.count == 2)
        #expect(discord.activities.first?["details"] as? String == "Roblox")
        #expect(discord.connections == 1, "the connection is reused")
    }

    @Test func reconnectsAfterDiscordRestartsOrTheIDChanges() async throws {
        let discord = try FakeDiscord()
        defer { discord.stop() }
        let client = DiscordClient(directories: [discord.directory])
        try await client.show(activity, applicationID: "42")
        discord.dropClient()
        try await client.show(activity, applicationID: "42")
        #expect(discord.connections == 2)
        try await client.show(activity, applicationID: "43")
        #expect(discord.connections == 3)
    }

    @Test func passesOnDiscordsReasonForRefusing() async throws {
        let discord = try FakeDiscord(reject: "Invalid Client ID")
        defer { discord.stop() }
        let client = DiscordClient(directories: [discord.directory])
        await #expect(throws: DiscordError.rejected("Invalid Client ID")) {
            try await client.show(activity, applicationID: "1")
        }
    }

    @Test func leftoverSocketFilesCountAsNotRunning() async throws {
        let discord = try FakeDiscord()
        let dir = discord.directory
        discord.stop()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(dir)/discord-ipc-0", contents: nil)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        await #expect(throws: DiscordError.notRunning) {
            try await DiscordClient(directories: [dir]).show(activity, applicationID: "42")
        }
    }
}

@Suite("Game names")
struct GameNameTests {
    func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    @Test func popularGamesAreRecognized() {
        #expect(GameDetector.title(at: url("/Applications/Roblox.app")) == "Roblox")
        #expect(GameDetector.title(at: url("/Applications/League of Legends.app/Contents/LoL/Game/LeagueofLegends.app")) == "League of Legends")
        #expect(GameDetector.looksLikeGame(id: "com.roblox.RobloxPlayer", at: url("/Applications/Roblox.app")))
        #expect(GameDetector.title(at: url("/Applications/Safari.app")) == nil)
    }

    @Test func steamGamesUseTheirFolderName() {
        #expect(GameDetector.title(at: url("/x/steamapps/common/Hollow Knight/hollow_knight.app")) == "Hollow Knight")
        #expect(GameDetector.title(at: url("/x/steamapps/common/Some Indie/run.app")) == "Some Indie")
    }

    @Test(arguments: ["com.moonsworth.client", "com.epicgames.eglv2", "com.overwolf.betterstrap", "com.Roblox.RobloxStudio"])
    func launchersAndToolsAreNotGames(_ id: String) {
        #expect(!GameDetector.looksLikeGame(id: id, at: url("/Applications/Whatever.app")))
        #expect(GameDetector.launchers.contains(id))
    }

    @Test func minecraftIsToldApartFromOtherJavaPrograms() {
        #expect(GameCatalog.isMinecraft(arguments: ["/jre/bin/java", "-Xmx2G", "net.minecraft.client.main.Main"]))
        #expect(GameCatalog.isMinecraft(arguments: ["java", "net.fabricmc.loader.impl.launch.knot.KnotClient"]))
        #expect(!GameCatalog.isMinecraft(arguments: ["java", "-jar", "/Users/me/minecraft/server-tool.jar"]))
        #expect(!GameCatalog.isMinecraft(arguments: ["java", "org.jetbrains.idea.Main"]))
    }
}
