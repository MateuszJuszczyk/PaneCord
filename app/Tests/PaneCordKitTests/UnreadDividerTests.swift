import AppKit
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct UnreadDividerTests {
    private func message(_ id: Snowflake, time: Double = 0) -> Message {
        Message(id: id, channelID: 9, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0), content: "row", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + time))
    }

    @Test func dividerSitsOnFirstUnreadMessage() throws {
        let items = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })
        let index = try #require(MessageListPlan.unreadDividerIndex(items: items, lastRead: 2, hasUnread: true))
        #expect(items[index].message?.id == 3)
        // The marker itself is read, so the divider never lands on it.
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 1, hasUnread: true) == 2)
    }

    @Test func dividerFollowsTheMarkerAcrossADayBoundary() throws {
        let items = Timeline.build([message(1), message(2, time: 86_400), message(3, time: 86_460)])
        let index = try #require(MessageListPlan.unreadDividerIndex(items: items, lastRead: 1, hasUnread: true))
        // Day separator, message 1, day separator, message 2, message 3.
        #expect(items[index].message?.id == 2)
    }

    @Test func noDividerWhenChannelIsRead() {
        let items = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 5, hasUnread: false) == nil)
        // A stale unread flag cannot place a divider when nothing is newer than the marker.
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 5, hasUnread: true) == nil)
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: nil, hasUnread: true) == nil)
    }

    @Test func noDividerWhenMarkerIsOutsideTheWindow() {
        let items = Timeline.build((10...20).map { message(Snowflake($0), time: Double($0) * 60) })
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 5, hasUnread: true) == nil)
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 40, hasUnread: true) == nil)
        #expect(MessageListPlan.unreadDividerIndex(items: [], lastRead: 5, hasUnread: true) == nil)
    }

    @Test func noDividerWhenChannelHasNoUnread() {
        let items = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })
        #expect(MessageListPlan.unreadDividerIndex(items: items, lastRead: 2, hasUnread: false) == nil)
    }

    @MainActor @Test func sameRevisionDividerChangeReloadsAffectedRows() throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let items = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })

        let firstDivider = try #require(MessageListPlan.unreadDividerIndex(items: items, lastRead: 2, hasUnread: true))
        controller.update(channelID: 9, items: items, revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 2, hasUnread: true)
        let withDividerHeight = controller.tableView(controller.tableView, heightOfRow: firstDivider)
        let oldCell = try #require(controller.tableView.view(atColumn: 0, row: firstDivider, makeIfNecessary: true) as? HostingCell)
        // `_ConditionalContent`'s static type always names `UnreadDivider`; inspect the active storage branch.
        #expect(String(describing: oldCell.host.rootView).contains(".trueContent("))

        // Move divider on the same revision and context.
        let secondDivider = try #require(MessageListPlan.unreadDividerIndex(items: items, lastRead: 4, hasUnread: true))
        controller.update(channelID: 9, items: items, revision: 1, change: .update,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 4, hasUnread: true)
        let withoutDividerHeight = controller.tableView(controller.tableView, heightOfRow: firstDivider)
        let movedDividerHeight = controller.tableView(controller.tableView, heightOfRow: secondDivider)
        let reloadedFirst = try #require(controller.tableView.view(atColumn: 0, row: firstDivider, makeIfNecessary: true) as? HostingCell)
        let reloadedSecond = try #require(controller.tableView.view(atColumn: 0, row: secondDivider, makeIfNecessary: true) as? HostingCell)

        #expect(withoutDividerHeight < withDividerHeight)
        #expect(movedDividerHeight == withDividerHeight)
        #expect(String(describing: reloadedFirst.host.rootView).contains(".falseContent("))
        #expect(String(describing: reloadedSecond.host.rootView).contains(".trueContent("))
    }

    @MainActor @Test func deletingDividerMessageAtSameIndexReloadsNextUnread() throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let initial = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })
        let dividerIndex = try #require(MessageListPlan.unreadDividerIndex(items: initial, lastRead: 2, hasUnread: true))
        controller.update(channelID: 9, items: initial, revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 2, hasUnread: true)
        let dividerHeight = controller.tableView(controller.tableView, heightOfRow: dividerIndex)

        // Delete message 3 (the divider owner). Message 4 slides into the exact same row index.
        let afterDelete = Timeline.build([1, 2, 4, 5].map { message(Snowflake($0), time: Double($0) * 60) })
        #expect(MessageListPlan.unreadDividerIndex(items: afterDelete, lastRead: 2, hasUnread: true) == dividerIndex)
        controller.update(channelID: 9, items: afterDelete, revision: 2, change: .update,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 2, hasUnread: true)
        let survivorCell = try #require(controller.tableView.view(atColumn: 0, row: dividerIndex, makeIfNecessary: true) as? HostingCell)
        #expect(controller.tableView(controller.tableView, heightOfRow: dividerIndex) == dividerHeight)
        #expect(String(describing: survivorCell.host.rootView).contains(".trueContent("))
    }

    @MainActor @Test func deletingAboveWhileAdvancingLastReadMovesDividerOffOldOwner() throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let initial = Timeline.build((1...5).map { message(Snowflake($0), time: Double($0) * 60) })
        let dividerIndex = try #require(MessageListPlan.unreadDividerIndex(items: initial, lastRead: 2, hasUnread: true))
        controller.update(channelID: 9, items: initial, revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 2, hasUnread: true)
        let dividerHeight = controller.tableView(controller.tableView, heightOfRow: dividerIndex)

        // Delete message 1 above while advancing lastReadID to 3:
        // message 3 shifts up one row and loses the divider; message 4 stays at `dividerIndex` and gains it.
        let afterUpdate = Timeline.build([2, 3, 4, 5].map { message(Snowflake($0), time: Double($0) * 60) })
        #expect(MessageListPlan.unreadDividerIndex(items: afterUpdate, lastRead: 3, hasUnread: true) == dividerIndex)
        let oldOwnerRow = try #require(afterUpdate.firstIndex { $0.message?.id == 3 })
        controller.update(channelID: 9, items: afterUpdate, revision: 2, change: .update,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 3, hasUnread: true)
        let oldOwnerCell = try #require(controller.tableView.view(atColumn: 0, row: oldOwnerRow, makeIfNecessary: true) as? HostingCell)
        let newOwnerCell = try #require(controller.tableView.view(atColumn: 0, row: dividerIndex, makeIfNecessary: true) as? HostingCell)
        #expect(controller.tableView(controller.tableView, heightOfRow: oldOwnerRow) < dividerHeight)
        #expect(controller.tableView(controller.tableView, heightOfRow: dividerIndex) == dividerHeight)
        #expect(String(describing: oldOwnerCell.host.rootView).contains(".falseContent("))
        #expect(String(describing: newOwnerCell.host.rootView).contains(".trueContent("))
    }

    @MainActor @Test func prependWithActiveDividerKeepsDividerOnUnreadMessage() throws {
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let initial = Timeline.build((10...14).map { message(Snowflake($0), time: Double($0) * 60) })
        let initialDivider = try #require(MessageListPlan.unreadDividerIndex(items: initial, lastRead: 11, hasUnread: true))
        let unreadMessageID = initial[initialDivider].id
        controller.update(channelID: 9, items: initial, revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 11, hasUnread: true)
        let dividerHeight = controller.tableView(controller.tableView, heightOfRow: initialDivider)

        // Prepend older messages above the divider.
        let extended = Timeline.build((5...14).map { message(Snowflake($0), time: Double($0) * 60) })
        let newDivider = try #require(MessageListPlan.unreadDividerIndex(items: extended, lastRead: 11, hasUnread: true))
        #expect(extended[newDivider].id == unreadMessageID)
        controller.update(channelID: 9, items: extended, revision: 2, change: .prepend(count: 5),
                          rowContext: context, topInset: 0, bottomInset: 0, lastReadID: 11, hasUnread: true)
        let oldIndexHeight = controller.tableView(controller.tableView, heightOfRow: initialDivider)
        let movedIndexHeight = controller.tableView(controller.tableView, heightOfRow: newDivider)
        #expect(oldIndexHeight < dividerHeight)
        #expect(movedIndexHeight == dividerHeight)
    }
}
