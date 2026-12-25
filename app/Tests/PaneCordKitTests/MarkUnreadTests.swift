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
    var fetchFails = false
    func failFetch() { fetchFails = true }
    private func history(_ ids: ClosedRange<Snowflake>) -> [Message] {
        let author = User(id: 9, username: "them", displayName: "Them", avatarHue: 0)
        return ids.map { id in
            Message(id: id, channelID: 2, author: author, content: "m", timestamp: Date(timeIntervalSince1970: Double(id)), mentionsMe: id == 80)
        }
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        history(1...50)
    }
    func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message] {
        if fetchFails { throw DiscordServiceError.unknownChannel }
        guard after < 100 else { return [] }
        return history((after + 1)...min(100, after + Snowflake(limit)))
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

@Test @MainActor func guildMentionCountAddsOnlyPingsTheMarkerMoveNewlyUncovers() {
    let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
    func message(_ id: Snowflake, ping: Bool, delivery: DeliveryState = .sent) -> Message {
        Message(id: id, channelID: 1, author: author, content: "", timestamp: .now, mentionsMe: ping, delivery: delivery)
    }
    // Acknowledged at 30 with one unacked ping (40) already projected. Moving the marker
    // to 15 uncovers only the ping at 20: 1 + 1 = 2. The ping at 10 stays read, and the
    // unsent ping at 25 never counts.
    let loaded = [message(10, ping: true), message(20, ping: true), message(25, ping: true, delivery: .sending),
                  message(30, ping: false), message(40, ping: true)]
    #expect(AppModel.unreadMentionCount(after: 15, loaded: loaded, isPrivate: false, me: 7,
                                        currentCount: 1, acknowledgedID: 30) == 2)
}

@Test @MainActor func guildMarkUnreadDoesNotDoubleCountUnackedMentions() {
    let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
    func message(_ id: Snowflake, ping: Bool) -> Message { Message(id: id, channelID: 1, author: author, content: "", timestamp: .now, mentionsMe: ping) }
    // Two unacked mentions (40, 50) are already in the projected count of 2. Marking an
    // older message (cursor 10, acknowledged 30) uncovers the ping at 20 only: 2 + 1 = 3,
    // not 2 + 3. Without a ping in (10, 30] the count stays exactly 2.
    let loaded = [message(20, ping: true), message(40, ping: true), message(50, ping: true)]
    #expect(AppModel.unreadMentionCount(after: 10, loaded: loaded, isPrivate: false, me: 7,
                                        currentCount: 2, acknowledgedID: 30) == 3)
    let quiet = [message(20, ping: false), message(40, ping: true), message(50, ping: true)]
    #expect(AppModel.unreadMentionCount(after: 10, loaded: quiet, isPrivate: false, me: 7,
                                        currentCount: 2, acknowledgedID: 30) == 2)
    // Moving the marker forward past an unacked ping uncovers it from the badge instead.
    #expect(AppModel.unreadMentionCount(after: 45, loaded: loaded, isPrivate: false, me: 7,
                                        currentCount: 2, acknowledgedID: 30) == 1)
}

@Test(arguments: [true, false]) @MainActor func markUnreadAcrossHistory(isPrivate: Bool) async throws {
    let service = MarkUnreadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2)
    let timeline = model.timeline(for: 2)
    await timeline.jump(to: 25)
    try await service.acknowledge(channel: 2, message: 100)
    await model.refreshReadStates(ids: [2])
    if !isPrivate { model.privateChannels = [] }
    let target = try #require(timeline.messages.first { $0.id == 25 })
    await model.markUnread(target)
    #expect(await service.calls.first?.mentions == (isPrivate ? 76 : 1))
    #expect(timeline.messages.count == 50)
}

@Test @MainActor func markUnreadFetchFailurePreservesMarker() async throws {
    let service = MarkUnreadFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(channel: 2)
    let timeline = model.timeline(for: 2)
    await timeline.jump(to: 25)
    try await service.acknowledge(channel: 2, message: 100)
    await model.refreshReadStates(ids: [2])
    await service.failFetch()
    let target = try #require(timeline.messages.first { $0.id == 25 })
    await model.markUnread(target)
    #expect(await service.calls.isEmpty)
    #expect(!model.manualUnreadChannels.contains(2))
    #expect(model.readStates.states[2]?.acknowledgedID == 100)
}
