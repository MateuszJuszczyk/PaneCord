import Foundation
import Testing
@testable import PaneCordKit

private func sample(_ id: UInt64, channel: UInt64 = 101) -> Message {
    Message(id: id, channelID: channel, author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0), content: "message \(id)", timestamp: Date(timeIntervalSince1970: Double(id)))
}
private actor RaceService: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    var active: Snowflake?
    var pages: [Snowflake: [Message]] = [101: [sample(1)], 102: [sample(2, channel: 102)]]
    var calls: [Snowflake: Int] = [:]
    var holdHistory = false
    var holdGuild: Snowflake?
    var historyWaiter: CheckedContinuation<[Message], Never>?
    var guildWaiter: CheckedContinuation<[Channel], Never>?
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [100, 200].map { .guild(Guild(id: $0, name: "Guild \($0)", iconHue: 0)) } }
    func channels(guild: Snowflake) async throws -> [Channel] {
        if holdGuild == guild { return await withCheckedContinuation { guildWaiter = $0 } }
        return Self.channels(guild)
    }
    static func channels(_ guild: Snowflake) -> [Channel] {
        [Channel(id: guild + 1, guildID: guild, name: "general", kind: .text, position: 0), Channel(id: guild + 2, guildID: guild, name: "other", kind: .text, position: 1)]
    }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func activate(channel: Snowflake?) async { active = channel }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        calls[channel, default: 0] += 1
        if holdHistory { return await withCheckedContinuation { historyWaiter = $0 } }
        return pages[channel] ?? []
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.sendFailed("fixture") }
    func pauseHistory() { holdHistory = true }
    func pauseGuild(_ id: Snowflake) { holdGuild = id }
    func releaseHistory(_ messages: [Message]) { historyWaiter?.resume(returning: messages); historyWaiter = nil; holdHistory = false }
    func releaseGuild(_ id: Snowflake) { guildWaiter?.resume(returning: Self.channels(id)); guildWaiter = nil; holdGuild = nil }
    func setPage(_ channel: Snowflake, _ messages: [Message]) { pages[channel] = messages }
    var waitingForHistory: Bool { historyWaiter != nil }
    var waitingForGuild: Bool { guildWaiter != nil }
}
@MainActor @Test func initialHistoryPreservesNewGatewayMessages() async {
    let service = RaceService()
    await service.pauseHistory()
    let timeline = ChannelTimeline(channelID: 101, service: service)
    let task = Task { await timeline.loadInitial() }
    for _ in 0..<1000 { if await service.waitingForHistory { break }; await Task.yield() }
    #expect(await service.waitingForHistory)
    timeline.receive(sample(9))
    await service.releaseHistory([sample(1)])
    await task.value
    #expect(timeline.messages.map(\.id) == [1, 9])
}
@MainActor @Test func cachedChannelReactivatesAndRefreshes() async {
    let service = RaceService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 102)
    await service.setPage(101, [sample(10)])
    await model.select(channel: 101)
    #expect(await service.active == 101)
    #expect(await service.calls[101] == 2)
    #expect(model.selectedTimeline?.messages.map(\.id) == [10])
}
@MainActor @Test func slowGuildCannotOverrideNewerSelection() async {
    let service = RaceService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.pauseGuild(200)
    let slow = Task { await model.select(scope: .guild(200)) }
    for _ in 0..<1000 { if await service.waitingForGuild { break }; await Task.yield() }
    #expect(await service.waitingForGuild)
    await model.select(scope: .guild(100))
    await service.releaseGuild(200)
    await slow.value
    #expect(model.scope == .guild(100))
    #expect(model.selectedChannelID == 101)
    #expect(await service.active == 101)
}
