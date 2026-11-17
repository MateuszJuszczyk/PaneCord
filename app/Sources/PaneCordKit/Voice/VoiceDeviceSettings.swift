import Foundation

/// How the microphone is keyed while connected.
public enum VoiceInputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case voiceActivity, pushToTalk
    public var id: String { rawValue }
    public var title: String { self == .voiceActivity ? "Voice Activity" : "Push to Talk" }
}

/// Selected audio endpoints and levels, persisted in UserDefaults.
public struct VoiceDeviceSettings: Equatable, Codable, Sendable {
    /// CoreAudio device UID. `nil` selects the system default.
    public var inputUID: String?
    public var outputUID: String?
    public var inputVolume: Double = 1
    public var outputVolume: Double = 1
    public var inputMode: VoiceInputMode = .voiceActivity
    public var pushToTalkKey = "Control"
    public init() {}

    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown values and out-of-range levels fall back to defaults.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputUID = (try? c.decodeIfPresent(String.self, forKey: .inputUID)) ?? nil
        outputUID = (try? c.decodeIfPresent(String.self, forKey: .outputUID)) ?? nil
        inputVolume = Self.level(try? c.decode(Double.self, forKey: .inputVolume))
        outputVolume = Self.level(try? c.decode(Double.self, forKey: .outputVolume))
        inputMode = (try? c.decode(VoiceInputMode.self, forKey: .inputMode)) ?? .voiceActivity
        let key = (try? c.decode(String.self, forKey: .pushToTalkKey)) ?? ""
        pushToTalkKey = key.isEmpty ? "Control" : key
    }

    /// Clamps a persisted level into 0...1, treating missing or non-finite values as full volume.
    private static func level(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 1 }
        return min(max(value, 0), 1)
    }

    static let defaultsKey = "PaneCord.voiceDevices"
    public static func load(from defaults: UserDefaults = .standard) -> VoiceDeviceSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(VoiceDeviceSettings.self, from: data) else { return VoiceDeviceSettings() }
        return value
    }
    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: .voiceDeviceSettingsChanged, object: nil)
    }
}

extension Notification.Name {
    /// Posted after a saved selection so a connected call can re-apply it.
    static let voiceDeviceSettingsChanged = Notification.Name("PaneCord.voiceDeviceSettingsChanged")
}
