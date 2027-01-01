import Foundation

/// How the microphone is keyed while connected.
public enum VoiceInputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case voiceActivity, pushToTalk
    public var id: String { rawValue }
    public var title: String { LocalizedString.string(self == .voiceActivity ? "settings.voice.modeActivity" : "settings.voice.modePushToTalk") }
}

/// Selected audio endpoints and levels, persisted in UserDefaults.
public struct VoiceDeviceSettings: Equatable, Codable, Sendable {
    /// CoreAudio device UID. `nil` selects the system default.
    public var inputUID: String?
    public var outputUID: String?
    public var inputVolume: Double = 1
    public var outputVolume: Double = 1
    public var inputMode: VoiceInputMode = .voiceActivity
    /// Nil when nothing usable is recorded; push to talk then keeps the microphone closed.
    public var pushToTalkShortcut: PushToTalkShortcut? = .control
    /// Seconds the microphone stays open after the shortcut is released, 0...2.
    public var pushToTalkReleaseDelay = 0.02
    /// Apple voice processing. macOS runs noise suppression and echo cancellation in one unit,
    /// so either switch turns it on; see `VoiceProcessingOptions`.
    public var noiseSuppression: VoiceNoiseSuppression = .standard
    public var echoCancellation = true
    public var automaticGainControl = true
    /// Voice activity: transmit only above the threshold, or let the detector follow the room.
    public var voiceActivityAutomatic = true
    /// dBFS of a 20 ms frame, -100...0.
    public var voiceActivityThreshold: Double = -50
    public init() {}

    /// The highest input and output level, 200 %. Levels above 100 % pass a soft limiter.
    public static let maximumLevel = 2.0
    public static let maximumReleaseDelay = 2.0

    private enum CodingKeys: String, CodingKey {
        case inputUID, outputUID, inputVolume, outputVolume, inputMode, pushToTalkShortcut
        case pushToTalkReleaseDelay, noiseSuppression, echoCancellation, automaticGainControl
        case voiceActivityAutomatic, voiceActivityThreshold
        /// Read only, to migrate the typed key name of earlier versions.
        case pushToTalkKey
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(inputUID, forKey: .inputUID)
        try c.encodeIfPresent(outputUID, forKey: .outputUID)
        try c.encode(inputVolume, forKey: .inputVolume)
        try c.encode(outputVolume, forKey: .outputVolume)
        try c.encode(inputMode, forKey: .inputMode)
        // An explicit null keeps "no shortcut" from migrating back to the default.
        try c.encode(pushToTalkShortcut, forKey: .pushToTalkShortcut)
        try c.encode(pushToTalkReleaseDelay, forKey: .pushToTalkReleaseDelay)
        try c.encode(noiseSuppression, forKey: .noiseSuppression)
        try c.encode(echoCancellation, forKey: .echoCancellation)
        try c.encode(automaticGainControl, forKey: .automaticGainControl)
        try c.encode(voiceActivityAutomatic, forKey: .voiceActivityAutomatic)
        try c.encode(voiceActivityThreshold, forKey: .voiceActivityThreshold)
    }

    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown values and out-of-range levels fall back to defaults.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputUID = (try? c.decodeIfPresent(String.self, forKey: .inputUID)) ?? nil
        outputUID = (try? c.decodeIfPresent(String.self, forKey: .outputUID)) ?? nil
        inputVolume = Self.level(try? c.decode(Double.self, forKey: .inputVolume))
        outputVolume = Self.level(try? c.decode(Double.self, forKey: .outputVolume))
        inputMode = (try? c.decode(VoiceInputMode.self, forKey: .inputMode)) ?? .voiceActivity
        if c.contains(.pushToTalkShortcut) {
            pushToTalkShortcut = (try? c.decodeIfPresent(PushToTalkShortcut.self, forKey: .pushToTalkShortcut)) ?? nil
        } else if let name = try? c.decode(String.self, forKey: .pushToTalkKey), !name.isEmpty {
            // Earlier versions stored a typed key name.
            pushToTalkShortcut = PushToTalkShortcut.legacy(name)
        }
        let delay = (try? c.decode(Double.self, forKey: .pushToTalkReleaseDelay)) ?? 0.02
        pushToTalkReleaseDelay = delay.isFinite ? min(max(delay, 0), Self.maximumReleaseDelay) : 0.02
        noiseSuppression = (try? c.decode(VoiceNoiseSuppression.self, forKey: .noiseSuppression)) ?? .standard
        echoCancellation = (try? c.decode(Bool.self, forKey: .echoCancellation)) ?? true
        automaticGainControl = (try? c.decode(Bool.self, forKey: .automaticGainControl)) ?? true
        voiceActivityAutomatic = (try? c.decode(Bool.self, forKey: .voiceActivityAutomatic)) ?? true
        voiceActivityThreshold = VoiceActivityDetector.clampThreshold(
            (try? c.decode(Double.self, forKey: .voiceActivityThreshold)) ?? -50)
    }

    /// Clamps a persisted level into 0...200 %, treating missing or non-finite values as full volume.
    private static func level(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 1 }
        return min(max(value, 0), maximumLevel)
    }

    /// What the engine's voice processing unit should do for these settings.
    var processing: VoiceProcessingOptions {
        VoiceProcessingOptions(enabled: noiseSuppression != .off || echoCancellation || automaticGainControl,
                               automaticGainControl: automaticGainControl)
    }

    /// How the voice-activity gate is configured. Push to talk bypasses it.
    var voiceActivity: VoiceActivityConfiguration {
        VoiceActivityConfiguration(enabled: inputMode == .voiceActivity,
                                   automatic: voiceActivityAutomatic,
                                   threshold: voiceActivityThreshold)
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
