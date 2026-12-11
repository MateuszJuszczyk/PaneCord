import SwiftUI

enum GIFSearchPreviewLoader {
    static let klipyMediaHosts: Set<String> = ["static.klipy.com", "static1.klipy.com", "static2.klipy.com"]
    private static let mediaHosts = klipyMediaHosts.union(["media.tenor.com", "c.tenor.com", "media.giphy.com"])

    static func allowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        let format = url.pathExtension.lowercased()
        return mediaHosts.contains(host) && ["gif", "webp", "png", "jpeg", "jpg"].contains(format)
    }

    /// Metadata retained for an account favorite. Only `allowed` image URLs enter the downloader.
    static func favoriteSource(_ url: URL) -> Bool {
        guard url.fragment == nil, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        let discordMedia = ["cdn.discordapp.com", "media.discordapp.net", "images-ext-1.discordapp.net", "images-ext-2.discordapp.net"].contains(host)
            && (url.path.hasPrefix("/attachments/") || url.path.hasPrefix("/external/"))
        return (discordMedia || mediaHosts.contains(host))
            && ["gif", "webp", "png", "jpg", "jpeg", "mp4", "webm", "mov"].contains(url.pathExtension.lowercased())
    }

    /// Decoded first frames, so reopening the picker does not download every GIF again.
    /// Bounded by decoded bytes and emptied under memory pressure.
    nonisolated(unsafe) private static let cache: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    nonisolated(unsafe) private static let memoryPressure: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { clear() }
        source.resume()
        return source
    }()

    private static let transport = BoundedMediaDownload()
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var generation = UUID()

    /// One shared configuration, so every preview reuses the same pooled session.
    private static let configuration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        return configuration
    }()

    static func cached(_ url: URL) -> CGImage? { cache.object(forKey: url as NSURL) }

    /// Drops every decoded preview, for logout or backgrounding.
    static func clear() {
        cacheLock.withLock {
            generation = UUID()
            transport.invalidate()
            cache.removeAllObjects()
        }
    }

    static func store(_ frame: CGImage, for url: URL) {
        _ = memoryPressure
        cache.setObject(frame, forKey: url as NSURL, cost: frame.width * frame.height * 4)
    }

    @concurrent static func load(_ url: URL) async -> CGImage? {
        guard allowed(url) else { return nil }
        let owner = cacheLock.withLock { generation }
        if let hit = cached(url) { return hit }
        guard case .data(let data) = await transport.fetch(url, limit: 2 << 20,
                                                      configuration: configuration, allowsURL: allowed),
              !Task.isCancelled else { return nil }
        guard let frame = MediaPipeline.decode(data, maxPixel: 192, animated: false)?.first else { return nil }
        return cacheLock.withLock {
            guard owner == generation, !Task.isCancelled else { return nil }
            store(frame, for: url)
            return frame
        }
    }
}

struct GIFSearchPreview: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let url, MediaPipeline.allowed(url) {
                // Favorites saved from Discord messages live on Discord's CDN: the media pipeline
                // re-signs expired links, asks the proxy for a small still and caches it on disk.
                // Video favorites (Discord's GIFs are often MP4) get the proxy's JPEG poster frame.
                let video = ["mp4", "webm", "mov"].contains(url.pathExtension.lowercased())
                RemoteImage(request: MediaRequest(url: MediaPipeline.resized(url, width: 168, height: 100, format: video ? "jpeg" : "webp"),
                                                  maxPixel: 192, animated: false),
                            placeholder: .clear)
            } else if let image = image ?? url.flatMap(GIFSearchPreviewLoader.cached) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: 84, height: 50)
        .background(.quaternary, in: .rect(cornerRadius: 5))
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, !MediaPipeline.allowed(url), let loaded = await GIFSearchPreviewLoader.load(url), !Task.isCancelled else { return }
            image = loaded
        }
    }
}
