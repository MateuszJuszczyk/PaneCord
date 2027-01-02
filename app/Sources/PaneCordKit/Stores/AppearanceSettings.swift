import Foundation

/// Light / Dark / follow the system.
public enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .system: LocalizedString.string("settings.appearance.modeSystem")
        case .light: LocalizedString.string("themeEditor.light")
        case .dark: LocalizedString.string("themeEditor.dark")
        }
    }
}

/// Window background preference. System retains the default glass appearance.
public enum BackgroundStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, opaque
    public var id: String { rawValue }
    public var title: String { LocalizedString.string(self == .system ? "settings.appearance.glass" : "settings.appearance.opaque") }
}

/// Optional accent color; monochrome remains the default.
public enum AccentChoice: Hashable, Codable, Sendable {
    case monochrome
    case custom(UInt32)

    /// Canonical 24-bit sRGB value when a custom accent color is chosen.
    public var rgb: UInt32? {
        switch self {
        case .monochrome: nil
        case .custom(let value): value & 0xFF_FF_FF
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "monochrome", "system":
            self = .monochrome
        case "blue":
            self = .custom(0x00_7A_FF)
        case "purple":
            self = .custom(0xAF_52_DE)
        case "green":
            self = .custom(0x34_C7_59)
        default:
            guard raw.count == 7, raw.first == "#",
                  let value = UInt32(raw.dropFirst(), radix: 16) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "Unknown accent choice: \(raw)"))
            }
            self = .custom(value & 0xFF_FF_FF)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .monochrome:
            try container.encode("monochrome")
        case .custom(let value):
            let masked = value & 0xFF_FF_FF
            let hex = String(masked, radix: 16, uppercase: true)
            let padded = String(repeating: "0", count: max(0, 6 - hex.count)) + hex
            try container.encode("#" + padded)
        }
    }
}

public enum Density: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact, cozy, roomy
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .compact: LocalizedString.string("settings.appearance.densityCompact")
        case .cozy: LocalizedString.string("settings.appearance.densityCozy")
        case .roomy: LocalizedString.string("settings.appearance.densityRoomy")
        }
    }
}

/// Theme tokens, persisted in UserDefaults.
public struct AppearanceSettings: Equatable, Codable, Sendable {
    public var mode: AppearanceMode = .system
    public var background: BackgroundStyle = .system
    /// How much of the desktop shows through the glass background: 0 is opaque, 0.5 the
    /// standard look, 1 the most see-through. Ignored for the opaque background.
    public var transparency: Double = 0.5
    public var accent: AccentChoice = .monochrome
    public var density: Density = .cozy
    var communityTheme: CommunityTheme?
    public init() {}

    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown/removed values fall back to defaults.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decode(AppearanceMode.self, forKey: .mode)) ?? .system
        background = (try? c.decode(BackgroundStyle.self, forKey: .background)) ?? .system
        transparency = min(1, max(0, (try? c.decode(Double.self, forKey: .transparency)) ?? 0.5))
        accent = (try? c.decode(AccentChoice.self, forKey: .accent)) ?? .monochrome
        density = (try? c.decode(Density.self, forKey: .density)) ?? .cozy
        communityTheme = try? c.decodeIfPresent(CommunityTheme.self, forKey: .communityTheme)
    }

    static let defaultsKey = "PaneCord.appearance"
    public static func load(from defaults: UserDefaults = .standard) -> AppearanceSettings {
        AppearanceSettings(saved: defaults.data(forKey: defaultsKey) ?? Data())
    }
    /// The appearance `save(to:)` stored, or the standard one when there is none.
    init(saved data: Data) {
        self = (try? JSONDecoder().decode(AppearanceSettings.self, from: data)) ?? AppearanceSettings()
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
