import AppKit
import ImageIO
import SwiftUI

/// Discord draws Unicode emoji with Twemoji rather than the system font. The artwork ships in
/// one packed resource (see `scripts/build-twemoji-pack.py`), so it needs no network and
/// no host outside Discord's own.
enum Twemoji {
    private struct Pack: Sendable {
        let index: [String: [Int]]
        let data: Data
        let base: Int
    }

    private static let pack: Pack? = {
        guard let url = PaneCordResourceBundle.bundle.url(forResource: "Twemoji", withExtension: "pack"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 4 else { return nil }
        let length = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard data.count >= 4 + length,
              let index = try? JSONDecoder().decode([String: [Int]].self, from: data.subdata(in: 4..<(4 + length))) else { return nil }
        return Pack(index: index, data: data, base: 4 + length)
    }()

    /// Decoded artwork by emoji string and pixel bucket, bounded by bytes.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    nonisolated(unsafe) private static let memoryPressure: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { clearCache() }
        source.resume()
        return source
    }()

    /// Parses the pack index off the main thread, so the first emoji does not wait for it.
    static func prewarm() async {
        await Task.detached(priority: .utility) {
            _ = pack
            _ = memoryPressure
        }.value
    }

    static func clearCache() { cache.removeAllObjects() }

    /// Small emoji decode at 44 px (22 pt on Retina); larger ones at the artwork's native 72.
    static func pixelBucket(for points: CGFloat) -> Int { points * 2 <= 44 ? 44 : 72 }

    /// Twemoji's file name: lowercase hex code points joined by "-", dropping the emoji
    /// presentation selector (FE0F) unless the sequence is joined with ZWJ.
    static func key(for emoji: String) -> String {
        let scalars = emoji.unicodeScalars
        let joined = scalars.contains { $0.value == 0x200D }
        return scalars.filter { joined || $0.value != 0xFE0F }.map { String($0.value, radix: 16) }.joined(separator: "-")
    }

    static func image(for emoji: String, pixels: Int = 44) -> NSImage? {
        let cacheKey = "\(emoji)|\(pixels)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        _ = memoryPressure
        guard let pack else { return nil }
        let raw = emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "-")
        for key in [key(for: emoji), raw] {
            guard let entry = pack.index[key], entry.count == 2 else { continue }
            let start = pack.base + entry[0], end = start + entry[1]
            guard start >= pack.base, end <= pack.data.count,
                  let source = CGImageSourceCreateWithData(pack.data.subdata(in: start..<end) as CFData, nil),
                  let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: pixels,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { continue }
            let image = NSImage(cgImage: frame, size: NSSize(width: CGFloat(frame.width) / 2, height: CGFloat(frame.height) / 2))
            cache.setObject(image, forKey: cacheKey, cost: frame.bytesPerRow * frame.height)
            return image
        }
        return nil
    }
}

/// A Unicode emoji drawn the way Discord draws it, falling back to the system glyph for an
/// emoji newer than the bundled set.
struct EmojiGlyph: View {
    var emoji: String
    var size: CGFloat

    var body: some View {
        if let image = Twemoji.image(for: emoji, pixels: Twemoji.pixelBucket(for: size)) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityLabel(emoji)
        } else {
            Text(emoji).font(.system(size: size * 0.8))
        }
    }
}
