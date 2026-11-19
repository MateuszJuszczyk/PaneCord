import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose reaction-user reads fail on demand, so the error path is reachable.
private actor ReactionUserFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true

    func setFailing(_ value: Bool) { failing = value }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                       after: Snowflake?, limit: Int) async throws -> [User] {
        if failing { throw DiscordServiceError.sendFailed("reactions unavailable") }
        return try await base.reactionUsers(channel: channel, message: message, reaction: reaction,
                                            after: after, limit: limit)
    }
    func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction,
                     add: Bool) async throws {
        try await base.setReaction(channel: channel, message: message, reaction: reaction, add: add)
    }
}

/// Implements only the required surface, so the reaction-user read falls back to the default.
private struct BareReactionUserService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@MainActor @Suite struct ReactionUserTests {
    /// The first text channel of the first guild and its newest message.
    private func firstMessage(_ service: any DiscordClientService) async throws -> Message {
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text })
        return try #require(try await service.messages(channel: channel.id, before: nil, limit: 50).first)
    }

    @Test func mockAnswersWithTheAuthorAndTheAccount() async throws {
        let mock = MockDiscordClient()
        let message = try await firstMessage(mock)
        let reaction = Reaction(emoji: "👍", count: 1, me: true)
        try await mock.setReaction(channel: message.channelID, message: message.id,
                                   reaction: reaction, add: true)

        let users = try await mock.reactionUsers(channel: message.channelID, message: message.id,
                                                 reaction: reaction, after: nil, limit: 100)
        #expect(users.isEmpty == false)
        #expect(users.contains { $0.id == message.author.id } || message.author.id == users.first?.id)
        #expect(Set(users.map(\.id)).count == users.count, "no duplicate rows")
    }

    @Test func mockRejectsAnUnknownMessageOrReaction() async throws {
        let mock = MockDiscordClient()
        let message = try await firstMessage(mock)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.reactionUsers(channel: message.channelID, message: 0,
                                             reaction: Reaction(emoji: "👍", count: 1, me: false),
                                             after: nil, limit: 100)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.reactionUsers(channel: message.channelID, message: message.id,
                                             reaction: Reaction(emoji: "🦄", count: 1, me: false),
                                             after: nil, limit: 100)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.reactionUsers(channel: message.channelID, message: message.id,
                                             reaction: Reaction(emoji: "👍", count: 1, me: false),
                                             after: nil, limit: 0)
        }
    }

    @Test func timelineReturnsTheListAndSurfacesFailures() async throws {
        let service = ReactionUserFailingService()
        let message = try await firstMessage(service)
        let reaction = Reaction(emoji: "👍", count: 1, me: true)
        try await service.setReaction(channel: message.channelID, message: message.id,
                                      reaction: reaction, add: true)
        let timeline = ChannelTimeline(channelID: message.channelID, service: service)

        let failed = await timeline.reactionUsers(message: message.id, reaction: reaction)
        #expect(failed.isEmpty)
        #expect(timeline.lastError != nil)

        await service.setFailing(false)
        let listed = await timeline.reactionUsers(message: message.id, reaction: reaction)
        #expect(timeline.lastError == nil)
        #expect(listed.isEmpty == false)
    }

    @Test func timelineRejectsAZeroMessageWithoutACall() async {
        let service = BareReactionUserService()
        let timeline = ChannelTimeline(channelID: 1, service: service)
        let users = await timeline.reactionUsers(message: 0, reaction: Reaction(emoji: "👍", count: 1, me: false))
        #expect(users.isEmpty)
        #expect(timeline.lastError == nil, "a zero id is not a service failure")
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareReactionUserService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.reactionUsers(channel: 1, message: 2,
                                                reaction: Reaction(emoji: "👍", count: 1, me: false),
                                                after: nil, limit: 100)
        }
    }
}
