import Foundation

/// The widget settings a guild can change. The widget is the small public card that
/// shows a server's name, invite and online count on a website.
public struct GuildWidgetSettings: Hashable, Sendable {
    public var enabled: Bool
    /// The invite channel the public widget points at. Discord clears it when the
    /// widget is disabled.
    public var channelID: Snowflake?

    public init(enabled: Bool = false, channelID: Snowflake? = nil) {
        self.enabled = enabled
        self.channelID = channelID
    }
}

/// One channel the public widget advertises.
public struct WidgetChannel: Hashable, Sendable, Identifiable {
    public var id: Snowflake
    public var name: String
    public var position: Int

    public init(id: Snowflake, name: String, position: Int = 0) {
        self.id = id; self.name = name; self.position = position
    }
}

/// One member the public widget advertises. The payload carries no id, only a name.
public struct WidgetMember: Hashable, Sendable, Identifiable {
    public var username: String
    public var status: PresenceStatus
    public var avatarURL: URL?

    /// The payload has no id, so the name is the identity. Two members with the same
    /// name are indistinguishable in the widget, which is what Discord serves.
    public var id: String { username }

    public init(username: String, status: PresenceStatus = .unknown, avatarURL: URL? = nil) {
        self.username = username; self.status = status; self.avatarURL = avatarURL
    }
}

/// The anonymous payload served by the public widget endpoint, which is what an
/// embedded widget shows.
public struct GuildWidget: Hashable, Sendable {
    public var name: String
    public var instantInvite: URL?
    public var presenceCount: Int
    public var channels: [WidgetChannel]
    public var members: [WidgetMember]

    public init(name: String = "", instantInvite: URL? = nil, presenceCount: Int = 0,
                channels: [WidgetChannel] = [], members: [WidgetMember] = []) {
        self.name = name; self.instantInvite = instantInvite
        self.presenceCount = presenceCount; self.channels = channels; self.members = members
    }

    /// "1 member online" or "12 members online", so the card reads as a sentence.
    public var presenceText: String {
        presenceCount == 1
            ? LocalizedString.string("members.widget.presence.one")
            : LocalizedString.string("members.widget.presence.other", presenceCount)
    }
}
