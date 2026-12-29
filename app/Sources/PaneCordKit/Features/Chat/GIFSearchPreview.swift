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

    /// GIFs with their first frame decoded, so reopening the picker does not download every one
    /// again. The other frames are decoded as they play. Bounded by the bytes held and emptied
    /// under memory pressure.
    nonisolated(unsafe) private static let cache: NSCache<NSURL, DecodedImage> = {
        let cache = NSCache<NSURL, DecodedImage>()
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

    static func cached(_ url: URL) -> DecodedImage? { cache.object(forKey: url as NSURL) }

    /// Drops every decoded preview, for logout or backgrounding.
    static func clear() {
        cacheLock.withLock {
            generation = UUID()
            transport.invalidate()
            cache.removeAllObjects()
        }
    }

    static func store(_ image: DecodedImage, for url: URL) {
        _ = memoryPressure
        cache.setObject(image, forKey: url as NSURL, cost: image.cost)
    }

    @concurrent static func load(_ url: URL) async -> DecodedImage? {
        guard allowed(url) else { return nil }
        let owner = cacheLock.withLock { generation }
        if let hit = cached(url) { return hit }
        guard case .data(let data) = await transport.fetch(url, limit: 2 << 20,
                                                      configuration: configuration, allowsURL: allowed),
              !Task.isCancelled else { return nil }
        guard let image = MediaPipeline.decode(data, maxPixel: 448, animated: true, keptBytes: 0) else { return nil }
        return cacheLock.withLock {
            guard owner == generation, !Task.isCancelled else { return nil }
            store(image, for: url)
            return image
        }
    }
}

/// Whose turn it is to play among the video GIFs of the picker. Each needs a player and one of
/// the app's few playback files, so only some play at the same time and the others wait.
@MainActor @Observable final class GIFTurns {
    static let limit = 3
    private(set) var playing: [String] = []
    private var waiting: [String] = []

    func enter(_ id: String) {
        guard !playing.contains(id), !waiting.contains(id) else { return }
        waiting.append(id)
        advance()
    }

    /// It has played, or is no longer shown.
    func leave(_ id: String) {
        waiting.removeAll { $0 == id }
        guard playing.contains(id) else { return }
        playing.removeAll { $0 == id }
        advance()
    }

    private func advance() {
        while playing.count < Self.limit, !waiting.isEmpty { playing.append(waiting.removeFirst()) }
    }
}

/// A GIF of the picker, filling its frame. It plays once, and then while the pointer is over it.
/// Without a picture it shows the GIF's name instead.
struct GIFPreview: View {
    let favorite: FavoriteGIF
    let url: URL?
    let size: CGSize
    var plays = true
    var isHovered = false
    let turns: GIFTurns
    @State private var loaded: DecodedImage?
    @State private var failed = false
    @State private var showsVideo = false

    private var isVideo: Bool { url.map { ["mp4", "webm", "mov"].contains($0.pathExtension.lowercased()) } ?? false }

    /// Favorites saved from Discord messages live on Discord's CDN: the media pipeline re-signs
    /// expired links, asks the proxy for a small copy and caches it on disk. Of a video favorite
    /// (Discord's GIFs are often MP4) it gets the proxy's JPEG poster frame.
    private var request: MediaRequest? {
        guard let url, MediaPipeline.allowed(url) else { return nil }
        let width = Int(size.width * mediaScale), height = Int(size.height * mediaScale), moves = plays && !isVideo
        return MediaRequest(url: MediaPipeline.resized(url, width: width, height: height, format: isVideo ? "jpeg" : "webp", animated: moves),
                            maxPixel: max(width, height), animated: moves)
    }

    var body: some View {
        let image = loaded ?? request.flatMap(MediaPipeline.shared.cached) ?? url.flatMap(GIFSearchPreviewLoader.cached)
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                if plays { MediaLayer(image: image, playsOnce: true) }
                else { Image(decorative: image.first, scale: 1).resizable().scaledToFill() }
            } else if url == nil || failed {
                VStack(alignment: .leading, spacing: 2) {
                    Text(favorite.name).font(.callout.weight(.medium)).lineLimit(2)
                    Text(favorite.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            if showsVideo, let url {
                LoopingVideo(url: url, onFailure: endVideo, onFinish: endVideo)
            }
        }
        .frame(maxWidth: .infinity).frame(height: size.height)
        .clipped()
        .accessibilityHidden(true)
        .task(id: url) {
            loaded = nil
            failed = false
            guard let url else { return }
            let result = if let request { await MediaPipeline.shared.image(request) } else { await GIFSearchPreviewLoader.load(url) }
            guard !Task.isCancelled else { return }
            loaded = result
            failed = result == nil
        }
        .onAppear { if playsVideo { turns.enter(favorite.id) } }
        .onDisappear {
            loaded = nil
            endVideo()
        }
        .onChange(of: playsVideo && (isHovered || turns.playing.contains(favorite.id)), initial: true) { _, starts in
            if starts { showsVideo = true }
        }
    }

    private var playsVideo: Bool { plays && isVideo && url.map(MediaPipeline.allowed) == true }

    private func endVideo() {
        showsVideo = false
        turns.leave(favorite.id)
    }
}

/// GIFs in columns, each at its own shape. The next one goes where there is most room.
struct GIFGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let shape: (Item) -> CGSize?
    @ViewBuilder let cell: (Item, CGSize) -> Cell

    var body: some View {
        let sizes = items.map { GIFGridLayout.size(shape($0)) }
        ScrollView {
            HStack(alignment: .top, spacing: GIFGridLayout.spacing) {
                ForEach(Array(GIFGridLayout.columns(sizes.map(\.height)).enumerated()), id: \.offset) { _, column in
                    LazyVStack(spacing: GIFGridLayout.spacing) {
                        ForEach(column.map { (item: items[$0], size: sizes[$0]) }, id: \.item.id) { cell($0.item, $0.size) }
                    }
                }
            }
        }
        .contentMargins(.bottom, 12, for: .scrollContent)
    }
}

enum GIFGridLayout {
    static let width: CGFloat = 204
    static let spacing: CGFloat = 8

    /// The size of a GIF in its column. One without a picture has room for its name.
    static func size(_ natural: CGSize?) -> CGSize {
        guard let natural else { return CGSize(width: width, height: 72) }
        guard natural.width > 0, natural.height > 0 else { return CGSize(width: width, height: 150) }
        return CGSize(width: width, height: min(300, max(80, (width * natural.height / natural.width).rounded())))
    }

    static func columns(_ heights: [CGFloat], count: Int = 2) -> [[Int]] {
        var columns = [[Int]](repeating: [], count: count)
        var filled = [CGFloat](repeating: 0, count: count)
        for (index, height) in heights.enumerated() {
            let shortest = filled.indices.min { filled[$0] < filled[$1] } ?? 0
            columns[shortest].append(index)
            filled[shortest] += height + spacing
        }
        return columns
    }
}
