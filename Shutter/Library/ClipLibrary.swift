import AppKit
import AVFoundation

/// File-level operations on clips. Keeps the files on disk and the metadata in `ClipStore` in step.
@MainActor
final class ClipLibrary {
    let store: ClipStore
    let supportDirectory: URL
    private let settings: SettingsStore
    /// How clip files are removed. Moves to the Trash; tests swap in a plain delete.
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    var thumbnailsDirectory: URL { supportDirectory.appendingPathComponent("Thumbnails", isDirectory: true) }

    init(store: ClipStore, settings: SettingsStore, supportDirectory: URL) {
        self.store = store
        self.settings = settings
        self.supportDirectory = supportDirectory
    }

    static func defaultSupportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shutter", isDirectory: true)
    }

    /// A fresh destination in the clips folder, named like screenshots are ("Replay 2026-12-17 at 14.03.22.mp4").
    func newClipURL(date: Date = Date(), prefix: String = "Replay") -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return uniqueURL(in: settings.clipsDirectory, base: "\(prefix) \(f.string(from: date))", ext: "mp4")
    }

    @discardableResult
    func addClip(file: URL, duration: Double, width: Int, height: Int, frameRate: Double, bytes: Int64,
                 sourceName: String?, name: String? = nil, exportedFrom: UUID? = nil, project: EditProject? = nil,
                 markers: [Double]? = nil, audioStems: [AudioTrack]? = nil, appName: String? = nil) async -> Clip {
        let id = UUID()
        let thumb = thumbnailsDirectory.appendingPathComponent("\(id.uuidString).jpg")
        var thumbPath: String?
        do {
            try await ThumbnailGenerator.writeThumbnail(for: file, duration: duration, to: thumb)
            thumbPath = thumb.path
        } catch {
            Log.library.error("Thumbnail failed for \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        var clip = Clip(id: id,
                        name: name ?? file.deletingPathExtension().lastPathComponent,
                        filePath: file.path, thumbnailPath: thumbPath, createdAt: Date(),
                        duration: duration, width: width, height: height, frameRate: frameRate,
                        fileSize: bytes, sourceName: sourceName, exportedFrom: exportedFrom, project: project)
        clip.markers = markers?.isEmpty == false ? markers : nil
        clip.audioStems = audioStems
        clip.appName = appName
        store.add(clip)
        Log.library.notice("Added clip \(id.uuidString, privacy: .public)")
        return clip
    }

    /// Adds a video file that already exists (an export) by reading its properties.
    @discardableResult
    func importFile(_ url: URL, name: String, exportedFrom: UUID?, frameRate: Double? = nil,
                    markers: [Double]? = nil) async throws -> Clip {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ShutterError.exportFailed("the exported file has no video")
        }
        let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
        let bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        return await addClip(file: url, duration: duration, width: Int(size.width), height: Int(size.height),
                             frameRate: frameRate ?? Double(fps), bytes: bytes, sourceName: nil, name: name, exportedFrom: exportedFrom,
                             markers: markers)
    }

    /// Renames the clip and its file. If the file can't be renamed (permissions, name clash outside
    /// our control) the display name still changes and the file keeps its old name.
    func rename(_ id: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let clip = store.clip(id), clip.name != name else { return }

        var newPath = clip.filePath
        let old = clip.url
        if FileManager.default.fileExists(atPath: old.path) {
            let safe = Self.sanitize(name)
            if !safe.isEmpty && safe != old.deletingPathExtension().lastPathComponent {
                let target = uniqueURL(in: old.deletingLastPathComponent(), base: safe, ext: old.pathExtension)
                do {
                    try FileManager.default.moveItem(at: old, to: target)
                    newPath = target.path
                } catch {
                    Log.library.error("Couldn't rename file: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        store.update(id) {
            $0.name = name
            $0.filePath = newPath
        }
    }

    func setFavorite(_ ids: Set<UUID>, _ value: Bool) {
        for id in ids {
            store.update(id) { $0.isFavorite = value }
        }
    }

    func toggleFavorite(_ id: UUID) {
        store.update(id) { $0.isFavorite.toggle() }
    }

    /// Moves clip files to the Trash and removes their metadata and generated thumbnails.
    /// Only the clip's own recorded file and Shutter's thumbnail for it are touched.
    @discardableResult
    func delete(_ ids: Set<UUID>) -> [String] {
        var failures: [String] = []
        var removed: Set<UUID> = []
        for id in ids {
            guard let clip = store.clip(id) else { continue }
            if FileManager.default.fileExists(atPath: clip.filePath) {
                do {
                    try trash(clip.url)
                } catch {
                    Log.library.error("Couldn't trash \(clip.url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    failures.append(clip.name)
                    continue
                }
            }
            if let thumb = clip.thumbnailURL, isOwnedThumbnail(thumb, for: id) {
                ThumbnailCache.shared.evict(thumb.path)
                do {
                    try FileManager.default.removeItem(at: thumb)
                } catch {
                    Log.library.error("Couldn't remove thumbnail: \(error.localizedDescription, privacy: .public)")
                }
            }
            removed.insert(id)
        }
        store.remove(removed)
        return failures
    }

    func reveal(_ ids: Set<UUID>) {
        let urls = ids.compactMap { store.clip($0)?.url }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func saveProject(_ project: EditProject, for id: UUID) {
        store.update(id) { $0.project = project }
    }

    private func isOwnedThumbnail(_ url: URL, for id: UUID) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().path == thumbnailsDirectory.standardizedFileURL.path
            && url.lastPathComponent == "\(id.uuidString).jpg"
    }

    private func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    static func sanitize(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        return name.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
            .prefix(200).description
    }
}
