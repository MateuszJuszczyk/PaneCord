import Foundation

/// Light / Dark / follow the system.
public enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// Window background token. Only the neutral system background exists for now;
/// richer backgrounds can be added here later (theme engine, phase 5).
public enum BackgroundStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    public var id: String { rawValue }
}

/// Accent token. Only the user's system accent color for now.
public enum AccentChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    public var id: String { rawValue }
}

public enum Density: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact, cozy, roomy
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// Theme tokens, persisted in UserDefaults.
public struct AppearanceSettings: Equatable, Codable, Sendable {
    public var mode: AppearanceMode = .system
    public var background: BackgroundStyle = .system
    public var accent: AccentChoice = .system
    public var density: Density = .cozy
    public init() {}

    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown/removed values fall back to defaults.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decode(AppearanceMode.self, forKey: .mode)) ?? .system
        background = (try? c.decode(BackgroundStyle.self, forKey: .background)) ?? .system
        accent = (try? c.decode(AccentChoice.self, forKey: .accent)) ?? .system
        density = (try? c.decode(Density.self, forKey: .density)) ?? .cozy
    }

    static let defaultsKey = "PaneCord.appearance"
    public static func load(from defaults: UserDefaults = .standard) -> AppearanceSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(AppearanceSettings.self, from: data) else { return AppearanceSettings() }
        return value
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
