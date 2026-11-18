import Foundation
import Testing
@testable import PaneCordKit

private let windowNow = Date(timeIntervalSince1970: 1_793_000_000)

private func windowMessage(_ id: UInt64, channel: UInt64 = 3) -> Message {
    Message(id: id, channelID: channel, author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0),
            content: "m\(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
}

/// Serves fixed pages per direction so a test can assert which side was requested.
private actor WindowService: DiscordClientService {
    private let initial: [Message]
    private var olderPage: [Message] = []
    private var newerPage: [Message] = []
    private var aroundPage: [Message] = []
    private var fails = false
    private(set) var beforeCalls: [Snowflake?] = []
    private(set) var afterCalls: [Snowflake] = []
    private(set) var aroundCalls: [Snowflake] = []

    init(initial: [Message]) { self.initial = initial }
    func setOlder(_ page: [Message]) { olderPage = page }
    func setNewer(_ page: [Message]) { newerPage = page }
    func setAround(_ page: [Message]) { aroundPage = page }
    func setFailure(_ value: Bool) { fails = value }

    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        beforeCalls.append(before)
        if fails { throw DiscordServiceError.unknownChannel }
        return before == nil ? initial : olderPage
    }
    func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message] {
        afterCalls.append(after)
        if fails { throw DiscordServiceError.unknownChannel }
        return newerPage
    }
    func messages(channel: Snowflake, around: Snowflake, limit: Int) async throws -> [Message] {
        aroundCalls.append(around)
        if fails { throw DiscordServiceError.unknownChannel }
        return aroundPage
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        try await messages(channel: channel, around: message, limit: limit)
    }
    func currentUser() async throws -> User { windowMessage(1).author }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite struct MockMessageWindowTests {
    private func seededChannel(_ client: MockDiscordClient) async throws -> Snowflake {
        let guild = try await client.guilds().first!.allGuilds.first!
        return try await client.channels(guild: guild.id).first { $0.kind.isMessageable }!.id
    }

    @Test func forwardPagingStartsAfterTheGivenMessage() async throws {
        let client = MockDiscordClient(now: windowNow, messagesPerChannel: 40)
        let channel = try await seededChannel(client)
        let all = try await client.messages(channel: channel, before: nil, limit: 40)
        #expect(all.count == 40)
        let forward = try await client.messages(channel: channel, after: all[10].id, limit: 5)
        #expect(forward.map(\.id) == all[11...15].map(\.id))
        #expect(try await client.messages(channel: channel, after: all[39].id, limit: 5).isEmpty)
        #expect(try await client.messages(channel: channel, after: all[35].id, limit: 50).map(\.id) == all[36...39].map(\.id))
    }

    @Test func aroundPagingClampsAtBothEndsOfHistory() async throws {
        let client = MockDiscordClient(now: windowNow, messagesPerChannel: 40)
        let channel = try await seededChannel(client)
        let all = try await client.messages(channel: channel, before: nil, limit: 40)
        #expect(try await client.messages(channel: channel, around: all[0].id, limit: 10).map(\.id) == all[0...9].map(\.id))
        #expect(try await client.messages(channel: channel, around: all[20].id, limit: 10).map(\.id) == all[15...24].map(\.id))
        #expect(try await client.messages(channel: channel, around: all[39].id, limit: 10).map(\.id) == all[30...39].map(\.id))
        #expect(try await client.messages(channel: channel, around: 1, limit: 10).isEmpty)
    }
}

