import Foundation
import Testing
@testable import PaneCordKit

private func uploadUser() -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
private actor UploadFixture: DiscordClientService {
    var drafts: [MessageDraft] = []
    var observers: [UploadProgressHandler] = []
    func sendMessage(channel: Snowflake, draft: MessageDraft, progress: UploadProgressHandler?) async throws -> Message {
        if let progress { observers.append(progress) }
        return try await sendMessage(channel: channel, draft: draft)
    }
    var history: [Message] = []
    func setHistory(_ messages: [Message]) { history = messages }
    var fail = true
    var held = false
    var waiter: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    func configure(fail: Bool, hold: Bool = false) { self.fail = fail; self.held = hold }
    func waitForSend() async { if waiter != nil { return }; await withCheckedContinuation { entered = $0 } }
    func finish() { waiter?.resume(); waiter = nil }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        drafts.append(draft)
        if held { await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil } }
        if fail { throw DiscordServiceError.sendFailed("fixture") }
        return Message(id: 100, channelID: channel, author: uploadUser(), content: draft.content, timestamp: Date(), nonce: draft.nonce)
    }
    func currentUser() async throws -> User { uploadUser() }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { history }
    func members(guild: Snowflake) async throws -> [Member] { [] }
}

@Suite @MainActor struct UploadLifecycleTests {
    let file = MessageUpload(filename: "fixture.txt", data: Data([1, 2, 3]))

    @Test func failedRetryPreservesFilesReplyAndNonce() async {
        let service = UploadFixture()
        let budget = UploadRetentionBudget(limit: 10)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        var enqueued = false
        #expect(!(await timeline.send("caption", author: uploadUser(), replyTo: 7, files: [file], onEnqueued: { enqueued = true })))
        #expect(enqueued)
        #expect(timeline.messages.first?.pendingUploadNames == ["fixture.txt"])
        #expect(budget.retainedBytes == 3)
        let nonce = timeline.messages[0].nonce!
        await service.configure(fail: false)
        #expect(await timeline.retry(nonce: nonce))
        let drafts = await service.drafts
        #expect(drafts.count == 2 && drafts[0] == drafts[1])
        #expect(drafts[1].replyTo == 7 && drafts[1].files == [file])
        #expect(budget.retainedBytes == 0)
        #expect(timeline.lastError == nil)
        #expect(timeline.messages.count == 1 && timeline.messages[0].delivery == .sent)
    }

