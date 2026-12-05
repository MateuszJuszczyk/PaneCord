import AppKit
import Foundation
import Testing
@testable import PaneCordKit

#if DEBUG
/// Before/after workloads for the performance audit. Opt-in like the B6 baseline:
/// `PANECORD_PERF_BASELINE=1 ./scripts/swiftw test --package-path app --filter PerformanceAuditTests`.
/// Synthetic data, no window, no app launch, no network.
private enum AuditFixture {
    static let channelA: Snowflake = 999_000
    static let channelB: Snowflake = 999_100
    static let authors = (0..<20).map { User(id: 50_000 + Snowflake($0), username: "user\($0)", displayName: "User \($0)", avatarHue: 0, status: .unknown) }

    static func messages(_ count: Int, channel: Snowflake = channelA) -> [Message] {
        MockStress.messages().prefix(count).enumerated().map { index, message in
            var copy = message
            copy.author = authors[(index / 3) % authors.count]
            return Message(id: copy.id + (channel == channelA ? 0 : 1_000_000), channelID: channel, author: copy.author,
                           content: copy.content, timestamp: copy.timestamp)
        }
    }
}

private struct AuditService: DiscordClientService {
    let pages: [Snowflake: [Message]]
    func currentUser() async throws -> User { AuditFixture.authors[0] }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        Array((pages[channel] ?? []).filter { before == nil || $0.id < before! }.suffix(limit))
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

/// Records when history was requested; every REST-like call waits `latency`.
private final class SelectionClock: @unchecked Sendable {
    let lock = NSLock()
    var start = ContinuousClock.now
    var historyRequested: Duration?
    var historyLoaded: Duration?
    func mark(_ keyPath: ReferenceWritableKeyPath<SelectionClock, Duration?>) {
        lock.lock(); defer { lock.unlock() }
        if self[keyPath: keyPath] == nil { self[keyPath: keyPath] = start.duration(to: .now) }
    }
    func reset() { lock.lock(); start = .now; historyRequested = nil; historyLoaded = nil; lock.unlock() }
}

private struct LatencyService: DiscordClientService {
    static let guild: Snowflake = 7_000
    let clock: SelectionClock
    let latency: Duration
    func currentUser() async throws -> User { AuditFixture.authors[0] }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: Self.guild, name: "G", iconHue: 0))] }
    func channels(guild: Snowflake) async throws -> [Channel] {
        [Channel(id: 1, guildID: guild, name: "general", kind: .text, position: 0),
         Channel(id: 2, guildID: guild, name: "second", kind: .text, position: 1)]
    }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func membershipScreening(guild: Snowflake) async throws -> MembershipScreening {
        try await Task.sleep(for: latency)
        throw DiscordServiceError.unknownChannel
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        clock.mark(\.historyRequested)
        try await Task.sleep(for: latency)
        defer { clock.mark(\.historyLoaded) }
        return AuditFixture.messages(50, channel: channel)
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite(.serialized) @MainActor struct PerformanceAuditTests {
    private var enabled: Bool { ProcessInfo.processInfo.environment["PANECORD_PERF_BASELINE"] == "1" }

    private func loadedController(_ timeline: ChannelTimeline, context: RowContext) -> MessageListController {
        let controller = MessageListController()
        controller.update(channelID: timeline.channelID, items: timeline.items, revision: timeline.revision,
                          change: timeline.lastChange, rowContext: context, topInset: 0, bottomInset: 0)
        measureAll(controller)
        return controller
    }

    /// What AppKit does after a reload: ask every row for its height.
    @discardableResult private func measureAll(_ controller: MessageListController) -> (Int, Duration) {
        let before = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
        let start = ContinuousClock.now
        for row in 0..<controller.items.count { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        return ((PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0) - before, start.duration(to: .now))
    }

    private func report(_ name: String, _ elapsed: Duration, _ heights: Int) {
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        print("AUDIT \(name) ms=\(String(format: "%.1f", ms)) heightCalculations=\(heights)")
    }

    private func timeline(_ count: Int, channel: Snowflake = AuditFixture.channelA) async -> ChannelTimeline {
        let timeline = ChannelTimeline(channelID: channel, service: AuditService(pages: [channel: AuditFixture.messages(count, channel: channel)]),
                                       pageSize: count, messageLimit: 1_500)
        await timeline.loadInitial()
        return timeline
    }

    @Test func memberListChangeKeepsRowHeights() async {
        guard enabled else { return }
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = nil }
        let timeline = await timeline(1_500)
        let base = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:])
        let controller = loadedController(timeline, context: base)
        // A member the timeline does not show changes its nickname (typical op14 churn).
        var changed = base
        changed.displayNames = [123_456: "Someone else"]
        let start = ContinuousClock.now
        controller.update(channelID: timeline.channelID, items: timeline.items, revision: timeline.revision,
                          change: timeline.lastChange, rowContext: changed, topInset: 0, bottomInset: 0)
        let (heights, _) = measureAll(controller)
        report("memberListChange rows=1500", start.duration(to: .now), heights)
    }

    @Test func returningToCachedChannelKeepsRowHeights() async {
        guard enabled else { return }
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = nil }
        let a = await timeline(1_500)
        let b = await timeline(50, channel: AuditFixture.channelB)
        let context = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:])
        let controller = loadedController(a, context: context)
        controller.update(channelID: b.channelID, items: b.items, revision: b.revision, change: b.lastChange, rowContext: context, topInset: 0, bottomInset: 0)
        measureAll(controller)
        let start = ContinuousClock.now
        controller.update(channelID: a.channelID, items: a.items, revision: a.revision, change: a.lastChange, rowContext: context, topInset: 0, bottomInset: 0)
        let (heights, _) = measureAll(controller)
        report("returnToChannel rows=1500", start.duration(to: .now), heights)
    }

    @Test func presenceOnlyUpdateDoesNotReloadRows() async {
        guard enabled else { return }
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = nil }
        let timeline = await timeline(1_500)
        let context = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:])
        let controller = loadedController(timeline, context: context)
        let revision = timeline.revision
        var users: [Snowflake: User] = [:]
        for author in AuditFixture.authors {
            var live = author
            live.status = .online
            live.activities = ["Playing something"]
            users[author.id] = live
        }
        let start = ContinuousClock.now
        timeline.updateUsers(users)
        controller.update(channelID: timeline.channelID, items: timeline.items, revision: timeline.revision,
                          change: timeline.lastChange, rowContext: context, topInset: 0, bottomInset: 0)
        let (heights, _) = measureAll(controller)
        report("presenceUpdate rows=1500 commits=\(timeline.revision - revision)", start.duration(to: .now), heights)
    }

    @Test func channelSelectionStartsHistoryEarly() async throws {
        guard enabled else { return }
        let clock = SelectionClock()
        let model = AppModel(service: LatencyService(clock: clock, latency: .milliseconds(120)), persistsAppearance: false)
        await model.select(scope: .guild(LatencyService.guild))
        clock.reset()
        await model.select(channel: 2)
        let requested = clock.historyRequested ?? .zero
        let loaded = clock.historyLoaded ?? .zero
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
        print("AUDIT channelSelect simulatedRestLatency=120ms historyRequestedAfter=\(String(format: "%.1f", ms(requested)))ms historyLoadedAfter=\(String(format: "%.1f", ms(loaded)))ms")
        #expect(model.timeline(for: 2).messages.count == 50)
    }
}
#endif
