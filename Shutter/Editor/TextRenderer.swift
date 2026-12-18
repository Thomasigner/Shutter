import CoreImage
import CoreText
import Foundation

/// Rasterizes text overlays with Core Text (thread-safe, so it can run inside the video
/// composition's render callback) and caches the result per overlay and frame size.
enum TextRenderer {
    struct Rendered: @unchecked Sendable {
        let image: CGImage
        /// Where the image goes on the canvas, top-left origin, in pixels.
        let frame: CGRect
    }

    private static let cache = Cache()

    static let systemFontName = "SF Pro"

    static func font(name: String, size: CGFloat, bold: Bool) -> CTFont {
        let base: CTFont
        if name == systemFontName {
            base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        } else {
            let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            base = CTFontCreateWithFontDescriptor(desc, size, nil)
        }
        guard bold else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
    }

    static func render(_ overlay: TextOverlay, canvas: CGSize) -> Rendered? {
        let key = Cache.Key(overlay: overlay, width: Int(canvas.width), height: Int(canvas.height))
        if let hit = cache.get(key) { return hit }
        guard let rendered = draw(overlay, canvas: canvas) else { return nil }
        cache.set(key, rendered)
        return rendered
    }

    /// The overlay composited onto a CIImage canvas whose origin is bottom-left.
    static func ciImage(_ overlay: TextOverlay, canvas: CGSize) -> CIImage? {
        guard let r = render(overlay, canvas: canvas) else { return nil }
        let y = canvas.height - r.frame.maxY
        return CIImage(cgImage: r.image).transformed(by: CGAffineTransform(translationX: r.frame.minX, y: y))
    }

    /// Bounding box of the text, normalized to the canvas, for hit-testing in the editor.
    static func normalizedFrame(_ overlay: TextOverlay, canvas: CGSize) -> CGRect? {
        guard canvas.width > 0, canvas.height > 0, let r = render(overlay, canvas: canvas) else { return nil }
        return CGRect(x: r.frame.minX / canvas.width, y: r.frame.minY / canvas.height,
                      width: r.frame.width / canvas.width, height: r.frame.height / canvas.height)
    }

    private static func draw(_ overlay: TextOverlay, canvas: CGSize) -> Rendered? {
        let text = overlay.text.isEmpty ? " " : overlay.text
        let pointSize = max(4, overlay.pixelSize(forHeight: canvas.height))
        let ctFont = font(name: overlay.fontName, size: pointSize, bold: overlay.isBold)

        var alignment: CTTextAlignment = switch overlay.alignment {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
        let paragraph = withUnsafeMutablePointer(to: &alignment) { ptr in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: ptr)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): overlay.color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let maxWidth = canvas.width * 0.92
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: maxWidth, height: .greatestFiniteMagnitude), nil)

        let textSize = CGSize(width: ceil(suggested.width), height: ceil(suggested.height))
        let pad = ceil(pointSize * 0.25)
        let width = Int(textSize.width + pad * 2), height = Int(textSize.height + pad * 2)
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        if overlay.hasShadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -pointSize * 0.04), blur: pointSize * 0.15,
                          color: CGColor(gray: 0, alpha: 0.75))
        }
        let path = CGPath(rect: CGRect(x: pad, y: pad, width: textSize.width, height: textSize.height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        guard let image = ctx.makeImage() else { return nil }

        let center = CGPoint(x: overlay.centerX * canvas.width, y: overlay.centerY * canvas.height)
        let rect = CGRect(x: (center.x - CGFloat(width) / 2).rounded(), y: (center.y - CGFloat(height) / 2).rounded(),
                          width: CGFloat(width), height: CGFloat(height))
        return Rendered(image: image, frame: rect)
    }

    private final class Cache: @unchecked Sendable {
        struct Key: Hashable {
            let overlay: TextOverlay
            let width: Int
            let height: Int
        }

        private let lock = NSLock()
        private var items: [Key: Rendered] = [:]

        func get(_ key: Key) -> Rendered? {
            lock.lock()
            defer { lock.unlock() }
            return items[key]
        }

        func set(_ key: Key, _ value: Rendered) {
            lock.lock()
            if items.count > 64 { items.removeAll() }
            items[key] = value
            lock.unlock()
        }
    }
}
