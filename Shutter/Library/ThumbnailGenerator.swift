import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum ThumbnailGenerator {
    static func image(for url: URL, at seconds: Double, maxPixelSize: CGSize) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxPixelSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// Writes a JPEG poster frame for the library grid, taken a little way in to skip a black first frame.
    static func writeThumbnail(for url: URL, duration: Double, to destination: URL) async throws {
        let image = try await image(for: url, at: min(1.0, duration / 2), maxPixelSize: CGSize(width: 640, height: 640))
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ShutterError.writerFailed("couldn't create thumbnail file")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ShutterError.writerFailed("couldn't write thumbnail") }
    }

    /// Evenly spaced frames for the editor timeline.
    static func strip(for url: URL, duration: Double, count: Int, height: CGFloat) -> AsyncStream<(Int, CGImage)> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: height * 3, height: height * 2)
                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 0.3, preferredTimescale: 600)
                let step = duration / Double(max(count, 1))
                let times = (0..<count).map { CMTime(seconds: step * (Double($0) + 0.5), preferredTimescale: 600) }
                var index = 0
                for await result in generator.images(for: times) {
                    if Task.isCancelled { break }
                    switch result {
                    case .success(_, let image, _):
                        continuation.yield((index, image))
                    case .failure(let requested, let error):
                        Log.editor.debug("Strip frame at \(requested.seconds) failed: \(error.localizedDescription, privacy: .public)")
                    }
                    index += 1
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Decoded thumbnails kept in memory for the grid; NSCache evicts under memory pressure.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 400
    }

    func cached(_ path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    func load(_ path: String) async -> NSImage? {
        if let hit = cached(path) { return hit }
        let image = await Task.detached(priority: .utility) { NSImage(contentsOfFile: path) }.value
        if let image { cache.setObject(image, forKey: path as NSString) }
        return image
    }

    func evict(_ path: String) {
        cache.removeObject(forKey: path as NSString)
    }
}
