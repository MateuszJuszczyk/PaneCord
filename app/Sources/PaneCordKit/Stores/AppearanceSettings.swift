import Foundation

/// Light / Dark / follow the system.
public enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// Window background preference. System retains the default glass appearance.
public enum BackgroundStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, opaque
    public var id: String { rawValue }
    public var title: String { self == .system ? "Glass" : "Opaque" }
}

/// Optional accent; system remains the default.
public enum AccentChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, blue, purple, green
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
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
    var communityTheme: CommunityTheme?
    public init() {}

    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown/removed values fall back to defaults.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decode(AppearanceMode.self, forKey: .mode)) ?? .system
        background = (try? c.decode(BackgroundStyle.self, forKey: .background)) ?? .system
        accent = (try? c.decode(AccentChoice.self, forKey: .accent)) ?? .system
        density = (try? c.decode(Density.self, forKey: .density)) ?? .cozy
        communityTheme = try? c.decodeIfPresent(CommunityTheme.self, forKey: .communityTheme)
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
