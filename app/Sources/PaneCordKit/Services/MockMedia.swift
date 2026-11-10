import AVFoundation
import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Procedurally generated placeholder media for mock mode (`panecord-mock://…`). Nothing is
/// downloaded and no real user content is involved.
///
/// - `panecord-mock://image/<name>?w=&h=&hue=&style=landscape|abstract|grid`
/// - `panecord-mock://gif/<name>?w=&h=&hue=` (animated GIF)
/// - `panecord-mock://emoji/<name>?hue=&animated=1`
/// - `panecord-mock://sticker/<name>?hue=&animated=1`
/// - `panecord-mock://video/<name>?w=&h=&hue=` (MP4 via `videoFile(for:)`; `data(for:)` returns its poster)
enum MockMedia {
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSData>()
    private static let videoLock = NSLock()
    nonisolated(unsafe) private static var videos: [String: URL] = [:]

    static func url(_ kind: String, _ name: String, _ params: [String: String] = [:]) -> URL {
        var c = URLComponents()
        c.scheme = MediaPipeline.mockScheme
        c.host = kind
        c.path = "/" + name
        c.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url!
    }

    static func data(for url: URL) -> Data? {
        let key = url.absoluteString as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        let p = params(url)
        let w = Int(p["w"] ?? "") ?? 800, h = Int(p["h"] ?? "") ?? 600
        let hue = CGFloat(Double(p["hue"] ?? "") ?? 0.6)
        let name = url.lastPathComponent
        let data: Data?
        switch url.host {
        case "image", "video": data = png(scaledSize(w, h, max: 1600)) { ctx, size in drawScene(ctx, size, hue: hue, style: p["style"] ?? "landscape") }
        case "gif": data = gif(scaledSize(w, h, max: 480), frames: 24, delay: 0.06) { ctx, size, t in drawBounce(ctx, size, hue: hue, t: t) }
        case "emoji":
            data = p["animated"] == "1"
                ? gif(CGSize(width: 96, height: 96), frames: 16, delay: 0.07) { ctx, size, t in drawEmoji(ctx, size, hue: hue, letter: name, t: t) }
                : png(CGSize(width: 96, height: 96)) { ctx, size in drawEmoji(ctx, size, hue: hue, letter: name, t: 0) }
        case "sticker":
            data = p["animated"] == "1"
                ? gif(CGSize(width: 320, height: 320), frames: 20, delay: 0.06) { ctx, size, t in drawSticker(ctx, size, hue: hue, t: t) }
                : png(CGSize(width: 320, height: 320)) { ctx, size in drawSticker(ctx, size, hue: hue, t: 0) }
        default: data = nil
        }
        if let data { cache.setObject(data as NSData, forKey: key) }
        return data
    }

    /// Writes (once) a short looping MP4 for `panecord-mock://video/…`.
    static func videoFile(for url: URL) async -> URL? {
        let key = url.absoluteString
        if let existing = videoLock.withLock({ videos[key] }), FileManager.default.fileExists(atPath: existing.path) { return existing }
        let p = params(url)
        let hue = CGFloat(Double(p["hue"] ?? "") ?? 0.55)
        let size = scaledSize(Int(p["w"] ?? "") ?? 640, Int(p["h"] ?? "") ?? 360, max: 640)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PaneCordMockMedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(abs(key.hashValue)).mp4")
        try? FileManager.default.removeItem(at: file)
        guard await writeVideo(to: file, size: size, hue: hue) else { return nil }
        videoLock.withLock { videos[key] = file }
        return file
    }

    // MARK: Encoding

