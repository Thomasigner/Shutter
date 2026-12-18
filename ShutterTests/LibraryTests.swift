import Foundation
import Testing
@testable import Shutter

@MainActor
@Suite("Clip library")
struct LibraryTests {
    struct Env {
        let support: URL
        let clips: URL
        let settings: SettingsStore
        let store: ClipStore
        let library: ClipLibrary
    }

    func makeEnv(_ name: String = #function) -> Env {
        let root = TestMedia.tempDir(name)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let clips = root.appendingPathComponent("Clips", isDirectory: true)
        try! FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "ShutterTests.\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.app.clipsDirectoryPath = clips.path
        let store = ClipStore(directory: support)
        let library = ClipLibrary(store: store, settings: settings, supportDirectory: support)
        library.trash = { try FileManager.default.removeItem(at: $0) }
        return Env(support: support, clips: clips, settings: settings, store: store, library: library)
    }

    func addSampleClip(_ env: Env, name: String? = nil) async throws -> Clip {
        let url = env.library.newClipURL()
        try await TestMedia.makeVideo(at: url, seconds: 2)
        let bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        return await env.library.addClip(file: url, duration: 2, width: 640, height: 360, frameRate: 30,
                                         bytes: bytes, sourceName: "Test", name: name)
    }

    @Test func addingAClipStoresMetadataAndThumbnail() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        let stored = try #require(env.store.clip(clip.id))
        #expect(stored.duration == 2 && stored.width == 640 && stored.frameRate == 30)
        let thumb = try #require(stored.thumbnailPath)
        #expect(FileManager.default.fileExists(atPath: thumb))
        #expect(stored.url.deletingLastPathComponent().standardizedFileURL == env.clips.standardizedFileURL)
    }

    @Test func renameRenamesFileAndPersists() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        env.library.rename(clip.id, to: "Ace: clutch / round 12")
        let renamed = try #require(env.store.clip(clip.id))
        #expect(renamed.name == "Ace: clutch / round 12")
        #expect(renamed.url.lastPathComponent == "Ace- clutch - round 12.mp4")
        #expect(FileManager.default.fileExists(atPath: renamed.filePath))
        #expect(!FileManager.default.fileExists(atPath: clip.filePath))

        let reloaded = ClipStore(directory: env.support)
        #expect(reloaded.clip(clip.id)?.name == "Ace: clutch / round 12")
        #expect(reloaded.clip(clip.id)?.filePath == renamed.filePath)
    }

    @Test func renameIgnoresBlankNames() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        env.library.rename(clip.id, to: "   ")
        #expect(env.store.clip(clip.id)?.name == clip.name)
    }

    @Test func favoritePersistsAcrossRestart() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        env.library.toggleFavorite(clip.id)
        #expect(env.store.clip(clip.id)?.isFavorite == true)
        #expect(ClipStore(directory: env.support).clip(clip.id)?.isFavorite == true)
        env.library.setFavorite([clip.id], false)
        #expect(ClipStore(directory: env.support).clip(clip.id)?.isFavorite == false)
    }

    @Test func searchSortAndFavoritesFilter() async throws {
        let env = makeEnv()
        let a = try await addSampleClip(env, name: "Boss fight")
        try await Task.sleep(for: .milliseconds(20))
        let b = try await addSampleClip(env, name: "Clutch round")
        env.library.toggleFavorite(b.id)
        #expect(env.store.search("boss", favoritesOnly: false, sort: .newest).map(\.id) == [a.id])
        #expect(env.store.search("", favoritesOnly: true, sort: .newest).map(\.id) == [b.id])
        #expect(env.store.search("", favoritesOnly: false, sort: .newest).map(\.id) == [b.id, a.id])
        #expect(env.store.search("", favoritesOnly: false, sort: .oldest).map(\.id) == [a.id, b.id])
        #expect(env.store.search("", favoritesOnly: false, sort: .name).map(\.id) == [a.id, b.id])
    }

    @Test func deleteRemovesOnlyTheClipsFiles() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        let other = try await addSampleClip(env)
        let unrelated = env.clips.appendingPathComponent("my notes.txt")
        try Data("not a clip".utf8).write(to: unrelated)

        let failures = env.library.delete([clip.id])
        #expect(failures.isEmpty)
        #expect(env.store.clip(clip.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: clip.filePath))
        #expect(!FileManager.default.fileExists(atPath: clip.thumbnailPath!))
        #expect(FileManager.default.fileExists(atPath: other.filePath))
        #expect(FileManager.default.fileExists(atPath: other.thumbnailPath!))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(ClipStore(directory: env.support).clip(clip.id) == nil)
    }

    @Test func missingFilesAreDetected() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        try FileManager.default.removeItem(at: clip.url)
        let reloaded = ClipStore(directory: env.support)
        #expect(reloaded.missingIDs.contains(clip.id))
    }

    @Test func corruptLibraryIsSetAsideNotOverwritten() throws {
        let dir = TestMedia.tempDir()
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("Library.json"))
        let store = ClipStore(directory: dir)
        #expect(store.clips.isEmpty)
        #expect(store.loadError != nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("Library.corrupt-") })
    }

    @Test func projectIsSavedWithTheClip() async throws {
        let env = makeEnv()
        let clip = try await addSampleClip(env)
        var project = EditProject(duration: 2)
        project.split(atSource: 1)
        project.crop = CropRect(x: 0.1, y: 0, width: 0.5, height: 1)
        project.texts = [TextOverlay(text: "Hi", start: 0.2, end: 1.5)]
        env.library.saveProject(project, for: clip.id)
        let loaded = try #require(ClipStore(directory: env.support).clip(clip.id)?.project)
        #expect(loaded.segments == project.segments)
        #expect(loaded.crop == project.crop)
        #expect(loaded.texts == project.texts)
        #expect(abs(loaded.modifiedAt.timeIntervalSince(project.modifiedAt)) < 0.01)
    }

    @Test func cleanupNeverTouchesFavoritesAndIsOffByDefault() async throws {
        let env = makeEnv()
        let storage = StorageMonitor(store: env.store, settings: env.settings)
        let old = try await addSampleClip(env)
        let fav = try await addSampleClip(env)
        let newest = try await addSampleClip(env)
        env.library.toggleFavorite(fav.id)
        env.settings.app.cleanup.maxBytes = 1
        #expect(storage.cleanupCandidates().isEmpty, "cleanup must be opt-in")
        env.settings.app.cleanup.enabled = true
        let ids = storage.cleanupCandidates().map(\.id)
        #expect(!ids.contains(fav.id))
        #expect(ids.first == old.id)
        #expect(ids.contains(newest.id))
    }
}
