import Foundation
import Testing
@testable import PaneCordKit

private func retainedMessage(_ id: UInt64, delivery: DeliveryState = .sent) -> Message {
    Message(id: id, channelID: 1, author: User(id: 1, username: "retention", displayName: "Retention", avatarHue: 0), content: "synthetic", timestamp: Date(timeIntervalSince1970: Double(id)), delivery: delivery)
}

private actor RetentionService: DiscordClientService {
    var historyCalls = 0
    var latest: [UInt64]?
    var nextOverride: Snowflake?
    func setLatest(_ ids: [UInt64], nextBefore: Snowflake? = nil) {
        latest = ids
        nextOverride = nextBefore
    }
    func historyPage(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> (messages: [Message], nextBefore: Snowflake?) {
        let page = try await messages(channel: channel, before: before, limit: limit)
        let cursor = page.count == limit ? page.first?.id : nil
        return (page, before == nil ? nextOverride ?? cursor : cursor)
    }
    var lastDraft: MessageDraft?
    var sendWaiter: CheckedContinuation<Message, any Error>?
    func currentUser() async throws -> User { retainedMessage(1).author }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        historyCalls += 1
        if before == nil, let latest { return latest.map { retainedMessage($0) } }
        let end = before ?? 10_001
        return (max(1, end - UInt64(limit))..<end).map { retainedMessage($0) }
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        lastDraft = draft
        return try await withCheckedThrowingContinuation { sendWaiter = $0 }
    }
    var isSending: Bool { sendWaiter != nil }
    func finishSend(_ message: Message) { sendWaiter?.resume(returning: message); sendWaiter = nil }
    func failSend() { sendWaiter?.resume(throwing: CancellationError()); sendWaiter = nil }
}

@MainActor @Suite struct TimelineRetentionTests {
    @Test func resyncDropsMissingRowsButKeepsOlderHistoryAndLiveChanges() async {
        let service = RetentionService()
        let timeline = ChannelTimeline(channelID: 1, service: service, pageSize: 3)
        await timeline.loadInitial()
        await timeline.loadOlder()
        await service.setLatest([9998, 10000], nextBefore: 9998)
        await timeline.resync().value
        #expect(timeline.messages.map(\.id) == [9995, 9996, 9997, 9998, 10000])
        #expect(timeline.hasMoreOlder)
        await service.setLatest([9998, 10000, 10001])
        await timeline.resync().value
        #expect(timeline.messages.map(\.id) == [9995, 9996, 9997, 9998, 10000, 10001])
        await service.setLatest([10000, 10001])
        await timeline.resync().value
        #expect(timeline.messages.map(\.id) == [10000, 10001])
        #expect(!timeline.hasMoreOlder)
    }

    @Test func paginationStopsAtProductionBoundAndRefreshReopensHistory() async {
        let service = RetentionService()
        let timeline = ChannelTimeline(channelID: 1, service: service, pageSize: 127)
        await timeline.loadInitial()
        for _ in 0..<20 { await timeline.loadOlder() }
        #expect(timeline.messages.count == 1_500)
        #expect(timeline.isHistoryCapped)
        let calls = await service.historyCalls
        await timeline.loadOlder()
        #expect(await service.historyCalls == calls)
        await timeline.refreshLatest()
        #expect(timeline.messages.count == 127)
        #expect(!timeline.isHistoryCapped)
        await timeline.loadOlder()
        #expect(timeline.messages.count == 254)
    }

    @Test func duplicateIDsInShownRowsDoNotTrapLoads() async {
        let timeline = ChannelTimeline(channelID: 1, service: RetentionService(), pageSize: 5)
        timeline.seedCachedMessages([retainedMessage(9_990), retainedMessage(9_990)])
        await timeline.loadInitial()
        #expect(timeline.isLoaded)
        await timeline.refreshLatest()
        #expect(timeline.messages.contains { $0.id == 10_000 })
    }

