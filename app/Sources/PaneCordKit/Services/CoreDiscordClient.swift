import Foundation
import PaneCordCore

/// UI projection of the account data owned and fetched by Rust.
public actor CoreDiscordClient: DiscordClientService {
    public nonisolated let loadsChannelsOnDemand = true
    public nonisolated let client: PaneClient
    private var openChannel: Snowflake?
    public init(client: PaneClient) { self.client = client }
    public func activate(channel: Snowflake?) async {
        if let old = openChannel { client.closeChannel(channel: old) }
        openChannel = channel
        if let channel { client.openChannel(channel: channel) }
    }
    public func currentUser() async throws -> User { Self.user(try await client.accountUser()) }
    public func guilds() async throws -> [GuildNode] {
        client.navigationSnapshot().guilds.map { .guild(Guild(id: $0.id, name: $0.name, iconHue: 0)) }
    }
    public func channels(guild: Snowflake) async throws -> [Channel] {
        try await client.guildChannels(guild: guild).compactMap { c in
            let kind: ChannelKind
            switch c.kind {
            case 0: kind = .text
            case 4: kind = .category
            case 5: kind = .announcement
            case 15, 16: kind = .forum
            case 2, 13: kind = .voice
            default: return nil
            }
            return Channel(id: c.id, guildID: guild, name: c.name, kind: kind, parentID: c.parentId, position: Int(c.position), topic: c.topic)
        }
    }
    public func privateChannels() async throws -> [PrivateChannel] {
        try await client.privateChannels().map { c in
            PrivateChannel(id: c.id, recipients: c.recipients.map(Self.user), name: c.name.isEmpty ? nil : c.name)
        }
    }
    public func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        return try await client.channelMessages(channel: channel, before: before, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func members(guild: Snowflake) async throws -> [Member] { [] }
    public func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        Self.message(try await client.sendChatMessage(channel: channel, content: draft.content, nonce: draft.nonce, replyTo: draft.replyTo))
    }
    nonisolated public static func user(_ value: AccountUser) -> User {
        User(id: value.id, username: value.username, displayName: value.displayName, avatarHue: 0, status: .offline, isBot: value.bot)
    }
    nonisolated public static func message(_ value: ChatMessage) -> Message {
        Message(id: value.id, channelID: value.channelId, author: user(value.author), content: value.content, timestamp: Date(timeIntervalSince1970: Double(value.timestampMs) / 1000), editedAt: value.editedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }, nonce: value.nonce)
    }
    nonisolated public static func message(_ value: MessageView) -> Message {
        Message(id: value.id, channelID: value.channelId, author: User(id: value.authorId, username: value.authorName, displayName: value.authorName, avatarHue: 0, status: .offline), content: value.content, timestamp: Date(timeIntervalSince1970: Double(value.timestampMs) / 1000), nonce: value.nonce)
    }
}
