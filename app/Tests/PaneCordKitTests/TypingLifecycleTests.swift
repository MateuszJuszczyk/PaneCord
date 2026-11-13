import Foundation
import Testing
@testable import PaneCordKit

private actor TypingFixture: DiscordClientService {
    var holdLookup = false
    var holdActivation = false
    var holdMembers = false
    var lookup: CheckedContinuation<Void, Never>?
    var lookupEntered: CheckedContinuation<Void, Never>?
    var activation: CheckedContinuation<Void, Never>?
    var activationEntered: CheckedContinuation<Void, Never>?
    var members: CheckedContinuation<Void, Never>?
    var membersEntered: CheckedContinuation<Void, Never>?
    func pauseLookup() { holdLookup = true }
    func pauseActivation() { holdActivation = true }
    func pauseMembers() { holdMembers = true }
    func waitLookup() async { if lookup != nil { return }; await withCheckedContinuation { lookupEntered = $0 } }
    func waitActivation() async { if activation != nil { return }; await withCheckedContinuation { activationEntered = $0 } }
    func waitMembers() async { if members != nil { return }; await withCheckedContinuation { membersEntered = $0 } }
    func releaseLookup() { lookup?.resume(); lookup = nil }
    func releaseActivation() { activation?.resume(); activation = nil }
    func releaseMembers() { members?.resume(); members = nil }
    func knownUsers(ids: [Snowflake]) async -> [User] {
        if holdLookup { holdLookup = false; await withCheckedContinuation { lookup = $0; lookupEntered?.resume(); lookupEntered = nil } }
        return ids.map { User(id: $0, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    }
    func activate(channel: Snowflake?) async {
        if holdActivation { holdActivation = false; await withCheckedContinuation { activation = $0; activationEntered?.resume(); activationEntered = nil } }
    }
    func selectMembers(guild: Snowflake?, channel: Snowflake?) async {
        if holdMembers { holdMembers = false; await withCheckedContinuation { members = $0; membersEntered?.resume(); membersEntered = nil } }
    }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [Snowflake(3), 4].map { PrivateChannel(id: $0, recipients: []) } }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct TypingLifecycleTests {
    @Test func messageStopCannotBeUndoneByHeldNameLookup() async {
        let service = TypingFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap(); await model.select(channel: 3, loadHistory: false)
        await service.pauseLookup()
        let resolving = model.receiveTypingChanges(channel: 3, started: [1, 2], stopped: [])
        await service.waitLookup()
        #expect(model.typingUsers[3]?.map(\.id) == [2])
        model.receiveTypingChanges(channel: 3, started: [], stopped: [2])
        await service.releaseLookup(); await resolving?.value
        #expect(model.typingUsers[3]?.isEmpty == true)
        model.clearTyping()
    }
    @Test func oldLookupCannotReappearAfterChannelRoundTripOrReset() async {
        for reset in [false, true] {
            let service = TypingFixture()
            let model = AppModel(service: service, persistsAppearance: false)
            await model.bootstrap(); await model.select(channel: 3, loadHistory: false)
            await service.pauseLookup()
            let resolving = model.receiveTypingChanges(channel: 3, started: [2], stopped: [])
            await service.waitLookup()
            if reset { model.handleSessionReset() }
            else { await model.select(channel: 4, loadHistory: false); await model.select(channel: 3, loadHistory: false) }
            await service.releaseLookup(); await resolving?.value
            #expect(model.typingUsers.values.allSatisfy { $0.isEmpty })
            model.clearTyping()
        }
    }
    @Test func pendingActivationRejectsOlderPulsesForSameChannel() async {
        let service = TypingFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap(); await model.select(channel: 3, loadHistory: false)
        await service.pauseActivation()
        let selecting = Task { await model.select(channel: 3, loadHistory: false) }
        await service.waitActivation()
        #expect(model.receiveTypingChanges(channel: 3, started: [2], stopped: []) == nil)
        #expect(model.typingUsers.isEmpty)
        await service.releaseActivation(); await selecting.value
        await model.receiveTypingChanges(channel: 3, started: [2], stopped: [])?.value
        #expect(model.typingUsers[3]?.map(\.id) == [2])
        model.clearTyping()
    }
    @Test func finishingSelectionDoesNotCancelRealTypingExpiry() async throws {
        let service = TypingFixture()
        let model = AppModel(service: service, persistsAppearance: false, typingLifetime: .seconds(1))
        await model.bootstrap()
        await service.pauseMembers()
        let selecting = Task { await model.select(channel: 3, loadHistory: false) }
        await service.waitMembers()
        await model.receiveTypingChanges(channel: 3, started: [2], stopped: [])?.value
        #expect(model.typingUsers[3]?.map(\.id) == [2])
        await service.releaseMembers(); await selecting.value
        try await Task.sleep(for: .milliseconds(1250))
        #expect(model.typingUsers[3]?.isEmpty == true)
        model.clearTyping()
    }
    @Test func boundedUsersExpireAtIndependentMonotonicDeadlines() {
        var now = ContinuousClock().now
        let store = TypingStateStore(now: { now })
        store.pulse([1, 2], excluding: 1)
        now = now.advanced(by: .seconds(5))
        store.pulse([3], excluding: 1)
        now = now.advanced(by: .seconds(4))
        store.expire(at: now)
        #expect(store.ids == [3])
        store.pulse(Array(4...400), excluding: 1)
        #expect(store.ids.count == 256)
        store.remove(3)
        store.pulse([401], excluding: 1)
        #expect(store.ids.contains(401) && store.ids.count == 256)
    }
}
