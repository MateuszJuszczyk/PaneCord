import Foundation
import Testing
@testable import PaneCordKit

private actor HeldSearchNavigationService: DiscordClientService {
    var continuation: CheckedContinuation<Void, Never>?
    var waiting = false
    var jumps: [Snowflake] = []
    func activate(channel: Snowflake?) async {
        guard channel == 3 else { return }
        waiting = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        jumps.append(message)
        return [Message(id: message, channelID: channel, author: try await currentUser(), content: "fixture", timestamp: Date())]
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func newerSearchResultWinsWhilePriorNavigationIsHeld() async {
    let service = HeldSearchNavigationService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let user = User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0)
    let first = Message(id: 10, channelID: 3, author: user, content: "first", timestamp: Date())
    let second = Message(id: 11, channelID: 3, author: user, content: "second", timestamp: Date())
    let older = Task { await model.openSearchResult(first) }
    for _ in 0..<1000 { if await service.waiting { break }; await Task.yield() }
    #expect(await service.waiting)
    await model.openSearchResult(second)
    await service.release()
    await older.value
    #expect(await service.jumps == [11])
    #expect(model.selectedTimeline?.contextTarget == 11)
}
