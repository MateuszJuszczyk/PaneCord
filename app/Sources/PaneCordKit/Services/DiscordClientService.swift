import Foundation

/// The UI's only window into Discord. Today it is backed by `MockDiscordClient`;
/// later by an adapter over the Rust `PaneClient` (UniFFI, see docs/plan.md D1/D3),
/// which owns all state and hands Swift ready-made snapshots.
public protocol DiscordClientService: Sendable {
    var loadsChannelsOnDemand: Bool { get }
    func activate(channel: Snowflake?) async
    func currentUser() async throws -> User
    func guilds() async throws -> [GuildNode]
    func channels(guild: Snowflake) async throws -> [Channel]
    func privateChannels() async throws -> [PrivateChannel]
    /// Messages older than `before` (or newest when nil), ascending by id, at most `limit`.
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message]
    func members(guild: Snowflake) async throws -> [Member]
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message
}

public enum DiscordServiceError: Error, Equatable, Sendable {
    case unknownChannel
    case sendFailed(String)
}

public extension DiscordClientService {
    var loadsChannelsOnDemand: Bool { false }
    func activate(channel: Snowflake?) async {}
}
