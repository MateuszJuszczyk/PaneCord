import AppKit
import CryptoKit
import ImageIO
import IOSurface
import os

/// Reservations follow decoded objects, including objects retained outside NSCache.
final class AnimationFrameBudget: @unchecked Sendable {
    static let shared = AnimationFrameBudget(limit: 64 << 20)
    let limit: Int
    private let lock = NSLock()
    private var used = 0
    var usedBytes: Int { lock.withLock { used } }
    init(limit: Int) { self.limit = max(0, limit) }
    func reserve(_ bytes: Int) -> Lease? {
        lock.withLock {
            guard bytes >= 0, bytes <= limit - used else { return nil }
            used += bytes
            return Lease(budget: self, bytes: bytes)
        }
    }
    final class Lease: @unchecked Sendable {
        private let budget: AnimationFrameBudget
        private let bytes: Int
        fileprivate init(budget: AnimationFrameBudget, bytes: Int) { self.budget = budget; self.bytes = bytes }
        deinit { budget.lock.withLock { budget.used -= bytes } }
    }
}

/// A Bool readable without a lock (relaxed is enough: the cache it guards is thread-safe).
final class AtomicFlag: @unchecked Sendable {
    private let storage = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    init(_ value: Bool = false) { storage.initialize(to: value); lock.initialize(to: os_unfair_lock()) }
    deinit { storage.deallocate(); lock.deallocate() }
    func load() -> Bool { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return storage.pointee }
    func store(_ value: Bool) { os_unfair_lock_lock(lock); storage.pointee = value; os_unfair_lock_unlock(lock) }
}

private actor MediaDownloadSlots {
    private var active = 0
    private let limit: Int
    private var waiting: [(UUID, CheckedContinuation<Bool, Never>)] = []
    init(limit: Int) { self.limit = max(1, limit) }
    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < limit { active += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                waiting.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }
    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0 == id }) else { return }
        waiting.remove(at: index).1.resume(returning: false)
    }
    func release() {
        precondition(active > 0)
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().1.resume(returning: true) }
    }
}

/// The frames of a longer animation, drawn one at a time while it is on screen. It costs the
/// encoded file and the frame being shown, where keeping every decoded frame takes tens of
/// megabytes for one GIF.
final class AnimationStream: @unchecked Sendable {
    struct Drawer {
        let draw: (Int) -> CGImage?
        /// Lets go of what drawing the next frame would need.
        var pause: () -> Void = {}
    }
    let delays: [Double]
    let encodedBytes: Int
    private let makeDrawer: () -> Drawer
    /// Only used on the queue.
    private lazy var drawer = makeDrawer()
    private let queue = DispatchQueue(label: "PaneCord.media.animation", qos: .userInitiated)

    init(delays: [Double], encodedBytes: Int, drawer: @escaping () -> Drawer) {
        self.delays = delays; self.encodedBytes = encodedBytes; makeDrawer = drawer
    }

    /// For one view. Two that show the same GIF are not at the same frame, and each keeps what it
    /// needs for its next one.
    func copy() -> AnimationStream { AnimationStream(delays: delays, encodedBytes: encodedBytes, drawer: makeDrawer) }

    /// No frame is needed for now.
    func rest() { queue.async { self.drawer.pause() } }

    /// Draws off the main thread.
    func frame(_ index: Int) async -> CGImage? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.drawer.draw(index)) }
        }
    }
}

/// A picture in memory that a layer shows as it is. Core Animation makes a copy of a `CGImage` it
/// shows and keeps it as long as the image, so every picture took its size twice.
struct SharedPicture: @unchecked Sendable {
    let surface: IOSurface
    /// The same memory as an image, for everything that is not a layer.
    let image: CGImage

