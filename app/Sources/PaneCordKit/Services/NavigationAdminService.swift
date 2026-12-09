import Foundation
import PaneCordCore

/// The account's place in one server's role hierarchy. Discord lets a member act on another
/// only when their highest role ranks above the target's; the owner outranks every role.
public struct GuildStanding: Equatable, Sendable {
    public var ownerID: Snowflake
    /// Position of the account's highest role; `@everyone` alone is 0.
    public var highestRole: Int
    public init(ownerID: Snowflake, highestRole: Int) {
        self.ownerID = ownerID; self.highestRole = highestRole
    }
}

/// One channel's new place in a server: its slot among its siblings and, when it changes
/// category, the new parent (nil moves it out of any category).
public struct ChannelPlacement: Equatable, Sendable {
    public var id: Snowflake
    public var position: Int
    public var changesParent: Bool
    public var parentID: Snowflake?
    public init(id: Snowflake, position: Int, changesParent: Bool = false, parentID: Snowflake? = nil) {
        self.id = id; self.position = position; self.changesParent = changesParent; self.parentID = parentID
    }
}

/// The settings a forum channel keeps besides its name, tags and permissions.
public struct ForumSettings: Equatable, Sendable {
    public var guidelines: String
    public var defaultReaction: ForumTagEmoji?
    /// 0 latest activity, 1 creation date; nil leaves Discord's default.
    public var defaultSortOrder: Int?
    /// 0 not set, 1 list, 2 gallery.
    public var defaultLayout: Int
    public var requireTag: Bool
    /// Slowmode a new post starts with, in seconds.
    public var defaultThreadSlowmode: Int
    public init(guidelines: String = "", defaultReaction: ForumTagEmoji? = nil, defaultSortOrder: Int? = nil,
                defaultLayout: Int = 0, requireTag: Bool = false, defaultThreadSlowmode: Int = 0) {
        self.guidelines = guidelines; self.defaultReaction = defaultReaction
        self.defaultSortOrder = defaultSortOrder; self.defaultLayout = defaultLayout
        self.requireTag = requireTag; self.defaultThreadSlowmode = defaultThreadSlowmode
    }
}

/// How loudly a followed thread reaches the account, in Discord's thread member flags.
public enum ThreadNotificationLevel: Sendable, Equatable, CaseIterable {
    case allMessages, onlyMentions, nothing

    static let mask: UInt64 = 0b1110
    var bit: UInt64 {
        switch self { case .allMessages: 1 << 1; case .onlyMentions: 1 << 2; case .nothing: 1 << 3 }
    }
    /// The flags with this level in place of whichever one they carried.
    func applied(to flags: UInt64) -> UInt64 { (flags & ~Self.mask) | bit }
    init?(flags: UInt64) {
        guard let level = Self.allCases.first(where: { flags & $0.bit != 0 }) else { return nil }
        self = level
    }
}

/// Channel layout, forum post moderation and forum settings. Every call has a default that
/// reports itself unimplemented, so a service that predates it keeps compiling.
public protocol NavigationAdminService: Sendable {
    /// The account's role-hierarchy standing, for the servers that report it.
    func guildStanding() async -> [Snowflake: GuildStanding]
    /// Moves channels and categories in one call.
    func moveChannels(guild: Snowflake, _ placements: [ChannelPlacement]) async throws
    func setThreadPinned(_ thread: Snowflake, pinned: Bool) async throws
    /// Locks or unlocks a thread. Declared here as well as on `ThreadAdministrationService`, so
    /// the model reaches it without asking which concrete service it holds.
    func setThreadLocked(_ thread: Channel, locked: Bool) async throws
    /// Changes the account's own notification level or mute for a thread it follows and
    /// returns the member flags afterwards when Discord reports them.
    func updateThreadNotifications(thread: Snowflake, flags: UInt64?, muted: Bool?,
                                   mute: ChannelMuteWindow?) async throws -> UInt64?
    func forumSettings(channel: Snowflake) async throws -> ForumSettings
    func saveForumSettings(channel: Snowflake, _ settings: ForumSettings) async throws -> ForumSettings
    /// Reads one thread of the server that no listing has carried, for a link to it.
    func fetchThread(guild: Snowflake, thread: Snowflake) async throws -> Channel
    /// Starts or stops asking Discord for one thread's participant list.
    func watchThreadRoster(_ thread: Snowflake?) async
}

