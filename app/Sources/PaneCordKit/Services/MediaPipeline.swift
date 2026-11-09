import SwiftUI
import ImageIO

/// Memory-only Discord media loader. Image decoding runs away from the UI executor.
final class MediaPipeline: @unchecked Sendable {
    static let shared = MediaPipeline()
    private let cache = NSCache<NSString, NSImage>()
    private let session: URLSession
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    init(session injectedSession: URLSession? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = injectedSession ?? URLSession(configuration: config, delegate: MediaRedirectPolicy(), delegateQueue: nil)
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 256
    }

    static func allowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && ["cdn.discordapp.com", "media.discordapp.net"].contains(url.host?.lowercased() ?? "") && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    func image(for url: URL, pixels: Int) async -> NSImage? {
        guard Self.allowed(url), !Task.isCancelled else { return nil }
        let pixels = min(512, max(16, pixels))
        let key = "\(url.absoluteString)|\(pixels)" as NSString
        if let image = cache.object(forKey: key) { return image }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), let finalURL = http.url, Self.allowed(finalURL),
                  response.expectedContentLength <= 8 * 1024 * 1024 else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, data.count < 8 * 1024 * 1024 else { return nil }
                data.append(byte)
            }
            let imageData = data
            let image: NSImage? = await withCheckedContinuation { continuation in
                queue.addOperation {
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
                    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continuation.resume(returning: nil); return }
                    continuation.resume(returning: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                }
            }
            guard !Task.isCancelled, let image else { return nil }
            cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
            return image
        } catch { return nil }
    }
}

private final class MediaRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { MediaPipeline.allowed($0) } == true ? request : nil)
    }
}

struct MediaImage: View {
    let url: URL?
    let size: CGFloat
    let initials: String
    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.7)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(initials).font(.system(size: size * 0.36, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .task(id: "\(url?.absoluteString ?? "")|\(size)|\(scale)") {
            image = nil
            guard let url else { return }
            image = await MediaPipeline.shared.image(for: url, pixels: Int(size * scale))
        }
    }
}