    /// Nil for a picture that cannot be drawn into such memory.
    init?(_ picture: CGImage) {
        guard let space = picture.colorSpace.flatMap({ $0.model == .rgb && $0.supportsOutput ? $0 : nil }) ?? CGColorSpace(name: CGColorSpace.sRGB),
              let surface = IOSurface(properties: [.width: picture.width, .height: picture.height, .bytesPerElement: 4,
                                                   .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
        // The class and the reference are the same object, but Swift 6.3 does not convert between them.
        if let colors = space.copyPropertyList() { IOSurfaceSetValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace, colors) }
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        surface.lock(options: [], seed: nil)
        let context = CGContext(data: surface.baseAddress, width: surface.width, height: surface.height, bitsPerComponent: 8,
                                bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: layout.rawValue)
        context?.setBlendMode(.copy)
        context?.draw(picture, in: CGRect(x: 0, y: 0, width: surface.width, height: surface.height))
        surface.unlock(options: [], seed: nil)
        // The image holds the surface, and locks it while its pixels are read.
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: { info in
            guard let info else { return nil }
            let surface = Unmanaged<IOSurface>.fromOpaque(info).takeUnretainedValue()
            surface.lock(options: .readOnly, seed: nil)
            return UnsafeRawPointer(surface.baseAddress)
        }, releaseBytePointer: { info, _ in
            if let info { Unmanaged<IOSurface>.fromOpaque(info).takeUnretainedValue().unlock(options: .readOnly, seed: nil) }
        }, getBytesAtPosition: nil, releaseInfo: { info in
            if let info { Unmanaged<IOSurface>.fromOpaque(info).release() }
        })
        let info = Unmanaged.passRetained(surface)
        guard context != nil else { info.release(); return nil }
        guard let provider = CGDataProvider(directInfo: info.toOpaque(), size: off_t(surface.bytesPerRow * surface.height), callbacks: &callbacks) else {
            info.release()
            return nil
        }
        guard let image = CGImage(width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow,
                                  space: space, bitmapInfo: layout, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        self.surface = surface
        self.image = image
    }
}

/// A decoded, display-ready image: one frame (static), several with per-frame delays, or the
/// first frame of an animation that is drawn while it plays.
/// Frames are already downsampled and decoded, so the main thread only hands them to a layer.
final class DecodedImage: @unchecked Sendable {
    let frames: [CGImage]
    /// The frames for a layer: surfaces, or the images themselves when there are none.
    let contents: [Any]
    let delays: [Double]
    let stream: AnimationStream?
    private let frameLeases: [AnimationFrameBudget.Lease]
    /// What the image takes in memory once it is shown.
    let cost: Int
    var isAnimated: Bool { frames.count > 1 || stream != nil }
    var first: CGImage { frames[0] }
    var duration: Double { delays.reduce(0, +) }
    var pixelSize: CGSize { CGSize(width: first.width, height: first.height) }
    init(frames: [CGImage], delays: [Double], stream: AnimationStream? = nil, leases: [AnimationFrameBudget.Lease] = []) {
        let shared = frames.compactMap(SharedPicture.init)
        let isShared = shared.count == frames.count
        self.frames = isShared ? shared.map(\.image) : frames
        contents = isShared ? shared.map(\.surface) : frames
        cost = self.frames.reduce(stream?.encodedBytes ?? 0) { $0 + $1.bytesPerRow * $1.height * (isShared ? 1 : 2) }
        self.delays = delays; self.stream = stream; self.frameLeases = leases
    }
}

/// What to load: URL, longest-edge pixel budget, and whether animation should be kept.
/// `key` and `expiry` are computed once here, so render-time cache lookups never parse URLs.
struct MediaRequest: Hashable, Sendable {
    let url: URL
    /// Bucketed, so one avatar shown at several sizes shares a single decoded entry.
    let maxPixel: Int
    let animated: Bool
    let key: String
    let expiry: Date?

    init(url: URL, maxPixel: Int, animated: Bool) {
        self.url = url
        self.maxPixel = Self.bucket(maxPixel)
        self.animated = animated
        key = "\(MediaPipeline.cacheIdentity(url))|\(self.maxPixel)|\(animated ? 1 : 0)"
        expiry = MediaPipeline.expiry(url)
    }

    /// Small sizes snap up to 64/96/128/256/512; larger ones round up to a multiple of 128.
    static func bucket(_ pixels: Int) -> Int {
        for step in [64, 96, 128, 256, 512] where pixels <= step { return step }
        return (pixels + 127) / 128 * 128
    }

    static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.url == b.url }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

private final class MediaDiskCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Internal synchronous backend seam; every call is confined to the serial disk queue.
protocol MediaDiskStore: Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ data: Data)
    func purge()
    /// Brings the store back under its size limit, after the limit changed.
    func trim()
}

extension MediaDiskStore {
    func trim() {}
}

/// Owns a private playback file independently of the evictable disk cache.
final class MediaFileLease: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var cleanup: (@Sendable () -> Void)?

    init(url: URL, cleanup: @escaping @Sendable () -> Void) {
        self.url = url
        self.cleanup = cleanup
    }

    func release() {
        let action = lock.withLock { let action = cleanup; cleanup = nil; return action }
        action?()
    }

    deinit { release() }
}

/// Discord media loader: HTTPS allowlist (also re-checked on redirects), media-proxy resizing,
/// coalesced loads, ImageIO downsampling off the main thread, memory + small disk cache and
/// transparent re-signing of expired attachment URLs.
final class MediaPipeline: @unchecked Sendable {
    static let shared = MediaPipeline()
    /// Set while the app runs on mock data: `panecord-mock://` URLs are rendered locally.
    nonisolated(unsafe) static var mockSchemeEnabled = false
    static let mockScheme = "panecord-mock"
    /// Images picked for local cosmetics: `panecord-local-cosmetic://<file name>`, read only from
    /// the folder `LocalCosmeticsStore` copies them into.
    static let localCosmeticScheme = "panecord-local-cosmetic"
    /// Media that is on this Mac, so it needs no signed-in account.
    private static func isLocal(_ url: URL) -> Bool { url.scheme == mockScheme || url.scheme == localCosmeticScheme }

