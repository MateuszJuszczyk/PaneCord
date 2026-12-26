import Foundation
import Testing
@testable import PaneCordKit

private actor SwitcherService: DiscordClientService {
    let listing: ChannelNavigationListing
    var remoteCalls = 0
    var held = false
    var waiter: CheckedContinuation<ChannelNavigationListing?, Never>?
    var entered: CheckedContinuation<Void, Never>?
    func waitForBuild() async { if waiter != nil { return }; await withCheckedContinuation { entered = $0 } }
    func pause() { held = true }
    var waiting: Bool { waiter != nil }
    func release() { held = false; waiter?.resume(returning: listing); waiter = nil }
    init(_ listing: ChannelNavigationListing) { self.listing = listing }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        if held { return await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil } }
        return listing
    }
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] { [102: .denied, 103: .unknown] }
    func channels(guild: Snowflake) async throws -> [Channel] { remoteCalls += 1; return [] }
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func quickSwitcherIndexesUnvisitedProjectionLocally() async {
    let channels = [101, 102, 103].map { Channel(id: UInt64($0), guildID: 100, name: "channel-\($0)", kind: .text, position: $0) }
    let service = SwitcherService(ChannelNavigationListing(received: true, channels: channels + [channels[0]], knownIDs: [101, 102, 103]))
    let index = QuickSwitcherIndex()
    let dm = PrivateChannel(id: 104, recipients: [], name: "Alice")
    await index.build(service: service, guilds: [Guild(id: 100, name: "Guild", iconHue: 0)], cached: [:], privateChannels: [dm])
    #expect(index.entries.map(\.id) == [104, 101, 103])
    #expect(index.matches("alice").first?.isDM == true)
    #expect(index.matches("103").first?.id == 103)
    #expect(index.matches("Guild 103").first?.id == 103)
    #expect(await service.remoteCalls == 0)
    #expect(!index.isPartial)
}

@Test @MainActor func quickSwitcherMarksIncompleteProjection() async {
    let service = SwitcherService(ChannelNavigationListing(received: false, channels: [], knownIDs: []))
    let index = QuickSwitcherIndex()
    await index.build(service: service, guilds: [Guild(id: 100, name: "Guild", iconHue: 0)], cached: [:], privateChannels: [])
    #expect(index.isPartial)
    #expect(index.matches("missing").isEmpty)
}

@Test @MainActor func quickSwitcherDiscardsCancelledBuild() async {
    let channel = Channel(id: 101, guildID: 100, name: "old", kind: .text, position: 0)
    let service = SwitcherService(ChannelNavigationListing(received: true, channels: [channel], knownIDs: [101]))
    let index = QuickSwitcherIndex()
    await service.pause()
    let build = Task { await index.build(service: service, guilds: [Guild(id: 100, name: "Guild", iconHue: 0)], cached: [:], privateChannels: []) }
    await service.waitForBuild()
    index.cancel()
    await service.release()
    await build.value
    #expect(index.entries.isEmpty)
    #expect(!index.isLoading)
}

@Test @MainActor func quickSwitcherDropsCachedChannelsForKnownAbsentGuild() async {
    let channel = Channel(id: 101, guildID: 100, name: "removed", kind: .text, position: 0)
    let service = SwitcherService(ChannelNavigationListing(guildExists: false, received: false, channels: [], knownIDs: []))
    let index = QuickSwitcherIndex()
    await index.build(service: service, guilds: [Guild(id: 100, name: "Gone", iconHue: 0)], cached: [100: [channel]], privateChannels: [])
    #expect(index.entries.isEmpty)
    #expect(index.isPartial)
}

@Test @MainActor func quickSwitcherKeepsItsListWhileRebuilding() async {
    let channel = Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)
    let guild = Guild(id: 100, name: "Guild", iconHue: 0)
    let service = SwitcherService(ChannelNavigationListing(received: true, channels: [channel], knownIDs: [101]))
    let index = QuickSwitcherIndex()
    await index.build(service: service, guilds: [guild], cached: [:], privateChannels: [])
    await service.pause()
    let rebuild = Task { await index.build(service: service, guilds: [guild], cached: [:], privateChannels: []) }
    await service.waitForBuild()
    #expect(index.entries.map(\.id) == [101])
    #expect(!index.isLoading)
    await service.release()
    await rebuild.value
    #expect(index.entries.map(\.id) == [101])
}
