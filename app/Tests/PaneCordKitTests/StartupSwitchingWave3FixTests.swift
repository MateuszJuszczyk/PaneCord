import AppKit
import Foundation
import Testing
@testable import PaneCordKit

/// Five guilds with "general" (n1) and "target" (n2), one DM. Visibility can be changed
/// mid-test; one channel's history can be held to model a read in flight across READY.
private actor FixFixture: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    var activated: [Snowflake?] = []
    var fetched: [Snowflake] = []
    var denied: Set<Snowflake> = []
    var missingGuilds: Set<Snowflake> = []
    var nonexistentGuilds: Set<Snowflake> = []
    var manageable: [Snowflake: Set<Snowflake>] = [:]
    var guildThreads: [Snowflake: [Channel]] = [:]
    var pauseProjectionGuild: Snowflake?
    var projectionWaiting: CheckedContinuation<Void, Never>?
    var projectionEntered: CheckedContinuation<Void, Never>?
    var held: Snowflake?
    var heldReturnsEmpty = true
    var heldReads: [CheckedContinuation<Void, Never>] = []
    var cached: [Snowflake: [Message]] = [:]
    var live: [Snowflake: [Message]] = [:]
    var around: [Snowflake: [Message]] = [:]

    func deny(_ id: Snowflake) { denied.insert(id) }
    func drop(guild: Snowflake) { missingGuilds.insert(guild) }
    func markGuildGone(_ guild: Snowflake) { nonexistentGuilds.insert(guild) }
    func setManageable(guild: Snowflake, channels: Set<Snowflake>) { manageable[guild] = channels }
    func setThreads(guild: Snowflake, _ list: [Channel]) { guildThreads[guild] = list }
    func pauseProjection(guild: Snowflake) { pauseProjectionGuild = guild }
    func waitForProjection() async { if projectionWaiting != nil { return }; await withCheckedContinuation { projectionEntered = $0 } }
    func releaseProjection() { projectionWaiting?.resume(); projectionWaiting = nil }
    func hold(_ id: Snowflake?, returnsEmpty: Bool = true) { held = id; heldReturnsEmpty = returnsEmpty }
    func setCached(_ id: Snowflake, _ rows: [Message]) { cached[id] = rows }
    func setLive(_ id: Snowflake, _ rows: [Message]) { live[id] = rows }
    func setAround(_ target: Snowflake, _ rows: [Message]) { around[target] = rows }
    func releaseHeld() { heldReads.forEach { $0.resume() }; heldReads = [] }
    var heldCount: Int { heldReads.count }

    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { (1...5).map { .guild(Guild(id: UInt64($0), name: "Guild \($0)", iconHue: 0)) } }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        if guild == pauseProjectionGuild {
            pauseProjectionGuild = nil
            await withCheckedContinuation { projectionWaiting = $0; projectionEntered?.resume(); projectionEntered = nil }
        }
        if nonexistentGuilds.contains(guild) {
            return ChannelNavigationListing(guildExists: false, received: false, channels: [], knownIDs: [], usable: false)
        }
        guard !missingGuilds.contains(guild) else { return nil }
        let channels = [1, 2].map { n in Channel(id: guild * 10 + UInt64(n), guildID: guild, name: n == 1 ? "general" : "target", kind: .text, position: n) }
        let threads = guildThreads[guild] ?? []
        return ChannelNavigationListing(received: true, channels: channels, threads: threads,
                                        knownIDs: Set(channels.map(\.id) + threads.map(\.id)))
    }
    func manageableChannels(guild: Snowflake) async -> Set<Snowflake> { manageable[guild] ?? [] }
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] {
        Dictionary(uniqueKeysWithValues: denied.map { ($0, .denied) })
    }
    func channels(guild: Snowflake) async throws -> [Channel] { throw DiscordServiceError.unknownChannel }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        MemberPresentation(members: [], isLoading: false, isPartial: false)
    }
    func activate(channel: Snowflake?) async { activated.append(channel) }
    func cachedMessages(channel: Snowflake, limit: Int) async -> [Message] { cached[channel] ?? [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        fetched.append(channel)
        if channel == held {
            held = nil
            // A read issued before READY: the core's cache epoch reset makes it come back empty.
            await withCheckedContinuation { heldReads.append($0) }
            if heldReturnsEmpty { return [] }
        }
        return live[channel] ?? []
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        around[message] ?? []
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

private func row(_ id: Snowflake, channel: Snowflake) -> Message {
    Message(id: id, channelID: channel, author: User(id: 2, username: "u", displayName: "U", avatarHue: 0),
            content: "m\(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
}

@MainActor private func settle(_ until: @MainActor () async -> Bool = { false }) async {
    for _ in 0..<200 {
        if await until() { return }
        await Task.yield()
    }
}

@Suite(.serialized) @MainActor struct StartupSwitchingWave3FixTests {
    /// S1: a first read started before READY is retried, not reused; cached rows stay up
    /// during the retry and rows deleted while offline are evicted once live history arrives.
    @Test func sameAccountReadyRetriesAnInitialReadInFlight() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let cached = [row(100, channel: 12), row(101, channel: 12)]
        await service.setCached(12, cached)
        // Row 100 was deleted while offline; row 102 arrived.
        await service.setLive(12, [row(101, channel: 12), row(102, channel: 12)])
        await service.hold(12)
        let selecting = Task { await model.select(channel: 12) }
        await settle { await service.heldCount == 1 }
        let timeline = model.timeline(for: 12)
        #expect(timeline.isLoadingInitial)
        #expect(timeline.messages.map(\.id) == [100, 101])
        model.handleSessionReset(reconcilingSameAccount: true)
        await service.releaseHeld()
        await selecting.value
        await settle { timeline.isLoaded && timeline.messages.map(\.id) == [101, 102] }
        #expect(timeline.messages.map(\.id) == [101, 102])
        #expect(timeline.isLoaded)
    }

    /// S2: a retained guild list is revalidated before one of its channels opens.
    @Test func staleGuildIsRevalidatedBeforeOpeningItsChannel() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .guild(2))
        await model.select(scope: .guild(1))
        #expect(model.channelsByGuild[2]?.contains { $0.id == 22 } == true)
        model.handleSessionReset(reconcilingSameAccount: true)
        #expect(model.staleGuildProjections.contains(2))
        #expect(!model.staleGuildProjections.contains(1))
        #expect(model.channelsByGuild[2] != nil) // Kept on screen meanwhile.
        await service.deny(22)
        await model.open(channel: 22)
        #expect(model.selectedChannelID != 22)
        #expect(!model.staleGuildProjections.contains(2))
        #expect(!(await service.activated).contains(22))
    }

    /// S2: scope selection of a stale guild reads fresh visibility too.
    @Test func staleGuildScopeSelectionDropsDeniedRememberedChannel() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .guild(2))
        await model.select(channel: 22)
        await model.select(scope: .guild(1))
        model.handleSessionReset(reconcilingSameAccount: true)
        await service.deny(22)
        await model.select(scope: .guild(2))
        #expect(model.scope == .guild(2))
        #expect(model.selectedChannelID == 21)
        #expect(model.channelsByGuild[2]?.contains { $0.id == 22 } == false)
    }

    /// S4: a switcher jump to a now-denied channel never opens it.
    @Test func switcherJumpToDeniedChannelIsUnavailableWithoutOpening() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .guild(4))
        await model.select(scope: .guild(1))
        await service.deny(42)
        let entry = QuickSwitcherIndex.Entry(id: 42, guildID: 4, title: "target", subtitle: "Guild 4", kind: .text, hasUnread: false)
        let intent = model.beginNavigationIntent()
        #expect(await QuickSwitcherNavigation.open(entry, model: model, intent: intent) == .unavailable)
        #expect(model.selectedChannelID != 42)
        #expect(!(await service.activated).contains(42))
        #expect(!(await service.fetched).contains(42))
    }

    /// S5: Friends stays up when the destination guild cannot load.
    @Test func friendsStaysVisibleWhenTheDestinationFails() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.selectFriends()
        #expect(model.showingFriends)
        await service.drop(guild: 5)
        await model.select(scope: .guild(5))
        #expect(model.showingFriends)
        #expect(model.loadError != nil)
        await model.select(scope: .guild(4))
        #expect(!model.showingFriends && model.scope == .guild(4) && model.selectedChannelID != nil)
    }

    /// S6: a cross-guild deep link selects (and fetches) its target once.
    @Test func crossGuildDeepLinkSelectsTargetOnce() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.open(link: .channel(guild: 5, channel: 52, message: nil))
        #expect(model.selectedChannelID == 52)
        await settle()
        #expect((await service.activated).filter { $0 == 52 }.count == 1)
        #expect((await service.fetched).filter { $0 == 52 }.count == 1)
    }

    /// S3: the timeline reports a pure tail append with the revision it built on.
    @Test func tailAppendReportsItsBaseRevision() async {
        let timeline = ChannelTimeline(channelID: 12, service: FixFixture())
        timeline.receive(row(1, channel: 12))
        let before = timeline.revision
        timeline.receive(row(2, channel: 12))
        #expect(timeline.tailAppendBase == before)
        #expect(timeline.messages.map(\.id) == [1, 2])
        #expect(timeline.items == Timeline.build(timeline.messages))
        var edited = row(2, channel: 12)
        edited.content = "edited"
        timeline.receive(edited)
        #expect(timeline.tailAppendBase == nil)
    }

    /// S3: the direct plan inserts only the new tail; a skipped revision takes the full diff.
    @Test func directTailAppendPlanSkipsTheOldRows() {
        let plan = MessageListPlan.tailAppend(oldCount: 3, newCount: 5)
        #expect(plan.insertions == IndexSet(integersIn: 3..<5))
        #expect(plan.removals.isEmpty && plan.reloads.isEmpty)
        let controller = MessageListController()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let first = Timeline.build([row(1, channel: 9)])
        controller.update(channelID: 9, items: first, revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        let second = Timeline.build([row(1, channel: 9), row(2, channel: 9)])
        controller.update(channelID: 9, items: second, revision: 2, change: .append(fromMe: false), appendBase: 1,
                          rowContext: context, topInset: 0, bottomInset: 0)
        #expect(controller.tableView.numberOfRows == second.count)
        // Revision 3 skipped: base 3 does not match 2 on screen, so the full diff runs.
        let fourth = Timeline.build((1...4).map { row($0, channel: 9) })
        controller.update(channelID: 9, items: fourth, revision: 4, change: .append(fromMe: false), appendBase: 3,
                          rowContext: context, topInset: 0, bottomInset: 0)
        #expect(controller.tableView.numberOfRows == fourth.count)
    }

    /// S7: a forgotten account's media namespace is deleted; the running one never is.
    @Test func purgeNamespaceRemovesOnlyInactiveValidNamespaces() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pc-purge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appendingPathComponent("account-other", isDirectory: true)
        let mine = root.appendingPathComponent("account-mine", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let pipeline = MediaPipeline(cacheRoot: root)
        pipeline.beginAccount(namespace: "mine")
        #expect(!pipeline.purgeNamespace("mine"))
        #expect(!pipeline.purgeNamespace("../mine"))
        #expect(!pipeline.purgeNamespace(""))
        #expect(pipeline.purgeNamespace("other"))
        for _ in 0..<100 where FileManager.default.fileExists(atPath: other.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: mine.path))
        pipeline.endAccount(clearDisk: false)
        #expect(pipeline.purgeNamespace("mine"))
    }

    /// S8: a wide name that cannot share a line with the timestamp leaves the fast path.
    @Test func wideHeaderNameDoesNotFitOneLine() {
        let type = TypographyStyle()
        let stamp = MessageAnnouncement.timestamp(Date(timeIntervalSince1970: 1_700_000_000))
        #expect(RowHeightFastPath.headerFits(name: "Bob", timestamp: stamp, type: type, width: 240))
        #expect(!RowHeightFastPath.headerFits(name: String(repeating: "W", count: 32), timestamp: stamp, type: type, width: 240))
    }

    /// S11: workspace events and stop() supersede a scan still running.
    @Test func workspaceEventsSupersedeRunningScan() {
        let games = RunningGames(changed: { _ in })
        let start = games.scanGeneration
        #expect(start >= 1)
        games.workspaceChanged()
        #expect(games.scanGeneration > start)
        let beforeStop = games.scanGeneration
        games.stop()
        #expect(games.scanGeneration == beforeStop + 1)
    }

    /// S2 & S4: a removed guild (guildExists == false) clears stale channels/threads instead
    /// of reusing them, and QuickSwitcher never activates or fetches its channels.
    @Test func removedGuildNeverReusesStaleChannelsOrThreads() async {
        let service = FixFixture()
        var thread = Channel(id: 29, guildID: 2, name: "old-thread", kind: .text, parentID: 21, position: 1)
        thread.threadKind = .public
        await service.setThreads(guild: 2, [thread])
        await service.setManageable(guild: 2, channels: [21])
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .guild(2))
        await model.select(channel: 29)
        await model.select(scope: .guild(1))
        #expect(model.threads[29] != nil)
        model.handleSessionReset(reconcilingSameAccount: true)
        // First verify a surviving guild prunes deleted threads and refreshes manageableChannels.
        await service.setThreads(guild: 2, [])
        await service.setManageable(guild: 2, channels: [22])
        await model.select(scope: .guild(2))
        #expect(model.threads[29] == nil)
        #expect(model.selectedChannelID == 21)
        #expect(model.canModerateMessages(in: 22))
        #expect(!model.canModerateMessages(in: 21))
        // Now guild 2 disappears completely on READY.
        await model.select(scope: .guild(1))
        model.handleSessionReset(reconcilingSameAccount: true)
        await service.markGuildGone(2)
        let activatedBefore = (await service.activated).count
        let fetchedBefore = (await service.fetched).count
        let entry = QuickSwitcherIndex.Entry(id: 22, guildID: 2, title: "target", subtitle: "Guild 2", kind: .text, hasUnread: false)
        let intent = model.beginNavigationIntent()
        let outcome = await QuickSwitcherNavigation.open(entry, model: model, intent: intent)
        #expect(outcome != .opened)
        #expect(model.channelsByGuild[2] == nil)
        #expect(model.selectedChannelID != 22)
        #expect(!(await service.activated).dropFirst(activatedBefore).contains(22))
        #expect(!(await service.fetched).dropFirst(fetchedBefore).contains(22))
    }

    /// S6: a user click while a cross-guild deep link is in flight wins without being
    /// overridden or raising a spurious deep-link error.
    @Test func supersededCrossGuildDeepLinkDoesNotOverrideOrError() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await service.pauseProjection(guild: 5)
        let linking = Task { await model.open(link: .channel(guild: 5, channel: 52, message: nil)) }
        await service.waitForProjection()
        // User switches to guild 3 while guild 5's deep link is waiting.
        await model.select(scope: .guild(3))
        await service.releaseProjection()
        await linking.value
        #expect(model.scope == .guild(3))
        #expect(model.selectedChannelID == 31)
        #expect(model.deepLinkError == nil)
    }

    /// Instant cached conversation: revisiting a previously opened channel whose timeline was
    /// evicted paints its cached messages synchronously with no spinner, then reconciles live.
    @Test func revisitingEvictedConversationPaintsSynchronouslyThenReconciles() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await service.setLive(12, [row(200, channel: 12), row(201, channel: 12)])
        await model.select(channel: 12)
        #expect(model.timeline(for: 12).messages.map(\.id) == [200, 201])
        // Switch away and evict background timelines.
        await model.select(scope: .guild(2))
        model.trimForBackground()
        #expect(model.timelines[12] == nil)
        // Revisit channel 12 while live history is held (200 deleted while away, 202 added).
        await service.setLive(12, [row(201, channel: 12), row(202, channel: 12)])
        await service.hold(12, returnsEmpty: false)
        let reopening = Task { await model.select(scope: .guild(1), preferredChannel: 12, intent: model.beginNavigationIntent()) }
        await settle { await service.heldCount == 1 }
        let reopened = model.timeline(for: 12)
        #expect(!reopened.showsInitialLoading)
        #expect(reopened.messages.map(\.id) == [200, 201])
        await service.releaseHeld()
        await reopening.value
        #expect(reopened.isLoaded)
        #expect(reopened.messages.map(\.id) == [201, 202])
    }

    /// S12: a timeline parked in an older jump/context window is never cached as the latest page.
    @Test func contextJumpWindowIsNeverCachedAsRecentPage() async {
        let service = FixFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await service.setLive(12, [row(200, channel: 12), row(201, channel: 12)])
        await service.setAround(50, [row(49, channel: 12), row(50, channel: 12)])
        await model.select(channel: 12)
        await model.timeline(for: 12).jump(to: 50)
        #expect(model.timeline(for: 12).contextTarget == 50)
        await model.select(scope: .guild(2))
        model.trimForBackground()
        #expect(model.timelines[12] == nil)
        // Reopening channel 12 must not seed the old jump window [49, 50].
        await service.hold(12, returnsEmpty: false)
        let reopening = Task { await model.select(scope: .guild(1), preferredChannel: 12, intent: model.beginNavigationIntent()) }
        await settle { await service.heldCount == 1 }
        #expect(model.timeline(for: 12).messages.isEmpty)
        await service.releaseHeld()
        await reopening.value
        #expect(model.timeline(for: 12).messages.map(\.id) == [200, 201])
    }
}
