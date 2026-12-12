import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

private actor VisibilityService: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    static let one = Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)
    static let two = Channel(id: 102, guildID: 100, name: "other", kind: .text, position: 1)
    var policy: [Snowflake: ChannelVisibilityState] = [:]
    var listing: ChannelNavigationListing? = ChannelNavigationListing(received: true, channels: [one, two], knownIDs: [101, 102])
    var calls = 0
    private var holdPolicy = false
    private var policyReply: CheckedContinuation<[Snowflake: ChannelVisibilityState], Never>?
    private var policyStarted: CheckedContinuation<Void, Never>?
    func pausePolicy() { holdPolicy = true }
    func waitForPolicyRead() async {
        if policyReply != nil { return }
        await withCheckedContinuation { policyStarted = $0 }
    }
    func finishPolicy(_ value: [Snowflake: ChannelVisibilityState]) {
        holdPolicy = false
        policy = value
        policyReply?.resume(returning: value)
        policyReply = nil
    }
    func setPolicy(_ value: [Snowflake: ChannelVisibilityState]) { policy = value }
    func setListing(_ value: ChannelNavigationListing?) { listing = value }
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] {
        if holdPolicy {
            return await withCheckedContinuation {
                policyReply = $0
                policyStarted?.resume()
                policyStarted = nil
            }
        }
        return policy
    }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? { listing }
    private var holdManageable = false
    private var manageableReply: CheckedContinuation<Set<Snowflake>, Never>?
    private var manageableStarted: CheckedContinuation<Void, Never>?
    func pauseManageable() { holdManageable = true }
    func waitForManageableRead() async {
        if manageableReply != nil { return }
        await withCheckedContinuation { manageableStarted = $0 }
    }
    func finishManageable() {
        manageableReply?.resume(returning: [])
        manageableReply = nil
    }
    func manageableChannels(guild: Snowflake) async -> Set<Snowflake> {
        guard holdManageable else { return [] }
        holdManageable = false
        return await withCheckedContinuation {
            manageableReply = $0
            manageableStarted?.resume()
            manageableStarted = nil
        }
    }
    func channels(guild: Snowflake) async throws -> [Channel] { calls += 1; return [Self.one, Self.two] }
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Synthetic", iconHue: 0))] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test func visibilityFiltersFallbackAndSearch() async throws {
    let service = VisibilityService()
    await service.setPolicy([101: .denied, 102: .unknown])
    #expect(try await service.resolveSearchChannels(guild: 100, names: ["general"]).map(\.id) == [102])
    #expect(await service.calls == 0)
    await service.setListing(nil)
    #expect(try await service.navigationChannels(guild: 100).map(\.id) == [102])
    #expect(try await service.resolveSearchChannels(guild: 100, names: ["other"]).map(\.id) == [102])
}

@Test @MainActor func visibilityInvalidationClearsSelectionAndFiltersSwitcher() async {
    let service = VisibilityService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.selectedChannelID == 101)
    await service.setPolicy([101: .denied, 102: .unknown])
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.selectedChannelID == nil)
    #expect(model.channelsByGuild[100]?.map(\.id) == [102])
    #expect(model.switcherEntries(matching: "general").isEmpty)
    await model.select(channel: 101)
    #expect(model.selectedChannelID == nil)
    await model.select(channel: 102)
    await service.setListing(ChannelNavigationListing(received: true, channels: [], knownIDs: []))
    model.handleSessionReset()
    await model.refreshProjectedChannels(guild: 100, reset: true)
    #expect(model.selectedChannelID == 102)
}

@Test func coreVisibilityMappingKeepsUnknownDistinct() {
    let policy = CoreDiscordClient.visibilityPolicy([
        ChannelVisibilityEntry(channelId: 1, visibility: .allowed),
        ChannelVisibilityEntry(channelId: 2, visibility: .denied),
        ChannelVisibilityEntry(channelId: 3, visibility: .unknown)
    ])
    #expect(policy == [1: .allowed, 2: .denied, 3: .unknown])
    #expect(CoreDiscordClient.visibilityPolicy([]).isEmpty)
}