    @Test func liveBatchBoundsSentRowsAndPreservesDeliveryRows() {
        let timeline = ChannelTimeline(channelID: 1, service: RetentionService())
        timeline.apply((1...2_000).map { .upsert(retainedMessage(UInt64($0))) } + [
            .upsert(retainedMessage(0, delivery: .failed)), .upsert(retainedMessage(2_001, delivery: .sending))
        ])
        #expect(timeline.messages.filter { $0.delivery == .sent }.count == 1_500)
        #expect(timeline.messages.first?.delivery == .failed)
        #expect(timeline.messages.last?.delivery == .sending)
        #expect(timeline.revision == 1)
        timeline.receive(retainedMessage(2_002))
        #expect(timeline.messages.count == 1_502)
        #expect(timeline.messages.contains { $0.id == 502 })
        #expect(!timeline.messages.contains { $0.id == 501 })
    }

    @Test func lruProtectsSelectedAndRetiresCallerHeldReferences() async {
        let service = RetentionService()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.select(channel: 1)
        let selected = model.timeline(for: 1)
        let evicted = model.timeline(for: 2)
        for id in 3...10 { _ = model.timeline(for: UInt64(id)) }
        #expect(model.timeline(for: 1) === selected)
        let calls = await service.historyCalls
        await evicted.loadInitial()
        await evicted.refreshLatest()
        await evicted.resync().value
        #expect(await service.historyCalls == calls)
        #expect(model.timeline(for: 2) !== evicted)
        await model.select(channel: 2)
        #expect(model.selectedTimeline?.isLoaded == true)
        model.handleSessionReset()
        #expect(model.selectedTimeline?.channelID == 2)
    }

    @Test func pendingAndFailedSendSurviveEvictionAndReset() async {
        let service = RetentionService()
        let model = AppModel(service: service, persistsAppearance: false)
        let pending = model.timeline(for: 1)
        let send = Task { await pending.send("synthetic", author: retainedMessage(1).author) }
        while !(await service.isSending) { await Task.yield() }
        for id in 2...12 { _ = model.timeline(for: UInt64(id)) }
        model.handleSessionReset()
        #expect(model.timeline(for: 1) === pending)
        let reset = pending.resync()
        await reset.value
        await service.failSend()
        #expect(await send.value == false)
        #expect(pending.messages.contains { $0.delivery == .failed })
        for id in 13...24 { _ = model.timeline(for: UInt64(id)) }
        #expect(model.timeline(for: 1) === pending)
        if let failed = pending.messages.first(where: { $0.delivery == .failed }) { pending.remove(id: failed.id) }
        for id in 25...34 { _ = model.timeline(for: UInt64(id)) }
        #expect(model.timeline(for: 1) !== pending)
    }

    @Test func cappedWindowKeepsSendTombstonesAcrossResync() async {
        let service = RetentionService()
        let timeline = ChannelTimeline(channelID: 1, service: service)
        await timeline.loadInitial()
        let send = Task { await timeline.send("synthetic", author: retainedMessage(1).author) }
        while !(await service.isSending) { await Task.yield() }
        var echo = retainedMessage(20_000)
        echo.nonce = await service.lastDraft?.nonce
        timeline.receive(echo)
        timeline.remove(id: echo.id)
        timeline.apply((20_001...22_000).map { .upsert(retainedMessage(UInt64($0))) })
        #expect(timeline.messages.count == 1_500)
        #expect(timeline.deletedDuringSnapshots.contains(echo.id))
        await timeline.resync().value
        await service.finishSend(echo)
        #expect(await send.value)
        #expect(!timeline.messages.contains { $0.id == echo.id })
        #expect(timeline.outstandingSnapshots == 0)
        #expect(timeline.deletedDuringSnapshots.isEmpty)
    }

    @Test func explicitStressLimit() {
        let timeline = ChannelTimeline(channelID: 1, service: RetentionService(), pageSize: 10_000, messageLimit: 10_000)
        timeline.apply((1...10_000).map { .upsert(retainedMessage(UInt64($0))) })
        #expect(timeline.messages.count == 10_000)
    }
}
