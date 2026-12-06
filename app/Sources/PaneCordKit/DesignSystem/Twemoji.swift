import AppKit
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
        guard let url = Bundle.module.url(forResource: "Twemoji", withExtension: "pack"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 4 else { return nil }
        let length = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard data.count >= 4 + length,
              let index = try? JSONDecoder().decode([String: [Int]].self, from: data.subdata(in: 4..<(4 + length))) else { return nil }
        return Pack(index: index, data: data, base: 4 + length)
    }()

    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        return cache
    }()

    /// Twemoji's file name: lowercase hex code points joined by "-", dropping the emoji
    /// presentation selector (FE0F) unless the sequence is joined with ZWJ.
    static func key(for emoji: String) -> String {
        let scalars = emoji.unicodeScalars
        let joined = scalars.contains { $0.value == 0x200D }
        return scalars.filter { joined || $0.value != 0xFE0F }.map { String($0.value, radix: 16) }.joined(separator: "-")
    }

    static func image(for emoji: String) -> NSImage? {
        guard let pack else { return nil }
        let raw = emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "-")
        for key in [key(for: emoji), raw] {
            if let cached = cache.object(forKey: key as NSString) { return cached }
            guard let entry = pack.index[key], entry.count == 2 else { continue }
            let start = pack.base + entry[0], end = start + entry[1]
            guard end <= pack.data.count, let image = NSImage(data: pack.data.subdata(in: start..<end)) else { continue }
            cache.setObject(image, forKey: key as NSString)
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
        if let image = Twemoji.image(for: emoji) {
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
