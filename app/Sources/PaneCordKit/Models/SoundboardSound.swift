import Foundation

/// One soundboard sound, projected for the picker and the management sheet. The core's
/// FFI record stays behind the service boundary.
public struct SoundboardSound: Identifiable, Hashable, Sendable {
    /// The limits the core enforces before it creates or modifies a sound.
    public enum Limits {
        public static let nameLength = 2...32
        public static let volumeRange = 0.0...1.0
    }

    /// Why the core would reject a name, or nil when it would accept it.
    public enum ValidationFailure: Error, Equatable, Sendable {
        case nameTooShort
        case nameTooLong
        case controlCharacter

        public var message: String {
            switch self {
            case .nameTooShort:
                LocalizedString.string("members.soundboard.validation.nameTooShort",
                                       SoundboardSound.Limits.nameLength.lowerBound)
            case .nameTooLong:
                LocalizedString.string("members.soundboard.validation.nameTooLong",
                                       SoundboardSound.Limits.nameLength.upperBound)
            case .controlCharacter:
                LocalizedString.string("members.soundboard.validation.controlCharacter")
            }
        }
    }

    public let id: Snowflake
    /// The guild that owns the sound, or nil for a sound Discord ships with every account.
    public var guildID: Snowflake?
    public var name: String
    /// Playback volume from 0 to 1. A sound the core did not report plays at full volume.
    public var volume: Double
    /// The unicode emoji the picker shows on the button.
    public var emojiName: String?
    /// False once the guild lost the sound; the picker shows it disabled.
    public var available: Bool
    /// True for a sound Discord ships with every account.
    public var isDefault: Bool

    public init(id: Snowflake, guildID: Snowflake?, name: String, volume: Double = 1,
                emojiName: String? = nil, available: Bool = true, isDefault: Bool = false) {
        self.id = id
        self.guildID = guildID
        self.name = name
        self.volume = volume
        self.emojiName = emojiName
        self.available = available
        self.isDefault = isDefault
    }

    /// The checks the core runs before it creates or modifies a sound: a trimmed name of
    /// 2 to 32 characters with no control characters.
    public static func validationFailure(name: String) -> ValidationFailure? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count < Limits.nameLength.lowerBound { return .nameTooShort }
        if name.count > Limits.nameLength.upperBound { return .nameTooLong }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .controlCharacter
        }
        return nil
    }
}
