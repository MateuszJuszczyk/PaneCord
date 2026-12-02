import Foundation
import Testing
@testable import PaneCordKit

private actor AcknowledgementFixture: DiscordClientService {
    nonisolated let supportsReadStates = true
    var marker: Snowflake? = 10
    var calls: [(Snowflake, Snowflake)] = []
    var shouldFail = false
    var held = false
    var waiting = false
    var continuation: CheckedContinuation<Void, Never>?
    var holdRead = false
    var readContinuation: CheckedContinuation<Void, Never>?
    var readEntered: CheckedContinuation<Void, Never>?
    var ackEntered: CheckedContinuation<Void, Never>?
    func waitForAck() async { if waiting { return }; await withCheckedContinuation { ackEntered = $0 } }
    func pauseRead() { holdRead = true }
    func waitForRead() async { if readContinuation != nil { return }; await withCheckedContinuation { readEntered = $0 } }
    func releaseRead() { readContinuation?.resume(); readContinuation = nil }
    func configure(marker: Snowflake?) { self.marker = marker }
    func fail(_ value: Bool) { shouldFail = value }
    func hold() { held = true; waiting = false }
    func release() { continuation?.resume(); continuation = nil }
    func acknowledge(channel: Snowflake, message: Snowflake) async throws {
        calls.append((channel, message))
        if held { held = false; waiting = true; await withCheckedContinuation { continuation = $0; ackEntered?.resume(); ackEntered = nil } }
        if shouldFail { throw DiscordServiceError.unknownChannel }
    }
    func acknowledgeBulk(_ states: [(channel: Snowflake, message: Snowflake)]) async throws -> Int {
        guard let first = states.first else { return 0 }
        try await acknowledge(channel: first.channel, message: first.message)
        return states.count
    }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        let captured = marker
        if holdRead { holdRead = false; await withCheckedContinuation { readContinuation = $0; readEntered?.resume(); readEntered = nil } }
        return ids.map { ChannelReadState(channelID: $0, known: true, acknowledgedID: captured, projectedMentionCount: 1) }
    }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] {
        [Snowflake(2), 3].map { id in var dm = PrivateChannel(id: id, recipients: []); dm.latestMessageID = 20; return dm }
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func explicitReadActionRequiresKnownBehindMarkerAndRetries() async {
    let service = AcknowledgementFixture()
    await service.configure(marker: nil)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2, loadHistory: false)
    #expect(!model.canMarkSelectedChannelRead)
    await model.markSelectedChannelRead()
    #expect(await service.calls.isEmpty)
    await service.configure(marker: 20)
    await model.refreshReadStates(ids: [2])
    #expect(!model.canMarkSelectedChannelRead)
    await service.configure(marker: 10)
    await model.refreshReadStates(ids: [2])
    await service.fail(true)
    await model.markSelectedChannelRead()
    #expect(model.channelReadAction == .failed)
    #expect(model.canMarkSelectedChannelRead)
    await service.fail(false)
    await model.markSelectedChannelRead()
    #expect(model.channelReadAction == .accepted)
    #expect(model.privateChannels.first?.hasUnread == true)
    let calls = await service.calls
    #expect(calls.count == 2 && calls.allSatisfy { $0.0 == 2 && $0.1 == 20 })
}

@Test @MainActor func explicitReadActionRejectsOldSelectionAndResetResponses() async {
    let service = AcknowledgementFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2, loadHistory: false)
    await service.hold()
    let pending = Task { await model.markSelectedChannelRead() }
    await service.waitForAck()
    #expect(model.channelReadAction == .pending)
    await model.select(channel: 3, loadHistory: false)
    await model.select(channel: 2, loadHistory: false)
    await service.release()
    await pending.value
    #expect(model.channelReadAction == .idle)
    #expect(model.privateChannels.first?.hasUnread == true)
    await service.hold()
    let resetPending = Task { await model.markSelectedChannelRead() }
    await service.waitForAck()
    model.handleSessionReset()
    await service.release()
    await resetPending.value
    #expect(model.channelReadAction == .idle)
}

@Test @MainActor func bulkReadCannotRepeatOrPublishFeedbackInANewScope() async {
    let service = AcknowledgementFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .home)
    await service.hold()
    let pending = Task { await model.markScopeRead() }
    await service.waitForAck()
    #expect(!model.canMarkScopeRead)
    await model.markScopeRead()
    #expect(await service.calls.count == 1)
    await model.select(scope: .guild(7))
    await model.select(scope: .home)
    await service.release()
    await pending.value
    #expect(model.scopeReadAction == .idle)
    #expect(model.privateChannels.first?.hasUnread == true)
}

@Test @MainActor func explicitReadActionCannotOverwriteNewerReadProjection() async {
    let service = AcknowledgementFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2, loadHistory: false)
    await service.pauseRead()
    let action = Task { await model.markSelectedChannelRead() }
    await service.waitForRead()
    await service.configure(marker: 20)
    await model.refreshReadStates(ids: [2])
    #expect(model.privateChannels.first?.hasUnread == false)
    await service.releaseRead()
    await action.value
    #expect(model.channelReadAction == .accepted)
    #expect(model.privateChannels.first?.hasUnread == false)
    #expect(!model.canMarkSelectedChannelRead)
}
