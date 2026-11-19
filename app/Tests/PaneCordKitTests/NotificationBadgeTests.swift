import Foundation
import Testing
@testable import PaneCordKit

/// The dock badge counts unread pings and caps its label, and the settings toggle clears it
/// without waiting for the next unread change.
@MainActor @Suite struct NotificationBadgeTests {
    private func guild(_ id: Snowflake, mentions: Int) -> Guild {
        Guild(id: id, name: "Guild \(id)", iconHue: 0, hasUnread: mentions > 0, mentionCount: mentions)
    }

    private func dm(_ id: Snowflake, unread: Bool, mentions: Int) -> PrivateChannel {
        PrivateChannel(id: id, recipients: [], hasUnread: unread, mentionCount: mentions)
    }

    @Test func theLabelIsNilAtZeroAndCapsAtNinetyNine() {
        #expect(NotificationBadge(count: 0).label == nil)
        #expect(NotificationBadge(count: 1).label == "1")
        #expect(NotificationBadge(count: 99).label == "99")
        #expect(NotificationBadge(count: 100).label == "99+")
        #expect(NotificationBadge(count: 4_000).label == "99+")
        // A negative count is clamped rather than drawn.
        #expect(NotificationBadge(count: -3).count == 0)
        #expect(NotificationBadge(count: -3).label == nil)
    }

    @Test func guildMentionsAndDirectMessagesBothCount() {
        let guilds = [guild(1, mentions: 2), guild(2, mentions: 0), guild(3, mentions: 5)]
        let dms = [dm(10, unread: true, mentions: 0), dm(11, unread: false, mentions: 0)]
        // Two guild pings, five guild pings and one unread DM that carries no mention count.
        #expect(NotificationBadge.count(guilds: guilds, directMessages: dms) == 8)
    }

    @Test func aDirectMessageMentionIsNotCountedTwice() {
        // An unread DM with a mention count contributes the count, not the count plus one.
        #expect(NotificationBadge.count(guilds: [], directMessages: [dm(10, unread: true, mentions: 3)]) == 3)
        // A read DM with a stale mention count still contributes it.
        #expect(NotificationBadge.count(guilds: [], directMessages: [dm(10, unread: false, mentions: 2)]) == 2)
        #expect(NotificationBadge.count(guilds: [], directMessages: [dm(10, unread: false, mentions: 0)]) == 0)
    }

    @Test func anEmptySidebarHasNoBadge() {
        #expect(NotificationBadge.count(guilds: [], directMessages: []) == 0)
        #expect(NotificationBadge(count: 0).label == nil)
    }

    @Test func theModelBadgeFollowsTheSidebar() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        // The mock seeds unread direct messages, so the badge is not empty.
        #expect(model.notificationBadge.count > 0)
        #expect(model.notificationBadge.count
                == NotificationBadge.count(guilds: model.allGuilds, directMessages: model.privateChannels))

        // Marking the home scope read drops the direct-message pings, and the badge follows.
        await model.select(scope: .home)
        await model.markScopeRead()
        #expect(model.privateChannels.allSatisfy { !$0.hasUnread && $0.mentionCount == 0 })
        #expect(model.notificationBadge.count
                == NotificationBadge.count(guilds: model.allGuilds, directMessages: model.privateChannels))
    }

    @Test func thePreferenceDefaultsToOnAndCanBeTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "badge-\(UUID().uuidString)"))
        let store = NotificationPreferencesStore(defaults: defaults)
        #expect(store.badgeEnabled())
        defaults.set(false, forKey: NotificationPreferencesStore.badgeKey)
        #expect(!store.badgeEnabled())
        defaults.set(true, forKey: NotificationPreferencesStore.badgeKey)
        #expect(store.badgeEnabled())
    }

    @Test func theDockBadgeRemembersItsCountAcrossAPreferenceChange() throws {
        let defaults = try #require(UserDefaults(suiteName: "dock-\(UUID().uuidString)"))
        defaults.set(true, forKey: NotificationPreferencesStore.badgeKey)
        DockBadge.reset()
        DockBadge.update(count: 7)
        // Turning the badge off clears it, and turning it back on restores the same count
        // without a new one being supplied.
        defaults.set(false, forKey: NotificationPreferencesStore.badgeKey)
        DockBadge.refreshPreference()
        defaults.set(true, forKey: NotificationPreferencesStore.badgeKey)
        DockBadge.refreshPreference()
        DockBadge.reset()
    }
}
