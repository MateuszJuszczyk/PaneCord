import Foundation
import PaneCordCore

/// How large the media cache may grow.
enum MediaCacheLimit: Int, CaseIterable, Identifiable, Sendable {
    case small = 128, standard = 256, large = 512, huge = 1024

    static let key = "PaneCordMediaCacheLimitMB"

    var id: Int { rawValue }
    var bytes: Int { rawValue << 20 }

    static func current(_ defaults: UserDefaults = .standard) -> MediaCacheLimit {
        MediaCacheLimit(rawValue: defaults.integer(forKey: key)) ?? .standard
    }
}

/// What PaneCord's caches occupy on disk.
struct StorageUsage: Equatable, Sendable {
    var media: Int64
    var messages: Int64

    static var cacheRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }

    /// `caches` is the user's Caches folder.
    static func measure(in caches: URL) -> StorageUsage {
        let app = caches.appending(path: "app.panecord.PaneCord")
        let media = ["Media-v2", "Media", "fsCachedData", "Cache.db", "Cache.db-wal", "Cache.db-shm"]
            .reduce(Int64(0)) { $0 + size(of: app.appending(path: $1)) }
        return StorageUsage(media: media + size(of: caches.appending(path: "PaneCord/Sounds")),
                            messages: size(of: app.appending(path: "Core-v1")))
    }

    /// A file's size, or everything under a folder. Symbolic links are not followed.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.fileSize ?? 0)
        }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

/// The signed-in client's own cached history.
public protocol LocalCacheService: Sendable {
    func clearMessageCache() async throws
}

extension CoreDiscordClient: LocalCacheService {
    public func clearMessageCache() async throws {
        let client = client
        // Compacting the database is disk work, so it stays off the caller's actor.
        try await Task.detached(priority: .userInitiated) { try client.clearMessageCache() }.value
    }
}

extension MockDiscordClient: LocalCacheService {
    public func clearMessageCache() async throws {}
}
