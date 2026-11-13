import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

private actor FriendsFixture: DiscordClientService {
    var waiter: CheckedContinuation<[RelationshipEntry], Never>?
    var started: CheckedContinuation<Void, Never>?
    func waitUntilHeld() async { if waiter != nil { return }; await withCheckedContinuation { started = $0 } }
    func relationships() async -> [RelationshipEntry] {
        await withCheckedContinuation { continuation in
            waiter = continuation; started?.resume(); started = nil
        }
    }
    func release(_ entries: [RelationshipEntry]) { waiter?.resume(returning: entries); waiter = nil }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func friendsResetRejectsHeldResponse() async {
    let service = FriendsFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    let pending = Task { await model.refreshFriends() }
    await service.waitUntilHeld()
    model.handleSessionReset()
    await service.release([RelationshipEntry(id: 2, kind: 99, nickname: nil, user: nil)])
    await pending.value
    #expect(model.friends.isEmpty)
}

@Test func friendsFiltersKeepUnknownKinds() {
    #expect(FriendsView.Filter.unknown.includes(nil))
    #expect(FriendsView.Filter.unknown.includes(99))
    #expect(!FriendsView.Filter.unknown.includes(1))
    #expect(FriendsView.Filter.incoming.includes(3))
}

private struct FriendsCredentials: SessionCredentialStore {
    func load() throws -> String? { nil }
    func save(_ token: String) throws {}
    func remove() throws {}
}
@Test @MainActor func accountInvalidationSchedulesFriendsAndResetCancelsHeldRead() async {
    let service = FriendsFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    let session = AppSession(credentials: FriendsCredentials())
    for reset in [false, true] {
        session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.accountInvalidated]), model: model)
        let refresh = model.friendsRefreshTask
        await service.waitUntilHeld()
        #expect(model.friendsLoading)
        if reset { model.handleSessionReset() }
        await service.release([RelationshipEntry(id: 2, kind: 1, nickname: nil, user: nil)])
        await refresh?.value
        #expect(model.friends.map(\.id) == (reset ? [] : [2]))
        #expect(!model.friendsLoading)
    }
}
