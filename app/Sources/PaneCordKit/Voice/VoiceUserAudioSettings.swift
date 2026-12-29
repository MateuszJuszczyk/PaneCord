import Foundation

/// One speaker's local playback level and mute. Applies on this device only.
public struct VoiceUserAudio: Equatable, Sendable {
    public var volume: Double
    public var muted: Bool
    public init(volume: Double = 1, muted: Bool = false) {
        self.volume = volume; self.muted = muted
    }
}

/// Per-speaker playback settings, persisted in UserDefaults under their own key.
public struct VoiceUserAudioSettings: Equatable, Sendable {
    private var entries: [Snowflake: VoiceUserAudio] = [:]
    public init() {}

    /// A user with no entry plays at full volume and unmuted.
    public func audio(for user: Snowflake) -> VoiceUserAudio { entries[user] ?? VoiceUserAudio() }
    public func volume(for user: Snowflake) -> Double { audio(for: user).volume }
    public func isMuted(_ user: Snowflake) -> Bool { audio(for: user).muted }

    public mutating func setVolume(_ volume: Double, for user: Snowflake) {
        var entry = audio(for: user)
        entry.volume = Self.level(volume)
        store(entry, for: user)
    }

    public mutating func setMuted(_ muted: Bool, for user: Snowflake) {
        var entry = audio(for: user)
        entry.muted = muted
        store(entry, for: user)
    }

    /// Keeps only overrides, so a user returned to the defaults leaves no entry behind.
    private mutating func store(_ entry: VoiceUserAudio, for user: Snowflake) {
        entries[user] = entry == VoiceUserAudio() ? nil : entry
    }

    /// The highest local level, 200 %. The mixer limits the boosted sum.
    public static let maximumVolume = 2.0

    /// Clamps a level into 0...200 %, treating a non-finite value as full volume.
    static func level(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, 0), maximumVolume)
    }

    static let defaultsKey = "PaneCord.voiceUserAudio"
    static let screenDefaultsKey = "PaneCord.voiceScreenAudio"
    public static func load(from defaults: UserDefaults = .standard) -> VoiceUserAudioSettings {
        load(from: defaults, forKey: defaultsKey)
    }
    static func load(from defaults: UserDefaults, forKey key: String) -> VoiceUserAudioSettings {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(VoiceUserAudioSettings.self, from: data) else {
            return VoiceUserAudioSettings()
        }
        return value
    }
    /// Changes the stored settings and returns them. Every row of a call holds a copy, and saving
    /// an old one would undo what another row has changed since.
    static func change(in defaults: UserDefaults = .standard, _ edit: (inout VoiceUserAudioSettings) -> Void) -> VoiceUserAudioSettings {
        var settings = load(from: defaults)
        edit(&settings)
        settings.save(to: defaults)
        return settings
    }
    public func save(to defaults: UserDefaults = .standard) {
        save(to: defaults, forKey: Self.defaultsKey, notification: .voiceUserAudioChanged)
    }
    func save(to defaults: UserDefaults, forKey key: String, notification: Notification.Name) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: notification, object: nil)
    }
}

extension VoiceUserAudioSettings: Codable {
    private struct Entry: Codable {
        var volume: Double
        var muted: Bool
        init(volume: Double, muted: Bool) {
            self.volume = volume; self.muted = muted
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            volume = VoiceUserAudioSettings.level((try? c.decode(Double.self, forKey: .volume)) ?? 1)
            muted = (try? c.decode(Bool.self, forKey: .muted)) ?? false
        }
    }

    /// Tolerant decoding: a payload that is not a user map, or an entry that cannot be read,
    /// falls back to full volume and unmuted.
    public init(from decoder: Decoder) throws {
        let raw = (try? [String: Entry](from: decoder)) ?? [:]
        entries = [:]
        for (key, entry) in raw {
            guard let user = Snowflake(key) else { continue }
            entries[user] = VoiceUserAudio(volume: entry.volume, muted: entry.muted)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let raw = Dictionary(uniqueKeysWithValues: entries.map {
            (String($0.key), Entry(volume: $0.value.volume, muted: $0.value.muted))
        })
        try container.encode(raw)
    }
}

extension Notification.Name {
    /// Posted after a saved per-user level so a connected call picks it up on the next tick.
    static let voiceUserAudioChanged = Notification.Name("PaneCord.voiceUserAudioChanged")
    /// Posted after a saved per-stream Go Live level so a connected call picks it up on the next tick.
    static let voiceScreenAudioChanged = Notification.Name("PaneCord.voiceScreenAudioChanged")
}
