import CryptoKit
import Foundation

/// Downloads a release, checks it, and swaps it in for the app at `target`.
struct UpdateInstaller: Sendable {
    /// Ed25519 key whose private half signs every Shutter.zip (see scripts/sign-update.swift).
    static let publicKey = Data(base64Encoded: "bztf5IWByGXf3RbpsY8FiAc1mSc56WH/EoknJwRYROg=")!

    struct Download: Sendable {
        var zip: URL
        var signature: Data
        var folder: URL
    }

    var publicKey = UpdateInstaller.publicKey
    var session = URLSession(configuration: .ephemeral)
    var target = Bundle.main.bundleURL
    var bundleID = Bundle.main.bundleIdentifier ?? "dev.shutter.Shutter"
    var currentVersion: AppVersion
    var trash: @Sendable (URL) throws -> URL = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
    }
    var move: @Sendable (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }

    /// Why Shutter can't replace itself where it is, if it can't.
    func installProblem() -> String? {
        if target.path.contains("/AppTranslocation/") {
            return "macOS is running Shutter from a temporary read-only copy. Move Shutter to your Applications folder, open it from there, and try again — or download the update yourself."
        }
        if (try? target.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            return "Shutter is running from a read-only disk, so it can't update itself."
        }
        let folder = target.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.isWritableFile(atPath: folder.path) || !fm.isWritableFile(atPath: target.path) {
            return "Shutter doesn't have permission to replace itself in \(fm.displayName(atPath: folder.path))."
        }
        return nil
    }

    func download(_ release: Release, progress: @escaping @Sendable (Double?) -> Void) async throws -> Download {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: target, create: true)
        do {
            let signature = try await fetch(release.signature, progress: nil)
            let zip = folder.appendingPathComponent("Shutter.zip")
            try await fetch(release.zip, progress: progress).write(to: zip)
            return Download(zip: zip, signature: signature, folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Verifies the signature, unzips, and checks the app inside is a newer Shutter.
    /// Returns the unpacked app, ready for `install`.
    func unpack(_ download: Download, for release: Release) async throws -> URL {
        do {
            try verify(try Data(contentsOf: download.zip), signature: download.signature)
            let out = download.folder.appendingPathComponent("unpacked", isDirectory: true)
            try await run("/usr/bin/ditto", ["-x", "-k", download.zip.path, out.path])

            let apps = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            guard apps.count == 1, let app = apps.first else { throw UpdateError.badArchive("expected one app, found \(apps.count)") }
            try check(app, offered: release.version)
            return app
        } catch {
            try? FileManager.default.removeItem(at: download.folder)
            throw error
        }
    }

    func verify(_ data: Data, signature: Data) throws {
        let text = String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sig = Data(base64Encoded: text),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(sig, for: data)
        else { throw UpdateError.badSignature }
    }

    func check(_ app: URL, offered: AppVersion) throws {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateError.badArchive("the app has no Info.plist") }

        let id = info["CFBundleIdentifier"] as? String ?? "unknown"
        guard id == bundleID else { throw UpdateError.wrongApp(id) }
        let string = info["CFBundleShortVersionString"] as? String ?? "unknown"
        guard let version = AppVersion(string) else { throw UpdateError.badArchive("unreadable version \(string)") }
        guard version == offered else { throw UpdateError.wrongVersion(found: string, expected: offered.description) }
        guard version > currentVersion else { throw UpdateError.notNewer(string) }
    }

    /// Moves the running app to the Trash and the new one into its place. If the second move
    /// fails, the old app is put back.
    func install(_ app: URL) throws {
        let fm = FileManager.default
        // The download folder that `unpack` put the app in.
        defer { try? fm.removeItem(at: app.deletingLastPathComponent().deletingLastPathComponent()) }

        let old: URL
        do {
            old = try trash(target)
        } catch {
            throw UpdateError.installFailed("Couldn't move the current version to the Trash: \(error.localizedDescription)")
        }
        do {
            try move(app, target)
        } catch {
            if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
            do {
                try fm.moveItem(at: old, to: target)
            } catch {
                throw UpdateError.installFailed("Couldn't install the update, and the previous version couldn't be put back. It's in the Trash.")
            }
            throw UpdateError.installFailed("Couldn't install the update: \(error.localizedDescription)")
        }
    }

    private func fetch(_ url: URL, progress: (@Sendable (Double?) -> Void)?) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Shutter/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw UpdateError.server(http.statusCode)
        }

        let expected = response.expectedContentLength
        var data = Data()
        if expected > 0 { data.reserveCapacity(Int(expected)) }
        var chunk: [UInt8] = []
        chunk.reserveCapacity(1 << 16)
        progress?(expected > 0 ? 0 : nil)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 1 << 16 {
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                if expected > 0 { progress?(min(Double(data.count) / Double(expected), 1)) }
            }
        }
        data.append(contentsOf: chunk)
        progress?(expected > 0 ? 1 : nil)
        return data
    }

    private func run(_ tool: String, _ args: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { p in
                if p.terminationStatus == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: UpdateError.badArchive("\((tool as NSString).lastPathComponent) failed with status \(p.terminationStatus)"))
                }
            }
            do {
                try process.run()
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}
