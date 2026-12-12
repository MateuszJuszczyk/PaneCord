import AppKit
import Foundation
import Testing
@testable import PaneCordKit

/// N4/N5: dismantling a message list must not let deferred work from the old
/// controller fire afterwards, and spoiler reveal matching must keep its
/// behaviour (reused ids match every row, removed ids match none), with its
/// cost measured at 1k/10k rows. No windows are shown and no
/// AppKit mouse/keyboard events are synthesized; controllers are driven
/// directly.
@Suite(.serialized, IsolatedPerformanceTrace()) @MainActor struct MessageListLifecycleTests {
    private func message(_ id: Snowflake, channel: Snowflake = 9, time: Double = 0, content: String = "row") -> Message {
        Message(id: id, channelID: channel, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000 + time))
    }
    private var context: RowContext { RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]) }

    private func loadedController(_ messages: [Message], channel: Snowflake = 9) -> MessageListController {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        controller.update(channelID: channel, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0)
        for row in 0..<controller.items.count { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        return controller
    }

    /// Runs everything already enqueued on the main queue ahead of this block.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func dismantlePersistsHeightsOnceAndIsIdempotent() {
        MessageListController.clearSavedHeights()
        let messages = [message(1), message(2, time: 10)]
        let controller = loadedController(messages)
        #expect(MessageListController.savedHeightChannelCount == 0)
        #expect(controller.retainedHeightCount == controller.items.count)

        controller.dismantle()
        #expect(controller.isDismantled)
        #expect(MessageListController.savedHeightChannelCount == 1)
        // Dismantling saves heights; it does not throw the measured cache away.
        #expect(controller.retainedHeightCount == controller.items.count)

        // A fresh controller for the same channel reuses the saved heights:
        // asking for every row height calculates none of them.
        let savedCounts = PerformanceTrace.counts
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = savedCounts }
        let restored = MessageListController()
        restored.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        restored.scrollView.tile()
        restored.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload,
                        rowContext: context, topInset: 0, bottomInset: 0)
        for row in 0..<restored.items.count { _ = restored.tableView(restored.tableView, heightOfRow: row) }
        #expect(PerformanceTrace.counts?[.heightCalculation, default: 0] == 0)

        // A second dismantle must not write the heights again: after the shared
        // store is cleared, the stale controller cannot resurrect its snapshot
        // (which would clobber a second window's newer save for this channel).
        MessageListController.clearSavedHeights()
        controller.dismantle()
        #expect(MessageListController.savedHeightChannelCount == 0)

        // Updates after dismantle are ignored entirely.
        controller.update(channelID: 9, items: Timeline.build([message(7, time: 20)]), revision: 2, change: .append(fromMe: true),
                          rowContext: context, topInset: 0, bottomInset: 0)
        #expect(controller.items == Timeline.build(messages))
    }

    @Test func dismantleCancelsPendingVisibilitySpoilerAndHighlightWork() async {
        MessageListController.clearSavedHeights()
        let controller = loadedController([message(1), message(2, time: 10), message(3, time: 20)])
        var visibilityReports = 0
        var nearTopCalls = 0
        controller.onVisibleNewest = { _, _ in visibilityReports += 1 }
        controller.onNearTop = { nearTopCalls += 1 }
        let middle = controller.items.firstIndex { $0.message?.id == 2 }!
        controller.focusMessage(ChannelTimeline.Focus(id: 2, token: UUID()))
        #expect(controller.tableView.selectedRow == middle)
        let selectedBefore = controller.tableView.selectedRow

        // Enqueue the deferred work, then dismantle before the queue drains.
        controller.queueVisibilityReport()
        controller.spoilerDidReveal(MessagePresentationIdentity(channelID: 9, messageID: 2))
        controller.dismantle()
        await drainMainQueue()

        #expect(visibilityReports == 0)
        #expect(nearTopCalls == 0)
        #expect(controller.lastRemeasuredRows.isEmpty)
        #expect(controller.retainedHeightCount == controller.items.count)

        // Stale entry points after dismantle stay no-ops: the highlight task was
        // cancelled (a fresh focus request cannot move the selection), and
        // re-enqueued reports/reveals never run.
        controller.focusMessage(ChannelTimeline.Focus(id: 3, token: UUID()))
        #expect(controller.tableView.selectedRow == selectedBefore)
        controller.queueVisibilityReport()
        controller.spoilerDidReveal(MessagePresentationIdentity(channelID: 9, messageID: 2))
        controller.spoilerDidReveal()
        await drainMainQueue()
        #expect(visibilityReports == 0)
        #expect(controller.lastRemeasuredRows.isEmpty)
        #expect(controller.retainedHeightCount == controller.items.count)

        // Observers are gone: posting the view notifications the controller used
        // to observe must not reach it.
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: controller.scrollView.contentView)
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: controller.scrollView.contentView)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await drainMainQueue()
        #expect(visibilityReports == 0)
        #expect(nearTopCalls == 0)
    }

    @Test func dismantleOfOneControllerDoesNotInterfereWithAnother() async {
        MessageListController.clearSavedHeights()
        let first = loadedController([message(1), message(2, time: 10)], channel: 9)
        let second = loadedController([message(11, channel: 10), message(12, channel: 10, time: 10)], channel: 10)

        first.dismantle()
        #expect(first.isDismantled)
        #expect(!second.isDismantled)

        // The surviving controller still reports visibility and re-measures a
        // revealed spoiler, and still accepts updates.
        var reports = 0
        second.onVisibleNewest = { _, _ in reports += 1 }
        second.queueVisibilityReport()
        await drainMainQueue()
        // At least the report just queued; visibility reports queued during the
        // initial load drain here too.
        #expect(reports >= 1)

        second.spoilerDidReveal(MessagePresentationIdentity(channelID: 10, messageID: 12))
        await drainMainQueue()
        let row = second.items.firstIndex { $0.message?.id == 12 }!
        #expect(second.lastRemeasuredRows == IndexSet(integer: row))

        second.update(channelID: 10, items: Timeline.build([message(11, channel: 10), message(12, channel: 10, time: 10), message(13, channel: 10, time: 20)]),
                      revision: 2, change: .append(fromMe: true), rowContext: context, topInset: 0, bottomInset: 0)
        #expect(second.items.count == 4)
    }

    @Test func pendingWorkDoesNotRetainTheController() async {
        var controller: MessageListController? = loadedController([message(1), message(2, time: 10), message(3, time: 20)])
        weak let weakController = controller
        controller?.actions.spoilers.didRevealMessage = { [weak controller] identity in controller?.spoilerDidReveal(identity) }
        controller?.queueVisibilityReport()
        controller?.spoilerDidReveal(MessagePresentationIdentity(channelID: 9, messageID: 2))
        controller?.focusMessage(ChannelTimeline.Focus(id: 2, token: UUID()))
        // A width change schedules the 140 ms resize settle task.
        controller?.scrollView.frame.size.width = 580
        controller?.scrollView.tile()

        controller = nil
        #expect(weakController == nil)
        await drainMainQueue()
        #expect(weakController == nil)
    }

    @Test func keyboardMenuFollowsSearchTargetAcrossHistoryAndFocusChanges() throws {
        let original = [message(2, time: 20), message(3, time: 30)]
        let controller = loadedController(original)
        controller.focusMessage(ChannelTimeline.Focus(id: 2, token: UUID()))
        let table = controller.tableView
        table.onFocusChange?(true)
        let menu = try #require(controller.selectedActions())
        #expect(menu.message.id == 2)
        #expect(menu.actions === controller.actions)
        table.onFocusChange?(false)
        #expect(controller.selectedActions() == nil)
        let older = [message(1, time: 10)] + original
        controller.update(channelID: 9, items: Timeline.build(older), revision: 2, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0)
        table.onFocusChange?(true)
        #expect(controller.selectedActions()?.message.id == 2)
        table.onNavigate?(.down)
        #expect(controller.selectedActions()?.message.id == 3)
        controller.dismantle()
        #expect(table.onShowActions == nil)
        #expect(controller.selectedActions() == nil)
    }

    @Test func spoilerRowsMatchReusedIdsAndSkipRemovedOnes() {
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let rows: [TimelineItem] = [
            .day(day),
            .message(message(1), groupStart: true),
            .message(message(2, time: 10), groupStart: true),
            .message(message(2, channel: 10, time: 20), groupStart: false),
            .message(message(2, time: 30), groupStart: false),
        ]
        // A reused message id matches every row showing it in that channel.
        #expect(MessageListController.spoilerRows(in: rows, identity: MessagePresentationIdentity(channelID: 9, messageID: 2)) == IndexSet([2, 4]))
        #expect(MessageListController.spoilerRows(in: rows, identity: MessagePresentationIdentity(channelID: 10, messageID: 2)) == IndexSet(integer: 3))
        #expect(MessageListController.spoilerRows(in: rows, identity: MessagePresentationIdentity(channelID: 9, messageID: 1)) == IndexSet(integer: 1))
        // Removed or never-present rows match nothing.
        #expect(MessageListController.spoilerRows(in: rows, identity: MessagePresentationIdentity(channelID: 9, messageID: 999)).isEmpty)
        #expect(MessageListController.spoilerRows(in: [], identity: MessagePresentationIdentity(channelID: 9, messageID: 2)).isEmpty)
    }

    @Test func spoilerRevealAfterItsRowWasRemovedIsANoOp() async {
        MessageListController.clearSavedHeights()
        let controller = loadedController([message(1), message(2, time: 10), message(3, time: 20)])
        controller.spoilerDidReveal(MessagePresentationIdentity(channelID: 9, messageID: 2))
        await drainMainQueue()
        let row = controller.items.firstIndex { $0.message?.id == 2 }!
        #expect(controller.lastRemeasuredRows == IndexSet(integer: row))

        // Remove the message, then reveal the same identity again: the deferred
        // pass runs against the current items, matches nothing, re-measures none.
        controller.update(channelID: 9, items: Timeline.build([message(1), message(3, time: 20)]), revision: 2, change: .update,
                          rowContext: context, topInset: 0, bottomInset: 0)
        controller.spoilerDidReveal(MessagePresentationIdentity(channelID: 9, messageID: 2))
        await drainMainQueue()
        #expect(controller.lastRemeasuredRows == IndexSet(integer: row))
    }

    /// Prints the measured per-match cost of the spoiler scan at 1k and 10k rows
    /// (target at the end, plus a missing identity: both scan the whole list).
    /// Correctness is asserted; the printed timings are the evidence for whether
    /// an index would be justified. To stderr, which the test runner streams.
    @Test func longHistoryRetainsItsAnchorThroughScrollResizePrependAndEdit() throws {
        for count in [1_000, 10_000] {
            var messages = (1...count).map { message(Snowflake($0), time: Double($0) * 60) }
            let controller = loadedController(messages)
            let scroll = controller.scrollView
            let previous = PerformanceTrace.counts
            PerformanceTrace.counts = [:]
            defer {
                PerformanceTrace.counts = previous
                controller.dismantle()
            }
            var samples: [Double] = []
            for frame in 0..<24 {
                let started = ContinuousClock.now
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000 + CGFloat(frame) * 55))
                NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                if frame.isMultiple(of: 4) {
                    scroll.frame.size.width = frame.isMultiple(of: 8) ? 560 : 700
                    scroll.tile()
                }
                scroll.layoutSubtreeIfNeeded()
                let elapsed = started.duration(to: .now).components
                samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            let before = try #require(controller.captureAnchor())
            let measured = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
            let previousRows = (1...20).map { message(Snowflake(count + $0), time: Double($0 - 21) * 60) }
            messages.insert(contentsOf: previousRows, at: 0)
            controller.update(channelID: 9, items: Timeline.build(messages), revision: 2, change: .prepend(count: 20),
                              rowContext: context, topInset: 0, bottomInset: 0)
            let after = try #require(controller.captureAnchor())
            #expect(before.itemID == after.itemID)
            #expect(abs(before.offset - after.offset) < 1)
            messages[messages.count - 1].content = "edited ||hidden||"
            controller.update(channelID: 9, items: Timeline.build(messages), revision: 3, change: .update,
                              rowContext: context, topInset: 0, bottomInset: 0)
            let edited = try #require(controller.captureAnchor())
            #expect(edited.itemID == before.itemID)
            #expect(abs(edited.offset - before.offset) < 1)
            let p95 = samples.sorted()[22]
            FileHandle.standardError.write(Data("HISTORY rows=\(count) scrollResizeP95ms=\(p95) measured=\(measured) drift=\(abs(edited.offset - before.offset))\n".utf8))
        }
    }

    @Test func spoilerMatchingCostAt1000And10000Rows() {
        let author = User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
        func ms(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        for count in [1_000, 10_000] {
            let messages = (1...count).map { index in
                Message(id: Snowflake(index), channelID: 9, author: author, content: "row",
                        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60))
            }
            let items = Timeline.build(messages)
            let identity = MessagePresentationIdentity(channelID: 9, messageID: Snowflake(count))
            let missing = MessagePresentationIdentity(channelID: 9, messageID: Snowflake(count) + 1_000_000)
            let expected = IndexSet(integer: items.count - 1)
            #expect(items.last?.id == .message(Snowflake(count)))
            _ = MessageListController.spoilerRows(in: items, identity: identity)

            let reps = count == 1_000 ? 100 : 20
            var found = 0
            let start = ContinuousClock.now
            for _ in 0..<reps {
                if MessageListController.spoilerRows(in: items, identity: identity) == expected { found += 1 }
            }
            let targetMs = ms(start.duration(to: .now))
            var missed = 0
            let missingStart = ContinuousClock.now
            for _ in 0..<reps {
                if MessageListController.spoilerRows(in: items, identity: missing).isEmpty { missed += 1 }
            }
            let missingMs = ms(missingStart.duration(to: .now))
            FileHandle.standardError.write(Data("SPOILER_MATCH rows=\(items.count) reps=\(reps) targetLastTotalMs=\(String(format: "%.2f", targetMs)) perMatchUs=\(String(format: "%.2f", targetMs * 1000 / Double(reps))) missingTotalMs=\(String(format: "%.2f", missingMs)) perMissingUs=\(String(format: "%.2f", missingMs * 1000 / Double(reps)))\n".utf8))
            #expect(found == reps)
            #expect(missed == reps)
        }
    }
}