public extension NavigationAdminService {
    func guildStanding() async -> [Snowflake: GuildStanding] { [:] }
    func moveChannels(guild: Snowflake, _ placements: [ChannelPlacement]) async throws {
        throw MessageSearchError.notImplemented
    }
    func setThreadPinned(_ thread: Snowflake, pinned: Bool) async throws { throw MessageSearchError.notImplemented }
    func setThreadLocked(_ thread: Channel, locked: Bool) async throws { throw MessageSearchError.notImplemented }
    func updateThreadNotifications(thread: Snowflake, flags: UInt64?, muted: Bool?,
                                   mute: ChannelMuteWindow?) async throws -> UInt64? {
        throw MessageSearchError.notImplemented
    }
    func forumSettings(channel: Snowflake) async throws -> ForumSettings { throw MessageSearchError.notImplemented }
    func saveForumSettings(channel: Snowflake, _ settings: ForumSettings) async throws -> ForumSettings {
        throw MessageSearchError.notImplemented
    }
    func fetchThread(guild: Snowflake, thread: Snowflake) async throws -> Channel { throw MessageSearchError.notImplemented }
    func watchThreadRoster(_ thread: Snowflake?) async {}
}

extension CoreDiscordClient {
    public func fetchThread(guild: Snowflake, thread: Snowflake) async throws -> Channel {
        guard guild != 0, thread != 0 else { throw DiscordServiceError.unknownChannel }
        let found = try await client.fetchThread(guild: guild, thread: thread)
        return Self.listedThread(found, guild: guild)
    }

    public func guildStanding() async -> [Snowflake: GuildStanding] {
        Dictionary(client.guildStanding().map {
            ($0.guildId, GuildStanding(ownerID: $0.ownerId, highestRole: Int(clamping: $0.highestRolePosition)))
        }, uniquingKeysWith: { _, new in new })
    }

    public func moveChannels(guild: Snowflake, _ placements: [ChannelPlacement]) async throws {
        guard guild != 0, !placements.isEmpty else { throw DiscordServiceError.unknownChannel }
        try await client.modifyGuildChannelPositions(guild: guild, positions: placements.map {
            ChannelPositionInput(id: $0.id, position: UInt32(clamping: $0.position), changeParent: $0.changesParent,
                                 parentId: $0.parentID, lockPermissions: nil)
        })
    }

    public func setThreadPinned(_ thread: Snowflake, pinned: Bool) async throws {
        guard thread != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.setThreadPinned(thread: thread, pinned: pinned)
    }

    public func updateThreadNotifications(thread: Snowflake, flags: UInt64?, muted: Bool?,
                                          mute: ChannelMuteWindow?) async throws -> UInt64? {
        guard thread != 0 else { throw DiscordServiceError.unknownChannel }
        let formatter = ISO8601DateFormatter()
        return try await client.updateThreadMemberSettings(
            thread: thread,
            settings: ThreadMemberSettingsInput(
                flags: flags, muted: muted,
                muteEndTime: mute?.endTime.map { formatter.string(from: $0) },
                // Discord reads a window of -1 as "until turned back on".
                muteWindowSeconds: mute.map { $0.selectedTimeWindow == 0 ? -1 : Int64(clamping: $0.selectedTimeWindow) }))
    }

    public func forumSettings(channel: Snowflake) async throws -> ForumSettings {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.forumSettings(try await client.forumSettings(channel: channel))
    }

    public func saveForumSettings(channel: Snowflake, _ settings: ForumSettings) async throws -> ForumSettings {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        let reaction = settings.defaultReaction
        var emojiID: UInt64?
        var emojiName: String?
        switch reaction {
        case .custom(let id): emojiID = id
        case .unicode(let name): emojiName = name
        case nil: break
        }
        return Self.forumSettings(try await client.setForumSettings(
            channel: channel,
            settings: ForumSettingsRecord(
                guidelines: settings.guidelines.isEmpty ? nil : settings.guidelines,
                reactionEmojiId: emojiID, reactionEmojiName: emojiName,
                defaultSortOrder: settings.defaultSortOrder.map { UInt8(clamping: $0) },
                defaultLayout: UInt8(clamping: settings.defaultLayout), requireTag: settings.requireTag,
                defaultThreadSlowmode: UInt32(clamping: settings.defaultThreadSlowmode))))
    }

    public func watchThreadRoster(_ thread: Snowflake?) async {
        client.watchThreadRoster(thread: thread)
    }

    nonisolated static func forumSettings(_ record: ForumSettingsRecord) -> ForumSettings {
        let reaction: ForumTagEmoji? = if let id = record.reactionEmojiId {
            .custom(id)
        } else if let name = record.reactionEmojiName, !name.isEmpty {
            .unicode(name)
        } else {
            nil
        }
        return ForumSettings(guidelines: record.guidelines ?? "", defaultReaction: reaction,
                             defaultSortOrder: record.defaultSortOrder.map(Int.init),
                             defaultLayout: Int(record.defaultLayout), requireTag: record.requireTag,
                             defaultThreadSlowmode: Int(record.defaultThreadSlowmode))
    }
}
