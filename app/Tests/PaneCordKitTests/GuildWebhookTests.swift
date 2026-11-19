import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose guild-wide webhook calls fail on demand, so the error path is
/// reachable without a live account.
private actor GuildWebhookFailingService: DiscordClientService {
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
    func guildWebhooks(guild: Snowflake) async throws -> [Webhook] {
        if failing { throw DiscordServiceError.sendFailed("webhooks unavailable") }
        return try await base.guildWebhooks(guild: guild)
    }
    func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?,
                       avatar: String?) async throws -> Webhook {
        if failing { throw DiscordServiceError.sendFailed("webhooks unavailable") }
        return try await base.modifyWebhook(webhook, name: name, channel: channel, avatar: avatar)
    }
}

/// Implements only the required surface, so the guild-wide webhook methods fall back to
/// the protocol defaults.
private struct BareGuildWebhookService: DiscordClientService {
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

@MainActor @Suite struct GuildWebhookTests {
    /// The first guild and its first two text channels, which is where the mock seeds.
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    private func textChannels(_ service: any DiscordClientService,
                              guild: Snowflake) async throws -> [Channel] {
        try await service.channels(guild: guild).filter { $0.kind == .text }
    }

    @Test func mockListsEveryChannelWebhookWithTheGuildID() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channels = try await textChannels(mock, guild: guild)
        let seededChannel = try #require(channels.first)

        let listed = try await mock.guildWebhooks(guild: guild)
        #expect(listed.count == 2)
        #expect(listed.allSatisfy { $0.guildID == guild })
        #expect(listed.allSatisfy { $0.channelID == seededChannel.id })
        #expect(Set(listed.map(\.id)).count == 2)
    }

    @Test func modifyMovesAWebhookToAnotherChannel() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channels = try await textChannels(mock, guild: guild)
        try #require(channels.count >= 2)
        let source = channels[0]
        let target = channels[1]
        let seeded = try await mock.channelWebhooks(channel: source.id)
        let moving = try #require(seeded.first)

        let moved = try await mock.modifyWebhook(moving.id, name: nil, channel: target.id, avatar: nil)
        #expect(moved.id == moving.id)
        #expect(moved.channelID == target.id)
        #expect(moved.name == moving.name, "an absent name is left alone")

        let afterSource = try await mock.channelWebhooks(channel: source.id)
        #expect(afterSource.contains { $0.id == moving.id } == false)
        let afterTarget = try await mock.channelWebhooks(channel: target.id)
        #expect(afterTarget.contains { $0.id == moving.id })
        #expect(afterSource.count == seeded.count - 1)
    }

    @Test func modifyRenamesWithoutMoving() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try #require(try await textChannels(mock, guild: guild).first)
        let seeded = try await mock.channelWebhooks(channel: channel.id)
        let target = try #require(seeded.first)

        let renamed = try await mock.modifyWebhook(target.id, name: "Renamed bot", channel: nil, avatar: nil)
        #expect(renamed.name == "Renamed bot")
        #expect(renamed.channelID == channel.id, "an absent channel is left alone")

        let after = try await mock.channelWebhooks(channel: channel.id)
        #expect(after.count == seeded.count)
        #expect(after.first { $0.id == target.id }?.name == "Renamed bot")
    }

    @Test func modifyRejectsUnknownWebhookChannelAndEmptyName() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try #require(try await textChannels(mock, guild: guild).first)
        let seeded = try await mock.channelWebhooks(channel: channel.id)
        let target = try #require(seeded.first)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWebhook(0, name: "x", channel: nil, avatar: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWebhook(target.id, name: nil, channel: 0, avatar: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWebhook(target.id, name: "", channel: nil, avatar: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildWebhooks(guild: 0)
        }
    }

    @Test func modelLoadsTheGuildWideList() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadGuildWebhooks(guild: guild)
        #expect(model.webhookError == nil)
        let listed = try #require(model.guildWebhooksByGuild[guild])
        #expect(listed.count == 2)
        #expect(listed.allSatisfy { $0.guildID == guild })
    }

    @Test func modelModifyRefoldsTheGuildListAndDropsChannelCaches() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channels = try await textChannels(mock, guild: guild)
        try #require(channels.count >= 2)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadGuildWebhooks(guild: guild)
        await model.loadWebhooks(channel: channels[0].id)
        let listed = try #require(model.guildWebhooksByGuild[guild])
        let moving = try #require(listed.first)

        await model.modifyWebhook(moving.id, guild: guild, name: "Moved bot",
                                  channel: channels[1].id, avatar: nil)
        #expect(model.webhookError == nil)
        let after = try #require(model.guildWebhooksByGuild[guild])
        #expect(after.count == listed.count, "a move does not add or drop a row")
        let updated = try #require(after.first { $0.id == moving.id })
        #expect(updated.name == "Moved bot")
        #expect(updated.channelID == channels[1].id)
        #expect(model.webhooksByChannel.isEmpty, "a move invalidates both channel lists")
    }

    @Test func modelFailureSurfacesThroughTheErrorProperty() async throws {
        let service = GuildWebhookFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadGuildWebhooks(guild: guild)
        #expect(model.webhookError != nil)
        #expect(model.guildWebhooksByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadGuildWebhooks(guild: guild)
        #expect(model.webhookError == nil)
        let listed = try #require(model.guildWebhooksByGuild[guild])
        #expect(listed.count == 2)

        await service.setFailing(true)
        await model.modifyWebhook(listed[0].id, guild: guild, name: "Nope", channel: nil, avatar: nil)
        #expect(model.webhookError != nil)
        #expect(model.guildWebhooksByGuild[guild] == listed, "a failed modify changes nothing")
    }

    @Test func unimplementedServiceThrowsForTheNewMethods() async {
        let service = BareGuildWebhookService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildWebhooks(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyWebhook(2, name: "x", channel: nil, avatar: nil)
        }
    }

    @Test func webhookCarriesTheGuildID() {
        let webhook = Webhook(id: 1, name: "Build bot", channelID: 2, guildID: 3)
        #expect(webhook.guildID == 3)
        #expect(Webhook(id: 1, name: "Build bot", channelID: 2).guildID == nil,
                "the per-channel route reports no guild")
    }
}
