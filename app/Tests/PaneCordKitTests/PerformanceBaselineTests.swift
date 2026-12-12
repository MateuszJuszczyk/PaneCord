import AppKit
import Darwin
import Foundation
import Testing
@testable import PaneCordKit

/// Suites opt in to counting their own work, including child tasks.
struct IsolatedPerformanceTrace: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        #if DEBUG
        let recorder = await MainActor.run { PerformanceTrace.Recorder() }
        try await PerformanceTrace.$recorder.withValue(recorder) { try await function() }
        #else
        try await function()
        #endif
    }
}

#if DEBUG
private struct StressService: DiscordClientService {
    func currentUser() async throws -> User { MockStress.messages()[0].author }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        Array(MockStress.messages().filter { before == nil || $0.id < before! }.suffix(limit))
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite(.serialized, IsolatedPerformanceTrace()) @MainActor struct PerformanceBaselineTests {
    @Test func fixtureGuardsAndDeterminism() {
        #expect(!MockStress.allows(mock: false, requested: true))
        #expect(!MockStress.allows(mock: true, requested: false))
        #expect(MockStress.allows(mock: true, requested: true))
        let messages = MockStress.messages()
        #expect(messages.count == 10_000)
        #expect(Set(messages.map(\.id)).count == 10_000)
        #expect(messages == MockStress.messages())
        #expect(messages.allSatisfy { $0.attachments.isEmpty && $0.author.avatarURL == nil })
        let batch = MockStress.reactions(batch: 0)
        #expect(batch == MockStress.reactions(batch: 0))
        #expect(batch.count == 100 && Set(batch.map(\.id)).count == 100)
        #expect(Set(batch.map(\.id)).isDisjoint(with: Set(MockStress.reactions(batch: 1).map(\.id))))
        #expect(MockStress.reactions(batch: 100)[0].reactions[0].count == 2)
    }

    @Test func deterministicReactionEventCounts() async {
        let timeline = ChannelTimeline(channelID: MockStress.channelID, service: StressService(), pageSize: 100)
        await timeline.loadInitial()
        let originalIDs = timeline.messages.map(\.id)
        let originalText = timeline.messages.map(\.content)
        #expect(timeline.revision == 1)
        timeline.apply(MockStress.reactions(batch: 99).map { .upsert($0) })
        #expect(timeline.revision == 2)
        #expect(timeline.messages.map(\.id) == originalIDs)
        #expect(timeline.messages.map(\.content) == originalText)
        #expect(timeline.messages.allSatisfy { $0.reactions == [Reaction(emoji: "👍", count: 1, me: false)] })
    }

    @Test func syntheticBaseline() async {
        guard ProcessInfo.processInfo.environment["PANECORD_PERF_BASELINE"] == "1" else { return }
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = nil }
        let start = ContinuousClock.now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let timeline = ChannelTimeline(channelID: MockStress.channelID, service: StressService(), pageSize: 10_000, calendar: calendar, messageLimit: 10_000)
        await timeline.loadInitial()
        let controller = MessageListController()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        func update() {
            controller.update(channelID: MockStress.channelID, items: timeline.items, revision: timeline.revision,
                              change: timeline.lastChange, rowContext: context, topInset: 0, bottomInset: 0)
        }
        var tableElapsed = Duration.zero
        var mutationElapsed = Duration.zero
        let firstTableStart = ContinuousClock.now
        update()
        tableElapsed += firstTableStart.duration(to: .now)
        // One table delivery per batch, matching coalesced SwiftUI observation. No window/app launch.
        for batch in 0..<3 {
            let mutationStart = ContinuousClock.now
            timeline.apply(MockStress.reactions(batch: batch).map { .upsert($0) })
            mutationElapsed += mutationStart.duration(to: .now)
            let tableStart = ContinuousClock.now
            update()
            tableElapsed += tableStart.duration(to: .now)
        }
        // Explicitly exercise a repeatable 100-row height workload, including cache hits.
        let before = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
        for row in 1...100 { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        let after = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
        for row in 1...100 { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        #expect(PerformanceTrace.counts?[.heightCalculation] == after)
        #expect(after - before <= 100)
        #expect(timeline.messages.count == 10_000)
        #expect(timeline.revision == 4)
        #expect(timeline.messages.filter { !$0.reactions.isEmpty }.count == 300)
        #expect(PerformanceTrace.counts?[.timelineCommit] == 4)
        #expect(PerformanceTrace.counts?[.tableUpdate] == 4)
        #expect(PerformanceTrace.counts?[.tableReload] == 1)
        let counts = PerformanceTrace.Operation.allCases.map { "\($0.rawValue)=\(PerformanceTrace.counts?[$0, default: 0] ?? 0)" }.joined(separator: " ")
        print("B6_PHASES reactionMutation=\(mutationElapsed) tableUpdates=\(tableElapsed)")
        var usage = rusage()
        let rssResult = getrusage(RUSAGE_SELF, &usage)
        print("B6_TEST_PROCESS peakRSSBytes=\(rssResult == 0 ? String(usage.ru_maxrss) : "unavailable")")
        print("B6_BASELINE messages=10000 batches=3 changes=300 elapsed=\(start.duration(to: .now)) \(counts)")
    }
}
#endif
