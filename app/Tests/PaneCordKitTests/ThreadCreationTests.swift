import Foundation
import Testing
@testable import PaneCordKit

private actor CreationFixture: DiscordClientService {
    let base = MockDiscordClient(messagesPerChannel: 4)
    var calls = 0
    var hold = false
    var fail = false
    var held: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    func setup(hold: Bool = false, fail: Bool = false) { self.hold = hold; self.fail = fail }
    func wait() async { if held != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { held?.resume(); held = nil }
    func count() -> Int { calls }
    func createThread(from message: Message, parent: Channel, name: String) async throws -> Channel {
        calls += 1
        if hold { await withCheckedContinuation { held = $0; entered?.resume(); entered = nil } }
        if fail { throw DiscordServiceError.sendFailed("Creation failed") }
        return try await base.createThread(from: message, parent: parent, name: name)
    }
    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { try await base.messages(channel: channel, before: before, limit: limit) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct ThreadCreationTests {
    private func setup(_ service: CreationFixture) async throws -> (AppModel, Channel, Message) {
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        let message = try #require(model.selectedTimeline?.messages.first)
        return (model, parent, message)
    }
    @Test func creationUsesConfirmedResponseWithoutJoiningOrNavigating() async throws {
        let service = CreationFixture()
        let (model, parent, message) = try await setup(service)
        #expect(model.canCreateThread(from: message))
        let created = try #require(await model.createThread(from: message, name: "Discussion"))
        #expect(created.parentID == parent.id)
        #expect(created.guildID == parent.guildID)
        #expect(created.name == "Discussion")
        #expect(created.threadKind == .public)
        #expect(model.selectedChannelID == parent.id)
        #expect(await service.base.mockThreadMembership(created.id) == nil)
        #expect(try await service.base.activeThreads(guild: parent.guildID, parent: parent.id).contains { $0.id == created.id })
        #expect(await model.createThread(from: message, name: "Again") == nil)
        #expect(await service.count() == 1)
    }
    @Test func invalidNamesContextAndLocalMessagesNeverSend() async throws {
        let service = CreationFixture()
        let (model, _, message) = try await setup(service)
        for name in ["", String(repeating: "x", count: 101), String(repeating: "e\u{301}", count: 51)] {
            #expect(await model.createThread(from: message, name: name) == nil)
        }
        var wrong = message; wrong.channelID += 1
        #expect(!model.canCreateThread(from: wrong))
        var pending = message; pending.delivery = .sending
        #expect(!model.canCreateThread(from: pending))
        model.selectedTimeline?.remove(id: message.id)
        #expect(!model.canCreateThread(from: message))
        #expect(await service.count() == 0)
    }
    @Test func pendingAndErrorsDoNotReplay() async throws {
        let service = CreationFixture()
        let (model, _, message) = try await setup(service)
        await service.setup(hold: true, fail: true)
        let task = Task { await model.createThread(from: message, name: "Discussion") }
        await service.wait()
        #expect(model.threadCreations[message.id] == .pending)
        #expect(await model.createThread(from: message, name: "Duplicate") == nil)
        await service.release()
        #expect(await task.value == nil)
        guard case .failed = model.threadCreations[message.id] else { Issue.record("Expected recoverable creation error"); return }
        #expect(await service.count() == 1)
    }
    @Test func staleCancelledOrDeletedOriginCannotPublishCreation() async throws {
        for reason in ["reset", "selection", "cancel", "delete"] {
            let service = CreationFixture()
            let (model, _, message) = try await setup(service)
            await service.setup(hold: true)
            let task = Task { await model.createThread(from: message, name: "Discussion") }
            await service.wait()
            switch reason {
            case "reset": model.handleSessionReset()
            case "selection": await model.select(scope: .home)
            case "delete": model.selectedTimeline?.remove(id: message.id)
            default: task.cancel()
            }
            await service.release()
            #expect(await task.value == nil)
            #expect(model.threadCreations[message.id] == nil)
        }
    }
}