@Suite @MainActor struct MessageWindowMergeTests {
    @Test func olderPagePrependsWithoutDuplicating() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6)])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        timeline.mergeWindow([windowMessage(3), windowMessage(4), windowMessage(5)])
        #expect(timeline.messages.map(\.id) == [3, 4, 5, 6])
        #expect(timeline.lastChange == .prepend(count: 2))
    }

    @Test func newerPageAppendsWithoutDuplicating() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6)])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        timeline.mergeWindow([windowMessage(6), windowMessage(7)])
        #expect(timeline.messages.map(\.id) == [5, 6, 7])
        #expect(timeline.lastChange == .append(fromMe: false))
    }

    @Test func outOfOrderPageLeavesTheWindowSorted() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6)])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        timeline.mergeWindow([windowMessage(9), windowMessage(2), windowMessage(6)])
        #expect(timeline.messages.map(\.id) == [2, 5, 6, 9])
        #expect(timeline.lastChange == .prepend(count: 2))
    }

    @Test func repeatedPageIsANoOp() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6)])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        let revision = timeline.revision
        timeline.mergeWindow([windowMessage(5), windowMessage(6)])
        #expect(timeline.messages.map(\.id) == [5, 6])
        #expect(timeline.revision == revision)
    }
}

@Suite @MainActor struct MessageWindowJumpTests {
    @Test func jumpToLastLoadedMessageLoadsForwardOnly() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6), windowMessage(7)])
        await service.setNewer([windowMessage(8)])
        let timeline = ChannelTimeline(channelID: 3, service: service, pageSize: 3)
        await timeline.loadInitial()
        await timeline.open(target: 7)
        #expect(timeline.focus?.id == 7)
        #expect(await service.afterCalls == [7])
        #expect(await service.beforeCalls == [nil])
        #expect(await service.aroundCalls.isEmpty)
        #expect(timeline.messages.map(\.id) == [5, 6, 7, 8])
        #expect(timeline.contextTarget == nil)
    }

    @Test func jumpToFirstLoadedMessageLoadsBackwardOnly() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6), windowMessage(7)])
        await service.setOlder([windowMessage(3), windowMessage(4)])
        let timeline = ChannelTimeline(channelID: 3, service: service, pageSize: 3)
        await timeline.loadInitial()
        await timeline.open(target: 5)
        #expect(timeline.focus?.id == 5)
        #expect(await service.beforeCalls == [nil, 5])
        #expect(await service.afterCalls.isEmpty)
        #expect(await service.aroundCalls.isEmpty)
        #expect(timeline.messages.map(\.id) == [3, 4, 5, 6, 7])
        #expect(timeline.lastChange == .prepend(count: 2))
    }

    @Test func jumpOutsideTheWindowLoadsBothSides() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6), windowMessage(7)])
        await service.setAround([windowMessage(19), windowMessage(20), windowMessage(21)])
        let timeline = ChannelTimeline(channelID: 3, service: service, pageSize: 3)
        await timeline.loadInitial()
        await timeline.open(target: 20)
        #expect(await service.aroundCalls == [20])
        #expect(timeline.focus?.id == 20)
        #expect(timeline.contextTarget == 20)
        #expect(timeline.messages.map(\.id) == [19, 20, 21])
        #expect(timeline.messages.contains { $0.id < 20 })
        #expect(timeline.messages.contains { $0.id > 20 })
    }

    @Test func failedForwardLoadLeavesTheWindowUnchanged() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6), windowMessage(7)])
        let timeline = ChannelTimeline(channelID: 3, service: service, pageSize: 3)
        await timeline.loadInitial()
        await service.setFailure(true)
        await timeline.open(target: 7)
        #expect(timeline.messages.map(\.id) == [5, 6, 7])
        #expect(timeline.lastError != nil)
        #expect(!timeline.isLoadingNewer)
    }

    @Test func failedAroundLoadLeavesTheWindowUnchanged() async {
        let service = WindowService(initial: [windowMessage(5), windowMessage(6), windowMessage(7)])
        let timeline = ChannelTimeline(channelID: 3, service: service, pageSize: 3)
        await timeline.loadInitial()
        await service.setFailure(true)
        await timeline.open(target: 99)
        #expect(timeline.messages.map(\.id) == [5, 6, 7])
        #expect(timeline.focus == nil)
        #expect(timeline.lastError != nil)
        #expect(timeline.outstandingSnapshots == 0)
    }
}
