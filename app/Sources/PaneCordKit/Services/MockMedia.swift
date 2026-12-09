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
/// - `panecord-mock://guild/<slug>?hue=&symbol=` (256×256 server icon)
/// - `panecord-mock://avatar/<handle>?hue=&variant=&bot=0|1` (256×256 user avatar)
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
        case "guild":
            data = png(CGSize(width: 256, height: 256)) { ctx, size in
                drawGuildIcon(ctx, size, slug: name, hue: hue, symbol: p["symbol"])
            }
        case "avatar":
            let variant = Int(p["variant"] ?? "") ?? 0
            let isBot = p["bot"] == "1"
            data = png(CGSize(width: 256, height: 256)) { ctx, size in
                drawAvatar(ctx, size, hue: hue, variant: variant, isBot: isBot)
            }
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

    // MARK: Server icons & user avatars

    private static func radialGlow(_ ctx: CGContext, center: CGPoint, radius: CGFloat, inner: CGColor, outer: CGColor) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [inner, outer] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
    }

    private static func drawSymbol(_ ctx: CGContext, in rect: CGRect, name: String, pointSize: CGFloat, weight: NSFont.Weight = .semibold) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let repSize = symbol.size
        let scale = min(rect.width / max(repSize.width, 1), rect.height / max(repSize.height, 1))
        let drawSize = CGSize(width: repSize.width * scale, height: repSize.height * scale)
        let target = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: CGColor(gray: 0, alpha: 0.35))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        symbol.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private static func drawGuildIcon(_ ctx: CGContext, _ size: CGSize, slug: String, hue: CGFloat, symbol: String?) {
        let w = size.width, h = size.height
        switch slug {
        case "panecord":
            // Twilight dawn palette matching the PaneCord hero and app icon.
            gradient(ctx, size, CGColor(srgbRed: 0.16, green: 0.09, blue: 0.35, alpha: 1),
                     CGColor(srgbRed: 0.52, green: 0.15, blue: 0.42, alpha: 1))
            radialGlow(ctx, center: CGPoint(x: w * 0.16, y: h * 0.12), radius: w * 0.72,
                       inner: CGColor(srgbRed: 1.0, green: 0.60, blue: 0.24, alpha: 0.85),
                       outer: CGColor(srgbRed: 1.0, green: 0.60, blue: 0.24, alpha: 0))
            radialGlow(ctx, center: CGPoint(x: w * 0.92, y: h * 0.55), radius: w * 0.65,
                       inner: CGColor(srgbRed: 0.68, green: 0.28, blue: 0.98, alpha: 0.72),
                       outer: CGColor(srgbRed: 0.68, green: 0.28, blue: 0.98, alpha: 0))
            // Soft top-left glass sheen.
            radialGlow(ctx, center: CGPoint(x: w * 0.25, y: h * 0.88), radius: w * 0.65,
                       inner: CGColor(gray: 1, alpha: 0.26), outer: CGColor(gray: 1, alpha: 0))
            // Scaled PaneCord 3-layer mark (flipped to CoreGraphics y-up coordinates).
            ctx.saveGState()
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: w / 1024.0, y: -h / 1024.0)
            ctx.translateBy(x: 512, y: 508)
            ctx.scaleBy(x: 1.12, y: 1.12)
            ctx.translateBy(x: -512, y: -512)
            let rear = CGMutablePath()
            rear.move(to: CGPoint(x: 394, y: 250))
            rear.addLine(to: CGPoint(x: 520, y: 250))
            rear.addQuadCurve(to: CGPoint(x: 532, y: 270), control: CGPoint(x: 545, y: 250))
            rear.addLine(to: CGPoint(x: 476, y: 358))
            rear.addQuadCurve(to: CGPoint(x: 446, y: 375), control: CGPoint(x: 466, y: 375))
            rear.addLine(to: CGPoint(x: 412, y: 375))
            rear.addCurve(to: CGPoint(x: 362, y: 419), control1: CGPoint(x: 383, y: 375), control2: CGPoint(x: 366, y: 390))
            rear.addLine(to: CGPoint(x: 338, y: 601))
            rear.addLine(to: CGPoint(x: 282, y: 735))
            rear.addQuadCurve(to: CGPoint(x: 247, y: 758), control: CGPoint(x: 262, y: 782))
            rear.addQuadCurve(to: CGPoint(x: 240, y: 728), control: CGPoint(x: 241, y: 748))
            rear.addLine(to: CGPoint(x: 213, y: 462))
            rear.addCurve(to: CGPoint(x: 394, y: 250), control1: CGPoint(x: 199, y: 329), control2: CGPoint(x: 264, y: 250))
            rear.closeSubpath()
            ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 18, color: CGColor(srgbRed: 1, green: 0.4, blue: 0.08, alpha: 0.5))
            ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.70, blue: 0.22, alpha: 1))
            ctx.addPath(rear); ctx.fillPath()

            let midTop = CGMutablePath()
            midTop.move(to: CGPoint(x: 476, y: 250))
            midTop.addLine(to: CGPoint(x: 596, y: 250))
            midTop.addQuadCurve(to: CGPoint(x: 636, y: 290), control: CGPoint(x: 636, y: 250))
            midTop.addLine(to: CGPoint(x: 636, y: 335))
            midTop.addQuadCurve(to: CGPoint(x: 596, y: 375), control: CGPoint(x: 636, y: 375))
            midTop.addLine(to: CGPoint(x: 390, y: 375))
            midTop.addQuadCurve(to: CGPoint(x: 372, y: 345), control: CGPoint(x: 350, y: 375))
            midTop.addLine(to: CGPoint(x: 438, y: 268))
            midTop.addQuadCurve(to: CGPoint(x: 476, y: 250), control: CGPoint(x: 452, y: 250))
            midTop.closeSubpath()
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.45, blue: 0.12, alpha: 1))
            ctx.addPath(midTop); ctx.fillPath()

            let midBot = CGMutablePath()
            midBot.move(to: CGPoint(x: 417, y: 531))
            midBot.addLine(to: CGPoint(x: 596, y: 531))
            midBot.addQuadCurve(to: CGPoint(x: 636, y: 571), control: CGPoint(x: 636, y: 531))
            midBot.addLine(to: CGPoint(x: 636, y: 604))
            midBot.addQuadCurve(to: CGPoint(x: 596, y: 644), control: CGPoint(x: 636, y: 644))
            midBot.addLine(to: CGPoint(x: 478, y: 644))
            midBot.addQuadCurve(to: CGPoint(x: 451, y: 654), control: CGPoint(x: 463, y: 644))
            midBot.addLine(to: CGPoint(x: 286, y: 776))
            midBot.addCurve(to: CGPoint(x: 244, y: 756), control1: CGPoint(x: 258, y: 798), control2: CGPoint(x: 236, y: 784))
            midBot.addLine(to: CGPoint(x: 255, y: 724))
            midBot.addCurve(to: CGPoint(x: 286, y: 663), control1: CGPoint(x: 260, y: 702), control2: CGPoint(x: 270, y: 683))
            midBot.addLine(to: CGPoint(x: 374, y: 552))
            midBot.addQuadCurve(to: CGPoint(x: 417, y: 531), control: CGPoint(x: 391, y: 531))
            midBot.closeSubpath()
            ctx.addPath(midBot); ctx.fillPath()

            let front = CGMutablePath()
            front.move(to: CGPoint(x: 694, y: 250))
            front.addCurve(to: CGPoint(x: 820, y: 410), control1: CGPoint(x: 765, y: 250), control2: CGPoint(x: 820, y: 320))
            front.addLine(to: CGPoint(x: 820, y: 484))
            front.addCurve(to: CGPoint(x: 694, y: 644), control1: CGPoint(x: 820, y: 574), control2: CGPoint(x: 765, y: 644))
            front.addQuadCurve(to: CGPoint(x: 658, y: 608), control: CGPoint(x: 658, y: 644))
            front.addLine(to: CGPoint(x: 658, y: 286))
            front.addQuadCurve(to: CGPoint(x: 694, y: 250), control: CGPoint(x: 658, y: 250))
            front.closeSubpath()
            ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 18, color: CGColor(srgbRed: 0.9, green: 0.1, blue: 0.55, alpha: 0.55))
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.25, blue: 0.65, alpha: 1))
            ctx.addPath(front); ctx.fillPath()
            ctx.restoreGState()

        case "synthwave":
            // Retro sunset + horizon grid illustration.
            gradient(ctx, size, CGColor(srgbRed: 0.14, green: 0.05, blue: 0.30, alpha: 1),
                     CGColor(srgbRed: 0.92, green: 0.22, blue: 0.56, alpha: 1))
            radialGlow(ctx, center: CGPoint(x: w * 0.5, y: h * 0.56), radius: w * 0.42,
                       inner: CGColor(srgbRed: 1.0, green: 0.84, blue: 0.28, alpha: 0.98),
                       outer: CGColor(srgbRed: 1.0, green: 0.35, blue: 0.25, alpha: 0))
            ctx.saveGState()
            let sunRect = CGRect(x: w * 0.24, y: h * 0.34, width: w * 0.52, height: h * 0.52)
            ctx.addEllipse(in: sunRect); ctx.clip()
            gradient(ctx, size, CGColor(srgbRed: 1.0, green: 0.86, blue: 0.28, alpha: 1),
                     CGColor(srgbRed: 0.98, green: 0.24, blue: 0.52, alpha: 1))
            ctx.restoreGState()
            // Dark horizon plane + neon magenta grid lines.
            ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.04, blue: 0.20, alpha: 0.94))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.42))
            ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.32, blue: 0.78, alpha: 0.75))
            ctx.setLineWidth(2.2)
            for i in 0..<5 {
                let y = h * (0.42 - pow(CGFloat(i) / 4.5, 1.45) * 0.42)
                ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y))
            }
            for i in -4...4 {
                ctx.move(to: CGPoint(x: w * 0.5 + CGFloat(i) * 16, y: h * 0.42))
                ctx.addLine(to: CGPoint(x: w * 0.5 + CGFloat(i) * 72, y: 0))
            }
            ctx.strokePath()

        default:
            // Rich layered mesh gradient + glossy specular orb + crisp SF Symbol emblem.
            let topColor = color(hue, 0.72, 0.92)
            let bottomColor = color(hue + 0.09, 0.85, 0.42)
            gradient(ctx, size, topColor, bottomColor)
            radialGlow(ctx, center: CGPoint(x: w * 0.18, y: h * 0.86), radius: w * 0.72,
                       inner: color(hue - 0.06, 0.55, 1.0, 0.55),
                       outer: color(hue - 0.06, 0.55, 1.0, 0))
            radialGlow(ctx, center: CGPoint(x: w * 0.86, y: h * 0.16), radius: w * 0.62,
                       inner: color(hue + 0.16, 0.8, 0.95, 0.45),
                       outer: color(hue + 0.16, 0.8, 0.95, 0))
            // Subtle inner glass ring.
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
            ctx.setLineWidth(5)
            ctx.strokeEllipse(in: CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.72))
            let sym = symbol ?? "sparkles"
            drawSymbol(ctx, in: CGRect(x: w * 0.21, y: h * 0.21, width: w * 0.58, height: h * 0.58), name: sym, pointSize: 118, weight: .semibold)
        }
    }

    private static func drawAvatar(_ ctx: CGContext, _ size: CGSize, hue: CGFloat, variant: Int, isBot: Bool) {
        let w = size.width, h = size.height
        if isBot {
            gradient(ctx, size, CGColor(srgbRed: 0.12, green: 0.16, blue: 0.42, alpha: 1),
                     CGColor(srgbRed: 0.42, green: 0.12, blue: 0.58, alpha: 1))
            radialGlow(ctx, center: CGPoint(x: w * 0.25, y: h * 0.82), radius: w * 0.7,
                       inner: CGColor(srgbRed: 0.25, green: 0.82, blue: 1.0, alpha: 0.75),
                       outer: CGColor(srgbRed: 0.25, green: 0.82, blue: 1.0, alpha: 0))
            radialGlow(ctx, center: CGPoint(x: w * 0.82, y: h * 0.22), radius: w * 0.6,
                       inner: CGColor(srgbRed: 1.0, green: 0.35, blue: 0.78, alpha: 0.65),
                       outer: CGColor(srgbRed: 1.0, green: 0.35, blue: 0.78, alpha: 0))
            drawSymbol(ctx, in: CGRect(x: w * 0.2, y: h * 0.2, width: w * 0.6, height: h * 0.6), name: "sparkles", pointSize: 120, weight: .bold)
            return
        }

        switch abs(variant) % 5 {
        case 0:
            // Twilight mountain landscape illustration.
            gradient(ctx, size, color(hue, 0.58, 0.88), color(hue + 0.12, 0.72, 0.32))
            radialGlow(ctx, center: CGPoint(x: w * 0.68, y: h * 0.68), radius: w * 0.42,
                       inner: color(hue - 0.08, 0.25, 1.0, 0.92),
                       outer: color(hue - 0.08, 0.45, 1.0, 0))
            ctx.setFillColor(color(hue - 0.06, 0.18, 1.0, 0.95))
            ctx.fillEllipse(in: CGRect(x: w * 0.56, y: h * 0.56, width: w * 0.24, height: h * 0.24))
            // Distant + foreground mountain ridges.
            for (layer, peakY, alpha) in [(0, 0.52, 0.55), (1, 0.38, 0.88)] {
                ctx.setFillColor(color(hue + 0.08, 0.65, layer == 0 ? 0.34 : 0.18, alpha))
                ctx.move(to: CGPoint(x: 0, y: 0))
                ctx.addLine(to: CGPoint(x: 0, y: h * (peakY - 0.10)))
                ctx.addLine(to: CGPoint(x: w * (layer == 0 ? 0.32 : 0.24), y: h * peakY))
                ctx.addLine(to: CGPoint(x: w * (layer == 0 ? 0.62 : 0.55), y: h * (peakY - 0.14)))
                ctx.addLine(to: CGPoint(x: w * (layer == 0 ? 0.84 : 0.80), y: h * (peakY - 0.02)))
                ctx.addLine(to: CGPoint(x: w, y: h * (peakY - 0.14)))
                ctx.addLine(to: CGPoint(x: w, y: 0))
                ctx.closePath(); ctx.fillPath()
            }

        case 1:
            // Stylized soft-lit character silhouette portrait (classic minimal avatar).
            gradient(ctx, size, color(hue, 0.52, 0.92), color(hue + 0.08, 0.68, 0.52))
            radialGlow(ctx, center: CGPoint(x: w * 0.30, y: h * 0.82), radius: w * 0.72,
                       inner: CGColor(gray: 1, alpha: 0.35), outer: CGColor(gray: 1, alpha: 0))
            ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: CGColor(gray: 0, alpha: 0.22))
            // Shoulders
            ctx.setFillColor(color(hue + 0.04, 0.45, 0.20, 0.92))
            ctx.fillEllipse(in: CGRect(x: w * 0.14, y: -h * 0.16, width: w * 0.72, height: h * 0.56))
            // Head
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.94))
            ctx.fillEllipse(in: CGRect(x: w * 0.30, y: h * 0.44, width: w * 0.40, height: h * 0.40))
            // Hair / beanie accent cap
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x: w * 0.30, y: h * 0.44, width: w * 0.40, height: h * 0.40)); ctx.clip()
            ctx.setFillColor(color(hue + 0.06, 0.58, 0.28, 0.95))
            ctx.fillEllipse(in: CGRect(x: w * 0.22, y: h * 0.68, width: w * 0.58, height: h * 0.28))
            ctx.restoreGState()

        case 2:
            // Luminous aurora / mesh nebula orb with subtle stars.
            gradient(ctx, size, color(hue, 0.78, 0.24), color(hue + 0.14, 0.82, 0.14))
            radialGlow(ctx, center: CGPoint(x: w * 0.26, y: h * 0.74), radius: w * 0.66,
                       inner: color(hue, 0.75, 1.0, 0.95), outer: color(hue, 0.75, 1.0, 0))
            radialGlow(ctx, center: CGPoint(x: w * 0.76, y: h * 0.28), radius: w * 0.62,
                       inner: color(hue + 0.18, 0.78, 1.0, 0.88), outer: color(hue + 0.18, 0.78, 1.0, 0))
            radialGlow(ctx, center: CGPoint(x: w * 0.56, y: h * 0.56), radius: w * 0.38,
                       inner: CGColor(gray: 1, alpha: 0.48), outer: CGColor(gray: 1, alpha: 0))
            // Crisp little stars.
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.88))
            for (sx, sy, sr) in [(0.24, 0.30, 5.0), (0.78, 0.74, 4.5), (0.64, 0.22, 3.5), (0.36, 0.76, 3.5)] {
                ctx.fillEllipse(in: CGRect(x: w * sx - sr, y: h * sy - sr, width: sr * 2, height: sr * 2))
            }

        case 3:
            // Cute stylized cat / mascot avatar (classic Discord vibe).
            gradient(ctx, size, color(hue, 0.45, 0.96), color(hue + 0.10, 0.55, 0.72))
            // Ears
            ctx.setFillColor(color(hue + 0.05, 0.22, 0.98, 0.96))
            for left in [true, false] {
                ctx.move(to: CGPoint(x: left ? w * 0.24 : w * 0.76, y: h * 0.58))
                ctx.addLine(to: CGPoint(x: left ? w * 0.28 : w * 0.72, y: h * 0.84))
                ctx.addLine(to: CGPoint(x: left ? w * 0.45 : w * 0.55, y: h * 0.68))
                ctx.closePath(); ctx.fillPath()
            }
            // Inner ears
            ctx.setFillColor(color(hue + 0.92, 0.45, 0.95, 0.8))
            for left in [true, false] {
                ctx.move(to: CGPoint(x: left ? w * 0.28 : w * 0.72, y: h * 0.63))
                ctx.addLine(to: CGPoint(x: left ? w * 0.30 : w * 0.70, y: h * 0.78))
                ctx.addLine(to: CGPoint(x: left ? w * 0.40 : w * 0.60, y: h * 0.69))
                ctx.closePath(); ctx.fillPath()
            }
            // Head
            ctx.setFillColor(color(hue + 0.05, 0.18, 0.99, 0.98))
            ctx.fillEllipse(in: CGRect(x: w * 0.20, y: h * 0.20, width: w * 0.60, height: h * 0.54))
            // Eyes
            ctx.setFillColor(color(hue, 0.65, 0.20, 0.95))
            ctx.fillEllipse(in: CGRect(x: w * 0.34, y: h * 0.44, width: w * 0.09, height: h * 0.11))
            ctx.fillEllipse(in: CGRect(x: w * 0.57, y: h * 0.44, width: w * 0.09, height: h * 0.11))
            // Eye sparkles
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
            ctx.fillEllipse(in: CGRect(x: w * 0.36, y: h * 0.50, width: w * 0.035, height: h * 0.035))
            ctx.fillEllipse(in: CGRect(x: w * 0.59, y: h * 0.50, width: w * 0.035, height: h * 0.035))
            // Tiny nose
            ctx.setFillColor(color(0.95, 0.55, 0.85, 0.9))
            ctx.fillEllipse(in: CGRect(x: w * 0.475, y: h * 0.38, width: w * 0.05, height: h * 0.035))

        default:
            // Crisp geometric crystal / developer emblem.
            gradient(ctx, size, color(hue, 0.65, 0.88), color(hue + 0.15, 0.80, 0.36))
            radialGlow(ctx, center: CGPoint(x: w * 0.2, y: h * 0.85), radius: w * 0.65,
                       inner: CGColor(gray: 1, alpha: 0.32), outer: CGColor(gray: 1, alpha: 0))
            // Translucent layered diamond facets
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.24))
            ctx.move(to: CGPoint(x: w * 0.5, y: h * 0.82))
            ctx.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            ctx.addLine(to: CGPoint(x: w * 0.5, y: h * 0.18))
            ctx.addLine(to: CGPoint(x: w * 0.20, y: h * 0.50))
            ctx.closePath(); ctx.fillPath()
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.42))
            ctx.move(to: CGPoint(x: w * 0.5, y: h * 0.82))
            ctx.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            ctx.addLine(to: CGPoint(x: w * 0.5, y: h * 0.48))
            ctx.closePath(); ctx.fillPath()
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.65))
            ctx.setLineWidth(3.5)
            ctx.move(to: CGPoint(x: w * 0.5, y: h * 0.82))
            ctx.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            ctx.addLine(to: CGPoint(x: w * 0.5, y: h * 0.18))
            ctx.addLine(to: CGPoint(x: w * 0.20, y: h * 0.50))
            ctx.closePath(); ctx.strokePath()
        }
    }
}
