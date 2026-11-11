import Foundation

/// The UI's only window into Discord. Today it is backed by `MockDiscordClient`;
/// later by an adapter over the Rust `PaneClient` (UniFFI, see docs/plan.md D1/D3),
/// which owns all state and hands Swift ready-made snapshots.
public protocol DiscordClientService: Sendable {
    var loadsChannelsOnDemand: Bool { get }
    func accountPresentation() async -> AccountPresentation?
    func knownUsers(ids: [Snowflake]) async -> [User]
    func activate(channel: Snowflake?) async
    func currentUser() async throws -> User
    func guilds() async throws -> [GuildNode]
    func channels(guild: Snowflake) async throws -> [Channel]
    func privateChannels() async throws -> [PrivateChannel]
    /// Messages older than `before` (or newest when nil), ascending by id, at most `limit`.
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message]
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel]
    func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings
    func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?) async throws -> ChannelNotificationSettings
    func pins(channel: Snowflake) async throws -> [Message]
    func members(guild: Snowflake) async throws -> [Member]
    func selectMembers(guild: Snowflake?, channel: Snowflake?) async
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message
    func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message
    func deleteMessage(channel: Snowflake, message: Snowflake) async throws
    /// Discord message search (`GET /guilds/{id}/messages/search` or `/channels/{id}/messages/search`), newest first.
    func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage
}

public enum DiscordServiceError: Error, Equatable, Sendable {
    case unknownChannel
    case sendFailed(String)
}

public struct AccountPresentation: Sendable {
    public let user: User?
    public let guilds: [GuildNode]
    public let privateChannels: [PrivateChannel]
}
public extension DiscordClientService {
    func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message { throw MessageSearchError.notImplemented }
    func deleteMessage(channel: Snowflake, message: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] { [] }
    func pins(channel: Snowflake) async throws -> [Message] { throw MessageSearchError.notImplemented }
    func accountPresentation() async -> AccountPresentation? { nil }
    func knownUsers(ids: [Snowflake]) async -> [User] { [] }
    var loadsChannelsOnDemand: Bool { false }
    func activate(channel: Snowflake?) async {}
}

public extension DiscordClientService {
    func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        throw MessageSearchError.notImplemented
    }
}

public struct ChannelNotificationSettings: Equatable, Sendable {
    public var known: Bool
    public var messageNotifications: UInt64?
    public var muted: Bool?
    public var guildMessageNotifications: UInt64?
    public var guildMuted: Bool?
}

public extension DiscordClientService {
    func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings { throw MessageSearchError.notImplemented }
    func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?) async throws -> ChannelNotificationSettings { throw MessageSearchError.notImplemented }
}

/// A channel-scoped window, not an assertion that the whole guild is loaded.
public struct MemberPresentation: Sendable {
    public var members: [Member]
    public var isLoading: Bool
    public var isPartial: Bool
    public init(members: [Member], isLoading: Bool = false, isPartial: Bool = false) {
        self.members = members; self.isLoading = isLoading; self.isPartial = isPartial
    }
}
public extension DiscordClientService {
    func selectMembers(guild: Snowflake?, channel: Snowflake?) async {}
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        MemberPresentation(members: try await members(guild: guild))
    }
}
