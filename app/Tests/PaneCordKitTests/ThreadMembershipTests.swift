import Foundation
import Testing
@testable import PaneCordKit

private actor MembershipFixture: DiscordClientService {
    let base = MockDiscordClient(messagesPerChannel: 1)
    var calls = 0
    var hold = false
    var fail = false
    var held: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    func setup(hold: Bool = false, fail: Bool = false) { self.hold = hold; self.fail = fail }
    func wait() async { if held != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { held?.resume(); held = nil }
    func count() -> Int { calls }
    func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async throws {
        calls += 1
        if hold { await withCheckedContinuation { held = $0; entered?.resume(); entered = nil } }
        if fail { throw DiscordServiceError.sendFailed("Request failed; membership may be unchanged.") }
        try await base.setThreadMembership(thread, parent: parent, guild: guild, join: join)
    }
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] { try await base.activeThreads(guild: guild, parent: parent) }
    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct ThreadMembershipTests {
    private func setup(_ service: MembershipFixture) async throws -> (AppModel, Channel, Channel) {
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        let thread = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
        return (model, parent, thread)
    }
    @Test func explicitJoinLeaveAndInvalidContext() async throws {
        let service = MembershipFixture()
        let (model, parent, thread) = try await setup(service)
        #expect(await model.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: true))
        #expect(model.threadActions[thread.id] == .accepted)
        #expect(await service.base.mockThreadMembership(thread.id) == true)
        #expect(await model.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: false))
        #expect(await service.base.mockThreadMembership(thread.id) == false)
        var invalid = thread; invalid.threadKind = nil
        #expect(!model.canChangeThreadMembership(invalid, parent: parent.id, guild: parent.guildID))
        #expect(!model.canChangeThreadMembership(thread, parent: parent.id + 1, guild: parent.guildID))
        #expect(!model.canChangeThreadMembership(thread, parent: parent.id, guild: parent.guildID + 1))
        #expect(await model.setThreadMembership(invalid, parent: parent.id, guild: parent.guildID, join: true) == false)
        #expect(await service.count() == 2)
        #expect(model.selectedChannelID == parent.id)
    }
    @Test func pendingDeduplicatesAndFailuresAreNotRetried() async throws {
        let service = MembershipFixture()
        let (model, parent, thread) = try await setup(service)
        await service.setup(hold: true, fail: true)
        let task = Task { await model.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: true) }
        await service.wait()
        #expect(model.threadActions[thread.id] == .pending)
        #expect(await model.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: false) == false)
        await service.release()
        #expect(await task.value == false)
        guard case .failed = model.threadActions[thread.id] else { Issue.record("Expected a visible error"); return }
        #expect(await service.count() == 1)
        #expect(await service.base.mockThreadMembership(thread.id) == nil)
    }
    @Test func lateCompletionCannotPublishAfterResetSelectionOrCancellation() async throws {
        for reason in ["reset", "selection", "cancel"] {
            let service = MembershipFixture()
            let (model, parent, thread) = try await setup(service)
            await service.setup(hold: true)
            let task = Task { await model.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: true) }
            await service.wait()
            switch reason {
            case "reset": model.handleSessionReset()
            case "selection": await model.select(scope: .home)
            default: task.cancel()
            }
            await service.release()
            #expect(await task.value == false)
            #expect(model.threadActions[thread.id] == nil)
        }
    }
    @Test func mockJoinedPrivateArchiveRefreshReflectsLeave() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        let first = try await service.archivedThreads(guild: parent.guildID, parent: parent.id, kind: .joinedPrivateArchive, before: nil, limit: 50)
        let thread = try #require(first.threads.first?.channel)
        #expect(thread.threadKind == .private)
        try await service.setThreadMembership(thread, parent: parent.id, guild: parent.guildID, join: false)
        let next = try await service.archivedThreads(guild: parent.guildID, parent: parent.id, kind: .joinedPrivateArchive, before: nil, limit: 50)
        #expect(next.threads.isEmpty)
    }
}
