import AppKit
import Testing
@testable import PaneCordKit

private func jumpMessage(_ id: UInt64, content: String = "fixture", channel: UInt64 = 3) -> Message {
    Message(id: id, channelID: channel, author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0), content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
}
private actor JumpService: DiscordClientService {
    let guildMode: Bool
    var historyCalls = 0
    var failHistory = false
    func setHistoryFailure(_ value: Bool) { failHistory = value }
    init(guildMode: Bool = false) { self.guildMode = guildMode }
    var page = [jumpMessage(9), jumpMessage(10), jumpMessage(11)]
    var hold = false
    var reply: CheckedContinuation<[Message], Never>?
    var entered: CheckedContinuation<Void, Never>?
    var calls: [UInt64] = []
    func pause() { hold = true }
    func setPage(_ value: [Message]) { page = value }
    func waitForRequest() async { if reply != nil { return }; await withCheckedContinuation { entered = $0 } }
    func finish() { hold = false; reply?.resume(returning: page); reply = nil }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        calls.append(message)
        if hold { return await withCheckedContinuation { reply = $0; entered?.resume(); entered = nil } }
        return page
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        historyCalls += 1
        if failHistory { throw DiscordServiceError.unknownChannel }
        return [jumpMessage(100, channel: channel)]
    }
    func currentUser() async throws -> User { jumpMessage(1).author }
    func guilds() async throws -> [GuildNode] { guildMode ? [.guild(Guild(id: 100, name: "Fixture", iconHue: 0))] : [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)] }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [], name: "Fixture DM")] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}
@Suite @MainActor struct MessageJumpTests {
    @Test func aReplyOpensTheMessageItAnswers() async throws {
        let service = JumpService(), timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        let actions = RowActions()
        var answer = jumpMessage(100)
        #expect(actions.openReplied(by: answer) == nil)
        answer.reply = ReplyPreview(messageID: 10, author: answer.author, excerpt: "fixture")
        // Nothing to click where the list cannot open a message, such as in the pins.
        #expect(actions.openReplied(by: answer) == nil)
        var opened: Task<Void, Never>?
        actions.openMessage = { id in opened = Task { await timeline.open(target: id) } }
        let click = try #require(actions.openReplied(by: answer))
        click()
        await opened?.value
        // It was not loaded, so the messages around it are.
        #expect(await service.calls == [10])
        #expect(timeline.focus?.id == 10)
        // A loaded one only takes the focus.
        answer.reply?.messageID = 11
        let again = try #require(actions.openReplied(by: answer))
        again()
        await opened?.value
        #expect(await service.calls == [10])
        #expect(timeline.focus?.id == 11)
        // One whose text did not arrive may still be there. A deleted one is not.
        answer.reply?.state = .unknown
        #expect(actions.openReplied(by: answer) != nil)
        answer.reply?.state = .deleted
        #expect(actions.openReplied(by: answer) == nil)
    }

    @Test func historicalResultSupportsEditsAndRestoresLiveHistoryForAReply() async throws {
        let service = JumpService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        let edit = EditComposerState()
        let reply = ReplyComposerState()
        edit.switchChannel(3)
        reply.switchChannel(3)
        await timeline.open(target: 10, focusTable: true)
        let message = try #require(timeline.messages.first { $0.id == 10 })
        #expect(!edit.canUseComposer(in: timeline))
        edit.select(message, channelID: 3)
        #expect(edit.canUseComposer(in: timeline))
        edit.cancel()
        #expect(!edit.canUseComposer(in: timeline))
        let pending = try #require(reply.prepare(message, in: timeline))
        await pending.value
        #expect(timeline.contextTarget == nil)
        #expect(timeline.messages.map(\.id) == [100])
        #expect(reply.reply?.messageID == 10)
        #expect(edit.canUseComposer(in: timeline))
    }

