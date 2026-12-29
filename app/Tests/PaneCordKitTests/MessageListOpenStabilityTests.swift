import AppKit
import Foundation
import Testing
@testable import PaneCordKit

/// Opening a channel with many new messages: a cached page is on screen, live messages arrive
/// while history loads, then the fresh page replaces it. Each test hosts the real list in an
/// off-screen window and records where a row is actually drawn (the layer AppKit animates, not
/// only the table's final geometry) until the list has settled.
@Suite(.serialized, IsolatedPerformanceTrace()) @MainActor struct MessageListOpenStabilityTests {
    private static let old = (1...50).map { message($0) }
    private static let fresh = (300...349).map { message($0) }

    private static func message(_ id: Int, content: String? = nil) -> Message {
        Message(id: Snowflake(id), channelID: 9,
                author: User(id: Snowflake(id % 3 + 1), username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                content: content ?? String(repeating: "row \(id) ", count: 1 + (id * 7) % 23),
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id) * 60))
    }
    private func message(_ id: Int) -> Message { Self.message(id) }

    /// What the timeline publishes to the list after one change.
    @MainActor private struct TimelineState {
        let items: [TimelineItem], revision: Int, change: TimelineChange, appendBase: Int?
        init(_ timeline: ChannelTimeline) {
            items = timeline.items; revision = timeline.revision
            change = timeline.lastChange; appendBase = timeline.tailAppendBase
        }
    }

    @MainActor private final class HostedList {
        let controller = MessageListController()
        private let window: NSWindow
        private var revision = 0
        private let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        var clip: NSClipView { controller.scrollView.contentView }

        init() {
            window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
            root.wantsLayer = true
            window.contentView = root
            controller.scrollView.frame = root.bounds
            root.addSubview(controller.scrollView)
        }

        func close() {
            controller.dismantle()
            window.close()
        }

        func show(_ messages: [Message], _ change: TimelineChange, lastRead: Snowflake? = nil) {
            revision += 1
            controller.update(channelID: 9, items: Timeline.build(messages), revision: revision, change: change,
                              rowContext: context, topInset: 0, bottomInset: 84, lastReadID: lastRead, hasUnread: lastRead != nil)
        }

        func show(_ state: TimelineState, lastRead: Snowflake? = nil) {
            controller.update(channelID: 9, items: state.items, revision: state.revision, change: state.change,
                              appendBase: state.appendBase, rowContext: context, topInset: 0, bottomInset: 84,
                              lastReadID: lastRead, hasUnread: lastRead != nil)
        }

        /// Scrolls the way a reader does, outside any update.
        func scrollUp(_ distance: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - distance))
            controller.scrollView.reflectScrolledClipView(clip)
        }

        /// What `NSScrollView` does for a wheel or trackpad step. A real `scrollWheel` event would
        /// start AppKit's event thread, which announces every later event by stopping the main run
        /// loop. Without an app event loop that ends the test process and skips the other tests.
        func wheelUp() {
            scrollUp(60)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: controller.scrollView)
        }

        func spin(_ seconds: Double = 0.004) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(seconds))
        }

        /// Runs until the slide to the bottom is visibly under way (at once with reduced motion).
        func waitForSlide() {
            let start = clip.bounds.minY
            let limit = Date().addingTimeInterval(0.2)
            while clip.bounds.minY < start + 5, Date() < limit { spin() }
        }

        /// Distance from the top of the viewport to the bottom edge of a row, where it is drawn.
        func position(of id: Snowflake) -> CGFloat {
            guard let row = controller.items.firstIndex(where: { $0.message?.id == id }) else { return .nan }
            let table = controller.tableView
            guard let view = table.rowView(atRow: row, makeIfNecessary: false) else {
                return table.rect(ofRow: row).maxY - clip.bounds.minY
            }
            let drawn = view.layer?.presentation()?.frame ?? view.frame
            return drawn.maxY - (clip.layer?.presentation()?.bounds ?? clip.bounds).minY
        }

        /// Every distinct position of the row over the next `seconds`, longer than any animation.
        func positions(of id: Snowflake, for seconds: Double = 0.35) -> [CGFloat] {
            // The first turns commit the update; nothing before that has reached the screen.
            spin(); spin()
            var seen: [CGFloat] = []
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let now = position(of: id)
                if seen.last != now { seen.append(now) }
                spin()
            }
            return seen
        }
    }

    /// Where the newest row rests: just above the composer.
    private let resting: CGFloat = 516

    private func expectStill(_ positions: [CGFloat], at expected: CGFloat, _ comment: Comment? = nil,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!positions.isEmpty && positions.allSatisfy { abs($0 - expected) < 1 },
                "\(comment?.rawValue ?? "") moved through \(positions.prefix(12))", sourceLocation: sourceLocation)
    }

    // MARK: A scroll that lands while a new message slides in

    @Test(arguments: [false, true]) func pageThatLandsDuringASlideShowsTheNewestMessage(overlapping: Bool) {
        let list = HostedList(); defer { list.close() }
        let cached = overlapping ? (270...319).map { message($0) } : Self.old
        list.show(cached, .reload)
        list.show(cached + [message(350)], .append(fromMe: false))
        list.waitForSlide()
        list.show(Self.fresh + [message(350)], .reload)
        expectStill(list.positions(of: 350), at: resting)
        #expect(list.controller.pinnedToBottom)
    }

    @Test func olderPageThatLandsDuringASlideKeepsTheNewestMessage() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.show(Self.fresh + [message(350)], .append(fromMe: false))
        list.waitForSlide()
        list.show((250...350).map { message($0) }, .prepend(count: 50))
        expectStill(list.positions(of: 350), at: resting)
        #expect(list.controller.pinnedToBottom)
    }

    @Test func resizeDuringASlideStaysAtTheBottom() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.show(Self.fresh + [message(350)], .append(fromMe: false))
        list.waitForSlide()
        list.controller.scrollView.frame.size.height = 540
        expectStill(list.positions(of: 350), at: resting - 60)
        #expect(list.controller.pinnedToBottom)
    }

    @Test func jumpDuringASlideStaysOnItsTarget() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.show(Self.fresh + [message(350)], .append(fromMe: false))
        list.waitForSlide()
        list.controller.focusMessage(ChannelTimeline.Focus(id: 310, token: UUID()))
        let landed = list.position(of: 310)
        expectStill(list.positions(of: 310), at: landed)
        #expect(!list.controller.pinnedToBottom)
    }

    @Test func readerCanScrollUpDuringASlide() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.show(Self.fresh + [message(350)], .append(fromMe: false))
        list.waitForSlide()
        var origins = [list.clip.bounds.minY]
        for _ in 0..<5 {
            list.wheelUp()
            for _ in 0..<4 { list.spin(); origins.append(list.clip.bounds.minY) }
        }
        #expect(zip(origins, origins.dropFirst()).allSatisfy { $1 <= $0 }, "\(origins)")
        #expect(!list.controller.pinnedToBottom)
        // The next live message leaves them there.
        let before = list.position(of: 340)
        list.show(Self.fresh + [message(350), message(351)], .append(fromMe: false))
        expectStill(list.positions(of: 340), at: before)
    }

    // MARK: Updates SwiftUI delivers together

    @Test func pageAndLiveMessageInOneUpdateDoNotSweepThroughHistory() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.old, .reload)
        _ = list.positions(of: 50, for: 0.05)
        list.show((250...350).map { message($0) }, .append(fromMe: false))
        expectStill(list.positions(of: 350), at: resting)
    }

    @Test func olderPageAndLiveMessageInOneUpdateStayAtTheBottom() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.show((250...350).map { message($0) }, .prepend(count: 50))
        expectStill(list.positions(of: 350), at: resting)
        #expect(list.controller.pinnedToBottom)
    }

    // MARK: Row heights that change

    @Test func unreadDividerDoesNotBounceTheNewestMessage() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        _ = list.positions(of: 349, for: 0.05)
        list.show(Self.fresh, .update, lastRead: 345)
        #expect(list.controller.dividerIndex != nil)
        expectStill(list.positions(of: 349), at: resting, "appears")
        list.show(Self.fresh, .update)
        #expect(list.controller.dividerIndex == nil)
        expectStill(list.positions(of: 349), at: resting, "acknowledged")
    }

    @Test func rowThatGrowsLateDoesNotBounceTheRowsBelow() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        _ = list.positions(of: 349, for: 0.05)
        var grown = Self.fresh
        grown[47].content = String(repeating: "long text ", count: 90)
        list.show(grown, .update)
        expectStill(list.positions(of: 349), at: resting, "pinned")

        list.scrollUp(600)
        #expect(!list.controller.pinnedToBottom)
        _ = list.positions(of: 335, for: 0.05)
        let before = list.position(of: 335)
        grown[5].content = String(repeating: "long text ", count: 90)
        list.show(grown, .update)
        expectStill(list.positions(of: 335), at: before, "reading history")
    }

    // MARK: The reader's place

    @Test func windowWithoutAnySharedMessageShowsTheNewest() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.scrollUp(1_500)
        // The same day, so the day separator is the one row both windows have.
        list.show((900...949).map { message($0) }, .update)
        #expect(list.controller.items.first?.id == Timeline.build(Self.fresh).first?.id)
        expectStill(list.positions(of: 949), at: resting)
        #expect(list.controller.pinnedToBottom)
    }

    @Test func olderMessagesOfTheSameDayLeaveTheTopOfTheListInPlace() {
        let list = HostedList(); defer { list.close() }
        list.show(Self.fresh, .reload)
        list.scrollUp(10_000)
        list.clip.scroll(to: .zero)
        let before = list.position(of: 300)
        list.show((250...349).map { message($0) }, .prepend(count: 50))
        expectStill(list.positions(of: 300), at: before)
    }

    // MARK: The whole opening, through the timeline

    private actor GatedHistory: DiscordClientService {
        private let page: [Message]
        private var gate: CheckedContinuation<Void, Never>?
        private var waiting: CheckedContinuation<Void, Never>?
        init(page: [Message]) { self.page = page }
        func waitForRequest() async { if gate == nil { await withCheckedContinuation { waiting = $0 } } }
        func answer() { gate?.resume(); gate = nil }
        func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
            await withCheckedContinuation { gate = $0; waiting?.resume(); waiting = nil }
            return page
        }
        func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] { [] }
        func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { page[0] }
        func currentUser() async throws -> User { page[0].author }
        func guilds() async throws -> [GuildNode] { [] }
        func channels(guild: Snowflake) async throws -> [Channel] { [] }
        func privateChannels() async throws -> [PrivateChannel] { [] }
        func members(guild: Snowflake) async throws -> [Member] { [] }
    }

    // The timeline's states are collected first, so the hosted part runs without suspending and
    // no other test's work lands in the middle of an animation.

    @Test func busyChannelOpensWithoutMovingBackwards() async {
        let service = GatedHistory(page: Self.fresh)
        let timeline = ChannelTimeline(channelID: 9, service: service)
        timeline.seedCachedMessages(Self.old)
        let cached = TimelineState(timeline)
        let load = Task { await timeline.loadInitial() }
        await service.waitForRequest()
        timeline.receive(message(350))
        let live = TimelineState(timeline)
        await service.answer()
        await load.value
        let loaded = TimelineState(timeline)
        #expect(loaded.items.compactMap(\.message?.id) == (300...350).map { Snowflake($0) })

        let list = HostedList(); defer { list.close() }
        list.show(cached, lastRead: 50)
        list.show(live, lastRead: 50)
        list.waitForSlide()
        list.show(loaded, lastRead: 50)
        expectStill(list.positions(of: 350), at: resting, "fresh page")
        list.show(loaded)
        expectStill(list.positions(of: 350), at: resting, "acknowledged")
        #expect(list.controller.pinnedToBottom)
    }

    @Test(arguments: [false, true]) func readerInTheCachedPageKeepsTheirPlaceWhenHistoryArrives(revisit: Bool) async {
        let service = GatedHistory(page: (310...359).map { message($0) })
        let timeline = ChannelTimeline(channelID: 9, service: service)
        timeline.seedCachedMessages(Self.fresh)
        if revisit {
            let first = Task { await timeline.loadInitial() }
            await service.waitForRequest()
            await service.answer()
            await first.value
            timeline.receive(message(360))
        }
        let shown = TimelineState(timeline)
        let load = Task { revisit ? await timeline.refreshLatest(keepingPosition: true) : await timeline.loadInitial() }
        await service.waitForRequest()
        await service.answer()
        await load.value
        let loaded = TimelineState(timeline)
        #expect(loaded.revision > shown.revision)

        let list = HostedList(); defer { list.close() }
        list.show(shown)
        list.scrollUp(600)
        _ = list.positions(of: 335, for: 0.05)
        let before = list.position(of: 335)
        list.show(loaded)
        expectStill(list.positions(of: 335), at: before)
    }
}
