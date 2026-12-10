import Foundation

/// A cache of public registry entries. Local application paths are only used during matching.
struct MacGameCatalog: Codable, Sendable {
    let rules: [String: String]
    let fetched: Date
    /// The pre-file storage key. Read once to migrate, then deleted: a 2 MiB value in
    /// UserDefaults stays resident in cfprefsd for the life of the session.
    static let key = "PaneCord.macGameCatalog.v1"
    private static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let sizeLimit = 2 * 1024 * 1024

    /// `Caches/app.panecord.PaneCord/mac-game-catalog.json`.
    static var defaultFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("app.panecord.PaneCord", isDirectory: true)
            .appendingPathComponent("mac-game-catalog.json")
    }

    static func cached(at file: URL) -> Self? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(to file: URL) {
        guard let data = try? JSONEncoder().encode(self), data.count <= Self.sizeLimit else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Moves a catalog left in UserDefaults by an older build into `file` (when it has
    /// none yet) and removes the defaults key either way.
    static func migrateLegacy(from defaults: UserDefaults, to file: URL) {
        guard let data = defaults.data(forKey: key) else { return }
        defaults.removeObject(forKey: key)
        guard data.count <= sizeLimit, !FileManager.default.fileExists(atPath: file.path),
              let legacy = try? JSONDecoder().decode(Self.self, from: data) else { return }
        legacy.save(to: file)
    }

    func fresh(at now: Date) -> Bool {
        (0..<Self.lifetime).contains(now.timeIntervalSince(fetched))
    }

    /// The catalog includes qualified names such as "_retail_/World of Warcraft.app".
    /// Match complete path components, with a specific executable rule taking priority.
    func name(for bundle: URL, executable: URL?) -> String? {
        for url in [executable, bundle].compactMap({ $0 }) where url.isFileURL {
            let path = url.standardizedFileURL.path.lowercased()
            let components = path.split(separator: "/")
            for start in components.indices {
                let suffix = components[start...].joined(separator: "/")
                if let name = rules[suffix] { return name }
            }
        }
        return nil
    }
}