    @Test func failedRetryReplaysSilentAndTTSFlagsOfTheOriginalText() async {
        let service = UploadFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: UploadRetentionBudget(limit: 1024))
        #expect(!(await timeline.send("@silent /tts quiet words", author: uploadUser())))
        let nonce = timeline.messages[0].nonce!
        #expect(timeline.messages[0].delivery == .failed)
        await service.configure(fail: false)
        #expect(await timeline.retry(nonce: nonce))
        let drafts = await service.drafts
        #expect(drafts.count == 2)
        #expect(drafts[0] == drafts[1], "retry must replay the original draft, flags included")
        #expect(drafts[1].silent && drafts[1].tts)
        #expect(drafts[1].content == "quiet words")
        #expect(drafts[1].nonce == nonce)
    }

    @Test func plainTextRetryKeepsTheReplyTarget() async throws {
        let service = UploadFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: UploadRetentionBudget(limit: 1024))
        #expect(!(await timeline.send("answer", author: uploadUser(), replyTo: 42)))
        let nonce = try #require(timeline.messages.first?.nonce)
        await service.configure(fail: false)
        #expect(await timeline.retry(nonce: nonce))
        let drafts = await service.drafts
        #expect(drafts.count == 2 && drafts[1].replyTo == 42 && drafts[1].nonce == nonce)
    }

    @Test func twoTimelinesMintDifferentNoncesInTheSameMillisecond() async {
        let service = UploadFixture()
        await service.configure(fail: true)
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ChannelTimeline(channelID: 3, service: service, uploadBudget: UploadRetentionBudget(limit: 1024), sendDate: { instant })
        let second = ChannelTimeline(channelID: 3, service: service, uploadBudget: UploadRetentionBudget(limit: 1024), sendDate: { instant })
        #expect(!(await first.send("one", author: uploadUser())))
        #expect(!(await second.send("two", author: uploadUser())))
        let firstNonce = first.messages.first?.nonce
        let secondNonce = second.messages.first?.nonce
        #expect(firstNonce != nil && secondNonce != nil && firstNonce != secondNonce)
        second.receive(Message(id: 101, channelID: 3, author: uploadUser(), content: "one",
                               timestamp: instant, nonce: firstNonce))
        #expect(second.messages.count == 2)
        #expect(second.messages.contains { $0.nonce == secondNonce && $0.delivery == .failed })
    }
    @Test func fileOnlySendAndSharedBudgetRejectionAreAtomic() async {
        let service = UploadFixture()
        let budget = UploadRetentionBudget(limit: 3)
        let first = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let second = ChannelTimeline(channelID: 4, service: service, uploadBudget: budget)
        #expect(!(await first.send("", author: uploadUser(), files: [file])))
        #expect(first.messages.first?.content == "")
        var enqueued = false
        #expect(!(await second.send("", author: uploadUser(), files: [file], onEnqueued: { enqueued = true })))
        #expect(!enqueued && second.messages.isEmpty)
        #expect(await service.drafts.count == 1)
        first.remove(id: first.messages[0].id)
        #expect(budget.retainedBytes == 0)
        await service.configure(fail: false)
        #expect(await second.send("", author: uploadUser(), files: [file]))
        #expect(budget.retainedBytes == 0)
    }
    @Test func retryOwnsFreshByteCountsAndRejectsLateCallbacks() async throws {
        let service = UploadFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: UploadRetentionBudget(limit: 3))
        await service.configure(fail: true, hold: true)
        let first = Task { await timeline.send("caption", author: uploadUser(), files: [file]) }
        await service.waitForSend()
        let old = try #require(await service.observers.first)
        old(0, 0, 7, 100)
        #expect(timeline.messages.first?.uploadProgress?.counts?.sent == 7)
        await service.finish()
        #expect(!(await first.value))
        #expect(timeline.messages.first?.uploadProgress == nil)

        await service.configure(fail: false, hold: true)
        let nonce = try #require(timeline.messages.first?.nonce)
        let retry = Task { await timeline.retry(nonce: nonce) }
        await service.waitForSend()
        old(0, 0, 99, 100)
        let fresh = try #require(await service.observers.last)
        #expect(timeline.messages.first?.uploadProgress?.counts == nil)
        fresh(0, 0, 100, 100)
        fresh(0, 1, 0, 100)
        fresh(0, 0, 100, 100)
        fresh(0, 1, 8, 100)
        fresh(0, 1, 2, 100)
        #expect(timeline.messages.first?.uploadProgress?.counts?.sent == 8)
        await service.finish()
        #expect(await retry.value)
        fresh(0, 1, 100, 100)
        #expect(timeline.messages.first?.uploadProgress == nil)
    }

    @Test func echoKeepsBytesAccountedUntilHeldRequestFinishes() async {
        let service = UploadFixture()
        await service.configure(fail: true, hold: true)
        let budget = UploadRetentionBudget(limit: 3)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let sending = Task { await timeline.send("caption", author: uploadUser(), files: [file]) }
        await service.waitForSend()
        let nonce = timeline.messages[0].nonce!
        var echo = Message(id: 100, channelID: 3, author: uploadUser(), content: "gateway edit", timestamp: Date(), nonce: nonce)
        echo.editedAt = Date()
        let pending = timeline.messages[0].uploadProgress
        let callback = await service.observers.first
        timeline.receive(echo)
        callback?(0, 0, 3, 3)
        #expect(pending?.counts == nil)
        #expect(budget.retainedBytes == 3)
        #expect(timeline.messages[0].pendingUploadNames.isEmpty)
        await service.finish()
        #expect(await sending.value)
        #expect(timeline.messages == [echo])
        #expect(budget.retainedBytes == 0)
    }
    @Test func historyConfirmationWinsOverLateUploadFailureAndCompletesReply() async {
        let service = UploadFixture()
        await service.configure(fail: true, hold: true)
        let budget = UploadRetentionBudget(limit: 3)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        await timeline.loadInitial()
        let reply = ReplyComposerState()
        reply.switchChannel(3)
        let parent = Message(id: 7, channelID: 3, author: uploadUser(), content: "parent", timestamp: Date())
        reply.select(parent, channelID: 3)
        let token = reply.generation
        let sending = Task { () -> Bool in
            let sent = await timeline.send("caption", author: uploadUser(), replyTo: 7, files: [file])
            if sent { reply.complete(generation: token, channelID: 3) }
            return sent
        }
        await service.waitForSend()
        let nonce = timeline.messages[0].nonce!
        let confirmed = Message(id: 100, channelID: 3, author: uploadUser(), content: "caption", timestamp: Date(), nonce: nonce)
        await service.setHistory([confirmed])
        await timeline.refreshLatest()
        #expect(timeline.messages == [confirmed])
        #expect(budget.retainedBytes == 3)
        await service.finish()
        #expect(await sending.value)
        #expect(timeline.lastError == nil)
        #expect(reply.reply == nil)
        #expect(budget.retainedBytes == 0)
    }

    @Test func historyConfirmsRetryWithoutDuplicatingNewerGatewayEdit() async throws {
        let service = UploadFixture()
        let budget = UploadRetentionBudget(limit: 3)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        await timeline.loadInitial()
        #expect(!(await timeline.send("caption", author: uploadUser(), files: [file])))
        let nonce = try #require(timeline.messages.first?.nonce)
        await service.configure(fail: true, hold: true)
        let retry = Task { await timeline.retry(nonce: nonce) }
        await service.waitForSend()

        let history = Message(id: 100, channelID: 3, author: uploadUser(), content: "caption", timestamp: Date(), nonce: nonce)
        let edit = Message(id: 100, channelID: 3, author: uploadUser(), content: "edited", timestamp: history.timestamp)
        await service.setHistory([history])
        timeline.prewarm = { [weak timeline] _ in await timeline?.receive(edit) }
        await timeline.refreshLatest()
        #expect(timeline.messages == [edit])
        await service.finish()
        #expect(await retry.value)
        #expect(timeline.lastError == nil)
        #expect(timeline.messages == [edit])
        #expect(budget.retainedBytes == 0)
    }

    @Test func teardownRejectsLateResultAndNeverRetriesWithoutFiles() async {
        let service = UploadFixture()
        await service.configure(fail: false, hold: true)
        let budget = UploadRetentionBudget(limit: 3)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let sending = Task { await timeline.send("caption", author: uploadUser(), files: [file]) }
        await service.waitForSend()
        timeline.discardUploadPayloads()
        #expect(budget.retainedBytes == 3)
        await service.finish()
        #expect(!(await sending.value))
        #expect(!timeline.messages.contains { $0.id == 100 })
        #expect(budget.retainedBytes == 0)
        // A failed retained upload also loses its retry capability on teardown.
        let second = ChannelTimeline(channelID: 4, service: service, uploadBudget: budget)
        await service.configure(fail: true)
        #expect(!(await second.send("caption", author: uploadUser(), files: [file])))
        let nonce = second.messages[0].nonce!
        second.discardUploadPayloads()
        #expect(!(await second.retry(nonce: nonce)))
        #expect(await service.drafts.count == 2)
    }
    @Test func mockUploadReturnsMetadataWithoutInventedURLs() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let selected = try #require(model.selectedChannelID)
        let timeline = ChannelTimeline(channelID: selected, service: service, uploadBudget: UploadRetentionBudget(limit: 3))
        #expect(await timeline.send("", author: uploadUser(), files: [file]))
        let sent = try #require(timeline.messages.first)
        #expect(sent.attachments.first?.filename == file.filename)
        #expect(sent.attachments.first?.size == 3)
        #expect(sent.attachments.first?.url == nil)
        #expect(sent.delivery == .sent)
    }
    @Test func oversizeFilesDoNotCreateAnOptimisticMessage() async {
        let service = UploadFixture()
        let budget = UploadRetentionBudget(limit: 3)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        #expect(!(await timeline.send("caption", author: uploadUser(), files: Array(repeating: file, count: 11))))
        #expect(timeline.messages.isEmpty && budget.retainedBytes == 0)
        #expect(await service.drafts.isEmpty)
    }
}
