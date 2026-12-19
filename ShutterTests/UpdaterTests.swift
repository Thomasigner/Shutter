import CryptoKit
import Foundation
import Testing
@testable import Shutter

@Suite("Update versions")
struct UpdateVersionTests {
    @Test func comparesComponentsAsNumbers() throws {
        let v = { (s: String) in try #require(AppVersion(s)) }
        #expect(try v("1.10.0") > v("1.9.0"))
        #expect(try v("1.0.10") > v("1.0.9"))
        #expect(try v("2") > v("1.99.99"))
        #expect(try v("1.0.1") > v("1.0"))
        #expect(try v("1.2.0") < v("1.2.1"))
        #expect(try !(v("1.2.0") < v("1.2")))
    }

    @Test func leadingVAndTrailingZerosDontMatter() {
        #expect(AppVersion("v1.2.0") == AppVersion("1.2"))
        #expect(AppVersion("V1.2.0")?.description == "1.2.0")
        #expect(AppVersion(" 1.2\n") == AppVersion("1.2.0"))
        #expect(Set([AppVersion("1.2")!, AppVersion("1.2.0")!]).count == 1)
    }

    @Test(arguments: ["", "v", "1..2", "1.2.", ".1", "1.2.0-beta.1", "1.2.0+42", "1.2.x", "-1.0", "+1.0", "1.2.3.4.5", "one", "1.٢"])
    func rejectsAnythingButAPlainVersion(_ string: String) {
        #expect(AppVersion(string) == nil)
    }
}

@Suite("Update feed")
struct UpdateFeedTests {
    static let release = """
    {
      "url": "https://api.github.com/repos/Thomasigner/Shutter/releases/271828182",
      "assets_url": "https://api.github.com/repos/Thomasigner/Shutter/releases/271828182/assets",
      "html_url": "https://github.com/Thomasigner/Shutter/releases/tag/v1.10.0",
      "id": 271828182,
      "author": { "login": "Thomasigner", "id": 1234567, "type": "User", "site_admin": false },
      "node_id": "RE_kwDOOabc123",
      "tag_name": "v1.10.0",
      "target_commitish": "main",
      "name": "Shutter 1.10.0",
      "draft": false,
      "immutable": false,
      "prerelease": false,
      "created_at": "2026-12-20T18:02:11Z",
      "published_at": "2026-12-20T18:04:40Z",
      "assets": [
        {
          "url": "https://api.github.com/repos/Thomasigner/Shutter/releases/assets/9001",
          "id": 9001,
          "name": "Shutter.zip",
          "label": "",
          "content_type": "application/zip",
          "state": "uploaded",
          "size": 4718213,
          "download_count": 12,
          "created_at": "2026-12-20T18:03:02Z",
          "updated_at": "2026-12-20T18:03:05Z",
          "browser_download_url": "https://github.com/Thomasigner/Shutter/releases/download/v1.10.0/Shutter.zip"
        },
        {
          "url": "https://api.github.com/repos/Thomasigner/Shutter/releases/assets/9002",
          "id": 9002,
          "name": "Shutter.zip.sig",
          "label": "",
          "content_type": "application/octet-stream",
          "state": "uploaded",
          "size": 89,
          "download_count": 12,
          "created_at": "2026-12-20T18:03:06Z",
          "updated_at": "2026-12-20T18:03:06Z",
          "browser_download_url": "https://github.com/Thomasigner/Shutter/releases/download/v1.10.0/Shutter.zip.sig"
        }
      ],
      "tarball_url": "https://api.github.com/repos/Thomasigner/Shutter/tarball/v1.10.0",
      "zipball_url": "https://api.github.com/repos/Thomasigner/Shutter/zipball/v1.10.0",
      "body": "## New\\r\\n\\r\\n- **Markers.** Drop a marker while playing.\\r\\n- Automatic updates.\\r\\n\\r\\n**Full Changelog**: https://github.com/Thomasigner/Shutter/compare/v1.0.1...v1.10.0"
    }
    """

