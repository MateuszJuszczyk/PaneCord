import Foundation
import Testing
@testable import PaneCordKit

private func reactionMessage(_ reactions: [Reaction] = []) -> Message {
    Message(id: 30, channelID: 3, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0), content: "fixture", timestamp: Date(timeIntervalSince1970: 1_700_000_000), reactions: reactions)
}
private actor ReactionFixture: DiscordClientService {
    var message = reactionMessage()
    var fail = false
    var holdAPI = false
    var holdHistory = false
    var calls: [Bool] = []
    var historyCalls = 0
    var api: CheckedContinuation<Void, Never>?
    var apiEntered: CheckedContinuation<Void, Never>?
    var history: CheckedContinuation<Void, Never>?
    var historyEntered: CheckedContinuation<Void, Never>?
    func configure(fail: Bool = false, api: Bool = false, history: Bool = false) { self.fail = fail; holdAPI = api; holdHistory = history }
    func waitAPI() async { if api != nil { return }; await withCheckedContinuation { apiEntered = $0 } }
    func waitHistory() async { if history != nil { return }; await withCheckedContinuation { historyEntered = $0 } }
    func releaseAPI() { api?.resume(); api = nil }
    func releaseHistory() { history?.resume(); history = nil }
    func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        calls.append(add)
        if holdAPI { await withCheckedContinuation { api = $0; apiEntered?.resume(); apiEntered = nil } }
        if fail { throw DiscordServiceError.sendFailed("fixture failure") }
        self.message.reactions = add ? [Reaction(emoji: reaction.emoji, count: 1, me: true, custom: reaction.custom)] : []
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        historyCalls += 1
        let captured = self.message
        if holdHistory { await withCheckedContinuation { history = $0; historyEntered?.resume(); historyEntered = nil } }
        return [captured]
    }
    func currentUser() async throws -> User { reactionMessage().author }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct ReactionLifecycleTests {
    let reaction = Reaction(emoji: "👍", count: 0, me: false)
    @Test func duplicateRequestIsBlockedAndCountsWaitForServer() async {
        let service = ReactionFixture()
        await service.configure(api: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        let sending = Task { await timeline.toggleReaction(message: 30, reaction: reaction) }
        await service.waitAPI()
        #expect(timeline.hasPendingReactions && timeline.isReactionPending(message: 30, reaction: reaction))
        #expect(timeline.messages[0].reactions.isEmpty)
        #expect(!(await timeline.toggleReaction(message: 30, reaction: reaction)))
        #expect(await service.calls == [true])
        await service.releaseAPI()
        #expect(await sending.value)
        #expect(!timeline.hasPendingReactions)
        #expect(timeline.messages[0].reactions.first?.me == true)
        #expect(timeline.messages[0].reactions.first?.count == 1)
    }
    @Test func failureCanRetryWithoutInventedCounts() async {
        let service = ReactionFixture()
        await service.configure(fail: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        #expect(!(await timeline.toggleReaction(message: 30, reaction: reaction)))
        #expect(timeline.lastError != nil && !timeline.hasPendingReactions)
        #expect(timeline.messages[0].reactions.isEmpty)
        await service.configure()
        #expect(await timeline.toggleReaction(message: 30, reaction: reaction))
        #expect(timeline.lastError == nil)
        #expect(await timeline.toggleReaction(message: 30, reaction: reaction))
        #expect(await service.calls == [true, true, false])
        #expect(timeline.messages[0].reactions.isEmpty)
    }
    @Test func gatewayConfirmationWinsOverLateFailure() async {
        let service = ReactionFixture()
        await service.configure(fail: true, api: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        let sending = Task { await timeline.toggleReaction(message: 30, reaction: reaction) }
        await service.waitAPI()
        let confirmed = reactionMessage([Reaction(emoji: "👍", count: 5, me: true)])
        timeline.receive(confirmed)
        await service.releaseAPI()
        #expect(await sending.value)
        #expect(timeline.messages == [confirmed] && timeline.lastError == nil)
    }
    @Test func lateHistoryCannotOverwriteNewerGatewayReaction() async {
        let service = ReactionFixture()
        await service.configure(history: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        let sending = Task { await timeline.toggleReaction(message: 30, reaction: reaction) }
        await service.waitHistory()
        let newer = reactionMessage([Reaction(emoji: "👍", count: 7, me: false)])
        timeline.receive(newer)
        await service.releaseHistory()
        #expect(await sending.value)
        #expect(timeline.messages == [newer])
    }
    @Test func cancellationSkipsFollowUpHistoryAndReleasesPendingState() async {
        let service = ReactionFixture()
        await service.configure(api: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        let sending = Task { await timeline.toggleReaction(message: 30, reaction: reaction) }
        await service.waitAPI()
        sending.cancel()
        await service.releaseAPI()
        _ = await sending.value
        #expect(await service.historyCalls == 0)
        #expect(!timeline.hasPendingReactions && timeline.outstandingSnapshots == 0)
        #expect(timeline.messages[0].reactions.isEmpty)
    }
    @Test func deletedMessageDoesNotReappearAfterReactionResponse() async {
        let service = ReactionFixture()
        await service.configure(api: true)
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        let sending = Task { await timeline.toggleReaction(message: 30, reaction: reaction) }
        await service.waitAPI()
        timeline.remove(id: 30)
        await service.releaseAPI()
        _ = await sending.value
        #expect(timeline.messages.isEmpty && !timeline.hasPendingReactions)
    }
    @Test func mockAddAndRemoveReturnAuthoritativeHistory() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let timeline = try #require(model.selectedTimeline)
        let message = try #require(timeline.messages.first { $0.delivery == .sent })
        let emoji = Reaction(emoji: "🧪", count: 0, me: false)
        #expect(await timeline.toggleReaction(message: message.id, reaction: emoji))
        #expect(timeline.messages.first { $0.id == message.id }?.reactions.first { $0.key == emoji.key }?.me == true)
        #expect(await timeline.toggleReaction(message: message.id, reaction: emoji))
        #expect(timeline.messages.first { $0.id == message.id }?.reactions.contains { $0.key == emoji.key } == false)
    }

    /// Adding a reaction records a use in the reaction ranking; removing one does not.
    @Test func addingAReactionRecordsAUseAndRemovingDoesNot() async {
        let service = ReactionFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        var recorded: [(String, Bool)] = []
        timeline.emojiUsed = { recorded.append(($0, $1)) }

        let thumbs = Reaction(emoji: "👍", count: 0, me: false)
        #expect(await timeline.toggleReaction(message: 30, reaction: thumbs))
        #expect(recorded.map(\.0) == ["thumbsup"])
        #expect(recorded.map(\.1) == [true])

        // Removing the same reaction is not a use.
        #expect(await timeline.toggleReaction(message: 30, reaction: thumbs))
        #expect(recorded.count == 1)
    }

    /// A custom emoji is keyed by its id, and a glyph the catalogue does not carry is skipped.
    @Test func reactionKeysMatchTheRankingAndUnknownGlyphsAreSkipped() async {
        let service = ReactionFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(reactionMessage())
        var recorded: [String] = []
        timeline.emojiUsed = { key, _ in recorded.append(key) }

        let custom = Reaction(emoji: "party", count: 0, me: false,
                              custom: CustomEmoji(id: 77, name: "party", animated: false, url: nil))
        #expect(custom.frecencyKey == "77")
        #expect(await timeline.toggleReaction(message: 30, reaction: custom))
        #expect(recorded == ["77"])

        // A glyph outside the catalogue has no key, so nothing is recorded for it.
        let unknown = Reaction(emoji: "🫠", count: 0, me: false)
        #expect(unknown.frecencyKey == nil)
        #expect(await timeline.toggleReaction(message: 30, reaction: unknown))
        #expect(recorded == ["77"])
    }
}
