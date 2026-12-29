import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// The action bar of the message under the pointer. The pointer is given as a point in the list,
/// so no mouse events are made.
@Suite(.serialized) @MainActor struct MessageHoverBarTests {
    @MainActor private final class HostedList {
        let controller = MessageListController()
        private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        private(set) var messages: [Message] = []
        private var revision = 0
        private var point: NSPoint?

        init() {
            window.isReleasedWhenClosed = false
            controller.scrollView.frame = window.contentView!.bounds
            window.contentView!.addSubview(controller.scrollView)
            controller.pointer = { [weak self] in self?.point }
        }
        func close() { controller.dismantle(); window.close() }

        func show(_ ids: ClosedRange<Int>, without removed: Set<Int> = []) {
            messages = ids.filter { !removed.contains($0) }.map { id in
                Message(id: Snowflake(id), channelID: 9, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                        content: "row", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
            }
            revision += 1
            controller.update(channelID: 9, items: Timeline.build(messages), revision: revision, change: .reload,
                              rowContext: RowContext(density: .compact, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:]),
                              topInset: 0, bottomInset: 0)
            controller.scrollView.layoutSubtreeIfNeeded()
        }

        var bar: NSView? {
            controller.scrollView.subviews.first { $0 !== controller.scrollView.contentView && $0 is NSHostingView<AnyView> && !$0.isHidden }
        }
        /// Where the message's row is, in the scroll view.
        func rect(of id: Int) throws -> NSRect {
            let row = try #require(Timeline.build(messages).firstIndex { $0.id == .message(Snowflake(id)) })
            return controller.scrollView.convert(controller.tableView.rect(ofRow: row), from: controller.tableView)
        }
        func move(to point: NSPoint?) {
            self.point = point
            controller.updateHover()
        }
        func move(to id: Int) throws {
            let rect = try rect(of: id)
            move(to: NSPoint(x: rect.minX + 100, y: rect.midY))
        }
        /// Whether the bar stands on the message's top edge.
        func barIsOn(_ id: Int) throws -> Bool {
            guard let bar else { return false }
            let rect = try rect(of: id)
            return abs(bar.frame.midY - (controller.scrollView.isFlipped ? rect.minY : rect.maxY)) <= 1.5
        }
    }

    /// It must not be clipped by its row: it floats above the list, straddling the row's top edge.
    @Test func itFloatsAboveTheRowInsteadOfInsideIt() throws {
        let list = HostedList()
        defer { list.close() }
        list.show(1...6)
        try list.move(to: 5)
        let bar = try #require(list.bar), row = try list.rect(of: 5)
        #expect(!bar.isDescendant(of: list.controller.tableView))
        #expect(try list.barIsOn(5))
        #expect(bar.frame.height > 20 && bar.frame.maxX <= row.maxX)
        list.move(to: nil)
        #expect(list.bar == nil)
    }

    /// The bar lies half over the row above. Leaving it there used to show nothing, because the
    /// pointer had been in that row all along and never entered it again.
    @Test func leavingTheBarUpwardsShowsTheBarOfTheRowAbove() throws {
        let list = HostedList()
        defer { list.close() }
        list.show(1...6)
        try list.move(to: 5)
        let bar = try #require(list.bar).frame
        // On its upper half it still belongs to the message below.
        let upper = list.controller.scrollView.isFlipped ? bar.minY + 3 : bar.maxY - 3
        list.move(to: NSPoint(x: bar.midX, y: upper))
        #expect(try list.barIsOn(5))
        // Beside it, in the same row.
        list.move(to: NSPoint(x: bar.minX - 20, y: upper))
        #expect(try list.barIsOn(4))
    }

    /// Deleting a message from its bar took the bar away under the pointer. The list went on
    /// believing that the pointer was on a bar, and never showed one again.
    @Test func itComesBackAfterItsMessageIsGone() throws {
        let list = HostedList()
        defer { list.close() }
        list.show(1...6)
        try list.move(to: 5)
        let bar = try #require(list.bar).frame
        list.move(to: NSPoint(x: bar.midX, y: bar.midY))
        list.show(1...6, without: [5])
        list.move(to: nil)
        #expect(list.bar == nil)
        try list.move(to: 3)
        #expect(try list.barIsOn(3))
    }

    @Test func itFollowsRowsThatMoveUnderARestingPointer() async throws {
        let list = HostedList()
        defer { list.close() }
        list.show(1...60)
        let clip = list.controller.scrollView.contentView
        try list.move(to: 58)
        #expect(try list.barIsOn(58))
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 200))
        list.controller.scrollView.reflectScrolledClipView(clip)
        let limit = ContinuousClock.now + .seconds(5)
        while try list.barIsOn(58) || list.bar == nil, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        #expect(list.bar != nil)
        #expect(try !list.barIsOn(58))
    }
}