    static func payload(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var json = try #require(try JSONSerialization.jsonObject(with: Data(release.utf8)) as? [String: Any])
        edit(&json)
        return try JSONSerialization.data(withJSONObject: json)
    }

    @Test func parsesAGitHubRelease() throws {
        let release = try #require(try UpdateFeed.parse(Self.payload(), newerThan: AppVersion("1.9.3")!))
        #expect(release.version == AppVersion("1.10.0"))
        #expect(release.name == "Shutter 1.10.0")
        #expect(release.notes.hasPrefix("## New\r\n"))
        #expect(release.page.absoluteString == "https://github.com/Thomasigner/Shutter/releases/tag/v1.10.0")
        #expect(release.zip.lastPathComponent == "Shutter.zip")
        #expect(release.signature.lastPathComponent == "Shutter.zip.sig")
    }

    @Test func onlyNewerReleasesAreOffered() throws {
        #expect(try UpdateFeed.parse(Self.payload(), newerThan: AppVersion("1.10.0")!) == nil)
        #expect(try UpdateFeed.parse(Self.payload(), newerThan: AppVersion("1.10")!) == nil)
        #expect(try UpdateFeed.parse(Self.payload(), newerThan: AppVersion("2.0")!) == nil)
        #expect(try UpdateFeed.parse(Self.payload(), newerThan: AppVersion("1.1.0")!) != nil)
    }

    @Test func preReleasesAndDraftsAreIgnored() throws {
        let old = AppVersion("1.0")!
        #expect(try UpdateFeed.parse(Self.payload { $0["prerelease"] = true }, newerThan: old) == nil)
        #expect(try UpdateFeed.parse(Self.payload { $0["draft"] = true }, newerThan: old) == nil)
        #expect(try UpdateFeed.parse(Self.payload { $0["tag_name"] = "v2.0.0-beta.1" }, newerThan: old) == nil)
    }

    @Test func missingNameFallsBackToVersion() throws {
        let release = try UpdateFeed.parse(Self.payload { $0["name"] = NSNull(); $0["body"] = NSNull() }, newerThan: AppVersion("1.0")!)
        #expect(release?.name == "Shutter 1.10.0")
        #expect(release?.notes == "")
    }

    @Test func aReleaseWithoutASignatureIsAnError() throws {
        let unsigned = try Self.payload { json in
            json["assets"] = (json["assets"] as! [[String: Any]]).filter { $0["name"] as? String != "Shutter.zip.sig" }
        }
        #expect(throws: UpdateError.missingAssets) { try UpdateFeed.parse(unsigned, newerThan: AppVersion("1.0")!) }
        // An old unsigned release that isn't newer is just "up to date".
        #expect(try UpdateFeed.parse(unsigned, newerThan: AppVersion("1.10")!) == nil)
    }

    @Test func assetsMustBeHTTPS() throws {
        let plain = try Self.payload { json in
            json["assets"] = (json["assets"] as! [[String: Any]]).map { asset in
                var asset = asset
                asset["browser_download_url"] = (asset["browser_download_url"] as! String).replacingOccurrences(of: "https:", with: "http:")
                return asset
            }
        }
        #expect(throws: UpdateError.missingAssets) { try UpdateFeed.parse(plain, newerThan: AppVersion("1.0")!) }
    }

    @Test func fetchesAndFilters() async throws {
        let dir = TestMedia.tempDir()
        let url = dir.appendingPathComponent("latest.json")
        try Self.payload().write(to: url)
        let newer = try await UpdateFeed(url: url, session: .shared, currentVersion: AppVersion("1.0.1")!).newerRelease()
        #expect(newer?.version == AppVersion("1.10.0"))
        let same = try await UpdateFeed(url: url, session: .shared, currentVersion: AppVersion("1.10.0")!).newerRelease()
        #expect(same == nil)
    }
}

@Suite("Update signatures")
struct UpdateSignatureTests {
    @Test func embeddedKeyIsAValidEd25519Key() {
        #expect(UpdateInstaller.publicKey.count == 32)
        #expect((try? Curve25519.Signing.PublicKey(rawRepresentation: UpdateInstaller.publicKey)) != nil)
    }

