import CoreGraphics
import Foundation
import ImageIO

/// The frames of an animated WebP, each drawn over the one before it. ImageIO keeps nothing between
/// two frames: for every one it draws all the frames before it again, so the hundredth takes
/// tens of milliseconds and a long GIF falls further behind the longer it plays. Discord's
/// media proxy sends its reduced GIFs in this format.
///
/// Not safe to use from two threads at once.
final class AnimatedWebP {
    private struct Frame {
        /// Its place on the canvas, from the top left.
        var rect: CGRect
        /// Drawn over what is there, instead of replacing it.
        var blends: Bool
        /// Its place is emptied before the next frame.
        var clears: Bool
        /// The frame as a WebP file of its own.
        var file: Data
    }

    /// The longest side a canvas is made for, as in `MediaPipeline.maxImagePixels`.
    private static let maxSide = 4096

    let count: Int
    private let width: Int
    private let height: Int
    private let maxPixel: Int
    private let frames: [Frame]
    private var canvas: CGContext?
    /// The frame the canvas shows.
    private var shown = -1
    /// How many frames were decoded so far, for tests.
    private(set) var decodedFrames = 0

    /// The same frames with a canvas of its own, for another view.
    func copy() -> AnimatedWebP { AnimatedWebP(self) }

    private init(_ other: AnimatedWebP) {
        count = other.count; width = other.width; height = other.height; maxPixel = other.maxPixel; frames = other.frames
    }

    /// Nil when the data is not an animated WebP or is damaged.
    init?(_ data: Data, maxPixel: Int) {
        let bytes = [UInt8](data)
        guard bytes.count > 12, Self.name(bytes, 0) == "RIFF", Self.name(bytes, 8) == "WEBP" else { return nil }
        var size: (width: Int, height: Int)?
        var frames: [Frame] = []
        for chunk in Self.chunks(bytes, 12..<bytes.count) {
            switch chunk.name {
            case "VP8X" where chunk.body.count >= 10:
                size = (Self.number(bytes, chunk.body.lowerBound + 4, 3) + 1, Self.number(bytes, chunk.body.lowerBound + 7, 3) + 1)
            case "ANMF":
                guard let frame = Self.frame(bytes, chunk.body) else { return nil }
                frames.append(frame)
            default: break
            }
        }
        guard let size, frames.count > 1, max(size.width, size.height) <= Self.maxSide else { return nil }
        self.width = size.width
        self.height = size.height
        self.frames = frames
        self.maxPixel = max(1, maxPixel)
        count = frames.count
    }

    /// One frame as it is seen. In order each costs the same; an earlier one starts again from the first.
    func image(at index: Int) -> CGImage? {
        guard frames.indices.contains(index) else { return nil }
        if index < shown { reset() }
        if canvas == nil {
            canvas = Self.context(width, height)
            shown = -1
        }
        guard let canvas else { return nil }
        while shown < index { draw(shown + 1, on: canvas) }
        guard let image = canvas.makeImage() else { return nil }
        guard max(width, height) > maxPixel else { return image }
        let scale = Double(maxPixel) / Double(max(width, height))
        let small = Self.context(max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
        small?.interpolationQuality = .high
        small?.draw(image, in: CGRect(x: 0, y: 0, width: small?.width ?? 0, height: small?.height ?? 0))
        return small?.makeImage()
    }

    /// Lets go of the canvas, until the next frame is asked for.
    func reset() {
        canvas = nil
        shown = -1
    }

    private func draw(_ index: Int, on canvas: CGContext) {
        if index > 0, frames[index - 1].clears { canvas.clear(flipped(frames[index - 1].rect)) }
        let frame = frames[index]
        decodedFrames += 1
        if let source = CGImageSourceCreateWithData(frame.file as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            canvas.setBlendMode(frame.blends ? .normal : .copy)
            canvas.draw(image, in: flipped(frame.rect))
        }
        shown = index
    }

    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: File

    private static func name(_ bytes: [UInt8], _ offset: Int) -> String { String(decoding: bytes[offset..<offset + 4], as: UTF8.self) }

    /// A little-endian number of `length` bytes.
    private static func number(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
    }

    /// The chunks of a file or a frame. A chunk that claims more than is there ends the list.
    private static func chunks(_ bytes: [UInt8], _ range: Range<Int>) -> [(name: String, body: Range<Int>, whole: Range<Int>)] {
        var result: [(String, Range<Int>, Range<Int>)] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            let length = number(bytes, offset + 4, 4), start = offset + 8
            guard length <= range.upperBound - start else { break }
            // An odd chunk is followed by a byte that is not counted.
            let end = min(range.upperBound, start + length + length % 2)
            result.append((name(bytes, offset), start..<start + length, offset..<end))
            offset = end
        }
        return result
    }

    private static func frame(_ bytes: [UInt8], _ body: Range<Int>) -> Frame? {
        guard body.count > 16 else { return nil }
        let start = body.lowerBound
        let width = number(bytes, start + 6, 3) + 1, height = number(bytes, start + 9, 3) + 1
        let rect = CGRect(x: number(bytes, start, 3) * 2, y: number(bytes, start + 3, 3) * 2, width: width, height: height)
        let parts = chunks(bytes, start + 16..<body.upperBound).filter { ["ALPH", "VP8 ", "VP8L"].contains($0.name) }
        guard parts.last.map({ $0.name != "ALPH" }) == true else { return nil }
        var content = Data("WEBP".utf8)
        if parts.contains(where: { $0.name == "ALPH" }) {
            // Separate transparency needs the header that announces it.
            content += Data("VP8X".utf8) + little(10, 4) + [0x10, 0, 0, 0] + little(width - 1, 3) + little(height - 1, 3)
        }
        for part in parts { content += bytes[part.whole] }
        return Frame(rect: rect, blends: bytes[start + 15] & 2 == 0, clears: bytes[start + 15] & 1 != 0,
                     file: Data("RIFF".utf8) + little(content.count, 4) + content)
    }

    private static func little(_ value: Int, _ length: Int) -> Data {
        Data((0..<length).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }
}
