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

private actor ActionFixture: DiscordClientService {
    var entries = [RelationshipEntry(id: 2, kind: 3, nickname: nil, user: nil)]
    var held: CheckedContinuation<Bool, Never>?
    var entered: CheckedContinuation<Void, Never>?
    var count = 0
    func waitHeld() async { if held != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release(_ success: Bool) { held?.resume(returning: success); held = nil }
    func setKind(_ kind: UInt64?) { entries = kind.map { [RelationshipEntry(id: 2, kind: $0, nickname: nil, user: nil)] } ?? [] }
    func relationships() async -> [RelationshipEntry] { entries }
    func relationshipAction(_ action: FriendAction, user: Snowflake) async throws {
        count += 1
        let success = await withCheckedContinuation { held = $0; entered?.resume(); entered = nil }
        if !success { throw DiscordServiceError.unknownChannel }
    }
    func openDM(user: Snowflake) async throws -> PrivateChannel {
        count += 1
        let success = await withCheckedContinuation { held = $0; entered?.resume(); entered = nil }
        if !success { throw DiscordServiceError.unknownChannel }
        return PrivateChannel(id: 42, recipients: [])
    }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func friendActionSuppressesDuplicateAndRetriesFailure() async {
    let service = ActionFixture(); let model = AppModel(service: service, persistsAppearance: false)
    await model.refreshFriends()
    let first = Task { await model.performFriendAction(.accept, user: 2) }
    await service.waitHeld()
    await model.performFriendAction(.accept, user: 2)
    #expect(await service.count == 1)
    await service.release(false); await first.value
    if case .failed = model.friendActions[2] {} else { Issue.record("Expected retryable failure") }
    let retry = Task { await model.performFriendAction(.accept, user: 2) }
    await service.waitHeld(); await service.setKind(1); await model.refreshFriends()
    await service.release(false); await retry.value
    #expect(model.friendActions[2] == nil)
    #expect(await service.count == 2)
}

@Test @MainActor func friendActionRejectsChangedIncomingAndResetDiscardsCompletion() async {
    let service = ActionFixture(); let model = AppModel(service: service, persistsAppearance: false)
    await model.refreshFriends(); await service.setKind(4); await model.refreshFriends()
    await model.performFriendAction(.accept, user: 2)
    #expect(await service.count == 0)
    await service.setKind(3); await model.refreshFriends()
    let task = Task { await model.performFriendAction(.accept, user: 2) }
    await service.waitHeld(); model.handleSessionReset(); await service.release(true); await task.value
    #expect(model.friendActions.isEmpty && model.friends.isEmpty)
}

@Test @MainActor func lateDMDoesNotStealSelectionOrSurviveReset() async {
    let service = ActionFixture(); let model = AppModel(service: service, persistsAppearance: false)
    let first = Task { await model.messageFriend(2) }
    await service.waitHeld(); await model.selectFriends(); await service.release(true); await first.value
    #expect(model.showingFriends && model.privateChannels.contains { $0.id == 42 })
    let second = Task { await model.messageFriend(2) }
    await service.waitHeld(); model.handleSessionReset(); await service.release(true); await second.value
    #expect(model.friendActions.isEmpty)
}

@Test @MainActor func gatewayConfirmationBeforeSuccessfulHTTPWins() async {
    let service = ActionFixture(); let model = AppModel(service: service, persistsAppearance: false)
    await model.refreshFriends()
    let task = Task { await model.performFriendAction(.accept, user: 2) }
    await service.waitHeld(); await service.setKind(1); await model.refreshFriends()
    await service.release(true); await task.value
    #expect(model.friendActions[2] == nil && model.friends.first?.kind == 1)
}

@Test @MainActor func destructiveConfirmationRejectsChangedRelationship() async {
    let service = ActionFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.refreshFriends()
    await service.setKind(2); await model.refreshFriends()
    await model.performFriendAction(.remove, user: 2, expectedKind: 3)
    #expect(await service.count == 0)
    if case .failed = model.friendActions[2] {} else { Issue.record("Expected stale confirmation error") }
}

private actor UsernameRequestFixture: DiscordClientService {
    var usernames: [String] = []
    var actions: [(FriendAction, Snowflake)] = []
    var shouldFail = false
    func fail() { shouldFail = true }
    func sendFriendRequest(username: String) async throws {
        usernames.append(username)
        if shouldFail { throw DiscordServiceError.unknownChannel }
    }
    func relationshipAction(_ action: FriendAction, user: Snowflake) async throws { actions.append((action, user)) }
    func relationships() async -> [RelationshipEntry] { [] }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test @MainActor func friendTargetTellsIdsFromUsernames() {
    #expect(AppModel.FriendTarget("  @wumpus ") == .username("wumpus"))
    #expect(AppModel.FriendTarget("1234") == .username("1234"))
    #expect(AppModel.FriendTarget("123456789012345678") == .id(123456789012345678))
    #expect(AppModel.FriendTarget("  ") == nil)
    #expect(AppModel.FriendTarget("@") == nil)
}

@Test @MainActor func addFriendByUsernameUsesTheNameRoute() async {
    let service = UsernameRequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.addFriend("@wumpus")
    #expect(await service.usernames == ["wumpus"])
    #expect(model.friendActionNotice == LocalizedString.string("friends.requestSent", "wumpus"))
    await model.addFriend("")
    #expect(await service.usernames == ["wumpus"])
}

@Test @MainActor func addFriendByUsernameReportsFailures() async {
    let service = UsernameRequestFixture()
    await service.fail()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.addFriend("ghost")
    #expect(model.friendActionNotice != nil)
    #expect(model.friendActionNotice != LocalizedString.string("friends.requestSent", "ghost"))
}