    private static func params(_ url: URL) -> [String: String] {
        Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }
    private static func scaledSize(_ w: Int, _ h: Int, max limit: Int) -> CGSize {
        let scale = min(1, Double(limit) / Double(max(w, h, 1)))
        return CGSize(width: max(8, (Double(w) * scale).rounded()), height: max(8, (Double(h) * scale).rounded()))
    }
    private static func context(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    private static func png(_ size: CGSize, draw: (CGContext, CGSize) -> Void) -> Data? {
        guard let ctx = context(size) else { return nil }
        draw(ctx, size)
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
    private static func gif(_ size: CGSize, frames: Int, delay: Double, draw: (CGContext, CGSize, Double) -> Void) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil) else { return nil }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<frames {
            guard let ctx = context(size) else { return nil }
            draw(ctx, size, Double(i) / Double(frames))
            guard let image = ctx.makeImage() else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
    private static func writeVideo(to file: URL, size: CGSize, hue: CGFloat) async -> Bool {
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return false }
        let w = Int(size.width) / 2 * 2, h = Int(size.height) / 2 * 2
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let frames = 72
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { return false }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { return false }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                drawBounce(ctx, CGSize(width: w, height: h), hue: hue, t: Double(i) / Double(frames))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 24))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }

    // MARK: Drawing

    private static func color(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        NSColor(hue: h.truncatingRemainder(dividingBy: 1), saturation: s, brightness: b, alpha: a).cgColor
    }
    private static func gradient(_ ctx: CGContext, _ size: CGSize, _ top: CGColor, _ bottom: CGColor) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [bottom, top] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
    }
    private static func drawScene(_ ctx: CGContext, _ size: CGSize, hue: CGFloat, style: String) {
        let w = size.width, h = size.height
        switch style {
        case "abstract":
            gradient(ctx, size, color(hue, 0.55, 0.95), color(hue + 0.15, 0.7, 0.55))
            for i in 0..<7 {
                let r = CGFloat(i + 2) * min(w, h) * 0.09
                ctx.setFillColor(color(hue + CGFloat(i) * 0.07, 0.5, 1, 0.22))
                ctx.fillEllipse(in: CGRect(x: w * (0.15 + 0.12 * CGFloat(i)) - r / 2, y: h * (0.25 + 0.08 * CGFloat(i % 3)) - r / 2, width: r, height: r))
            }
        case "grid":
            gradient(ctx, size, color(hue, 0.25, 0.97), color(hue, 0.35, 0.85))
            ctx.setStrokeColor(color(hue, 0.5, 0.6, 0.35)); ctx.setLineWidth(max(1, w / 400))
            for x in stride(from: 0, through: w, by: w / 12) { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)) }
            for y in stride(from: 0, through: h, by: h / 8) { ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y)) }
            ctx.strokePath()
            ctx.setFillColor(color(hue + 0.5, 0.6, 0.9))
            ctx.fill(CGRect(x: w * 0.2, y: h * 0.3, width: w * 0.35, height: h * 0.4))
            ctx.setFillColor(color(hue + 0.1, 0.6, 0.8))
            ctx.fillEllipse(in: CGRect(x: w * 0.55, y: h * 0.35, width: h * 0.35, height: h * 0.35))
        default: // landscape
            gradient(ctx, size, color(hue, 0.45, 0.98), color(hue + 0.08, 0.3, 1))
            ctx.setFillColor(color(0.12, 0.5, 1, 0.95))
            let sun = min(w, h) * 0.16
            ctx.fillEllipse(in: CGRect(x: w * 0.68, y: h * 0.58, width: sun, height: sun))
            for (layer, base) in [(0, 0.48), (1, 0.34), (2, 0.2)] {
                ctx.setFillColor(color(hue + 0.35, 0.35 + 0.12 * CGFloat(layer), 0.62 - 0.17 * CGFloat(layer)))
                ctx.move(to: CGPoint(x: 0, y: 0))
                let peaks = 5 + layer
                for i in 0...peaks * 2 {
                    let x = w * CGFloat(i) / CGFloat(peaks * 2)
                    let y = h * (CGFloat(base) + (i % 2 == 0 ? 0 : 0.12 + 0.05 * CGFloat((i * 7 + layer) % 3)))
                    ctx.addLine(to: CGPoint(x: x, y: y))
                }
                ctx.addLine(to: CGPoint(x: w, y: 0)); ctx.closePath(); ctx.fillPath()
            }
        }
    }
    private static func drawBounce(_ ctx: CGContext, _ size: CGSize, hue: CGFloat, t: Double) {
        let w = size.width, h = size.height
        gradient(ctx, size, color(hue + CGFloat(t) * 0.1, 0.5, 0.95), color(hue + 0.2, 0.6, 0.6))
        for i in 0..<3 {
            let phase = t * 2 * .pi + Double(i) * 0.9
            let r = min(w, h) * 0.16
            let x = w * (0.3 + 0.2 * CGFloat(i)) - r / 2
            let y = h * 0.25 + CGFloat(abs(sin(phase))) * h * 0.4
            ctx.setFillColor(color(hue + 0.5 + CGFloat(i) * 0.08, 0.55, 1))
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
        }
    }
    private static func drawEmoji(_ ctx: CGContext, _ size: CGSize, hue: CGFloat, letter: String, t: Double) {
        let s = size.width
        let bounce = CGFloat(sin(t * 2 * .pi)) * s * 0.06
        ctx.setFillColor(color(hue, 0.6, 0.95))
        ctx.fillEllipse(in: CGRect(x: s * 0.08, y: s * 0.08 + bounce, width: s * 0.84, height: s * 0.84))
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
        ctx.fillEllipse(in: CGRect(x: s * 0.3, y: s * 0.52 + bounce, width: s * 0.12, height: s * 0.16))
        ctx.fillEllipse(in: CGRect(x: s * 0.58, y: s * 0.52 + bounce, width: s * 0.12, height: s * 0.16))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95)); ctx.setLineWidth(s * 0.06); ctx.setLineCap(.round)
        ctx.addArc(center: CGPoint(x: s * 0.5, y: s * 0.42 + bounce), radius: s * 0.18, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
        ctx.strokePath()
    }
    private static func drawSticker(_ ctx: CGContext, _ size: CGSize, hue: CGFloat, t: Double) {
        let s = size.width
        let wobble = CGFloat(sin(t * 2 * .pi)) * 0.08
        ctx.saveGState()
        ctx.translateBy(x: s / 2, y: s / 2); ctx.rotate(by: wobble); ctx.translateBy(x: -s / 2, y: -s / 2)
        let rect = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: -s * 0.03, dy: -s * 0.03), cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)); ctx.fillPath()
        ctx.setFillColor(color(hue, 0.6, 0.95))
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.2, cornerHeight: s * 0.2, transform: nil)); ctx.fillPath()
        drawEmoji(ctx, size, hue: hue + 0.1, letter: "", t: t)
        ctx.restoreGState()
    }
}