    private let memory = NSCache<NSString, DecodedImage>()
    private var memoryPressure: DispatchSourceMemoryPressure?
    private let sessionConfiguration: URLSessionConfiguration
    private let decodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let lock = NSLock()
    private struct ImageLoad {
        let id: UUID
        let task: Task<DecodedImage?, Never>
        var consumers: Set<UUID>
    }
    private var inFlight: [String: ImageLoad] = [:]
    private let downloadSlots: MediaDownloadSlots
    private var refresher: (@Sendable ([URL]) async -> [URL: URL])?
    /// Fresh signatures by attachment path, learned from refresh-urls.
    private var signatures: [String: [URLQueryItem]] = [:]
    private var batcher = RefreshBatcher()
    private var disk: (any MediaDiskStore)?
    private var persistentNamespace = false
    /// The validated namespace the running account's disk cache lives under, if any.
    private var activeNamespace: String?
    private let diskFactory: @Sendable (URL) -> any MediaDiskStore
    private let diskQueue = DispatchQueue(label: "app.panecord.media-disk", qos: .utility)
    private let diskOperation: (@Sendable (String) -> Void)?
    private let diskRoot: URL?
    private var generation = UUID()
    private var active = false {
        didSet { activeFlag.store(active) }
    }
    /// Mirror of `active` for the lock-free `cached(_:)` hot path.
    private let activeFlag = AtomicFlag()
    /// Pooled transport; one HTTP/2 session per proxy configuration.
    private let transport = BoundedMediaDownload()
    private static let signatureLimit = 1_024
    private var playbackFiles: [UUID: (url: URL, bytes: Int)] = [:]
    private let playbackLeaseLimit = 8
    private let playbackByteLimit = 256 << 20
    private var byteTasks: [UUID: Task<Data?, Never>] = [:]
    private let beforeCacheWrite: (@Sendable () async -> Void)?
    private let downloader: (@Sendable (URL, Int) async -> Data?)?
    private let localCosmetics: URL

    var byteConsumerCount: Int { lock.withLock { byteTasks.count } }
    var imageConsumerCount: Int { lock.withLock { inFlight.values.reduce(0) { $0 + $1.consumers.count } } }

    var sessionID: UUID? { lock.withLock { active ? generation : nil } }
    func isCurrent(_ id: UUID?) -> Bool { lock.withLock { active && id == generation } }

    /// A fresh random namespace per validated login; no account ID or credential is persisted.
    /// With a stable, non-secret `namespace` (such as a hash of the account ID) the disk cache
    /// survives restarts in a deterministic folder; `endAccount(clearDisk: false)` keeps it.
    func beginAccount(namespace: String? = nil) {
        defer { postAccountEnded() }
        lock.withLock {
            endAccountLocked()
            generation = UUID()
            active = true
            let folder = namespace.flatMap(Self.safeNamespace).map { "account-\($0)" } ?? generation.uuidString
            persistentNamespace = namespace.flatMap(Self.safeNamespace) != nil
            activeNamespace = namespace.flatMap(Self.safeNamespace)
            disk = diskRoot.map { diskFactory($0.appendingPathComponent(folder)) }
        }
    }

    /// Only plain, short folder names; anything else falls back to a random namespace.
    private static func safeNamespace(_ name: String) -> String? {
        guard !name.isEmpty, name.count <= 64, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return name
    }

    /// Logical invalidation is complete on return; owned disk deletion is queued. A persistent
    /// namespace's disk cache is kept for the next launch unless `clearDisk` (logout) is true.
    func endAccount(clearDisk: Bool = true) {
        lock.withLock { endAccountLocked(clearDisk: clearDisk) }
        postAccountEnded()
    }

    /// Drops decoded images (the disk cache stays) when the app hides or goes to the background.
    func trimForBackground() {
        lock.withLock { memory.removeAllObjects() }
    }

    /// Posted (object: the pipeline) after a session ends, so idle consumers such as a
    /// paused player that no longer ticks can drop their stale lease.
    static let accountDidEnd = Notification.Name("MediaPipeline.accountDidEnd")
    private func postAccountEnded() { NotificationCenter.default.post(name: Self.accountDidEnd, object: self) }

