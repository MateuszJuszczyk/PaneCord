import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns an animated PNG sticker into an animated GIF, because Discord shows an uploaded
/// GIF inline to everyone while it never animates a linked APNG.
enum AnimatedStickerConverter {
    enum Failure: Error { case download, unreadable, encode }

    /// Fetches the sticker from Discord's media proxy and converts it.
    static let fetchAndConvert: @Sendable (Sticker, Int) async throws -> Data = { sticker, size in
        guard let url = URL(string: "https://media.discordapp.net/stickers/\(sticker.id).png?size=\(size)") else { throw Failure.download }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        guard case .data(let data) = await BoundedMediaDownload.fetch(url, limit: 8 << 20, configuration: configuration) else {
            throw Failure.download
        }
        return try gif(fromAPNG: data, size: size)
    }

    /// Every frame is drawn centred on a `size`×`size` transparent square, keeping the
    /// sticker's aspect ratio and frame delays; the GIF loops forever.
    static func gif(fromAPNG data: Data, size: Int) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unreadable }
        let count = CGImageSourceGetCount(source)
        guard count > 0, size > 0 else { throw Failure.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, count, nil) else {
            throw Failure.encode
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        var written = 0
        for index in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil),
                  let scaled = fit(frame, size: size) else { continue }
            let delay = frameDelay(source, index: index)
            CGImageDestinationAddImage(destination, scaled, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay],
            ] as CFDictionary)
            written += 1
        }
        guard written > 0, CGImageDestinationFinalize(destination) else { throw Failure.encode }
        return output as Data
    }

    /// The APNG delay of one frame. GIF stores hundredths, and players treat anything below
    /// two hundredths as "as fast as possible", so it is clamped there.
    private static func frameDelay(_ source: CGImageSource, index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let png = properties?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let delay = (png?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double) ?? (png?[kCGImagePropertyAPNGDelayTime] as? Double) ?? 0.1
        return max(delay, 0.02)
    }

    private static func fit(_ image: CGImage, size: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = Double(size) / Double(max(image.width, image.height, 1))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (Double(size) - width) / 2, y: (Double(size) - height) / 2, width: width, height: height))
        return context.makeImage()
    }
}
