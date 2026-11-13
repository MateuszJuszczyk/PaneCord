import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

private actor DeltaService: DiscordClientService {
    var userReads: [[Snowflake]] = []
    var privateReads = 0
    let first = User(id: 1, username: "one", displayName: "One", avatarHue: 0)
    let friend = User(id: 2, username: "two", displayName: "Two", avatarHue: 0)
    func currentUser() async throws -> User { first }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] {
        privateReads += 1
        return [PrivateChannel(id: 10, recipients: [friend])]
    }
    func knownUsers(ids: [Snowflake]) async -> [User] {
        userReads.append(ids)
        return ids.map { User(id: $0, username: "updated", displayName: "Updated", avatarHue: 0) }
    }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func accountDeltaReadsOnlyVisibleUsersAndPrivateProjectionOnce() async {
    let service = DeltaService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.refreshAccountChanges(ids: [1, 2, 999], all: false, privateChanged: false, broad: false)
    #expect(Set(await service.userReads[0]) == [1, 2])
    #expect(model.currentUser?.displayName == "Updated")
    #expect(model.privateChannels.first?.recipients.first?.displayName == "Updated")
    await model.refreshAccountChanges(ids: [], all: true, privateChanged: true, broad: false)
    #expect(await service.userReads.count == 2)
    #expect(await service.privateReads == 2) // bootstrap and this batch
    model.handleSessionReset()
    #expect(model.currentUser == nil)
    #expect(model.privateChannels.isEmpty)
}

private actor HeldBootstrapService: DiscordClientService {
    var waiting = false
    var continuation: CheckedContinuation<Void, Never>?
    var reads = 0
    func currentUser() async throws -> User {
        reads += 1
        if reads == 1 {
            waiting = true
            await withCheckedContinuation { continuation = $0 }
        }
        return User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0)
    }
    func release() { continuation?.resume(); continuation = nil }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Fixture", iconHue: 0))] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func resetDuringBootstrapRetriesAndSelectsChannel() async {
    let service = HeldBootstrapService()
    let model = AppModel(service: service, persistsAppearance: false)
    let bootstrap = Task { await model.bootstrap() }
    for _ in 0..<1000 { if await service.waiting { break }; await Task.yield() }
    #expect(await service.waiting)
    model.handleSessionReset()
    await service.release()
    await bootstrap.value
    #expect(await service.reads == 2)
    #expect(model.selectedGuild?.id == 100)
    #expect(model.selectedChannelID == 101)
    #expect(model.selectedTimeline?.isLoaded == true)
}