    @Test func onlyTheMatchingKeyAndBytesVerify() throws {
        let key = Curve25519.Signing.PrivateKey()
        let data = Data("the zip".utf8)
        let signature = Data((try key.signature(for: data).base64EncodedString() + "\n").utf8)
        let installer = UpdateInstaller(publicKey: key.publicKey.rawRepresentation, currentVersion: AppVersion("1.0")!)

        try installer.verify(data, signature: signature)
        #expect(throws: UpdateError.badSignature) { try installer.verify(Data("the zip!".utf8), signature: signature) }
        #expect(throws: UpdateError.badSignature) { try installer.verify(data, signature: Data("not base64".utf8)) }
        #expect(throws: UpdateError.badSignature) { try installer.verify(data, signature: Data()) }

        let other = UpdateInstaller(publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation, currentVersion: AppVersion("1.0")!)
        #expect(throws: UpdateError.badSignature) { try other.verify(data, signature: signature) }
        // The real key must not accept a signature from a throwaway key.
        let real = UpdateInstaller(currentVersion: AppVersion("1.0")!)
        #expect(throws: UpdateError.badSignature) { try real.verify(data, signature: signature) }
    }
}

/// A fake installed Shutter.app in a temp folder, and releases served from file:// URLs.
private struct InstallFixture {
    let root = TestMedia.tempDir("UpdateInstall")
    let key = Curve25519.Signing.PrivateKey()
    var installed: URL { root.appendingPathComponent("Applications/Shutter.app") }
    var trashFolder: URL { root.appendingPathComponent("Trash") }

    init() throws {
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try Self.makeApp(at: installed, id: "dev.shutter.Shutter", version: "1.0.0", marker: "old")
    }

    static func makeApp(at url: URL, id: String, version: String, marker: String) throws {
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Shutter"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data(marker.utf8).write(to: contents.appendingPathComponent("MacOS/Shutter"))
    }

    var marker: String? {
        (try? Data(contentsOf: installed.appendingPathComponent("Contents/MacOS/Shutter"))).map { String(decoding: $0, as: UTF8.self) }
    }