    private func endAccountLocked(clearDisk: Bool = true) {
        active = false
        generation = UUID()
        let files = playbackFiles.values.map(\.url)
        playbackFiles.removeAll()
        if !files.isEmpty {
            diskQueue.async { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        }
        inFlight.values.forEach { $0.task.cancel() }
        byteTasks.values.forEach { $0.cancel() }
        transport.invalidate()
        inFlight.removeAll()
        byteTasks.removeAll()
        memory.removeAllObjects()
        signatures.removeAll()
        refresher = nil
        let oldBatcher = batcher
        Task { await oldBatcher.cancel() }
        batcher = RefreshBatcher()
        if let disk, clearDisk || !persistentNamespace {
            diskQueue.async { [diskOperation] in
                diskOperation?("purge")
                disk.purge()
            }
        }
        disk = nil
        persistentNamespace = false
        activeNamespace = nil
    }

    /// Queues deletion of a forgotten account's persistent disk cache. Refuses an invalid
    /// name and the running account's own namespace. Returns whether deletion was queued.
    @discardableResult func purgeNamespace(_ namespace: String) -> Bool {
        guard let safe = Self.safeNamespace(namespace), let diskRoot else { return false }
        return lock.withLock {
            guard safe != activeNamespace else { return false }
            let store = diskFactory(diskRoot.appendingPathComponent("account-\(safe)"))
            diskQueue.async { [diskOperation] in
                diskOperation?("purge")
                store.purge()
            }
            return true
        }
    }

    /// Wired by the session to `PaneClient.refreshAttachmentUrls`.
    var urlRefresher: (@Sendable ([URL]) async -> [URL: URL])? {
        get { lock.withLock { refresher } }
        set { lock.withLock { refresher = newValue } }
    }

    init(session injectedSession: URLSession? = nil, diskCache: Bool = true, cacheRoot: URL? = nil, downloader: (@Sendable (URL, Int) async -> Data?)? = nil, beforeCacheWrite: (@Sendable () async -> Void)? = nil, downloadLimit: Int = 12, diskOperation: (@Sendable (String) -> Void)? = nil, diskFactory: (@Sendable (URL) -> any MediaDiskStore)? = nil, localCosmetics: URL = LocalCosmeticsStore.assetDirectory(in: LocalCosmeticsStore.defaultDirectory)) {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration = injectedSession?.configuration ?? config
        sessionConfiguration.urlCache = nil
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.httpShouldSetCookies = false
        sessionConfiguration.urlCredentialStorage = nil
        downloadSlots = MediaDownloadSlots(limit: downloadLimit)
        memory.totalCostLimit = 64 * 1024 * 1024
        memory.countLimit = 600
        self.diskFactory = diskFactory ?? { DiskCache(directory: $0, limit: { MediaCacheLimit.current().bytes }) }
        self.diskOperation = diskOperation
        self.downloader = downloader
        self.localCosmetics = localCosmetics
        self.beforeCacheWrite = beforeCacheWrite
        diskRoot = diskCache ? (cacheRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("app.panecord.PaneCord/Media-v2", isDirectory: true)) : nil
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.memory.removeAllObjects() }
        }
        memoryPressure = pressure
        pressure.resume()
    }

    deinit {
        transport.invalidate()
        memoryPressure?.cancel()
        let persistent = persistentNamespace
        let files = playbackFiles.values.map(\.url)
        diskQueue.async { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        // Only this instance's currently owned namespace; never scan cache roots.
        if let disk, !persistent { diskQueue.async { disk.purge() } }
    }

    /// Empties the memory cache and everything under the disk cache, including folders an
    /// earlier run left behind. The session keeps running and fills it again as needed.
    func clearCache() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                memory.removeAllObjects()
                let root = diskRoot
                diskQueue.async {
                    if let root, let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                        entries.forEach { try? FileManager.default.removeItem(at: $0) }
                    }
                    continuation.resume()
                }
            }
        }
    }

    /// Applies a changed size limit now rather than at a later write.
    func trimCache() {
        lock.withLock {
            guard let disk else { return }
            diskQueue.async { disk.trim() }
        }
    }

    /// Completion barrier for already submitted disk work, not a lifecycle invalidation.
    func waitForDiskOperations() async {
        await withCheckedContinuation { continuation in
            lock.withLock { diskQueue.async { continuation.resume() } }
        }
    }

    private func diskRead(_ key: String, owner: UUID, expiry: Date?) async -> Data? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                guard active, generation == owner, let disk else { continuation.resume(returning: nil); return }
                diskQueue.async { [self] in
                    diskOperation?("read")
                    guard isCurrent(owner), expiry.map({ $0 > Date() }) ?? true else { continuation.resume(returning: nil); return }
                    let bytes = disk.read(key)
                    diskOperation?("readComplete")
                    continuation.resume(returning: isCurrent(owner) ? bytes : nil)
                }
            }
        }
    }

    /// Queues the write. Image loads do not wait for it (the bytes go to the decoder at once);
    /// byte consumers do, so a logout racing the write still rejects their bytes.
    /// `waitForDiskOperations()` drains it, and a logout's purge is queued after it.
    private func diskWrite(_ key: String, data: Data, owner: UUID, cancellation: MediaDiskCancellation? = nil,
                           completion: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            guard active, generation == owner, let disk else { completion?(); return }
            diskQueue.async { [self] in
                diskOperation?("write")
                // Submission and purge are ordered under the lifecycle lock. If logout
                // races this write, its queued purge runs after the write completes.
                if cancellation?.isCancelled != true, isCurrent(owner) { disk.write(key, data) }
                completion?()
            }
        }
    }

    // MARK: URL policy

    static func allowed(_ url: URL) -> Bool {
        if url.scheme == mockScheme { return mockSchemeEnabled }
        if url.scheme == localCosmeticScheme { return LocalCosmeticsStore.assetName(url) != nil }
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        // Spotify album art, which a Listening to Spotify activity names by hash.
        if host == "i.scdn.co" { return url.path.hasPrefix("/image/") }
        return host == "cdn.discordapp.com" || host == "media.discordapp.net" || isExternalProxy(host)
    }
    private static func isExternalProxy(_ host: String) -> Bool {
        guard host.hasPrefix("images-ext-"), host.hasSuffix(".discordapp.net") else { return false }
        let middle = host.dropFirst("images-ext-".count).dropLast(".discordapp.net".count)
        return !middle.isEmpty && middle.allSatisfy(\.isNumber)
    }
    static func isAttachment(_ url: URL) -> Bool {
        guard allowed(url), url.scheme?.lowercased() == "https", ["cdn.discordapp.com", "media.discordapp.net"].contains(url.host?.lowercased() ?? "") else { return false }
        return url.path.hasPrefix("/attachments/") || url.path.hasPrefix("/ephemeral-attachments/")
    }
    /// Attachment signature expiry (`ex`, hex seconds).
    static func expiry(_ url: URL) -> Date? {
        guard let ex = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ex" })?.value,
              let seconds = UInt64(ex, radix: 16) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
    /// Cache identity without the volatile signature, so re-signed URLs hit the cache.
    static func cacheIdentity(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.queryItems = c.queryItems?.filter { !["ex", "is", "hm"].contains($0.name) }.sorted { $0.name < $1.name }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.string ?? url.absoluteString
    }
    /// The longest side an image is ever decoded with.
    static let maxImagePixels = 4096
    /// Media-proxy variant sized for a box of `width`×`height` pixels. Only Discord proxies
    /// understand these parameters; anything else is returned unchanged.
    static func resized(_ url: URL, width: Int, height: Int, format: String? = "webp", animated: Bool = false) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = c.host?.lowercased() else { return url }
        if host == "cdn.discordapp.com", url.path.hasPrefix("/attachments/") { c.host = "media.discordapp.net" }
        else if host != "media.discordapp.net" && !isExternalProxy(host) { return url }
        var items = (c.queryItems ?? []).filter { !["width", "height", "format", "quality", "animated"].contains($0.name) }
        items.append(URLQueryItem(name: "width", value: String(max(1, width))))
        items.append(URLQueryItem(name: "height", value: String(max(1, height))))
        if let format { items.append(URLQueryItem(name: "format", value: format)) }
        if animated { items.append(URLQueryItem(name: "animated", value: "true")) }
        c.queryItems = items
        return c.url ?? url
    }

    // MARK: Images

    /// Lock-free: NSCache is thread-safe, and a logout empties it under the lock before any
    /// new session can fill it again.
    func cached(_ request: MediaRequest) -> DecodedImage? {
        guard activeFlag.load() || Self.isLocal(request.url) else { return nil }
        if let expiry = request.expiry, expiry <= Date() { return nil }
        return memory.object(forKey: request.key as NSString)
    }

    /// Loads, decodes and caches; concurrent requests for the same key share one load.
    func image(_ request: MediaRequest) async -> DecodedImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = cached(request) { return hit }
        guard Self.allowed(request.url) else { return nil }
        let owner = lock.withLock { generation }
        let key = request.key
        let consumer = UUID()
        let task: Task<DecodedImage?, Never> = lock.withLock {
            guard generation == owner, active || Self.isLocal(request.url) else { return Task { nil } }
            if var running = inFlight[key] {
                running.consumers.insert(consumer)
                inFlight[key] = running
                return running.task
            }
            let loadID = UUID()
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> DecodedImage? in
                guard let self else { return nil }
                defer { self.lock.withLock { if self.inFlight[key]?.id == loadID { _ = self.inFlight.removeValue(forKey: key) } } }
                guard let data = await self.data(for: request.url, limit: request.animated ? 24 << 20 : 12 << 20, expectedOwner: owner, awaitWrite: false) else { return nil }
                // Inline animations decode at most 512 px; the full-size viewer asks for more.
                let decoded = await self.decode(data, maxPixel: request.animated && request.maxPixel <= 640 ? min(512, request.maxPixel) : request.maxPixel, animated: request.animated)
                return self.lock.withLock {
                    guard self.generation == owner, !Task.isCancelled else { return nil }
                    if let decoded { self.memory.setObject(decoded, forKey: key as NSString, cost: decoded.cost) }
                    return decoded
                }
            }
            inFlight[key] = ImageLoad(id: loadID, task: task, consumers: [consumer])
            return task
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: {
            self.releaseConsumer(consumer, key: key)
        }
        releaseConsumer(consumer, key: key)
        return Task.isCancelled ? nil : result
    }

    private func releaseConsumer(_ consumer: UUID, key: String) {
        lock.withLock {
            guard var load = inFlight[key], load.consumers.remove(consumer) != nil else { return }
            if load.consumers.isEmpty {
                inFlight.removeValue(forKey: key)
                load.task.cancel()
            } else { inFlight[key] = load }
        }
    }

    /// Avatar/icon convenience used by `MediaImage`.
    func image(for url: URL, pixels: Int) async -> NSImage? {
        guard let decoded = await image(MediaRequest(url: url, maxPixel: min(512, max(16, pixels)), animated: false)) else { return nil }
        return NSImage(cgImage: decoded.first, size: decoded.pixelSize)
    }

    func decode(_ data: Data, maxPixel: Int, animated: Bool) async -> DecodedImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.addOperation { continuation.resume(returning: Self.decode(data, maxPixel: maxPixel, animated: animated)) }
        }
    }

    static func decode(_ data: Data, maxPixel: Int, animated: Bool, frameBudget: AnimationFrameBudget = .shared,
                       keptBytes: Int = keptAnimationBytes) -> DecodedImage? {
        if let lottie = LottieAnimation(data) { return decoded(lottie, bytes: data.count, pixels: max(16, min(maxImagePixels, maxPixel)), animated: animated) }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, min(maxImagePixels, maxPixel)),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        if !animated || count == 1 {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return DecodedImage(frames: [image], delays: [0])
        }
        let webP = AnimatedWebP(data, maxPixel: max(16, min(maxImagePixels, maxPixel))).flatMap { $0.count == count ? $0 : nil }
        // Holds on to one of the two, not to the file twice.
        let draw: (Int) -> CGImage? = if let webP { { webP.image(at: $0) } }
            else { { CGImageSourceCreateThumbnailAtIndex(source, $0, options as CFDictionary) } }
        guard let first = draw(0) else { return nil }
        let frameBytes = max(1, first.bytesPerRow * first.height)
        let delays = (0..<count).map { frameDelay(source, $0) }
        // Everything that does not fit plays from a stream. It must never end up as a still picture:
        // that one would stay in the cache after the others let go of their frames.
        func streamed() -> DecodedImage {
            webP?.reset()
            return DecodedImage(frames: [first], delays: [0], stream: AnimationStream(delays: delays, encodedBytes: data.count) {
                guard let own = webP?.copy() else { return AnimationStream.Drawer(draw: draw) }
                return AnimationStream.Drawer(draw: { own.image(at: $0) }, pause: { own.reset() })
            })
        }
        guard count <= keptBytes / frameBytes else { return streamed() }
        var leases: [AnimationFrameBudget.Lease] = []
        var frames: [CGImage] = []
        for index in 0..<count {
            // Reserve before allocating another decoded frame, including concurrent decoders.
            guard let lease = frameBudget.reserve(frameBytes),
                  let frame = index == 0 ? first : draw(index),
                  frame.bytesPerRow * frame.height <= frameBytes else { return streamed() }
            leases.append(lease); frames.append(frame)
        }
        return DecodedImage(frames: frames, delays: delays, leases: leases)
    }

    /// Discord's own stickers, drawn anew for every frame. What was read of the file takes a few times its size.
    private static func decoded(_ lottie: LottieAnimation, bytes: Int, pixels: Int, animated: Bool) -> DecodedImage? {
        guard let first = lottie.image(at: 0, pixels: pixels) else { return nil }
        guard animated, lottie.count > 1 else { return DecodedImage(frames: [first], delays: [0]) }
        return DecodedImage(frames: [first], delays: [0], stream: AnimationStream(delays: Array(repeating: lottie.delay, count: lottie.count), encodedBytes: 4 * bytes) {
            AnimationStream.Drawer { lottie.image(at: $0, pixels: pixels) }
        })
    }

    /// Emoji and other short, small animations keep their decoded frames, which costs nothing
    /// while they play. A larger one is decoded as it plays.
    static let keptAnimationBytes = 6 << 20

    private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        let dictionaries: [CFString] = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary]
        for key in dictionaries {
            guard let dict = props[key] as? [CFString: Any] else { continue }
            let unclamped = (dict[kCGImagePropertyGIFUnclampedDelayTime] ?? dict[kCGImagePropertyAPNGUnclampedDelayTime] ?? dict[kCGImagePropertyWebPUnclampedDelayTime] ?? dict[kCGImagePropertyHEICSUnclampedDelayTime]) as? Double
            let clamped = (dict[kCGImagePropertyGIFDelayTime] ?? dict[kCGImagePropertyAPNGDelayTime] ?? dict[kCGImagePropertyWebPDelayTime] ?? dict[kCGImagePropertyHEICSDelayTime]) as? Double
            let delay = unclamped ?? clamped ?? 0.1
            // Browsers treat very small delays as 100 ms; so do we.
            return delay < 0.011 ? 0.1 : delay
        }
        return 0.1
    }

    // MARK: Bytes

    /// Playable URL for AVPlayer: re-signed if the attachment signature expired; local file for mock media.
    func playableURL(for url: URL) async -> URL? {
        if url.scheme == Self.mockScheme { return Self.mockSchemeEnabled ? await MockMedia.videoFile(for: url) : nil }
        // Remote playback is disabled until downloaded files have a player-owned lifetime.
        return nil
    }

    /// Creates a private, non-cache file. The caller must retain the lease until the player
    /// and its observers are torn down. Account invalidation also schedules its deletion.
    func playbackLease(for url: URL, owner: UUID) async -> MediaFileLease? {
        guard isCurrent(owner), let bytes = await data(for: url, limit: 100 << 20, expectedOwner: owner),
              !Task.isCancelled, isCurrent(owner) else { return nil }
        let id = UUID()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("panecord-video-\(id.uuidString)")
        let written: Bool = await withCheckedContinuation { continuation in
            lock.withLock {
                guard active, generation == owner, !Task.isCancelled else { continuation.resume(returning: false); return }
                diskQueue.async { [self] in
                    let reserved = lock.withLock { () -> Bool in
                        guard active, generation == owner, playbackFiles.count < playbackLeaseLimit,
                              bytes.count <= playbackByteLimit - playbackFiles.values.reduce(0, { $0 + $1.bytes }) else { return false }
                        playbackFiles[id] = (file, bytes.count)
                        return true
                    }
                    guard reserved else { continuation.resume(returning: false); return }
                    do {
                        try PrivateCacheFile.write(bytes, to: file)
                        let accepted = isCurrent(owner)
                        if !accepted { try? FileManager.default.removeItem(at: file) }
                        continuation.resume(returning: accepted)
                    } catch {
                        lock.withLock { _ = playbackFiles.removeValue(forKey: id) }
                        continuation.resume(returning: false)
                    }
                }
            }
        }
        guard written else { return nil }
        let lease = MediaFileLease(url: file) { [weak self] in self?.releasePlaybackFile(id) }
        guard !Task.isCancelled, isCurrent(owner) else { lease.release(); return nil }
        return lease
    }

    private func releasePlaybackFile(_ id: UUID) {
        lock.withLock {
            guard let file = playbackFiles.removeValue(forKey: id)?.url else { return }
            diskQueue.async { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Raw bytes for "Save…", bounded.
    static let originalByteLimit = 100 << 20
    func originalData(for url: URL) async -> Data? { await data(for: url, limit: Self.originalByteLimit) }

    private func data(for url: URL, limit: Int, expectedOwner: UUID? = nil, awaitWrite: Bool = true) async -> Data? {
        if url.scheme == Self.mockScheme { return Self.mockSchemeEnabled ? MockMedia.data(for: url) : nil }
        // Imports have their own size limit, and a copy in the disk cache would only repeat the file.
        if url.scheme == Self.localCosmeticScheme { return LocalCosmeticsStore.assetData(for: url, in: localCosmetics) }
        let id = UUID()
        let owner = lock.withLock { generation }
        let task: Task<Data?, Never>? = lock.withLock {
            guard active, generation == owner, expectedOwner == nil || expectedOwner == generation, !Task.isCancelled else { return nil }
            let owner = generation
            let task = Task.detached { [self] in await loadData(url, limit: limit, owner: owner, awaitWrite: awaitWrite) }
            byteTasks[id] = task
            return task
        }
        guard let task else { return nil }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        lock.withLock { _ = byteTasks.removeValue(forKey: id) }
        return Task.isCancelled || !isCurrent(owner) ? nil : result
    }

    private func loadData(_ url: URL, limit: Int, owner: UUID, awaitWrite: Bool) async -> Data? {
        guard Self.allowed(url) else { return nil }
        let identity = Self.cacheIdentity(url)
        // Never read cached bytes through an expired signature.
        let target = await signed(url, owner: owner)
        guard isCurrent(owner), !Task.isCancelled,
              Self.expiry(target).map({ $0 > Date() }) ?? true else { return nil }
        if let hit = await diskRead(identity, owner: owner, expiry: Self.expiry(target)), hit.count <= limit {
            return isCurrent(owner) && !Task.isCancelled && (Self.expiry(target).map { $0 > Date() } ?? true) ? hit : nil
        }
        guard isCurrent(owner), !Task.isCancelled else { return nil }
        var result = await download(target, limit: limit)
        if case .expired = result, Self.isAttachment(target), let fresh = await refresh(target, force: true, owner: owner) {
            result = await download(fresh, limit: limit)
        }
        guard case .data(let data) = result, data.count <= limit else { return nil }
        await beforeCacheWrite?()
        guard isCurrent(owner), !Task.isCancelled else { return nil }
        if awaitWrite {
            let cancellation = MediaDiskCancellation()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    diskWrite(identity, data: data, owner: owner, cancellation: cancellation) { continuation.resume() }
                }
            } onCancel: { cancellation.cancel() }
        } else {
            diskWrite(identity, data: data, owner: owner)
        }
        return isCurrent(owner) && !Task.isCancelled ? data : nil
    }

    private enum Download { case data(Data), expired, failed }

    private func download(_ url: URL, limit: Int) async -> Download {
        guard Self.allowed(url), !Task.isCancelled else { return .failed }
        guard await downloadSlots.acquire() else { return .failed }
        let result = await performDownload(url, limit: limit)
        await downloadSlots.release()
        return result
    }

    private func performDownload(_ url: URL, limit: Int) async -> Download {
        guard !Task.isCancelled else { return .failed }
        if let downloader { return await downloader(url, limit).map(Download.data) ?? .failed }
        switch await transport.fetch(url, limit: limit, configuration: sessionConfiguration) {
        case .data(let data): return .data(data)
        case .expired: return .expired
        case .failed: return .failed
        }
    }

    /// Applies known fresh signatures and pre-emptively refreshes expired attachment URLs.
    private func signed(_ url: URL, owner: UUID) async -> URL {
        guard Self.isAttachment(url) else { return url }
        if let known = lock.withLock({ signatures[url.path] }) { return Self.applying(known, to: url) }
        if let expiry = Self.expiry(url), expiry < Date().addingTimeInterval(60), let fresh = await refresh(url, force: false, owner: owner) { return fresh }
        return url
    }

    private func refresh(_ url: URL, force: Bool, owner: UUID) async -> URL? {
        let context = lock.withLock { generation == owner && active ? refresher.map { ($0, batcher) } : nil }
        guard let (refresher, batcher) = context, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.host = "cdn.discordapp.com"
        c.queryItems = c.queryItems?.filter { ["ex", "is", "hm"].contains($0.name) }
        guard let original = c.url, let refreshed = await batcher.refresh(original, using: { [weak self] urls in
                  guard let self, self.isCurrent(owner), !Task.isCancelled else { return [:] }
                  return await refresher(urls)
              }),
              let items = URLComponents(url: refreshed, resolvingAgainstBaseURL: false)?.queryItems?.filter({ ["ex", "is", "hm"].contains($0.name) }),
              !items.isEmpty else { return nil }
        guard isCurrent(owner), !Task.isCancelled else { return nil }
        lock.withLock {
            guard generation == owner else { return }
            if signatures.count >= Self.signatureLimit, signatures[url.path] == nil { signatures.removeAll(keepingCapacity: true) }
            signatures[url.path] = items
        }
        return Self.applying(items, to: url)
    }

    private static func applying(_ signature: [URLQueryItem], to url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = signature + (c.queryItems ?? []).filter { !["ex", "is", "hm"].contains($0.name) }
        return c.url ?? url
    }
}

