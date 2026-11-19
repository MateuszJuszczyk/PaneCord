import Foundation

/// What a notification candidate is, from the gate's point of view. A direct message
/// that also mentions the account counts as a direct message.
public enum NotificationKind: String, Sendable, CaseIterable {
    case mention
    case directMessage
    case guildMessage

    public init(_ event: IncomingNotification) {
        if event.isDM {
            self = .directMessage
        } else if event.mentionsMe {
            self = .mention
        } else {
            self = .guildMessage
        }
    }
}

/// The five privacy switches the user owns. Mentions and direct messages are on, other
/// guild messages are off, Do Not Disturb is respected and the sound is on.
public struct NotificationPreferences: Equatable, Sendable {
    public var notifyOnMention: Bool
    public var notifyOnDirectMessage: Bool
    public var notifyOnGuildMessage: Bool
    public var notifyWhileDoNotDisturb: Bool
    public var playSound: Bool

    public init(
        notifyOnMention: Bool = true,
        notifyOnDirectMessage: Bool = true,
        notifyOnGuildMessage: Bool = false,
        notifyWhileDoNotDisturb: Bool = false,
        playSound: Bool = true
    ) {
        self.notifyOnMention = notifyOnMention
        self.notifyOnDirectMessage = notifyOnDirectMessage
        self.notifyOnGuildMessage = notifyOnGuildMessage
        self.notifyWhileDoNotDisturb = notifyWhileDoNotDisturb
        self.playSound = playSound
    }

    /// Whether the switch for one kind of message is on.
    public func allows(_ kind: NotificationKind) -> Bool {
        switch kind {
        case .mention: notifyOnMention
        case .directMessage: notifyOnDirectMessage
        case .guildMessage: notifyOnGuildMessage
        }
    }
}

/// What the gate decided for one candidate: whether it is delivered at all, and whether
/// it plays a sound. A suppressed candidate never plays one.
public struct NotificationDecision: Equatable, Sendable {
    public var delivers: Bool
    public var playsSound: Bool

    public static let suppressed = NotificationDecision(delivers: false, playsSound: false)

    public init(delivers: Bool, playsSound: Bool) {
        self.delivers = delivers
        self.playsSound = playsSound
    }
}

/// The delivery policy for one notification candidate: the user's presence, the five
/// preferences and the kind of message. Pure, so every branch is unit-testable without
/// AppKit or UserNotifications.
public struct NotificationGate: Equatable, Sendable {
    public var presence: PresenceStatus
    public var preferences: NotificationPreferences
    public var kind: NotificationKind

    public init(presence: PresenceStatus, preferences: NotificationPreferences, kind: NotificationKind) {
        self.presence = presence
        self.preferences = preferences
        self.kind = kind
    }

    /// The kind's switch decides first, then Do Not Disturb suppresses everything the
    /// `notifyWhileDoNotDisturb` override does not re-enable.
    public var decision: NotificationDecision {
        guard preferences.allows(kind) else { return .suppressed }
        guard presence != .dnd || preferences.notifyWhileDoNotDisturb else { return .suppressed }
        return NotificationDecision(delivers: true, playsSound: preferences.playSound)
    }
}
