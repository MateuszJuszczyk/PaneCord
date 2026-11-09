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
    public func currentUser() async throws -> User {
        if let cached = client.accountProjection().user, cached.username != "Unknown user" { return Self.user(cached) }
        return Self.user(try await client.accountUser())
    }
    public func guilds() async throws -> [GuildNode] { Self.guilds(client.accountProjection()) }
    public func accountPresentation() async -> AccountPresentation? {
        let snapshot = client.accountProjection()
        return AccountPresentation(user: snapshot.user.map(Self.user), guilds: Self.guilds(snapshot), privateChannels: Self.privateChannels(snapshot))
    }
    public func knownUsers(ids: [Snowflake]) async -> [User] { client.projectedUsers(ids: ids).map(Self.user) }
    nonisolated static func guilds(_ snapshot: AccountProjection) -> [GuildNode] {
        let guilds = Dictionary(uniqueKeysWithValues: snapshot.guilds.map {
            ($0.id, Guild(id: $0.id, name: $0.name, iconHue: 0, iconURL: $0.iconUrl.flatMap(URL.init(string:))))
        })
        var seen: Set<Snowflake> = []
        var nodes: [GuildNode] = []
        for folder in snapshot.folders {
            let entries = folder.guildIds.compactMap { id -> Guild? in
                guard !seen.contains(id), let guild = guilds[id] else { return nil }
                seen.insert(id); return guild
            }
            guard !entries.isEmpty else { continue }
            if let id = folder.id {
                nodes.append(.folder(GuildFolder(id: id, name: folder.name ?? entries.map(\.name).joined(separator: ", "), hue: 0, guilds: entries, color: folder.color)))
            } else { nodes += entries.map(GuildNode.guild) }
        }
        nodes += snapshot.guilds.compactMap { seen.contains($0.id) ? nil : guilds[$0.id].map(GuildNode.guild) }
        return nodes
    }
    nonisolated static func privateChannels(_ snapshot: AccountProjection) -> [PrivateChannel] {
        snapshot.privateChannels.map { c in
            PrivateChannel(id: c.id, recipients: c.recipients.map(Self.user), name: c.name.isEmpty ? nil : c.name)
        }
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
    public func privateChannels() async throws -> [PrivateChannel] { Self.privateChannels(client.accountProjection()) }
    public func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        return try await client.channelMessages(channel: channel, before: before, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func members(guild: Snowflake) async throws -> [Member] { [] }
    public func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        Self.message(try await client.sendChatMessage(channel: channel, content: draft.content, nonce: draft.nonce, replyTo: draft.replyTo))
    }
    nonisolated public static func user(_ value: AccountUser) -> User {
        User(id: value.id, username: value.username, displayName: value.displayName, avatarHue: 0,
             status: value.status.flatMap(PresenceStatus.init(rawValue:)) ?? (value.status == "invisible" ? .offline : .unknown),
             isBot: value.bot, avatarURL: value.avatarUrl.flatMap(URL.init(string:)), activities: value.activities)
    }
    nonisolated public static func message(_ value: ChatMessage) -> Message {
        Message(id: value.id, channelID: value.channelId, author: user(value.author), content: value.content, timestamp: Date(timeIntervalSince1970: Double(value.timestampMs) / 1000), editedAt: value.editedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }, nonce: value.nonce)
    }
    nonisolated public static func message(_ value: MessageView, author: AccountUser? = nil) -> Message {
        Message(id: value.id, channelID: value.channelId, author: author.map(Self.user) ?? User(id: value.authorId, username: value.authorName, displayName: value.authorName, avatarHue: 0, status: .unknown), content: value.content, timestamp: Date(timeIntervalSince1970: Double(value.timestampMs) / 1000), nonce: value.nonce)
    }
}

extension CoreDiscordClient {
    /// TODO(search): wire `pc-ffi` to Discord's `GET /guilds/{id}/messages/search` and
    /// `GET /channels/{id}/messages/search` (resolve `from:` names to author ids, `in:` names to
    /// channel ids, days to snowflake min/max ids). Until then the panel shows this error.
    public func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        throw MessageSearchError.notImplemented
    }
}
