import Foundation
import Testing
@testable import PaneCordKit

/// Requests stop after taking their snapshot; tests release them in a chosen order.
private actor MutationService: DiscordClientService {
    enum Operation: Hashable, Sendable { case history, edit, send }
    private var pending: [Operation: CheckedContinuation<[Message], any Error>] = [:]
    private var started: [Operation: CheckedContinuation<Void, Never>] = [:]
    private(set) var draft: MessageDraft?
    func waitFor(_ operation: Operation) async {
        if pending[operation] != nil { return }
        await withCheckedContinuation { started[operation] = $0 }
    }
    private func snapshot(_ operation: Operation) async throws -> [Message] {
        try await withCheckedThrowingContinuation {
            pending[operation] = $0
            started.removeValue(forKey: operation)?.resume()
        }
    }
    func finish(_ operation: Operation, _ messages: [Message]) {
        pending.removeValue(forKey: operation)!.resume(returning: messages)
    }
    func cancel(_ operation: Operation) {
        pending.removeValue(forKey: operation)!.resume(throwing: CancellationError())
    }
    func currentUser() async throws -> User { fixture.author }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { try await snapshot(.history) }
    func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message { try await snapshot(.edit)[0] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        self.draft = draft
        return try await snapshot(.send)[0]
    }
}
private var fixture: Message {
    Message(id: 10, channelID: 9, author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0),
            content: "original", timestamp: Date(timeIntervalSince1970: 1_000))
}

@MainActor @Suite struct MessageMutationRaceTests {
    @Test func editChangesOnlyContentAndEditedAtAfterMediaAndAvatarUpdate() async throws {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service)
        timeline.receive(fixture)
        let task = Task { await timeline.edit(id: 10, content: "edited", authorID: 1) }
        await service.waitFor(.edit)
        var newer = fixture
        newer.author.avatarURL = URL(string: "https://example.com/avatar.png")
        newer.attachments = [Attachment(id: 20, filename: "new.png", width: 100, height: 100, placeholderHue: 0)]
        timeline.receive(newer)
        var response = fixture
        response.content = "edited"
        response.editedAt = Date(timeIntervalSince1970: 2_000)
        await service.finish(.edit, [response])
        #expect(await task.value)
        newer.content = response.content
        newer.editedAt = response.editedAt
        #expect(timeline.messages == [newer])
    }

    @Test func newerContentWinsOverLateEdit() async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service)
        timeline.receive(fixture)
        let task = Task { await timeline.edit(id: 10, content: "edited", authorID: 1) }
        await service.waitFor(.edit)
        var newer = fixture
        newer.content = "gateway edit"
        timeline.receive(newer)
        await service.finish(.edit, [fixture])
        #expect(await task.value)
        #expect(timeline.messages == [newer])
    }

    @Test(arguments: [0, 1, 2])
    func deletedMessageStaysDeletedAcrossHistoryResponses(_ mode: Int) async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service, pageSize: 1)
        if mode != 0 {
            let initial = Task { await timeline.loadInitial() }
            await service.waitFor(.history)
            await service.finish(.history, [fixture])
            await initial.value
        }
        let request = Task {
            if mode == 0 { await timeline.loadInitial() }
            else if mode == 1 { await timeline.refreshLatest() }
            else { await timeline.loadOlder() }
        }
        await service.waitFor(.history)
        // An older page may contain a deleted message not loaded locally yet.
        timeline.remove(id: 10)
        await service.finish(.history, [fixture])
        await request.value
        #expect(timeline.messages.isEmpty)
        #expect(timeline.outstandingSnapshots == 0)
        #expect(timeline.deletedDuringSnapshots.isEmpty)
    }

    @Test func overlappingRefreshAndSendKeepTombstoneUntilBothFinish() async throws {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service)
        let initial = Task { await timeline.loadInitial() }
        await service.waitFor(.history)
        await service.finish(.history, [fixture])
        await initial.value
        let refresh = Task { await timeline.refreshLatest() }
        await service.waitFor(.history)
        let send = Task { await timeline.send("original", author: fixture.author) }
        await service.waitFor(.send)
        var sent = fixture
        sent.nonce = await service.draft?.nonce
        timeline.receive(sent)
        timeline.remove(id: sent.id)
        await service.finish(.history, [sent])
        await refresh.value
        #expect(timeline.outstandingSnapshots == 1)
        #expect(timeline.deletedDuringSnapshots.contains(sent.id))
        await service.finish(.send, [sent])
        #expect(await send.value)
        #expect(timeline.messages.isEmpty)
        #expect(timeline.outstandingSnapshots == 0)
        #expect(timeline.deletedDuringSnapshots.isEmpty)
    }

    @Test(arguments: [0, 1, 2, 3])
    func cancelledRequestsBalanceSnapshots(_ mode: Int) async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service, pageSize: 1)
        if mode != 0 {
            let initial = Task { await timeline.loadInitial() }
            await service.waitFor(.history)
            await service.finish(.history, [fixture])
            await initial.value
        }
        let task = Task {
            switch mode {
            case 0: await timeline.loadInitial()
            case 1: await timeline.refreshLatest()
            case 2: await timeline.loadOlder()
            default: _ = await timeline.send("cancel", author: fixture.author)
            }
        }
        let operation: MutationService.Operation = mode == 3 ? .send : .history
        await service.waitFor(operation)
        timeline.remove(id: 10)
        task.cancel()
        await service.cancel(operation)
        await task.value
        #expect(timeline.outstandingSnapshots == 0)
        #expect(timeline.deletedDuringSnapshots.isEmpty)
        #expect(!timeline.isLoadingOlder)
    }
}
