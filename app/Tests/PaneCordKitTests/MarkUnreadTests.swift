import Foundation
import Testing
@testable import PaneCordKit

private actor MarkUnreadFixture: DiscordClientService {
    nonisolated let supportsReadStates = true
    var marker: Snowflake? = 30
    var calls: [(channel: Snowflake, cursor: Snowflake, mentions: Int)] = []
    var shouldFail = false
    func fail(_ value: Bool) { shouldFail = value }
    func markUnread(channel: Snowflake, cursor: Snowflake, mentionCount: Int) async throws {
        calls.append((channel, cursor, mentionCount))
        if shouldFail { throw DiscordServiceError.unknownChannel }
        marker = cursor
    }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        ids.map { ChannelReadState(channelID: $0, known: true, acknowledgedID: marker, projectedMentionCount: 0) }
    }
    func acknowledge(channel: Snowflake, message: Snowflake) async throws { marker = message }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] {
        var dm = PrivateChannel(id: 2, recipients: [User(id: 9, username: "them", displayName: "Them", avatarHue: 0)])
        dm.latestMessageID = 30
        return [dm]
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        let them = User(id: 9, username: "them", displayName: "Them", avatarHue: 0)
        let me = User(id: 1, username: "me", displayName: "Me", avatarHue: 0)
        return [10, 20, 30].map { id in
            Message(id: id, channelID: channel, author: id == 30 ? me : them, content: "m\(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
        }
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func markUnreadMovesTheMarkerJustBeforeTheMessage() async {
    let service = MarkUnreadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2)
    await model.refreshReadStates(ids: [2])
    let messages = model.timeline(for: 2).messages
    let target = messages.first { $0.id == 20 }!
    #expect(model.canMarkUnread(target))
    await model.markUnread(target)
    let calls = await service.calls
    #expect(calls.count == 1)
    #expect(calls[0].channel == 2 && calls[0].cursor == 10)
    // A direct message counts other people's loaded messages past the cursor: only 20 is theirs.
    #expect(calls[0].mentions == 1)
    #expect(model.privateChannels.first?.hasUnread == true)
}

@Test @MainActor func markUnreadUsesTheSnowflakeBeforeTheFirstLoadedMessage() async {
    let service = MarkUnreadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2)
    await model.refreshReadStates(ids: [2])
    let first = model.timeline(for: 2).messages.first { $0.id == 10 }!
    await model.markUnread(first)
    #expect(await service.calls.first?.cursor == 9)
}

@Test @MainActor func markUnreadIsRefusedWhenAlreadyMarkedAndOnFailureLeavesAutoReadAlone() async {
    let service = MarkUnreadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2)
    await model.refreshReadStates(ids: [2])
    let target = model.timeline(for: 2).messages.first { $0.id == 20 }!
    await service.fail(true)
    await model.markUnread(target)
    #expect(model.manualUnreadChannels.isEmpty)
    await service.fail(false)
    await model.markUnread(target)
    #expect(model.manualUnreadChannels == [2])
    // The marker now sits right before the message, so the same action is not offered again.
    #expect(!model.canMarkUnread(target))
    // An unsent message can never be marked.
    var pending = target
    pending.delivery = .sending
    #expect(!model.canMarkUnread(pending))
}

@Test @MainActor func unreadCursorPrefersThePreviousLoadedMessage() {
    let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
    func message(_ id: Snowflake) -> Message { Message(id: id, channelID: 1, author: author, content: "", timestamp: .now) }
    #expect(AppModel.unreadCursor(for: message(20), in: [message(10), message(20)]) == 10)
    #expect(AppModel.unreadCursor(for: message(20), in: [message(20)]) == 19)
}

@Test @MainActor func guildMentionCountAddsLoadedPingsPastTheCursor() {
    let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
    func message(_ id: Snowflake, ping: Bool) -> Message { Message(id: id, channelID: 1, author: author, content: "", timestamp: .now, mentionsMe: ping) }
    let loaded = [message(10, ping: true), message(20, ping: true), message(30, ping: false), message(40, ping: true)]
    #expect(AppModel.unreadMentionCount(after: 15, loaded: loaded, isPrivate: false, me: 7, currentCount: 1) == 3)
}
