import AppKit
import Foundation
import Testing
@testable import PaneCordKit

private struct BareTimelineService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "a", displayName: "A", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite(.serialized, IsolatedPerformanceTrace()) @MainActor struct MessageRenderWave2Tests {
    private func message(_ id: Snowflake, author: Snowflake = 1, time: Double, content: String = "row") -> Message {
        Message(id: id, channelID: 9, author: User(id: author, username: "u\(author)", displayName: "U\(author)", avatarHue: 0),
                content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000 + time))
    }
    private var context: RowContext { RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]) }

    @Test func liveTailAppendMatchesAFullRebuild() {
        let timeline = ChannelTimeline(channelID: 9, service: BareTimelineService(), messageLimit: 40)
        var expected: [Message] = []
        // Authors alternate in runs, gaps cross the grouping window and midnight.
        for n in 0..<30 {
            let next = message(Snowflake(100 + n), author: Snowflake(1 + (n / 3) % 2),
                               time: Double(n) * (n.isMultiple(of: 7) ? 30_000 : 120))
            expected.append(next)
            if n.isMultiple(of: 4) {
                timeline.apply([.upsert(next)])
            } else {
                timeline.receive(next)
            }
            #expect(timeline.lastChange == .append(fromMe: false))
        }
        #expect(timeline.messages == expected)
        #expect(timeline.items == Timeline.build(expected))
        #expect(timeline.sentCount == expected.count)
        // A batch of several appends at once.
        let batch = (0..<5).map { message(Snowflake(200 + $0), author: 3, time: 900_000 + Double($0) * 10) }
        timeline.apply(batch.map { .upsert($0) })
        expected += batch
        #expect(timeline.items == Timeline.build(expected))
        #expect(timeline.sentCount == 35)
        // An in-place edit after the fast appends still lands on the right row.
        var edited = expected[3]
        edited.content = "edited"
        timeline.receive(edited)
        expected[3] = edited
        #expect(timeline.items == Timeline.build(expected))
        // Past the cap the general reducer evicts, and the count follows.
        let overflow = (0..<10).map { message(Snowflake(300 + $0), time: 1_000_000 + Double($0)) }
        timeline.apply(overflow.map { .upsert($0) })
        #expect(timeline.messages.count == 40)
        #expect(timeline.sentCount == 40)
        #expect(timeline.items == Timeline.build(timeline.messages))
        timeline.apply([.remove(300), .remove(301)])
        #expect(timeline.sentCount == 38)
    }

    @Test func appendPlanMatchesTheGeneralDiff() throws {
        let a = message(1, time: 0), b = message(2, time: 10)
        let cases: [([Message], [Message])] = [
            ([a], [a, b]),
            ([a, b], [a, b, message(3, author: 2, time: 20), message(4, time: 86_400 * 2)]),
            ([a], [a, message(5, time: 100_000)]),
        ]
        for (old, new) in cases {
            let fast = try #require(MessageListPlan.make(old: Timeline.build(old), new: Timeline.build(new), assumeUniqueOld: true))
            let general = try #require(MessageListPlan.make(old: Timeline.build(old), new: Timeline.build(new)))
            #expect(fast == general)
        }
        // The last old row changing alongside the append reloads, like the general diff.
        var editedB = b
        editedB.content = "edited"
        let fast = MessageListPlan.make(old: Timeline.build([a, b]), new: Timeline.build([a, editedB, message(3, time: 20)]), assumeUniqueOld: true)
        #expect(fast?.reloads == IndexSet(integer: 2))
        #expect(fast?.insertions == IndexSet(integer: 3))
    }

    private func loadedController(_ messages: [Message]) -> MessageListController {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        controller.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0)
        for row in 0..<controller.items.count { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        return controller
    }

    @Test func revealingASpoilerRemeasuresOnlyItsRow() async {
        let messages = [message(1, time: 0), message(2, author: 2, time: 10, content: "||secret||"), message(3, time: 20)]
        let controller = loadedController(messages)
        let identity = MessagePresentationIdentity(channelID: 9, messageID: 2)
        controller.actions.spoilers.didRevealMessage = { [weak controller] in controller?.spoilerDidReveal($0) }
        controller.actions.spoilers.reveal(.init(message: identity, content: AnyHashable("secret"), segment: 0))
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        let row = controller.items.firstIndex { $0.message?.id == 2 }
        #expect(controller.lastRemeasuredRows == IndexSet(integer: row!))
    }

    @Test func aColourOnlyContextChangeKeepsEveryHeight() {
        let controller = loadedController((0..<6).map { message(Snowflake(10 + $0), author: Snowflake($0 % 2), time: Double($0) * 10) })
        let before = PerformanceTrace.counts
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = before }
        var recolored = context
        recolored.accent = .custom(0x3366FF)
        recolored.developerMode = true
        controller.update(channelID: 9, items: controller.items, revision: 1, change: .update,
                          rowContext: recolored, topInset: 0, bottomInset: 0)
        for row in 0..<controller.items.count { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        #expect(PerformanceTrace.counts?[.heightCalculation, default: 0] == 0)
        // A layout change still re-measures.
        var compact = recolored
        compact.density = .compact
        controller.update(channelID: 9, items: controller.items, revision: 1, change: .update,
                          rowContext: compact, topInset: 0, bottomInset: 0)
        _ = controller.tableView(controller.tableView, heightOfRow: 1)
        #expect((PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0) > 0)
    }

    @Test func savedHeightsOutliveTheControllerAndClearAllDropsThem() {
        MessageListController.clearSavedHeights()
        let controller = loadedController([message(1, time: 0), message(2, time: 10)])
        controller.persistHeights()
        #expect(MessageListController.savedHeightChannelCount == 1)
        ChatRenderCaches.clearAll()
        #expect(MessageListController.savedHeightChannelCount == 0)
        #expect(EmojiStore.shared.cachedCount == 0)
        #expect(EmojiStore.shared.cachedCost == 0)
    }

    @Test func languageOverrideIsCachedAndInvalidated() {
        let stored = UserDefaults.standard.string(forKey: LocalizedString.languageDefaultsKey)
        LocalizedString.invalidateLanguageCache()
        #expect(LocalizedString.override == LocalizedString.resolveOverride(stored))
        #expect(LocalizedString.resolveOverride(nil) == "en")
        #expect(LocalizedString.resolveOverride("system") == nil)
        #expect(LocalizedString.resolveOverride("pl") == "pl")
        #expect(LocalizedString.resolveOverride("nl") == "en")
    }

    @Test func pollExpiryParsesBothISOForms() {
        #expect(PollExpiry.date(from: "2024-01-01T00:00:00Z") != nil)
        #expect(PollExpiry.date(from: "2024-01-01T00:00:00.123+00:00") != nil)
        #expect(PollExpiry.date(from: "nope") == nil)
    }
}
