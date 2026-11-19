import Foundation

/// One guild's notification settings. A field stays `nil` until the server reports it, so
/// the sheet can tell "off" from "not known yet".
public struct GuildNotificationSettings: Equatable, Sendable {
    public var known: Bool
    public var messageNotifications: UInt64?
    public var muted: Bool?
    public var muteWindow: ChannelMuteWindow?
    public var suppressEveryone: Bool?
    public var suppressRoles: Bool?
    public var mobilePush: Bool?
    /// How many channels carry their own override.
    public var channelOverrideCount: Int

    public init(known: Bool, messageNotifications: UInt64? = nil, muted: Bool? = nil,
                muteWindow: ChannelMuteWindow? = nil, suppressEveryone: Bool? = nil,
                suppressRoles: Bool? = nil, mobilePush: Bool? = nil,
                channelOverrideCount: Int = 0) {
        self.known = known
        self.messageNotifications = messageNotifications
        self.muted = muted
        self.muteWindow = muteWindow
        self.suppressEveryone = suppressEveryone
        self.suppressRoles = suppressRoles
        self.mobilePush = mobilePush
        self.channelOverrideCount = channelOverrideCount
    }

    /// Whether the guild is muted, treating an unreported flag as not muted.
    public var isMuted: Bool { muted ?? false }

    /// "3 channels have their own settings" or "No channel overrides".
    public var overrideSummary: String {
        channelOverrideCount == 0
            ? LocalizedString.string("members.notifications.noOverrides")
            : LocalizedString.string("members.notifications.overrideCount", channelOverrideCount)
    }
}

/// The guild-wide notification levels Discord offers. Level 3 ("inherit") is a channel
/// concept and is not offered here.
public enum GuildNotificationLevel: UInt64, CaseIterable, Identifiable, Sendable {
    case allMessages = 0
    case onlyMentions = 1
    case nothing = 2

    public var id: UInt64 { rawValue }

    public var title: String {
        switch self {
        case .allMessages: LocalizedString.string("members.notifications.level.all")
        case .onlyMentions: LocalizedString.string("members.notifications.level.mentions")
        case .nothing: LocalizedString.string("members.notifications.level.nothing")
        }
    }

    /// The level a settings value names, or nil when the server reported something this
    /// build does not know.
    public static func named(_ raw: UInt64?) -> GuildNotificationLevel? {
        raw.flatMap(GuildNotificationLevel.init(rawValue:))
    }
}