    @Test func pendingContextReplyDoesNotSurviveChannelChangeOrHistoryFailure() async throws {
        let service = JumpService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        let reply = ReplyComposerState()
        reply.switchChannel(3)
        await timeline.jump(to: 10)
        let message = try #require(timeline.messages.first { $0.id == 10 })
        let pending = try #require(reply.prepare(message, in: timeline))
        reply.switchChannel(4)
        await pending.value
        #expect(reply.reply == nil)
        #expect(timeline.contextTarget == 10)
        reply.switchChannel(3)
        await service.setHistoryFailure(true)
        await reply.prepare(message, in: timeline)?.value
        #expect(reply.reply == nil)
        #expect(timeline.lastError != nil)
        #expect(timeline.contextTarget == 10)
    }

    @Test func contextIsBoundedAndReturnRestoresLiveWindow() async {
        let service = JumpService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        await timeline.jump(to: 10)
        #expect(timeline.messages.map(\.id) == [9, 10, 11])
        #expect(timeline.focus?.id == 10)
        timeline.receive(jumpMessage(101))
        #expect(timeline.messages.map(\.id) == [9, 10, 11])
        timeline.receive(jumpMessage(10, content: "edited"))
        #expect(timeline.messages.first { $0.id == 10 }?.content == "edited")
        #expect(!(await timeline.send("blocked in context", author: jumpMessage(1).author)))
        await timeline.returnToLatest()
        #expect(timeline.contextTarget == nil)
        #expect(timeline.messages.map(\.id) == [100])
        timeline.receive(jumpMessage(101))
        #expect(timeline.messages.map(\.id) == [100, 101])
    }
    @Test func failedReturnPreservesContextUntilRetrySucceeds() async {
        let service = JumpService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.jump(to: 10)
        await service.setHistoryFailure(true)
        await timeline.returnToLatest()
        #expect(timeline.contextTarget == 10)
        #expect(timeline.lastError != nil)
        timeline.receive(jumpMessage(101))
        #expect(timeline.messages.map(\.id) == [9, 10, 11])
        #expect(!(await timeline.send("blocked", author: jumpMessage(1).author)))
        await service.setHistoryFailure(false)
        await timeline.returnToLatest()
        #expect(timeline.contextTarget == nil)
        #expect(timeline.messages.map(\.id) == [100])
    }
    @Test func aroundPreservesEditsToRowsOutsidePreviousWindow() async {
        let service = JumpService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        await service.pause()
        let jump = Task { await timeline.jump(to: 10) }
        await service.waitForRequest()
        timeline.receive(jumpMessage(9, content: "newer edit"))
        timeline.receive(jumpMessage(102, content: "unrelated live row"))
        await service.finish()
        await jump.value
        #expect(timeline.messages.map(\.id) == [9, 10, 11])
        #expect(timeline.messages.first?.content == "newer edit")
    }

    @Test func overflowingInFlightMutationsRequiresRetry() async {
        let service = JumpService()
        await service.pause()
        let timeline = ChannelTimeline(channelID: 3, service: service, messageLimit: 2)
        let jump = Task { await timeline.jump(to: 10) }
        await service.waitForRequest()
        for id in UInt64(20)...22 { timeline.receive(jumpMessage(id)) }
        await service.finish()
        await jump.value
        #expect(timeline.focus == nil)
        #expect(timeline.lastError?.contains("Too many updates") == true)
        #expect(timeline.messages.isEmpty)
    }

