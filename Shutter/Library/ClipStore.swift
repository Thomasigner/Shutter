import Foundation
import Observation

/// Clip metadata, persisted as one JSON document written atomically on every change.
@MainActor
@Observable
final class ClipStore {
    private(set) var clips: [Clip] = []
    private(set) var missingIDs: Set<UUID> = []
    private(set) var loadError: String?
    private(set) var saveError: String?

    @ObservationIgnored let fileURL: URL

    nonisolated private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private struct Document: Codable {
        var version = 1
        var clips: [Clip]
    }

    init(directory: URL) {
        fileURL = directory.appendingPathComponent("Library.json")
        load()
    }

    func clip(_ id: UUID) -> Clip? {
        clips.first { $0.id == id }
    }

    func add(_ clip: Clip) {
        clips.append(clip)
        save()
    }

    func update(_ id: UUID, _ change: (inout Clip) -> Void) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        change(&clips[i])
        save()
    }

    func remove(_ ids: Set<UUID>) {
        clips.removeAll { ids.contains($0.id) }
        missingIDs.subtract(ids)
        save()
    }

    func search(_ query: String, favoritesOnly: Bool, sort: ClipSort) -> [Clip] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtered = clips.filter { clip in
            (!favoritesOnly || clip.isFavorite) && (q.isEmpty || clip.name.localizedStandardContains(q))
        }
        return sort.sorted(filtered)
    }

    var totalBytes: Int64 {
        clips.filter { !missingIDs.contains($0.id) }.reduce(0) { $0 + $1.fileSize }
    }

    func refreshMissing() {
        missingIDs = Set(clips.filter { !FileManager.default.fileExists(atPath: $0.filePath) }.map(\.id))
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { d in
                let raw = try d.singleValueContainer().decode(String.self)
                // Older files may lack fractional seconds.
                if let date = try? Self.dateStyle.parse(raw) { return date }
                return try Date.ISO8601FormatStyle().parse(raw)
            }
            clips = try decoder.decode(Document.self, from: data).clips
            refreshMissing()
            Log.library.info("Loaded \(self.clips.count) clips, \(self.missingIDs.count) missing")
        } catch {
            // Keep the unreadable file aside instead of overwriting it on the next save.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            do {
                try FileManager.default.moveItem(at: fileURL, to: backup)
            } catch let moveError {
                Log.library.error("Couldn't back up library: \(moveError.localizedDescription, privacy: .public)")
            }
            loadError = "Shutter's library file couldn't be read and was set aside as \(backup.lastPathComponent)."
            Log.library.fault("Library decode failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .custom { date, e in
                var c = e.singleValueContainer()
                try c.encode(date.formatted(Self.dateStyle))
            }
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Document(clips: clips)).write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = "Changes to your library couldn't be saved: \(error.localizedDescription)"
            Log.library.fault("Library save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
