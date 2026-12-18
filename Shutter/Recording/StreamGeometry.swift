import CoreGraphics

enum StreamGeometry {
    static let maxLongSide = 3840

    /// Output size for a source of `pixelSize`: the short side is brought down to `shortSide`
    /// (never upscaled), aspect ratio kept, both dimensions even as the encoders require.
    static func outputSize(for pixelSize: CGSize, shortSide: Int) -> (width: Int, height: Int) {
        let w = max(pixelSize.width, 2), h = max(pixelSize.height, 2)
        var scale = min(1, Double(shortSide) / min(w, h))
        if max(w, h) * scale > Double(maxLongSide) {
            scale = Double(maxLongSide) / max(w, h)
        }
        return (even(w * scale), even(h * scale))
    }

    private static func even(_ v: Double) -> Int {
        max(2, Int(v.rounded()) & ~1)
    }
}
