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
}
