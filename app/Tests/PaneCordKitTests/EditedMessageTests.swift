import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor struct EditedMessageTests {
    private static let author = User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
    private static let context = RowContext(density: .cozy, accent: .custom(0x00FF00), meID: 1, roleColors: [:], displayNames: [:])
    private static func message(_ id: Int) -> Message {
        Message(id: Snowflake(id), channelID: 9, author: author, content: "row \(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id) * 600))
    }

    @Test func theEditedMessageStaysInViewUntilTheReaderScrolls() throws {
        let controller = MessageListController()
        defer { controller.dismantle() }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let list = controller.scrollView
        list.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView?.addSubview(list)
        var messages = (1...80).map(Self.message), revision = 0
        func update(composer: CGFloat) {
            revision += 1
            controller.update(channelID: 9, items: Timeline.build(messages), revision: revision, change: .reload, rowContext: Self.context, topInset: 0, bottomInset: composer)
        }
        func isInView(_ id: Snowflake, composer: CGFloat) throws -> Bool {
            let row = try #require(controller.items.firstIndex { if case .message(let message, _) = $0 { message.id == id } else { false } })
            let rect = controller.tableView.rect(ofRow: row), seen = list.contentView.bounds
            return rect.minY >= seen.minY - 1 && rect.maxY <= seen.maxY - composer + 1
        }
        update(composer: 84)
        controller.revealEdited(nil, request: 0)
        #expect(try !isInView(40, composer: 84))

        controller.revealEdited(40, request: 1)
        #expect(try isInView(40, composer: 84))
        // The composer grows, and somebody writes.
        messages.append(Self.message(81))
        update(composer: 160)
        controller.revealEdited(40, request: 1)
        #expect(try isInView(40, composer: 160))

        // Scrolling away is respected, until the message is asked for again.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
        controller.scrollToBottom(animated: false)
        controller.revealEdited(40, request: 1)
        #expect(try !isInView(40, composer: 160))
        controller.revealEdited(40, request: 2)
        #expect(try isInView(40, composer: 160))
    }

    @Test func onlyTheEditedRowIsMarked() throws {
        let editing = EditComposerState(), actions = RowActions()
        editing.switchChannel(9)
        actions.editing = editing
        func left(_ id: Int) throws -> NSColor {
            let row = MessageRowView(item: .message(Self.message(id), groupStart: false), context: Self.context, actions: actions)
            let host = NSHostingView(rootView: row.frame(width: 300).background(.white).environment(\.colorScheme, .light))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            return try #require(picture.colorAt(x: 2, y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        let plain = try left(1)
        #expect(plain.redComponent > 0.95)
        editing.select(Self.message(1), channelID: 9)
        #expect(editing.reveals == 1)
        #expect(try left(1).redComponent < 0.5)
        #expect(try left(2).redComponent > 0.95)
        editing.cancel()
        #expect(try left(1) == plain)
    }
}
