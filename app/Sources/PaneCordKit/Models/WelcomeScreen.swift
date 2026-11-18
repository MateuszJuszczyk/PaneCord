import Foundation

/// One channel row of a guild welcome screen.
public struct WelcomeChannel: Identifiable, Hashable, Sendable {
    public var channelID: Snowflake
    public var description: String
    public var emojiID: Snowflake?
    public var emojiName: String?

    public var id: Snowflake { channelID }

    public init(channelID: Snowflake, description: String, emojiID: Snowflake? = nil, emojiName: String? = nil) {
        self.channelID = channelID
        self.description = description
        self.emojiID = emojiID
        self.emojiName = emojiName
    }
}

/// One guild welcome screen, projected from the core's record. The core reports no
/// enabled flag, so `isEnabled` is derived from the content Discord keeps for a screen.
public struct WelcomeScreen: Hashable, Sendable {
    /// The limits the core enforces when a welcome screen is replaced.
    public enum Limits {
        public static let descriptionLength = 140
        public static let channelDescriptionLength = 42
        public static let channelCount = 5
    }

    /// Why the core would reject a screen, or nil when it would accept it.
    public enum ValidationFailure: Equatable, Sendable {
        case missingChannel
        case tooManyChannels
        case duplicateChannel(Snowflake)
        case descriptionTooLong
        case channelDescriptionTooLong(Snowflake)
        case controlCharacter

        public var message: String {
            switch self {
            case .missingChannel:
                LocalizedString.string("members.welcome.validation.missingChannel")
            case .tooManyChannels:
                LocalizedString.string("members.welcome.validation.tooManyChannels",
                                       WelcomeScreen.Limits.channelCount)
            case .duplicateChannel:
                LocalizedString.string("members.welcome.validation.duplicateChannel")
            case .descriptionTooLong:
                LocalizedString.string("members.welcome.validation.descriptionTooLong",
                                       WelcomeScreen.Limits.descriptionLength)
            case .channelDescriptionTooLong:
                LocalizedString.string("members.welcome.validation.channelDescriptionTooLong",
                                       WelcomeScreen.Limits.channelDescriptionLength)
            case .controlCharacter:
                LocalizedString.string("members.welcome.validation.controlCharacter")
            }
        }
    }

    public var guildID: Snowflake
    public var description: String?
    public var channels: [WelcomeChannel]

    /// Discord treats a screen with no description and no channels as off.
    public var isEnabled: Bool {
        !(description ?? "").isEmpty || !channels.isEmpty
    }

    public init(guildID: Snowflake, description: String? = nil, channels: [WelcomeChannel] = []) {
        self.guildID = guildID
        self.description = description
        self.channels = channels
    }

    /// The checks the core runs before it sends an update, in the same order: the
    /// description, the channel count, then each channel's id, description and uniqueness.
    public var validationFailure: ValidationFailure? {
        if let description {
            if description.count > Limits.descriptionLength { return .descriptionTooLong }
            if Self.hasControlCharacter(description, allowingNewlines: true) { return .controlCharacter }
        }
        if channels.count > Limits.channelCount { return .tooManyChannels }
        var seen: Set<Snowflake> = []
        for channel in channels {
            if channel.channelID == 0 { return .missingChannel }
            if channel.description.count > Limits.channelDescriptionLength {
                return .channelDescriptionTooLong(channel.channelID)
            }
            if Self.hasControlCharacter(channel.description, allowingNewlines: false) { return .controlCharacter }
            if !seen.insert(channel.channelID).inserted { return .duplicateChannel(channel.channelID) }
        }
        return nil
    }

    private static func hasControlCharacter(_ text: String, allowingNewlines: Bool) -> Bool {
        text.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            return !(allowingNewlines && scalar == "\n")
        }
    }
}
