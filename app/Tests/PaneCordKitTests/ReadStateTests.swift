import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

private actor ReadFixture: DiscordClientService {
    nonisolated let supportsReadStates = true
    var batches: [[Snowflake]] = []
    var marker: Snowflake? = 10
    var hold = false
    var waiting = false
    var continuation: CheckedContinuation<Void, Never>?
    func release() { continuation?.resume(); continuation = nil }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        batches.append(ids)
        let captured = marker
        if hold { hold = false; waiting = true; await withCheckedContinuation { continuation = $0 } }
        return ids.map { ChannelReadState(channelID: $0, known: true, acknowledgedID: captured, projectedMentionCount: 0) }
    }
    func setMarker(_ value: Snowflake?) { marker = value }
    func holdNext() { hold = true; waiting = false }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { var dm = PrivateChannel(id: 2, recipients: []); dm.latestMessageID = 20; return [dm] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test func readStateKeepsUnknownAndKnownZeroDistinct() {
    let unknown = ChannelReadState(channelID: 1, known: false, acknowledgedID: nil, projectedMentionCount: nil)
    let zero = ChannelReadState(channelID: 1, known: true, acknowledgedID: nil, projectedMentionCount: 0)
    #expect(unknown != zero)
    #expect(unknown.unread(latest: 10) == nil)
    #expect(zero.unread(latest: 10) == nil)
    #expect(ChannelReadState(channelID: 1, known: true, acknowledgedID: 10, projectedMentionCount: nil).unread(latest: 20) == true)
    #expect(ChannelReadState(channelID: 1, known: true, acknowledgedID: 20, projectedMentionCount: nil).unread(latest: 20) == false)
}

@Test @MainActor func readStateChunksAndRejectsStaleReset() async {
    let service = ReadFixture()
    let store = ReadStateStore()
    await store.refresh(ids: Set(1...513), service: service)
    #expect(await service.batches.map(\.count) == [256, 256, 1])
    await service.holdNext()
    let pending = Task { await store.refresh(ids: [1], service: service) }
    while !(await service.waiting) { await Task.yield() }
    store.reset()
    await service.release()
    await pending.value
    #expect(store.states.isEmpty)
}

@Test @MainActor func readStateDeltaAndSelectionDoNotClearRealMarker() async {
    let service = ReadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.privateChannels.first?.hasUnread == true)
    await model.select(scope: .home)
    #expect(model.privateChannels.first?.hasUnread == true)
    await model.markScopeRead()
    #expect(model.privateChannels.first?.hasUnread == true)
    await service.setMarker(20)
    await model.refreshReadStates(ids: [2])
    #expect(model.privateChannels.first?.hasUnread == false)
}

@Test @MainActor func newerReadWinsOverOlderInFlightRead() async {
    let service = ReadFixture()
    let store = ReadStateStore()
    await service.holdNext()
    let older = Task { await store.refresh(ids: [1], service: service) }
    while !(await service.waiting) { await Task.yield() }
    await service.setMarker(20)
    await store.refresh(ids: [1], service: service)
    await service.release()
    await older.value
    #expect(store.states[1]?.acknowledgedID == 20)
}

/// The unread divider reads its marker through this accessor, so it must report the
/// acknowledged id for a known channel and nil for an unknown one.
@Test @MainActor func lastReadIDFeedsTheUnreadDivider() async {
    let service = ReadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.lastReadID(for: 2) == 10)
    #expect(model.lastReadID(for: 999) == nil)
    await service.setMarker(20)
    await model.refreshReadStates(ids: [2])
    #expect(model.lastReadID(for: 2) == 20)
}

@Test @MainActor func oneReadMarkerBatchClearsBadgesInBothWindows() async throws {
    let source = ReadFixture()
    let registry = WindowModelRegistry()
    let session = AppSession(credentials: TokenSlot(nil))
    session.windowRegistry = registry
    let primary = AppModel(service: source, persistsAppearance: false, persistsDrafts: false)
    defer { registry.releaseAll(); primary.retireWindow() }
    _ = registry.model(for: UUID(), primary: primary)
    let other = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
    for model in [primary, other] {
        await model.bootstrap()
        try #require(model.privateChannels.first?.hasUnread == true)
    }
    await source.setMarker(20)
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.readStatesChanged(ids: [2], all: false)]), model: primary)
    let deadline = ContinuousClock.now + .seconds(5)
    while [primary, other].contains(where: { $0.privateChannels.first?.hasUnread == true })
        && ContinuousClock.now < deadline { await Task.yield() }
    for model in [primary, other] { #expect(model.privateChannels.first?.hasUnread == false) }
}