/// Coalesces refresh requests for ~80 ms and sends them in batches of at most 50.
private actor RefreshBatcher {
    private var waiting: [URL: [CheckedContinuation<URL?, Never>]] = [:]
    private var scheduled = false
    private var cancelled = false
    private var workers: [UUID: Task<Void, Never>] = [:]

    func cancel() {
        cancelled = true
        workers.values.forEach { $0.cancel() }
        for continuations in waiting.values { for continuation in continuations { continuation.resume(returning: nil) } }
        waiting = [:]
    }

    func refresh(_ url: URL, using refresher: @escaping @Sendable ([URL]) async -> [URL: URL]) async -> URL? {
        guard !cancelled else { return nil }
        return await withCheckedContinuation { continuation in
            waiting[url, default: []].append(continuation)
            guard !scheduled else { return }
            scheduled = true
            let id = UUID()
            workers[id] = Task {
                try? await Task.sleep(for: .milliseconds(80))
                await self.flush(refresher)
                self.workers.removeValue(forKey: id)
            }
        }
    }

    private func flush(_ refresher: @Sendable ([URL]) async -> [URL: URL]) async {
        let batch = waiting
        waiting = [:]
        scheduled = false
        let urls = Array(batch.keys)
        var results: [URL: URL] = [:]
        for start in stride(from: 0, to: urls.count, by: 50) {
            guard !cancelled, !Task.isCancelled else { break }
            results.merge(await refresher(Array(urls[start..<min(urls.count, start + 50)]))) { a, _ in a }
        }
        for (url, continuations) in batch {
            for continuation in continuations { continuation.resume(returning: results[url]) }
        }
    }
}

