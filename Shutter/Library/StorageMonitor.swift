import Foundation
import Observation

@MainActor
@Observable
final class StorageMonitor {
    private(set) var availableBytes: Int64?
    private(set) var volumeName: String?

    private let store: ClipStore
    private let settings: SettingsStore

    init(store: ClipStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
    }

    var usedBytes: Int64 { store.totalBytes }

    func refresh() {
        var probe = settings.clipsDirectory
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        do {
            let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey])
            availableBytes = values.volumeAvailableCapacityForImportantUsage
            volumeName = values.volumeLocalizedName
        } catch {
            Log.library.error("Volume query failed: \(error.localizedDescription, privacy: .public)")
            availableBytes = nil
        }
    }

    /// Clips the cleanup policy would remove right now, oldest first. Favorites are never candidates,
    /// and edited clips only when the user opted in.
    func cleanupCandidates() -> [Clip] {
        let policy = settings.app.cleanup
        guard policy.enabled else { return [] }
        var total = usedBytes
        guard total > policy.maxBytes else { return [] }
        var picked: [Clip] = []
        let eligible = store.clips
            .filter { !$0.isFavorite && (policy.includeEditedClips || !$0.hasEdits) && !store.missingIDs.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }
        for clip in eligible where total > policy.maxBytes {
            picked.append(clip)
            total -= clip.fileSize
        }
        return picked
    }
}
