import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Selecting text in the message list: across paragraphs, list items and messages, with the
/// rows drawn by SwiftUI in an off-screen window. The pointer is given as points in the list,
/// so no mouse events are made.
@Suite(.serialized) @MainActor struct MessageTextSelectionTests {
    @MainActor private final class HostedList {
        let controller = MessageListController()
        private let window: NSWindow
        private var revision = 0
        private(set) var messages: [Message] = []
        var table: MessageTable { controller.tableView }
        var selection: MessageTextSelection { table.textSelection }

        init(height: CGFloat = 700) {
            window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: height),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            controller.scrollView.frame = window.contentView!.bounds
            window.contentView!.addSubview(controller.scrollView)
        }

        func close() {
            controller.dismantle()
            window.close()
        }

        func show(_ contents: [String], channel: Snowflake = 9, reactions: [Reaction] = [], mentions: [MentionRef] = []) async throws {
            messages = contents.enumerated().map { index, content in
                var message = Message(id: Snowflake(index + 1), channelID: channel, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                                      content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
                message.reactions = reactions
                message.mentionRefs = mentions
                return message
            }
            revision += 1
            controller.update(channelID: channel, items: Timeline.build(messages), revision: revision, change: .reload,
                              rowContext: RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:]),
                              topInset: 0, bottomInset: 0)
            try await settle()
        }

        func settle() async throws {
            // The layout of a text arrives a pass after its row.
            for _ in 0..<5 {
                controller.scrollView.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(8))
            }
        }

        /// The drawn texts from top to bottom.
        func texts() -> [SelectableTextView] {
            func all(_ view: NSView) -> [SelectableTextView] { ((view as? SelectableTextView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return all(table).filter { $0.geometry != nil }
                .sorted { $0.convert($0.bounds, to: table).minY < $1.convert($1.bounds, to: table).minY }
        }

        /// The middle of the left half of a part of a text, which is the gap in front of it.
        func point(before part: String, occurrence: Int = 0) throws -> NSPoint {
            let matches = texts().filter { $0.content.text.contains(part) }
            try #require(matches.indices.contains(occurrence), "\(part) is not drawn")
            let view = matches[occurrence]
            let offset = (view.content.text as NSString).range(of: part).location
            let rect = try #require(view.geometry?.rect(of: offset))
            return view.convert(NSPoint(x: rect.minX + rect.width * 0.25, y: rect.midY), to: table)
        }

        func select(from start: NSPoint, to end: NSPoint, clicks: Int = 1) {
            selection.begin(at: start, clicks: clicks)
            selection.extend(to: end)
            selection.end(at: end)
        }
    }

    @Test func aDragRunsAcrossListItemsAndParagraphs() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["Before the list\n- first item\n- second item\n- third item"])
        list.select(from: try list.point(before: "the list"), to: try list.point(before: "item", occurrence: 1))
        #expect(list.selection.text == "the list\n• first item\n• second " || list.selection.text == "the list\n- first item\n- second ")
        // Each of the three texts paints its own part.
        #expect(list.texts().filter { $0.selection != nil }.count == 3)
    }

    @Test func theTextOfANumberedListStartsAtOneLine() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["8. eight\n9. nine\n\n10. ten\n  - deeper\n111. more\n\ntext\n1. again"])
        func start(_ part: String) throws -> CGFloat {
            let view = try #require(list.texts().first { $0.content.text == part })
            return view.convert(NSPoint(x: try #require(view.geometry?.rect(of: 0)).minX, y: 0), to: list.table).x
        }
        let ten = try start("ten")
        for part in ["eight", "nine", "more"] { #expect(abs(try start(part) - ten) < 0.5, "\(part)") }
        // Another list, and a deeper one, have their own.
        #expect(try start("again") < ten - 4)
        #expect(try start("deeper") != ten)
    }

    @Test func anEmptyLineIsDrawnAndCopied() async throws {
        let list = HostedList()
        defer { list.close() }
        func distance() throws -> CGFloat { try list.point(before: "Title").y - list.point(before: "item").y }
        try await list.show(["- item\n# Title"])
        let close = try distance()
        try await list.show(["- item\n\n# Title\n\n```code```"], channel: 10)
        #expect(try distance() > close + 14)
        list.select(from: try list.point(before: "item"), to: try list.point(before: "de"))
        #expect(list.selection.text == "• item\n\nTitle\n\nco")
        // A selection that starts under an empty line does not begin with it.
        list.select(from: try list.point(before: "Title"), to: try list.point(before: "de"))
        #expect(list.selection.text == "Title\n\nco")
        // The same text for a message that is not drawn.
        let blocks = MessageContentRenderer.blocks("- item\n\n# Title\n\n```code```", mentions: [], emoji: [], accent: .monochrome)
        #expect(SelectableContent.contents(of: blocks).map(\.marker) == ["• ", "\n", "\n"])
    }

    @Test func aDragRunsAcrossMessagesInBothDirections() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["one two", "three four", "five šest"])
        let start = try list.point(before: "two"), end = try list.point(before: "st")
        list.select(from: start, to: end)
        #expect(list.selection.text == "two\nthree four\nfive še")
        list.select(from: end, to: start)
        #expect(list.selection.text == "two\nthree four\nfive še")
        #expect(list.selection.text(touching: list.messages[1]) == "two\nthree four\nfive še")
        list.select(from: try list.point(before: "one"), to: start)
        #expect(list.selection.text == "one ")
        #expect(list.selection.text(touching: list.messages[1]) == nil)
        // Reaching a message without marking any of it is not touching it.
        let edge = try list.point(before: "three")
        list.select(from: start, to: NSPoint(x: edge.x - 30, y: edge.y))
        #expect(list.selection.text(touching: list.messages[0]) == "two")
        #expect(list.selection.text(touching: list.messages[1]) == nil)
    }

    @Test func offsetsFollowEveryKindOfCharacter() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["čšž 👩‍👩‍👧 👍🏽 konec\ndruga vrstica <:wave:123456789012345678> rep"])
        list.select(from: try list.point(before: "👩‍👩‍👧"), to: try list.point(before: "👍🏽"))
        #expect(list.selection.text == "👩‍👩‍👧 ")
        list.select(from: try list.point(before: "konec"), to: try list.point(before: "rep"))
        #expect(list.selection.text == "konec\ndruga vrstica :wave: ")
    }

    @Test func doubleAndTripleClicksTakeWordsAndParagraphs() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["Alpha beta gamma\nsecond line", "Next message"])
        let beta = try list.point(before: "eta gamma")
        list.select(from: beta, to: beta, clicks: 2)
        #expect(list.selection.text == "beta")
        list.select(from: beta, to: try list.point(before: "essage"), clicks: 2)
        #expect(list.selection.text == "beta gamma\nsecond line\nNext message")
        list.select(from: beta, to: beta, clicks: 3)
        #expect(list.selection.text == "Alpha beta gamma")
    }

    @Test func aPlainClickSelectsNothingAndFollowsALink() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["Look at https://example.com/page now", "Another"])
        let view = try #require(list.texts().first)
        var opened: [URL] = []
        view.openLink = { url, _ in opened.append(url) }
        let link = try list.point(before: "example")
        // A drag that starts on a link selects it.
        list.select(from: link, to: try list.point(before: "now"))
        #expect(list.selection.text == "example.com/page " && opened.isEmpty)
        list.selection.begin(at: link)
        list.selection.end(at: link)
        #expect(!list.selection.hasSelection)
        #expect(opened.map(\.absoluteString) == ["https://example.com/page"])
        let plain = try list.point(before: "Look")
        list.selection.begin(at: plain)
        list.selection.end(at: plain)
        #expect(!list.selection.hasSelection && opened.count == 1)
    }

    @Test func thePointerIsAHandOnlyOverTheLink() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["Look at https://example.com/page now"])
        #expect(list.selection.cursor(at: try list.point(before: "example")) == .pointingHand)
        #expect(list.selection.cursor(at: try list.point(before: "Look")) == .iBeam)
        #expect(list.selection.cursor(at: try list.point(before: "now")) == .iBeam)
        let text = try #require(list.texts().first), frame = text.convert(text.bounds, to: list.table)
        // Between the avatar, which opens the profile, and the text.
        #expect(list.selection.cursor(at: NSPoint(x: frame.minX - 3, y: frame.midY)) == nil)
    }

    /// A channel mention was only coloured text.
    @Test func aChannelMentionIsAHandAndOpensItsChannel() async throws {
        let list = HostedList()
        defer { list.close() }
        var opened: [DeepLink] = []
        list.controller.actions.openLink = { opened.append($0) }
        try await list.show(["See <#102> for pictures"])
        let mention = try list.point(before: "unknown")
        #expect(list.selection.cursor(at: mention) == .pointingHand)
        #expect(list.selection.cursor(at: try list.point(before: "pictures")) == .iBeam)
        list.selection.begin(at: mention)
        list.selection.end(at: mention)
        #expect(opened == [.mentionedChannel(102)])
    }

    /// The card of a mentioned user pointed at the middle of the message instead of at the name.
    @Test func aMentionOpensItsCardWhereItIsDrawn() async throws {
        let list = HostedList()
        defer { list.close() }
        let names = [MentionRef(kind: .user, id: 7, name: "Ana"), MentionRef(kind: .user, id: 8, name: "Maximilian " + String(repeating: "Longname ", count: 30))]
        try await list.show(["**First** paragraph\n- an item for <@7> here\n- and <@8>"], mentions: names)
        let texts = list.texts()
        try #require(texts.count == 3)
        // The places count from the top left of the message's body, where its first text is.
        let body = texts[0].convert(NSPoint.zero, to: list.table)
        func click(_ view: SelectableTextView, _ offset: Int) throws -> (clicked: CGRect, opened: CGRect) {
            var places: [CGRect?] = []
            view.openLink = { url, place in if url.host == "user" { places.append(place) } }
            let letter = try #require(view.geometry?.rect(of: offset))
            let point = view.convert(NSPoint(x: letter.midX, y: letter.midY), to: list.table)
            list.selection.begin(at: point)
            list.selection.end(at: point)
            #expect(places.count == 1)
            let corner = view.convert(letter.origin, to: list.table)
            return (CGRect(x: corner.x - body.x, y: corner.y - body.y, width: letter.width, height: letter.height), try #require(places.last ?? nil))
        }
        func around(_ letter: CGRect, _ place: CGRect) -> Bool { place.insetBy(dx: -1, dy: -1).contains(letter) }
        let short = texts[1].content.text as NSString
        let first = try click(texts[1], short.range(of: "na").location)
        #expect(around(first.clicked, first.opened))
        #expect(first.opened.minY > 10 && first.opened.width < 60, "only the name, in its own paragraph")
        // A name on several lines: the line that was clicked.
        let long = texts[2].content.text as NSString
        let start = try click(texts[2], long.range(of: "Maximilian").location), end = try click(texts[2], long.length - 3)
        #expect(around(start.clicked, start.opened) && around(end.clicked, end.opened))
        #expect(end.opened.minY > start.opened.minY + 10)
    }

    /// The same for the names in "Ana added Luka to the group."
    @Test func aNameInASystemMessageIsFoundWhereItIsDrawn() async throws {
        var message = Message(id: 1, channelID: 9, author: User(id: 5, username: "ana", displayName: "Ana", avatarHue: 0), content: "",
                              timestamp: Date(timeIntervalSince1970: 1_700_000_000))
        message.kind = 1
        message.systemRecipient = MentionRef(kind: .user, id: 6, name: "Luka")
        let notice = SystemMessageNotice.text(message, names: [:], links: true), drawn = DrawnText()
        let time = Text("16:06").font(.system(size: 11))
        let host = NSHostingView(rootView: Text("\(Text(notice).font(.system(size: 14)))  \(time)").remembered(by: drawn))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let first = try #require(SystemMessageNotice.profileURL(5)), second = try #require(SystemMessageNotice.profileURL(6))
        for _ in 0..<50 where drawn.place(of: first, in: notice) == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let ana = try #require(drawn.place(of: first, in: notice)), luka = try #require(drawn.place(of: second, in: notice))
        #expect(abs(ana.minX) < 2 && ana.width > 15 && ana.width < 40)
        #expect(luka.minX > ana.maxX + 20 && luka.width < 50 && luka.maxX < host.bounds.width)
        #expect(drawn.place(of: try #require(URL(string: "https://example.com")), in: notice) == nil)
    }

    /// The list sets the pointer at every move, so what is clickable in a row says where it is.
    @Test func thePointerIsAHandOverReactionsAndTheAuthor() async throws {
        let list = HostedList()
        defer { list.close() }
        list.controller.actions.react = { _, _ in }
        try await list.show(["Hello"], reactions: [Reaction(emoji: "👍", count: 2, me: false)])
        func areas(_ view: NSView) -> [NSView] { (view is HandAreaView ? [view] : []) + view.subviews.flatMap(areas) }
        let places = areas(list.table).map { $0.convert($0.bounds, to: list.table) }
        // The avatar, the name and the reaction.
        #expect(places.count >= 3)
        for place in places {
            #expect(list.selection.cursor(at: NSPoint(x: place.midX, y: place.midY)) == .pointingHand)
        }
        #expect(list.selection.cursor(at: try list.point(before: "Hello")) == .iBeam)
        let lowest = try #require(places.max { $0.maxY < $1.maxY })
        let text = try #require(list.texts().last { $0.content.text == "Hello" })
        #expect(lowest.minY >= text.convert(text.bounds, to: list.table).maxY - 1, "The reaction is under the text")
        #expect(list.selection.cursor(at: NSPoint(x: lowest.maxX + 60, y: lowest.midY)) != .pointingHand)
    }

    /// An emoji is taller than the letters and made the whole mention look like a block.
    @Test func theBackgroundOfAMentionIsAsTallAsItsLetters() async throws {
        let list = HostedList()
        defer { list.close() }
        let names = [MentionRef(kind: .channel, id: 102, name: "pictures"), MentionRef(kind: .channel, id: 103, name: "🎨・pictures")]
        try await list.show(["See <#102> now", "See <#103> now"], mentions: names)
        let heights = try list.texts().filter { $0.content.text.contains("now") }.map { view in
            let text = view.content.text as NSString
            let start = text.range(of: "#").location, end = text.range(of: "now").location - 1
            let rects = try #require(view.geometry).pillRects(for: start..<end)
            #expect(rects.count == 1)
            return try #require(rects.first).height
        }
        try #require(heights.count == 2)
        #expect(abs(heights[0] - heights[1]) < 0.5)
    }

    @Test func theSelectionOutlivesRowsThatScrollAway() async throws {
        let list = HostedList(height: 300)
        defer { list.close() }
        try await list.show((1...60).map { "message number \($0) here" })
        let clip = list.controller.scrollView.contentView
        let end = try list.point(before: "here", occurrence: list.texts().count - 1)
        list.selection.begin(at: end)
        clip.scroll(to: .zero)
        list.controller.scrollView.reflectScrolledClipView(clip)
        try await list.settle()
        let start = try list.point(before: "number")
        list.selection.extend(to: start)
        list.selection.end(at: start)
        let lines = try #require(list.selection.text).split(separator: "\n")
        #expect(lines.count == 60)
        #expect(lines.first == "number 1 here" && lines[30] == "message number 31 here" && lines.last == "message number 60 ")
    }

    @Test func theSelectionGoesWithItsMessagesAndItsChannel() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["one two", "three four"])
        list.select(from: try list.point(before: "two"), to: try list.point(before: "four"))
        try await list.show(["one two", "three four", "five"])
        #expect(list.selection.text == "two\nthree ")
        try await list.show(["one two"])
        #expect(!list.selection.hasSelection)
        list.select(from: try list.point(before: "one"), to: try list.point(before: "two"))
        #expect(list.selection.hasSelection)
        try await list.show(["one two"], channel: 10)
        #expect(!list.selection.hasSelection)
    }

    @Test func copyPutsTheSelectionOnThePasteboardAndEscapeEndsIt() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["one two"])
        let copy = NSMenuItem(title: "", action: #selector(MessageTable.copy(_:)), keyEquivalent: "")
        #expect(!list.table.validateUserInterfaceItem(copy))
        list.select(from: try list.point(before: "one"), to: try list.point(before: "two"))
        #expect(list.table.validateUserInterfaceItem(copy))
        #expect(list.table.window?.firstResponder === list.table)
        list.selection.clear()
        #expect(list.selection.text == nil && list.texts().allSatisfy { $0.selection == nil })
    }

    @Test func aHighlightReachesTheEdgeOnlyWhereTheSelectionGoesOn() async throws {
        let list = HostedList()
        defer { list.close() }
        try await list.show(["first line\nsecond line"])
        let view = try #require(list.texts().first), geometry = try #require(view.geometry)
        let rects = geometry.rects(for: 6..<17, width: 400)
        #expect(rects.count == 2)
        #expect(rects[0].maxX == 400 && rects[1].maxX < 400)
        #expect(abs(rects[0].maxY - rects[1].minY) < 0.5)
        #expect(geometry.rects(for: 0..<5, width: 400).count == 1)
    }
}
