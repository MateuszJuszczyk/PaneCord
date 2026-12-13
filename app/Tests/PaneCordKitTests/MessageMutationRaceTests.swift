import Foundation
import Testing
@testable import PaneCordKit

/// Requests stop after taking their snapshot; tests release them in a chosen order.
private actor MutationService: DiscordClientService {
    enum Operation: Hashable, Sendable { case history, older, edit, send }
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
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { try await snapshot(before == nil ? .history : .older) }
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
    @Test func resyncKeepsGatewayEditsAndNewMessagesWhileRemovingMissingRows() async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service, pageSize: 2)
        func row(_ id: Snowflake) -> Message {
            Message(id: id, channelID: 9, author: fixture.author, content: "row", timestamp: fixture.timestamp)
        }
        let initial = Task { await timeline.loadInitial() }
        await service.waitFor(.history)
        await service.finish(.history, [fixture, row(11)])
        await initial.value
        let refresh = timeline.resync()
        await service.waitFor(.history)
        var edited = fixture
        edited.content = "edited"
        timeline.apply([.upsert(edited), .upsert(row(13))])
        await service.finish(.history, [fixture, row(12)])
        await refresh.value
        #expect(timeline.messages == [edited, row(12), row(13)])
    }

    @Test func orderedBatchMatchesSequentialAndOriginalReducer() {
        let batch = ChannelTimeline(channelID: 9, service: MutationService())
        let sequential = ChannelTimeline(channelID: 9, service: MutationService())
        var oracle: [Message] = []
        // Conflicting sent nonces exercise the old first-match/stable-sort rule,
        // even where it temporarily leaves two entries with the same ID.
        var operations: [ChannelTimeline.Mutation] = [(100, "a"), (200, "b"), (300, "a"), (300, "b")].map { id, nonce in
            .upsert(Message(id: UInt64(id), channelID: 9, author: fixture.author,
                            content: nonce, timestamp: fixture.timestamp, nonce: nonce))
        }
        for n in 0..<120 {
            var message = Message(id: UInt64(10 + n % 9), channelID: 9, author: fixture.author, content: "original", timestamp: fixture.timestamp)
            message.nonce = n % 3 == 0 ? "shared" : nil
            message.content = "edit \(n)"
            message.delivery = n % 5 == 0 ? .sending : .sent
            message.timestamp = fixture.timestamp.addingTimeInterval(Double(n % 4) * 500)
            operations.append(n % 4 == 0 ? .remove(message.id) : .upsert(message))
        }
        for operation in operations {
            switch operation {
            case .remove(let id):
                sequential.remove(id: id)
                oracle.removeAll { $0.id == id }
            case .upsert(let message):
                sequential.receive(message)
                oracle = oracle.filter { !($0.id != message.id && message.nonce != nil && $0.nonce == message.nonce && $0.delivery != .sent) }
                if let index = oracle.firstIndex(where: { $0.id == message.id || (message.nonce != nil && $0.nonce == message.nonce) }) { oracle[index] = message }
                else { oracle.append(message) }
                oracle.sort { $0.id < $1.id }
            }
            #expect(sequential.messages == oracle)
        }
        batch.apply(operations)
        #expect(batch.messages == oracle)
        #expect(batch.items == sequential.items)
        #expect(batch.lastChange == sequential.lastChange)
        #expect(batch.revision == 1)
        let revision = batch.revision
        batch.apply([])
        batch.apply([.remove(999)])
        #expect(batch.revision == revision)
    }

    @Test(arguments: [false, true]) func resetRejectsOldPaginationAndReconcilesGap(_ gap: Bool) async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service, pageSize: 1)
        let initial = Task { await timeline.loadInitial() }
        await service.waitFor(.history)
        await service.finish(.history, [fixture])
        await initial.value
        let older = Task { await timeline.loadOlder() }
        await service.waitFor(.older)
        let resync = timeline.resync()
        await service.waitFor(.history)
        let latest = Message(id: gap ? 30 : 10, channelID: 9, author: fixture.author, content: "latest", timestamp: fixture.timestamp)
        await service.finish(.history, [latest])
        await resync.value
        let stale = Message(id: 1, channelID: 9, author: fixture.author, content: "stale", timestamp: fixture.timestamp)
        await service.finish(.older, [stale])
        await older.value
        #expect(timeline.messages == [latest])
        #expect(timeline.lastChange == .update)
        #expect(!timeline.isLoadingOlder)
        #expect(timeline.outstandingSnapshots == 0)
    }

    @Test(arguments: [false, true])
    func anotherAuthorsNonceCannotConfirmOrDiscardAPendingSend(fromHistory: Bool) async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service)
        let send = Task { await timeline.send("original", author: fixture.author) }
        await service.waitFor(.send)
        var other = fixture
        other.author = User(id: 2, username: "other", displayName: "Other", avatarHue: 0)
        other.nonce = await service.draft?.nonce
        if fromHistory { timeline.mergeWindow([other]) }
        else { timeline.receive(other) }
        #expect(timeline.messages.count == 2)
        await service.cancel(.send)
        #expect(!(await send.value))
        #expect(timeline.messages.contains(other))
        #expect(timeline.messages.contains { $0.author.id == 1 && $0.delivery == .failed })
        #expect(timeline.outstandingSnapshots == 0)
    }

    @Test(arguments: [false, true], [false, true]) func echoThenEditSurvivesLateSend(_ fails: Bool, _ batched: Bool) async {
        let service = MutationService()
        let timeline = ChannelTimeline(channelID: 9, service: service)
        let send = Task { await timeline.send("original", author: fixture.author) }
        await service.waitFor(.send)
        var echo = fixture
        echo.nonce = await service.draft?.nonce
        var edited = echo
        edited.content = "gateway edit"
        edited.nonce = nil
        if batched { timeline.apply([.upsert(echo), .upsert(edited)]) }
        else { timeline.receive(echo); timeline.receive(edited) }
        if fails { await service.cancel(.send) }
        else { await service.finish(.send, [echo]) }
        _ = await send.value
        #expect(timeline.messages == [edited])
        #expect(timeline.lastError == nil)
    }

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
        await service.waitFor(mode == 2 ? .older : .history)
        // An older page may contain a deleted message not loaded locally yet.
        timeline.apply([.remove(10), .upsert(fixture)])
        await service.finish(mode == 2 ? .older : .history, [fixture])
        await request.value
        #expect(timeline.messages.isEmpty)
        #expect(timeline.outstandingSnapshots == 0)
        #expect(timeline.deletedDuringSnapshots.isEmpty)
    }

    @Test(arguments: [false, true]) func overlappingRefreshAndSendKeepTombstoneUntilBothFinish(_ echoed: Bool) async throws {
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
        timeline.apply((echoed ? [.upsert(sent)] : []) + [.remove(sent.id), .upsert(sent)])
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
        let operation: MutationService.Operation = mode == 3 ? .send : (mode == 2 ? .older : .history)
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