@Test @MainActor func deniedThreadCannotOpenWhileUnknownThreadCan() async {
    let service = VisibilityService()
    let thread = Channel(id: 103, guildID: 100, name: "thread", kind: .text, parentID: 101, position: 0)
    await service.setListing(ChannelNavigationListing(received: true, channels: [VisibilityService.one, VisibilityService.two], threads: [thread], knownIDs: [101, 102, 103]))
    await service.setPolicy([103: .denied])
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.openThread(thread, parent: 101, guild: 100)
    #expect(model.selectedChannelID == 101)
    await service.setPolicy([103: .unknown])
    await model.refreshProjectedChannels(guild: 100)
    await model.openThread(thread, parent: 101, guild: 100)
    #expect(model.selectedChannelID == 103)
}

@Test @MainActor func fallbackInventorySurvivesDeniedThenUnknownPolicy() async {
    let service = VisibilityService()
    await service.setListing(nil)
    await service.setPolicy([101: .denied])
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.channelsByGuild[100]?.map(\.id) == [102])
    let calls = await service.calls
    await service.setPolicy([101: .unknown])
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.channelsByGuild[100]?.map(\.id) == [101, 102])
    #expect(await service.calls == calls)
}

@Test @MainActor func latePolicyReadCannotClearNewerSelection() async {
    let service = VisibilityService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.pausePolicy()
    let oldRead = Task { await model.refreshProjectedChannels(guild: 100) }
    await service.waitForPolicyRead()
    await model.select(channel: 102)
    await service.finishPolicy([102: .denied])
    await oldRead.value
    #expect(model.selectedChannelID == 102)
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.selectedChannelID == nil)
}

@Test @MainActor func lateChannelRefreshCannotRestoreRemovedChannel() async {
    let service = VisibilityService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.channelsByGuild[100]?.map(\.id) == [101, 102])
    await service.pauseManageable()
    let oldRead = Task { await model.refreshProjectedChannels(guild: 100) }
    await service.waitForManageableRead()
    await service.setListing(ChannelNavigationListing(received: true, channels: [VisibilityService.one], knownIDs: [101]))
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.channelsByGuild[100]?.map(\.id) == [101])
    await service.finishManageable()
    await oldRead.value
    #expect(model.channelsByGuild[100]?.map(\.id) == [101])
}

@Test @MainActor func theSameChannelRevocationAndResetReachEveryWindow() async throws {
    let source = VisibilityService()
    let registry = WindowModelRegistry()
    let session = AppSession(credentials: TokenSlot(nil))
    session.windowRegistry = registry
    let primary = AppModel(service: source, persistsAppearance: false, persistsDrafts: false)
    defer { registry.releaseAll(); primary.retireWindow() }
    _ = registry.model(for: UUID(), primary: primary)
    let other = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
    for model in [primary, other] {
        await model.bootstrap()
        try #require(model.selectedChannelID == 101)
    }
    await source.setPolicy([101: .denied, 102: .allowed])
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.channelsChanged(guild: 100)]), model: primary)
    let deadline = ContinuousClock.now + .seconds(5)
    while (primary.selectedChannelID != nil || other.selectedChannelID != nil) && ContinuousClock.now < deadline {
        await Task.yield()
    }
    for model in [primary, other] {
        #expect(model.selectedChannelID == nil)
        #expect(model.channelsByGuild[100]?.map(\.id) == [102])
    }
    let oldA = primary.timeline(for: 101)
    let oldB = other.timeline(for: 101)
    session.consume(ChangeBatch(epoch: 2, seq: 1, changes: [.reset]), model: primary)
    #expect(primary.timeline(for: 101) !== oldA)
    #expect(other.timeline(for: 101) !== oldB)
}
