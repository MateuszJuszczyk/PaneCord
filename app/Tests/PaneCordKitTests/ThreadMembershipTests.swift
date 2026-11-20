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
    func editThread(_ thread: Channel, parent: Snowflake, guild: Snowflake, name: String?, archived: Bool?) async throws -> Channel {
        calls += 1
        if hold { await withCheckedContinuation { held = $0; entered?.resume(); entered = nil } }
        if fail { throw DiscordServiceError.sendFailed("Request failed; thread may be unchanged.") }
        return try await base.editThread(thread, parent: parent, guild: guild, name: name, archived: archived)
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
        for action: AppModel.ThreadAction in [.membership(true), .rename("updated"), .archive(true)] {
            for reason in ["reset", "selection", "cancel"] {
                let service = MembershipFixture()
                let (model, parent, thread) = try await setup(service)
                await service.setup(hold: true)
                let task = Task { await model.performThreadAction(action, thread: thread, parent: parent.id, guild: parent.guildID) }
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
    }
    @Test func renameArchiveAndUnarchiveRefreshFromMockWithoutOptimisticMutation() async throws {
        let service = MembershipFixture()
        let (model, parent, thread) = try await setup(service)
        #expect(thread.threadArchived == false)
        for invalid in ["", String(repeating: "x", count: 101), String(repeating: "e\u{301}", count: 51)] {
            #expect(await model.performThreadAction(.rename(invalid), thread: thread, parent: parent.id, guild: parent.guildID) == false)
        }
        var unknown = thread; unknown.threadArchived = nil
        #expect(await model.performThreadAction(.archive(true), thread: unknown, parent: parent.id, guild: parent.guildID) == false)
        #expect(await service.count() == 0)
        #expect(await model.performThreadAction(.rename("New name"), thread: thread, parent: parent.id, guild: parent.guildID))
        let renamed = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
        #expect(renamed.name == "New name")
        #expect(thread.name == "example-thread")
        #expect(await model.performThreadAction(.archive(true), thread: renamed, parent: parent.id, guild: parent.guildID))
        #expect(try await service.activeThreads(guild: parent.guildID, parent: parent.id).isEmpty)
        let archive = try await service.base.archivedThreads(guild: parent.guildID, parent: parent.id, kind: .publicArchive, before: nil, limit: 50)
        let archived = try #require(archive.threads.first { $0.channel.id == thread.id }?.channel)
        #expect(archived.threadArchived == true)
        #expect(await model.performThreadAction(.archive(false), thread: archived, parent: parent.id, guild: parent.guildID))
        let active = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
        #expect(active.threadArchived == false)
        #expect(active.name == "New name")
        #expect(await service.count() == 3)
    }
    @Test func editFailureIsVisibleAndNeverRetried() async throws {
        for action: AppModel.ThreadAction in [.rename("updated"), .archive(true)] {
            let service = MembershipFixture()
            let (model, parent, thread) = try await setup(service)
            await service.setup(fail: true)
            #expect(await model.performThreadAction(action, thread: thread, parent: parent.id, guild: parent.guildID) == false)
            guard case .failed = model.threadActions[thread.id] else { Issue.record("Expected edit error"); continue }
            #expect(await service.count() == 1)
            let current = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
            #expect(current == thread)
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
    @Test func threadListsReportWhetherTheAccountIsAMember() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        let active = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
        #expect(active.threadKind == .public)
        #expect(!active.isThreadMember)
        try await service.setThreadMembership(active, parent: parent.id, guild: parent.guildID, join: true)
        let joined = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first { $0.id == active.id })
        #expect(joined.isThreadMember)
        try await service.setThreadMembership(joined, parent: parent.id, guild: parent.guildID, join: false)
        let left = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first { $0.id == active.id })
        #expect(!left.isThreadMember)
        // The seeded private thread is one the account is already in, so leaving it is the
        // only action the menu can offer.
        let archive = try await service.archivedThreads(guild: parent.guildID, parent: parent.id, kind: .joinedPrivateArchive, before: nil, limit: 50)
        let privateThread = try #require(archive.threads.first?.channel)
        #expect(privateThread.isThreadMember)
    }
}
