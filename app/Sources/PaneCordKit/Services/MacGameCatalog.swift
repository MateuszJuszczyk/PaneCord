import Foundation

/// A cache of public registry entries. Local application paths are only used during matching.
struct MacGameCatalog: Codable {
    let rules: [String: String]
    let fetched: Date
    static let key = "PaneCord.macGameCatalog.v1"
    private static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    static func cached(in defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: key), data.count <= 2 * 1024 * 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func fresh(at now: Date) -> Bool {
        (0..<Self.lifetime).contains(now.timeIntervalSince(fetched))
    }

    func save(in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self), data.count <= 2 * 1024 * 1024 {
            defaults.set(data, forKey: Self.key)
        }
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
