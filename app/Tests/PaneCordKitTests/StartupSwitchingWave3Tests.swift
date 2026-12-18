import Foundation
import Observation
import Testing
@testable import PaneCordKit

/// Five guilds with "general" and "target" each, plus one DM. Records which channels were
/// activated and fetched so a test can tell a direct jump from a detour through #general.
private actor Wave3Fixture: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    var activated: [Snowflake?] = []
    var fetched: [Snowflake] = []
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { (1...5).map { .guild(Guild(id: UInt64($0), name: "Guild \($0)", iconHue: 0)) } }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        let channels = [1, 2].map { n in Channel(id: guild * 10 + UInt64(n), guildID: guild, name: n == 1 ? "general" : "target", kind: .text, position: n) }
        return ChannelNavigationListing(received: true, channels: channels, knownIDs: Set(channels.map(\.id)))
    }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [Self.member(guild)] }
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        MemberPresentation(members: [Self.member(guild)], isLoading: false, isPartial: false)
    }
    func activate(channel: Snowflake?) async { activated.append(channel) }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { fetched.append(channel); return [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
    static func member(_ guild: Snowflake) -> Member {
        Member(user: User(id: 1000 + guild, username: "m\(guild)", displayName: "Member \(guild)", avatarHue: 0), roles: [])
    }
}

@MainActor private final class SamplingFlag { var active = true }

/// Samples a value at every main-actor suspension while `work` runs.
@MainActor private func sampling<T>(_ read: @escaping @MainActor () -> T, during work: @escaping @MainActor () async -> Void) async -> [T] {
    var samples: [T] = [read()]
    let flag = SamplingFlag()
    let sampler = Task { @MainActor in
        while flag.active { samples.append(read()); await Task.yield() }
    }
    await work()
    flag.active = false
    await sampler.value
    samples.append(read())
    return samples
}

@Suite @MainActor struct StartupSwitchingWave3Tests {
    @Test func sameAccountReadyReconcilesWithoutBlankingTheWindow() async {
        let model = AppModel(service: Wave3Fixture(), persistsAppearance: false)
        await model.bootstrap()
        let user = model.currentUser
        let guilds = model.guildNodes
        let channels = model.channelsByGuild
        let selected = model.selectedChannelID
        #expect(user != nil && selected != nil && !channels.isEmpty)
        let seen = await sampling({ model.currentUser == nil || model.guildNodes.isEmpty }) {
            model.handleSessionReset(reconcilingSameAccount: true)
            for _ in 0..<20 { await Task.yield() }
        }
        #expect(!seen.contains(true))
        #expect(model.currentUser == user)
        #expect(model.guildNodes == guilds)
        #expect(model.channelsByGuild == channels)
        #expect(model.selectedChannelID == selected)
        // An account switch or new session still resets fully.
        model.handleSessionReset()
        #expect(model.currentUser == nil && model.guildNodes.isEmpty && model.channelsByGuild.isEmpty)
    }

    @Test func sessionDecidesSameAccountOnlyForTheShownUser() {
        #expect(AppSession.reconcilesSameAccount(shown: 7, live: 7))
        #expect(!AppSession.reconcilesSameAccount(shown: 7, live: 8))
        #expect(!AppSession.reconcilesSameAccount(shown: nil, live: 7))
        #expect(!AppSession.reconcilesSameAccount(shown: 7, live: nil))
        #expect(!AppSession.reconcilesSameAccount(shown: 0, live: 0))
        let namespace = AppSession.mediaNamespace(account: 42)
        #expect(namespace.count == 32 && namespace == AppSession.mediaNamespace(account: 42))
        #expect(namespace.allSatisfy { $0.isHexDigit })
        #expect(namespace != AppSession.mediaNamespace(account: 43))
    }

    @Test func guildSwitchNeverPassesThroughNoChannel() async {
        let model = AppModel(service: Wave3Fixture(), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.selectedChannelID != nil)
        let seen = await sampling({ model.selectedChannelID }) {
            await model.select(scope: .guild(3))
        }
        #expect(!seen.contains(where: { $0 == nil }))
        #expect(model.scope == .guild(3) && model.selectedChannelID == 31)
    }

    @Test func crossGuildSwitcherJumpOpensTargetDirectly() async {
        let service = Wave3Fixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let before = await service.activated.count
        let entry = QuickSwitcherIndex.Entry(id: 42, guildID: 4, title: "target", subtitle: "Guild 4", kind: .text, hasUnread: false)
        let intent = model.beginNavigationIntent()
        #expect(await QuickSwitcherNavigation.open(entry, model: model, intent: intent) == .opened)
        #expect(model.scope == .guild(4) && model.selectedChannelID == 42)
        let activated = await service.activated.dropFirst(before)
        #expect(!activated.contains(41))
        #expect(Array(activated) == [42])
    }

    @Test func deepLinkIntoAnotherGuildOpensTargetDirectly() async {
        let service = Wave3Fixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let before = await service.activated.count
        await model.open(link: .channel(guild: 5, channel: 52, message: nil))
        #expect(model.selectedChannelID == 52)
        #expect(!(await service.activated.dropFirst(before)).contains(51))
    }

    @Test func memberListsKeepOnlyThreeRecentGuilds() async {
        let model = AppModel(service: Wave3Fixture(), persistsAppearance: false)
        await model.bootstrap()
        for guild in 1...5 { await model.select(scope: .guild(UInt64(guild))) }
        #expect(model.membersByGuild.count <= AppModel.retainedMemberGuilds)
        #expect(model.membersByGuild[5] != nil)
        #expect(Set(model.membersByGuild.keys) == [3, 4, 5])
    }

    @Test func unchangedReadStatesWriteNothing() async {
        let model = AppModel(service: Wave3Fixture(), persistsAppearance: false)
        await model.bootstrap()
        model.applyReadStates()
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking {
            _ = model.channelsByGuild
            _ = model.guildNodes
            _ = model.privateChannels
        } onChange: { flag.fired = true }
        model.applyReadStates()
        #expect(!flag.fired)
    }

    @Test func backgroundTrimKeepsOnlyTheActiveGuildAndChannel() async {
        let model = AppModel(service: Wave3Fixture(), persistsAppearance: false)
        await model.bootstrap()
        for guild in 1...3 { await model.select(scope: .guild(UInt64(guild))) }
        #expect(model.membersByGuild.count > 1)
        #expect(model.timelines.count > 1)
        model.trimForBackground()
        #expect(Array(model.membersByGuild.keys) == [3])
        #expect(Array(model.timelines.keys) == [model.selectedChannelID].compactMap { $0 })
        // Select options and row maps rebuild from what is left.
        #expect(model.selectOptions(guild: 3).members.map(\.value) == ["1003"])
        #expect(model.memberRenderMaps(guild: 1).colors.isEmpty)
    }
}
