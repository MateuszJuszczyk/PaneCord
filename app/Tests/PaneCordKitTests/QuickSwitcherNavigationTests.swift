import Foundation
import Testing
@testable import PaneCordKit

private actor SwitchNavigationFixture: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    var paused = false
    var waiting: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    var history: [Snowflake] = []
    func pauseSecondGuild() { paused = true }
    func waitForProjection() async { if waiting != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { waiting?.resume(); waiting = nil }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [1, 2].map { .guild(Guild(id: UInt64($0), name: "Guild", iconHue: 0)) } }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        if guild == 2, paused {
            paused = false
            await withCheckedContinuation { waiting = $0; entered?.resume(); entered = nil }
        }
        let channels = [1, 2].map { n in Channel(id: guild * 10 + UInt64(n), guildID: guild, name: n == 1 ? "general" : "target", kind: .text, position: n) }
        return ChannelNavigationListing(received: true, channels: channels, knownIDs: Set(channels.map(\.id)))
    }
    func channels(guild: Snowflake) async throws -> [Channel] { Issue.record("Unexpected REST fallback"); return [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { history.append(channel); return [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct QuickSwitcherNavigationTests {
    let entry = QuickSwitcherIndex.Entry(id: 22, guildID: 2, title: "target", subtitle: "Guild", kind: .text, hasUnread: false)
    @Test func opensReceivedChannelInUnvisitedGuild() async {
        let service = SwitchNavigationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let intent = model.beginNavigationIntent()
        #expect(await QuickSwitcherNavigation.open(entry, model: model, intent: intent) == .opened)
        #expect(model.scope == .guild(2) && model.selectedChannelID == 22)
        #expect(model.navigationIntent == intent)
    }
    @Test func competingScopeRoundTripInvalidatesOlderOpen() async {
        let service = SwitchNavigationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await service.pauseSecondGuild()
        let intent = model.beginNavigationIntent()
        let opening = Task { await QuickSwitcherNavigation.open(entry, model: model, intent: intent) }
        await service.waitForProjection()
        await model.select(scope: .home)
        await model.select(scope: .guild(2))
        #expect(model.selectedChannelID == 21)
        await service.release()
        #expect(await opening.value == .superseded)
        #expect(model.selectedChannelID == 21)
        #expect(!(await service.history).contains(22))
    }
    @Test func newerIntentBeforeTaskStartsPreventsAnyTransition() async {
        let service = SwitchNavigationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let intent = model.beginNavigationIntent()
        await model.select(channel: 11, loadHistory: false)
        #expect(await QuickSwitcherNavigation.open(entry, model: model, intent: intent) == .superseded)
        #expect(model.scope == .guild(1) && model.selectedChannelID == 11)
    }
}