    @Test func deletionDuringAroundNeverResurrectsTarget() async {
        let service = JumpService()
        await service.pause()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        let jump = Task { await timeline.jump(to: 10) }
        await service.waitForRequest()
        timeline.remove(id: 10)
        await service.finish()
        await jump.value
        #expect(timeline.messages.map(\.id) == [9, 11])
        #expect(timeline.focus == nil)
        #expect(timeline.lastError != nil)
        #expect(timeline.outstandingSnapshots == 0)
    }
    @Test func lateAroundCannotOverwriteReturnToLatest() async {
        let service = JumpService()
        await service.pause()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.loadInitial()
        let jump = Task { await timeline.jump(to: 10) }
        await service.waitForRequest()
        await timeline.returnToLatest()
        await service.finish()
        await jump.value
        #expect(timeline.messages.map(\.id) == [100])
        #expect(timeline.contextTarget == nil)
        #expect(timeline.focus == nil)
    }
    @Test func missingTargetHasExplicitErrorAndCanRetry() async {
        let service = JumpService()
        await service.setPage([])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.jump(to: 10)
        #expect(timeline.lastError != nil)
        #expect(timeline.contextTarget == 10)
        await service.setPage([jumpMessage(10)])
        await timeline.jump(to: 10)
        #expect(timeline.lastError == nil)
        #expect(timeline.focus?.id == 10)
        #expect(await service.calls == [10, 10])
    }
    @Test func resultNavigationLoadsOneAroundPageWithoutExtraLatestRequest() async {
        for guildMode in [false, true] {
            let service = JumpService(guildMode: guildMode)
            let model = AppModel(service: service, persistsAppearance: false)
            await model.bootstrap()
            if guildMode {
                let thread = Channel(id: 3, guildID: 100, name: "thread", kind: .text, parentID: 101, position: 0)
                await model.openThread(thread, parent: 101, guild: 100)
                await model.select(channel: 101)
            }
            let before = await service.historyCalls
            await model.openSearchResult(jumpMessage(10))
            #expect(model.selectedChannelID == 3)
            #expect(model.selectedTimeline?.focus?.id == 10)
            #expect(await service.historyCalls == before)
            #expect(await service.calls == [10])
        }
    }

    @Test func responseFromWrongChannelCannotBecomeContext() async {
        let service = JumpService()
        await service.setPage([jumpMessage(10, channel: 4)])
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.jump(to: 10)
        #expect(timeline.messages.isEmpty)
        #expect(timeline.focus == nil)
        #expect(timeline.lastError != nil)
    }

    @Test func tableLocatesTargetRowAndSelectsIt() {
        let controller = MessageListController()
        let messages = [jumpMessage(9), jumpMessage(10), jumpMessage(11)]
        controller.update(channelID: 3, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 0)
        controller.focusMessage(ChannelTimeline.Focus(id: 10, token: UUID()))
        #expect(controller.tableView.selectedRow == 2)
        #expect(!controller.pinnedToBottom)
        controller.focusMessage(nil)
        #expect(controller.tableView.selectedRow == -1)
    }

    @Test func comingBackToTheChannelDoesNotRepeatTheJump() async throws {
        let timeline = ChannelTimeline(channelID: 3, service: JumpService())
        await timeline.open(target: 10)
        let list = MessageListController()
        defer { list.dismantle() }
        func show(_ channel: Snowflake, in list: MessageListController) {
            let items = channel == 3 ? timeline.items : Timeline.build([jumpMessage(20, channel: channel)])
            list.update(channelID: channel, items: items, revision: 1, change: .reload,
                        rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 0)
            list.focusMessage(channel == 3 ? timeline.focus : nil, source: channel == 3 ? timeline : nil)
        }
        show(3, in: list)
        try #require(list.tableView.selectedRow == 2)
        try #require(!list.pinnedToBottom)
        show(4, in: list)
        show(3, in: list)
        #expect(list.pinnedToBottom)
        #expect(list.tableView.selectedRow == -1)
        // Another server or the friends list takes the table away.
        let rebuilt = MessageListController()
        defer { rebuilt.dismantle() }
        show(3, in: rebuilt)
        #expect(rebuilt.pinnedToBottom)
        #expect(rebuilt.tableView.selectedRow == -1)
        // Asking for the same message again is a new jump.
        await timeline.open(target: 10)
        show(3, in: rebuilt)
        #expect(!rebuilt.pinnedToBottom)
        #expect(rebuilt.tableView.selectedRow == 2)
    }
}