    var trashed: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: trashFolder.path)) ?? []
    }

    /// Zips a build like scripts/release.sh does and signs it.
    func publish(offering offered: String, id: String = "dev.shutter.Shutter", bundleVersion: String? = nil,
                 signer: Curve25519.Signing.PrivateKey? = nil, tamper: Bool = false) throws -> Release {
        let server = root.appendingPathComponent("server-\(UUID().uuidString.prefix(6))")
        let app = server.appendingPathComponent("build/Shutter.app")
        try Self.makeApp(at: app, id: id, version: bundleVersion ?? offered, marker: "new \(offered)")

        let zip = server.appendingPathComponent("Shutter.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", app.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        try #require(ditto.terminationStatus == 0)

        var data = try Data(contentsOf: zip)
        let signature = try (signer ?? key).signature(for: data).base64EncodedString()
        if tamper {
            data[data.count / 2] ^= 0xFF
            try data.write(to: zip)
        }
        let sig = server.appendingPathComponent("Shutter.zip.sig")
        try Data(signature.utf8).write(to: sig)

        return Release(version: try #require(AppVersion(offered)), name: "Shutter \(offered)", notes: "",
                       page: URL(string: "https://github.com/Thomasigner/Shutter/releases/tag/v\(offered)")!,
                       zip: zip, signature: sig)
    }

    func installer(current: String = "1.0.0", failMove: Bool = false) -> UpdateInstaller {
        let trashFolder = trashFolder
        return UpdateInstaller(
            publicKey: key.publicKey.rawRepresentation,
            session: .shared,
            target: installed,
            bundleID: "dev.shutter.Shutter",
            currentVersion: AppVersion(current)!,
            trash: { url in
                let dest = trashFolder.appendingPathComponent("\(UUID().uuidString.prefix(6)) \(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: dest)
                return dest
            },
            move: { from, to in
                if failMove { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.moveItem(at: from, to: to)
            }
        )
    }
}

@Suite("Update install")
struct UpdateInstallTests {
    @Test func replacesTheAppWithASignedNewerBuild() async throws {
        let f = try InstallFixture()
        let release = try f.publish(offering: "1.1.0")
        let installer = f.installer()
        #expect(installer.installProblem() == nil)

        let fractions = Fractions()
        let download = try await installer.download(release) { fractions.add($0) }
        let app = try await installer.unpack(download, for: release)
        try installer.install(app)

        #expect(f.marker == "new 1.1.0")
        #expect(f.trashed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: download.folder.path))
        let last = try #require(fractions.values.last)
        #expect(last == nil || last == 1)
    }

    @Test func refusesABadSignature() async throws {
        let f = try InstallFixture()
        let installer = f.installer()

        let foreign = try f.publish(offering: "1.1.0", signer: Curve25519.Signing.PrivateKey())
        let d1 = try await installer.download(foreign) { _ in }
        await #expect(throws: UpdateError.badSignature) { try await installer.unpack(d1, for: foreign) }
        #expect(!FileManager.default.fileExists(atPath: d1.folder.path))

        let tampered = try f.publish(offering: "1.1.0", tamper: true)
        let d2 = try await installer.download(tampered) { _ in }
        await #expect(throws: UpdateError.badSignature) { try await installer.unpack(d2, for: tampered) }

        #expect(f.marker == "old")
        #expect(f.trashed.isEmpty)
    }

    @Test func refusesADifferentApp() async throws {
        let f = try InstallFixture()
        let installer = f.installer()
        let release = try f.publish(offering: "1.1.0", id: "com.example.Other")
        let download = try await installer.download(release) { _ in }
        await #expect(throws: UpdateError.wrongApp("com.example.Other")) { try await installer.unpack(download, for: release) }
        #expect(f.marker == "old")
    }

    @Test(arguments: ["1.0.0", "1.0", "0.9.5"])
    func refusesTheSameOrAnOlderVersion(_ version: String) async throws {
        let f = try InstallFixture()
        let installer = f.installer()
        let release = try f.publish(offering: version)
        let download = try await installer.download(release) { _ in }
        await #expect(throws: UpdateError.notNewer(version)) { try await installer.unpack(download, for: release) }
        #expect(f.marker == "old")
    }

    @Test func refusesABuildThatIsntTheOfferedVersion() async throws {
        let f = try InstallFixture()
        let installer = f.installer()
        let release = try f.publish(offering: "1.2.0", bundleVersion: "1.1.0")
        let download = try await installer.download(release) { _ in }
        await #expect(throws: UpdateError.wrongVersion(found: "1.1.0", expected: "1.2.0")) {
            try await installer.unpack(download, for: release)
        }
        #expect(f.marker == "old")
    }

    @Test func putsTheOldAppBackIfTheMoveFails() async throws {
        let f = try InstallFixture()
        let release = try f.publish(offering: "1.1.0")
        let installer = f.installer(failMove: true)
        let download = try await installer.download(release) { _ in }
        let app = try await installer.unpack(download, for: release)

        #expect(throws: UpdateError.self) { try installer.install(app) }
        #expect(f.marker == "old")
        #expect(f.trashed.isEmpty)
    }

    @Test func missingDownloadsFail() async throws {
        let f = try InstallFixture()
        var release = try f.publish(offering: "1.1.0")
        release.zip = f.root.appendingPathComponent("nowhere/Shutter.zip")
        await #expect(throws: (any Error).self) { try await f.installer().download(release) { _ in } }
        #expect(f.marker == "old")
    }

    @Test func noticesWhenItCantReplaceItself() throws {
        let f = try InstallFixture()
        let folder = f.installed.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(f.installer().installProblem() != nil)

        var translocated = f.installer()
        translocated.target = URL(fileURLWithPath: "/private/var/folders/xy/T/AppTranslocation/1234-5678/d/Shutter.app")
        #expect(translocated.installProblem()?.contains("read-only") == true)
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double?] = []

    func add(_ value: Double?) {
        lock.withLock { stored.append(value) }
    }

    var values: [Double?] { lock.withLock { stored } }
}
