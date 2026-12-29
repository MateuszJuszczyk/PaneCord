import Foundation

/// One stored mute and notification level, for a server, a channel or a conversation.
public struct NotificationChoice: Equatable, Sendable {
    public var muted: Bool
    /// When a timed mute ends. Nil means until it is turned off.
    public var mutedUntil: Date?
    /// 0 all messages, 1 only mentions, 2 nothing, 3 or nil inherits.
    public var level: UInt64?

    public init(muted: Bool = false, mutedUntil: Date? = nil, level: UInt64? = nil) {
        self.muted = muted; self.mutedUntil = mutedUntil; self.level = level
    }

    public func isMuted(at now: Date = Date()) -> Bool {
        muted && (mutedUntil.map { $0 > now } ?? true)
    }
}

/// Everything stored for one server. Direct and group messages live under id 0.
public struct NotificationScope: Equatable, Sendable {
    public var server: NotificationChoice
    public var suppressEveryone: Bool
    public var suppressRoles: Bool
    public var mobilePush: Bool
    public var channels: [Snowflake: NotificationChoice]
    /// The channels and categories the account picked for its channel list in Discord. Nil
    /// lists every channel, which is Discord's default.
    public var listed: Set<Snowflake>?
    /// "Hide Muted Channels" as set in Discord.
    public var hidesMuted: Bool

    public init(server: NotificationChoice = NotificationChoice(), suppressEveryone: Bool = false,
                suppressRoles: Bool = false, mobilePush: Bool = true,
                channels: [Snowflake: NotificationChoice] = [:],
                listed: Set<Snowflake>? = nil, hidesMuted: Bool = false) {
        self.server = server; self.suppressEveryone = suppressEveryone
        self.suppressRoles = suppressRoles; self.mobilePush = mobilePush; self.channels = channels
        self.listed = listed; self.hidesMuted = hidesMuted
    }
}
