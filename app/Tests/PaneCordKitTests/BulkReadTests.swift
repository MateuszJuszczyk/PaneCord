import Foundation
import Testing
@testable import PaneCordKit

/// A service with read states, so the scope-wide action has to reach the transport. It
/// records every bulk call and can be told to fail.
private actor BulkReadFixture: DiscordClientService {
    nonisolated let supportsReadStates = true
    var bulkCalls: [[(Snowflake, Snowflake)]] = []
    var singleCalls: [(Snowflake, Snowflake)] = []
    var shouldFail = false
    var readSizes: [Int] = []
    var failingPage: Int?
    func failRead(_ page: Int) { failingPage = page }
    /// What `readStates` reports as acknowledged, so a refresh can confirm the action.
    var marker: Snowflake? = 10

    func fail(_ value: Bool) { shouldFail = value }
    func setMarker(_ value: Snowflake?) { marker = value }

    func acknowledgeBulk(_ states: [(channel: Snowflake, message: Snowflake)]) async throws -> Int {
        bulkCalls.append(states.map { ($0.channel, $0.message) })
        if shouldFail { throw DiscordServiceError.unknownChannel }
        // The server moves the marker forward, so a following refresh confirms the action
        // instead of reporting the channel unread again.
        if let highest = states.map(\.message).max() { marker = highest }
        return states.count
    }
    func acknowledge(channel: Snowflake, message: Snowflake) async throws {
        singleCalls.append((channel, message))
    }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        readSizes.append(ids.count)
        guard ids.count <= 256, readSizes.count != failingPage else { throw DiscordServiceError.unknownChannel }
        let captured = marker
        return ids.map { ChannelReadState(channelID: $0, known: true, acknowledgedID: captured, projectedMentionCount: 0) }
    }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] {
        // 2 is unread with a latest message, 3 is unread with none, 4 is already read.
        var first = PrivateChannel(id: 2, recipients: [])
        first.latestMessageID = 20
        first.hasUnread = true
        var second = PrivateChannel(id: 3, recipients: [])
        second.hasUnread = true
        var third = PrivateChannel(id: 4, recipients: [])
        third.latestMessageID = 40
        third.hasUnread = false
        return [first, second, third]
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.unknownChannel
    }
}

@MainActor @Suite struct BulkReadTests {
    private func model(_ service: BulkReadFixture) async -> AppModel {
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .home)
        return model
    }

    @Test(arguments: [256, 257, 500])
    func serverReadUsesBoundedPages(count: Int) async {
        let service = BulkReadFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.markRead((1...count).map { (Snowflake($0), 20) })
        #expect(await service.readSizes == (count == 256 ? [256] : [256, count - 256]))
        #expect(await service.bulkCalls.first?.count == count)
    }

    @Test func failedSecondPageDoesNotAcknowledgeTheFirst() async {
        let service = BulkReadFixture()
        await service.failRead(2)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.markRead((1...257).map { (Snowflake($0), 20) })
        #expect(await service.bulkCalls.isEmpty)
        #expect(model.loadError != nil)
    }

    @Test func targetsSkipAChannelWithNoLatestMessage() async {
        let service = BulkReadFixture()
        let model = await model(service)
        let targets = model.scopeReadTargets
        #expect(targets.map(\.channel) == [2, 4], "3 has no latest message, so it cannot be acknowledged")
        #expect(targets.map(\.message) == [20, 40])
    }

    @Test func aChannelTheReadStateCallsReadIsLeftOut() async {
        let service = BulkReadFixture()
        await service.setMarker(40)
        let model = await model(service)
        #expect(model.scopeReadTargets.isEmpty)
        #expect(!model.canMarkScopeRead, "nothing unread means nothing to send")
        await model.markScopeRead()
        #expect(await service.bulkCalls.isEmpty)
    }

    @Test func oneRequestCarriesEveryUnreadChannel() async throws {
        let service = BulkReadFixture()
        let model = await model(service)
        await model.markScopeRead()
        let calls = await service.bulkCalls
        #expect(calls.count == 1, "one request, not one per channel")
        #expect(calls[0].map(\.0) == [2, 4])
        #expect(calls[0].map(\.1) == [20, 40])
        #expect(await service.singleCalls.isEmpty, "the per-channel route is not used")
        #expect(model.scopeReadAction == .accepted)
        #expect(model.privateChannels.allSatisfy { !$0.hasUnread })
    }

    @Test func aFailureIsReportedAndLeavesTheBadge() async {
        let service = BulkReadFixture()
        await service.fail(true)
        let model = await model(service)
        await model.markScopeRead()
        #expect(model.scopeReadAction == .failed)
        #expect(model.privateChannels.first { $0.id == 2 }?.hasUnread == true,
                "a failed request does not clear the badge")
    }

    @Test func aPartialFailureRefreshesTheSubmittedChannels() async {
        let service = BulkReadFixture()
        let model = await model(service)
        // The projection has acknowledged channel 2's latest (20), while channel 4
        // still has a newer message (40) when the bulk operation reports failure.
        await service.setMarker(20)
        await service.fail(true)
        await model.markScopeRead()
        #expect(model.scopeReadAction == .failed)
        #expect(model.privateChannels.first { $0.id == 2 }?.hasUnread == false)
        #expect(model.privateChannels.first { $0.id == 4 }?.hasUnread == true)
    }

    @Test func theActionStaysAvailableWhileSomethingIsUnread() async {
        let service = BulkReadFixture()
        let model = await model(service)
        #expect(model.canMarkScopeRead)
        await model.markScopeRead()
        #expect(await service.bulkCalls.count == 1)
    }

    @Test func withoutReadStatesTheBadgeIsClearedLocally() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .home)
        #expect(model.canMarkScopeRead, "a local badge is always clearable")
        await model.markScopeRead()
        #expect(model.privateChannels.allSatisfy { !$0.hasUnread && $0.mentionCount == 0 })
        #expect(model.scopeReadAction == .idle, "the local path reports nothing")
    }
}
