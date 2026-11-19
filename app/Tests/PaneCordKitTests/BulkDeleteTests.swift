import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose bulk delete always fails.
private struct FailingBulkDeleteService: DiscordClientService {
    private let base = MockDiscordClient()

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
    func deleteMessage(channel: Snowflake, message: Snowflake) async throws {
        throw DiscordServiceError.sendFailed("delete unavailable")
    }
    func bulkDeleteMessages(channel: Snowflake, ids: [Snowflake]) async throws -> Int {
        throw DiscordServiceError.sendFailed("delete unavailable")
    }
}

/// The first text channel of the mock's first guild.
private func firstTextChannel(_ service: MockDiscordClient) async throws -> Channel {
    let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
    return try #require(try await service.channels(guild: guild).first { $0.kind == .text })
}

@Test func theMockDeletesEveryListedMessage() async throws {
    let service = MockDiscordClient(messagesPerChannel: 10)
    let channel = try await firstTextChannel(service)
    let before = try await service.messages(channel: channel.id, before: nil, limit: 100)
    let ids = Array(before.suffix(3).map(\.id))
    #expect(ids.count == 3)
    let count = try await service.bulkDeleteMessages(channel: channel.id, ids: ids)
    #expect(count == 3)
    let after = try await service.messages(channel: channel.id, before: nil, limit: 100)
    #expect(after.count == before.count - 3)
    #expect(after.allSatisfy { !ids.contains($0.id) })
}

@Test func theMockRejectsFewerThanTwoOrDuplicateIds() async throws {
    let service = MockDiscordClient()
    let channel = try await firstTextChannel(service)
    let ids = try await service.messages(channel: channel.id, before: nil, limit: 50).map(\.id)
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.bulkDeleteMessages(channel: channel.id, ids: [ids[0]])
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.bulkDeleteMessages(channel: channel.id, ids: [ids[0], ids[0]])
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.bulkDeleteMessages(channel: 0, ids: [ids[0], ids[1]])
    }
}

@MainActor
@Test func theTimelineDeletesSeveralMessagesAndDropsThem() async throws {
    let service = MockDiscordClient()
    let channel = try await firstTextChannel(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.select(channel: channel.id)
    let timeline = model.timeline(for: channel.id)
    let loaded = timeline.messages.filter { $0.delivery == .sent }
    #expect(loaded.count >= 3)
    let ids = Array(loaded.suffix(3).map(\.id))
    let count = await timeline.bulkDelete(ids: ids)
    #expect(count == 3)
    #expect(timeline.messages.allSatisfy { !ids.contains($0.id) })
    #expect(timeline.lastError == nil)
}

@MainActor
@Test func aSingleSelectionFallsBackToThePerMessageRoute() async throws {
    let service = MockDiscordClient()
    let channel = try await firstTextChannel(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.select(channel: channel.id)
    let timeline = model.timeline(for: channel.id)
    let one = try #require(timeline.messages.last { $0.delivery == .sent }?.id)
    let count = await timeline.bulkDelete(ids: [one])
    #expect(count == 1)
    #expect(!timeline.messages.contains { $0.id == one })
}

@MainActor
@Test func aFailedBulkDeleteKeepsTheMessagesAndReportsTheError() async throws {
    let service = FailingBulkDeleteService()
    let model = AppModel(service: service, persistsAppearance: false)
    let channel = try await firstTextChannel(MockDiscordClient())
    await model.select(channel: channel.id)
    let timeline = model.timeline(for: channel.id)
    let ids = Array(timeline.messages.suffix(2).map(\.id))
    #expect(ids.count == 2)
    let count = await timeline.bulkDelete(ids: ids)
    #expect(count == 0)
    #expect(timeline.lastError != nil)
    #expect(timeline.messages.contains { ids.contains($0.id) })
}

@MainActor
@Test func anEmptySelectionDeletesNothing() async throws {
    let service = MockDiscordClient()
    let channel = try await firstTextChannel(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.select(channel: channel.id)
    let timeline = model.timeline(for: channel.id)
    #expect(await timeline.bulkDelete(ids: []) == 0)
    #expect(timeline.lastError == nil)
}
