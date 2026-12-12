import AppKit
import Testing
@testable import PaneCordKit

@Suite(.serialized, IsolatedPerformanceTrace()) @MainActor struct MessageListTests {
    private func message(_ id: Snowflake, time: Double = 0) -> Message {
        Message(id: id, channelID: 9, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0), content: "row", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + time))
    }
    private var context: RowContext { RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]) }

    @Test func deleteKeyOpensTheExistingActionForTheSelectedMessage() throws {
        let controller = MessageListController()
        var row = context
        row.meID = 1
        let own = message(7)
        var incoming = message(8)
        incoming.author = User(id: 2, username: "other", displayName: "Other", avatarHue: 0)
        controller.update(channelID: 9, items: [.message(own, groupStart: true), .message(incoming, groupStart: true)],
                          revision: 1, change: .reload, rowContext: row, topInset: 0, bottomInset: 0)
        var requests: [Snowflake] = []
        controller.actions.delete = { requests.append($0.id) }
        let table = controller.tableView
        table.onFocusChange?(true)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: 0, context: nil,
                                                characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
                                                isARepeat: false, keyCode: 51))
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.keyDown(with: key)
        table.selectRowIndexes([1], byExtendingSelection: false)
        table.keyDown(with: key)
        #expect(requests == [7])
    }

    @Test func planGroupingAndFallbacks() throws {
        let a = message(1), b = message(2, time: 10)
        let old = Timeline.build([b]), new = Timeline.build([a, b])
        let prepend = try #require(MessageListPlan.make(old: old, new: new))
        #expect(prepend.insertions == IndexSet(integer: 1))
        #expect(prepend.reloads == IndexSet(integer: 2))
        let delete = try #require(MessageListPlan.make(old: new, new: old))
        #expect(delete.removals == IndexSet(integer: 1))
        #expect(delete.reloads == IndexSet(integer: 1))
        #expect(MessageListPlan.make(old: new, new: [new[0], new[2], new[1]]) == nil)
        #expect(MessageListPlan.make(old: old, new: old + old) == nil)
        var reacted = b
        reacted.reactions = [Reaction(emoji: "👍", count: 1, me: false)]
        #expect(MessageListPlan.make(old: new, new: Timeline.build([a, reacted]))?.reloads == IndexSet(integer: 2))
        var changedAuthor = a
        changedAuthor.author = User(id: 8, username: "other", displayName: "Other", avatarHue: 0)
        #expect(MessageListPlan.make(old: new, new: Timeline.build([changedAuthor, b]))?.reloads == IndexSet(integersIn: 1...2))
        let nextDay = Timeline.build([a, message(3, time: 86_400)])
        #expect(MessageListPlan.make(old: Timeline.build([a]), new: nextDay)?.insertions.count == 2)
    }

    @Test func aShortConversationSitsAtTheBottom() throws {
        let controller = MessageListController()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = controller.scrollView
        defer { window.contentView = nil }
        controller.scrollView.tile()
        func gap() -> CGFloat {
            controller.scrollView.layoutSubtreeIfNeeded()
            let table = controller.tableView
            // Space between the newest row and the composer's inset.
            return controller.scrollView.contentView.bounds.maxY - 60 - table.rect(ofRow: table.numberOfRows - 1).maxY
        }
        controller.update(channelID: 9, items: Timeline.build([message(1)]), revision: 1, change: .reload,
                          rowContext: context, topInset: 40, bottomInset: 60)
        #expect(abs(gap()) < 1)
        controller.update(channelID: 9, items: Timeline.build([message(1), message(2, time: 10)]), revision: 2,
                          change: .append(fromMe: true), rowContext: context, topInset: 40, bottomInset: 60)
        window.setContentSize(NSSize(width: 700, height: 620))
        #expect(abs(gap()) < 1)
        // Nothing to scroll to either: the list stays put.
        let clip = controller.scrollView.contentView
        for offset in [-200.0, 200.0] {
            let moved = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: offset))
            #expect(abs(moved.minY - clip.bounds.minY) < 1)
        }
    }

    @Test func controllerStructuralChangesAndHeightRetention() async throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        var revision = 0
        func update(_ rows: [TimelineItem], _ change: TimelineChange = .update, channel: Snowflake = 9) {
            revision += 1
            controller.update(channelID: channel, items: rows, revision: revision, change: change, rowContext: context, topInset: 0, bottomInset: 0)
            #expect(controller.tableView.numberOfRows == rows.count)
            #expect(controller.items == rows)
        }
        var rows = Timeline.build([message(2, time: 10)])
        update(rows)
        let fullBefore = PerformanceTrace.counts
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = fullBefore }
        rows = Timeline.build([message(1), message(2, time: 10)])
        update(rows, .prepend(count: 1))
        var pending = message(3, time: 86_400)
        pending.nonce = "synthetic-nonce"
        pending.delivery = .sending
        rows = Timeline.build([message(2, time: 10), pending])
        update(rows, .append(fromMe: false))
        // Pending identity replaced by server echo, with stable surviving order.
        var echo = message(4, time: 86_400)
        echo.nonce = pending.nonce
        rows = Timeline.build([message(2, time: 10), echo])
        update(rows)
        for count in 1...1000 {
            var edited = message(2, time: 10)
            edited.content = "revision \(count)"
            rows = Timeline.build([edited])
            update(rows)
            _ = controller.tableView(controller.tableView, heightOfRow: 1)
            #expect(controller.retainedHeightCount <= rows.count)
            if count.isMultiple(of: 25) { await Task.yield() }
        }
        #expect(PerformanceTrace.counts?[.tableReload, default: 0] == 0)
        #expect(PerformanceTrace.counts?[.tableDiff] == 1003)
        #expect(PerformanceTrace.counts?[.rowInsertion] == 3)
        #expect(PerformanceTrace.counts?[.rowRemoval] == 3)
        #expect((PerformanceTrace.counts?[.rowReload, default: 0] ?? 0) >= 1000)
        let beforeResize = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
        controller.scrollView.frame.size.width = 400
        controller.scrollView.tile()
        _ = controller.tableView(controller.tableView, heightOfRow: 1)
        #expect((PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0) > beforeResize)
        #expect(controller.retainedHeightCount <= rows.count)
        update(rows, .reload)
        update(rows, channel: 10)
        #expect(PerformanceTrace.counts?[.tableReload] == 2)
        update(rows + rows)
        #expect(PerformanceTrace.counts?[.tableReload] == 3)
        let ordered = Timeline.build([message(1), message(2, time: 10)])
        update(ordered)
        update([ordered[0], ordered[2], ordered[1]])
        #expect(PerformanceTrace.counts?[.tableReload] == 5)
    }
    @Test func controllerPreservesPrependAndDeleteAnchor() throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        controller.scrollView.tile()
        var messages = (10...80).map { message(Snowflake($0), time: Double($0) * 60) }
        var revision = 0
        func update(_ change: TimelineChange) {
            revision += 1
            controller.update(channelID: 9, items: Timeline.build(messages), revision: revision, change: change, rowContext: context, topInset: 20, bottomInset: 15)
        }
        update(.reload)
        #expect(controller.isAtBottom)
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 600))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: controller.scrollView.contentView)
        let anchor = try #require(controller.captureAnchor())
        messages.insert(contentsOf: (1...9).map { message(Snowflake($0), time: Double($0) * 60) }, at: 0)
        update(.prepend(count: 9))
        let after = try #require(controller.captureAnchor())
        #expect(after.itemID == anchor.itemID)
        #expect(abs(after.offset - anchor.offset) < 1)
        messages.removeFirst()
        update(.update)
        let deleted = try #require(controller.captureAnchor())
        #expect(deleted.itemID == anchor.itemID)
        #expect(abs(deleted.offset - anchor.offset) < 1)
        controller.scrollToBottom(animated: false)
        messages.append(message(81, time: 81 * 60))
        update(.append(fromMe: false))
        // Animated append records pin intent synchronously; completion is visual/manual.
        #expect(controller.pinnedToBottom)
        update(.update)
        #expect(controller.isAtBottom)
    }

    @Test func contextAndSpoilerRemeasure() async {
        let controller = MessageListController()
        let rows = Timeline.build([message(1)])
        var rowContext = context
        func update() {
            controller.update(channelID: 9, items: rows, revision: 1, change: .update, rowContext: rowContext, topInset: 0, bottomInset: 0)
        }
        update()
        _ = controller.tableView(controller.tableView, heightOfRow: 1)
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = nil }
        rowContext.displayNames[1] = "Updated synthetic profile"
        update()
        _ = controller.tableView(controller.tableView, heightOfRow: 1)
        #expect((PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0) > 0)
        controller.spoilerDidReveal()
        // Drain the explicitly deferred remeasure without a timer or a window. The deferred
        // block runs on the main queue outside this test's task, so its height computations
        // are not counted by this test's recorder; `lastRemeasuredRows` is the direct evidence.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(controller.lastRemeasuredRows == IndexSet(0..<rows.count))
        _ = controller.tableView(controller.tableView, heightOfRow: 1)
        #expect(controller.pinnedToBottom)
        #expect(controller.retainedHeightCount <= rows.count)
    }

    @Test func widthResizeWithoutWindowLiveResizeOnlyRemeasuresVisibleRows() {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
        controller.scrollView.tile()
        let messages = (1...120).map { message(Snowflake($0), time: Double($0) * 60) }
        controller.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        for row in 0..<controller.items.count { _ = controller.tableView(controller.tableView, heightOfRow: row) }
        let fullBefore = PerformanceTrace.counts
        PerformanceTrace.counts = [:]
        defer { PerformanceTrace.counts = fullBefore }
        // Simulates dragging a sidebar/panel divider (`inLiveResize` stays false).
        controller.scrollView.frame.size.width = 580
        controller.scrollView.tile()
        let visibleCount = controller.tableView.rows(in: controller.scrollView.contentView.bounds).length
        let measured = PerformanceTrace.counts?[.heightCalculation, default: 0] ?? 0
        #expect(measured > 0)
        #expect(measured <= visibleCount + 5)
    }

    @Test func multilineChannelTopicCollapsesToSingleTitlebarLine() {
        let topic = "Support us on Patreon\n\n**For sponsoring questions please DM Marsup!**\nThis server is awesome"
        let collapsed = RootView.singleLineSubtitle(topic)
        #expect(collapsed == "Support us on Patreon · **For sponsoring questions please DM Marsup!** · This server is awesome")
        #expect(collapsed?.contains("\n") == false)
        #expect(RootView.singleLineSubtitle("  \n \t \n ") == nil)
        #expect(RootView.singleLineSubtitle(nil) == nil)
    }

}
