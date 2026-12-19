import Foundation

struct Release: Equatable, Sendable {
    var version: AppVersion
    var name: String
    var notes: String
    var page: URL
    var zip: URL
    var signature: URL
}

enum UpdateError: LocalizedError, Equatable {
    case server(Int)
    case rateLimited
    case missingAssets
    case badSignature
    case badArchive(String)
    case wrongApp(String)
    case wrongVersion(found: String, expected: String)
    case notNewer(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .server(let code): "GitHub returned an unexpected response (\(code))."
        case .rateLimited: "GitHub is limiting update checks right now. Try again in an hour."
        case .missingAssets: "The latest release doesn't include a signed Shutter.zip."
        case .badSignature: "The download's signature doesn't match. It wasn't installed."
        case .badArchive(let reason): "The download couldn't be opened: \(reason)"
        case .wrongApp(let id): "The download contains a different app (\(id)). It wasn't installed."
        case .wrongVersion(let found, let expected): "The download is version \(found), not \(expected). It wasn't installed."
        case .notNewer(let version): "The download (\(version)) isn't newer than this copy of Shutter."
        case .installFailed(let reason): reason
        }
    }
}

/// Reads the latest release from the GitHub API.
struct UpdateFeed: Sendable {
    static let latestRelease = URL(string: "https://api.github.com/repos/Thomasigner/Shutter/releases/latest")!

    var url = UpdateFeed.latestRelease
    var session = URLSession(configuration: .ephemeral)
    var currentVersion: AppVersion

    /// The latest release if it's newer than `currentVersion`.
    func newerRelease() async throws -> Release? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Shutter/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200: break
            case 404: return nil  // no published release yet
            case 403, 429: throw UpdateError.rateLimited
            default: throw UpdateError.server(http.statusCode)
            }
        }
        return try Self.parse(data, newerThan: currentVersion)
    }

    /// Nil for drafts, pre-releases, tags that aren't a plain version, and anything not newer than `current`.
    static func parse(_ data: Data, newerThan current: AppVersion) throws -> Release? {
        struct Payload: Decodable {
            struct Asset: Decodable {
                var name: String
                var browserDownloadUrl: URL
            }
            var tagName: String
            var name: String?
            var body: String?
            var htmlUrl: URL
            var draft: Bool?
            var prerelease: Bool?
            var assets: [Asset]
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let p = try decoder.decode(Payload.self, from: data)
        guard p.draft != true, p.prerelease != true, let version = AppVersion(p.tagName), version > current else { return nil }
        func asset(_ name: String) -> URL? {
            guard let url = p.assets.first(where: { $0.name == name })?.browserDownloadUrl, url.scheme == "https" else { return nil }
            return url
        }
        guard let zip = asset("Shutter.zip"), let signature = asset("Shutter.zip.sig") else {
            throw UpdateError.missingAssets
        }
        let name = p.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Shutter \(version)"
        return Release(version: version, name: name, notes: p.body ?? "", page: p.htmlUrl, zip: zip, signature: signature)
    }
}