/// Owner-only permissions for app-private cache and staging files. Media and
/// account-derived bytes must not be world-readable in a shared temp or Caches
/// directory, and installs created before this was enforced are tightened.
enum PrivateCacheFile {
    static func ensureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    static func write(_ data: Data, to url: URL, options: Data.WritingOptions = [.atomic]) throws {
        try data.write(to: url, options: options)
        tighten(url)
    }

    static func tighten(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Tightens a directory and the regular files already inside it.
    static func tightenContents(of directory: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for item in items {
            let url = directory.appendingPathComponent(item)
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { tighten(url) }
        }
    }
}

/// Owned session directory under Media-v2; filesystem access is confined to diskQueue.
private final class DiskCache: MediaDiskStore, @unchecked Sendable {
    private let directory: URL
    private let limit: @Sendable () -> Int
    private var writes = 0
    private var prepared = false
    private var tightened = false
    private static let hex = Array("0123456789abcdef".utf8)

    init(directory: URL, limit: @escaping @Sendable () -> Int) {
        self.directory = directory
        self.limit = limit
    }

    private func prepare() -> Bool {
        if prepared, FileManager.default.fileExists(atPath: directory.path) { return true }
        do {
            let root = directory.deletingLastPathComponent()
            if (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return false }
            try PrivateCacheFile.ensureDirectory(directory)
            if !tightened {
                PrivateCacheFile.tightenContents(of: directory)
                tightened = true
            }
            prepared = true
            return true
        } catch { return false }
    }

    func purge() { prepared = false; try? FileManager.default.removeItem(at: directory) }

    private func file(_ key: String) -> URL {
        var chars: [UInt8] = []
        chars.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(key.utf8)) {
            chars.append(Self.hex[Int(byte >> 4)])
            chars.append(Self.hex[Int(byte & 0x0f)])
        }
        return directory.appendingPathComponent(String(decoding: chars, as: UTF8.self))
    }

    func read(_ key: String) -> Data? {
        guard prepare() else { return nil }
        let url = file(key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // LRU touch, skipped when the file was used in the last five minutes.
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if Date().timeIntervalSince(modified) > 300 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return data
    }

    func write(_ key: String, _ data: Data) {
        guard prepare() else { return }
        try? PrivateCacheFile.write(data, to: file(key))
        writes += 1
        if writes % 64 == 1 { trim() }
    }

    func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        let limit = limit()
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for (url, size, _) in entries where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}
