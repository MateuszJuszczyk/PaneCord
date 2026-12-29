import Foundation

/// One live stage instance, projected from the core's record. The core reports the
/// privacy level as a raw number, so a level this build does not know reads as guild-only.
public struct StageInstance: Identifiable, Hashable, Sendable {
    /// Who may join the stage. The core accepts only these two values.
    public enum PrivacyLevel: UInt8, Sendable, Hashable, CaseIterable {
        case everyone = 1
        case guildOnly = 2

        public var title: String {
            switch self {
            case .everyone: LocalizedString.string("voice.stage.privacyEveryone")
            case .guildOnly: LocalizedString.string("voice.stage.privacyGuild")
            }
        }
    }

    /// The limits the core enforces before it sends a stage instance.
    public enum Limits {
        public static let topicLength = 120
    }

    /// Why the core would reject a topic, or nil when it would accept it.
    public enum ValidationFailure: Equatable, Sendable {
        case emptyTopic
        case topicTooLong
        case controlCharacter

        public var message: String {
            switch self {
            case .emptyTopic: LocalizedString.string("voice.stage.topicEmpty")
            case .topicTooLong: LocalizedString.string("voice.stage.topicTooLong", StageInstance.Limits.topicLength)
            case .controlCharacter: LocalizedString.string("voice.stage.topicControl")
            }
        }
    }

    public let id: Snowflake
    public var channelID: Snowflake
    public var topic: String
    public var privacyLevel: PrivacyLevel
    public var discoverableDisabled: Bool

    public init(id: Snowflake, channelID: Snowflake, topic: String,
                privacyLevel: PrivacyLevel = .guildOnly, discoverableDisabled: Bool = false) {
        self.id = id
        self.channelID = channelID
        self.topic = topic
        self.privacyLevel = privacyLevel
        self.discoverableDisabled = discoverableDisabled
    }

    /// The checks the core runs before it starts or modifies a stage: a non-empty topic
    /// of at most 120 characters with no control characters.
    public static func validationFailure(topic: String) -> ValidationFailure? {
        if topic.isEmpty { return .emptyTopic }
        if topic.count > Limits.topicLength { return .topicTooLong }
        if topic.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .controlCharacter
        }
        return nil
    }
}
