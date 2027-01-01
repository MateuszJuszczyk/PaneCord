import Foundation
import Testing
@testable import PaneCordKit

private func channel(_ id: Snowflake, _ position: Int, _ parent: Snowflake? = nil, kind: ChannelKind = .text) -> Channel {
    Channel(id: id, guildID: 1, name: "c\(id)", kind: kind, parentID: parent, position: position)
}

/// Category 10 holds 11 and 12, category 20 holds 21, and 1 sits above both.
private let layout = [
    channel(1, 0), channel(10, 0, kind: .category), channel(11, 0, 10), channel(12, 1, 10),
    channel(20, 1, kind: .category), channel(21, 0, 20),
]

@Suite struct ChannelReorderTests {
    @Test func movingWithinACategoryRenumbersOnlyWhatChanged() {
        #expect(ChannelReorder.plan(moving: 12, to: .before(11), channels: layout) == [
            ChannelPlacement(id: 12, position: 0), ChannelPlacement(id: 11, position: 1),
        ])
        #expect(ChannelReorder.plan(moving: 11, to: .before(12), channels: layout) == nil)
    }

    @Test func movingAcrossCategoriesNamesTheNewParent() {
        let plan = ChannelReorder.plan(moving: 11, to: .endOf(category: 20), channels: layout)
        #expect(plan?.contains(ChannelPlacement(id: 11, position: 1, changesParent: true, parentID: 20)) == true)
        #expect(plan?.contains(ChannelPlacement(id: 12, position: 0)) == true)
        let out = ChannelReorder.plan(moving: 11, to: .endOf(category: nil), channels: layout)
        #expect(out?.contains(ChannelPlacement(id: 11, position: 1, changesParent: true, parentID: nil)) == true)
    }

    @Test func categoriesMoveAmongCategories() {
        #expect(ChannelReorder.plan(moving: 20, to: .before(10), channels: layout) == [
            ChannelPlacement(id: 20, position: 0), ChannelPlacement(id: 10, position: 1),
        ])
        #expect(ChannelReorder.plan(moving: 99, to: .before(10), channels: layout) == nil)
    }

    @Test func stepsStopAtTheEndsOfTheirContainer() {
        #expect(ChannelReorder.step(11, up: true, channels: layout) == nil)
        #expect(ChannelReorder.step(12, up: false, channels: layout) == nil)
        #expect(ChannelReorder.step(11, up: false, channels: layout) == .endOf(category: 10))
        #expect(ChannelReorder.step(20, up: true, channels: layout) == .before(10))
    }
}

@Suite struct RoleHierarchyTests {
    let standing = GuildStanding(ownerID: 100, highestRole: 5)

    @Test func onlyHigherRolesMayBeModerated() {
        #expect(RoleHierarchy.canModerate(standing: standing, me: 1, target: 2, targetTop: 4))
        #expect(!RoleHierarchy.canModerate(standing: standing, me: 1, target: 2, targetTop: 5))
        #expect(!RoleHierarchy.canModerate(standing: standing, me: 1, target: 100, targetTop: 0))
        #expect(!RoleHierarchy.canModerate(standing: standing, me: 1, target: 1, targetTop: 0))
        #expect(RoleHierarchy.canModerate(standing: standing, me: 100, target: 2, targetTop: 50))
        #expect(RoleHierarchy.canAssign(standing: standing, me: 1, rolePosition: 4))
        #expect(!RoleHierarchy.canAssign(standing: standing, me: 1, rolePosition: 5))
        #expect(RoleHierarchy.canAssign(standing: standing, me: 100, rolePosition: 50))
    }

    @Test func serverMenuSectionsFollowPermissions() {
        func permitted(_ flags: [PermissionFlag]) -> [ServerAdminSection] {
            ServerAdminSection.allCases.filter { $0.isPermitted { flags.contains($0) } }
        }
        #expect(permitted([]) == [.memberOnboarding])
        #expect(permitted([.banMembers]).contains(.bans))
        #expect(permitted([.kickMembers]).contains(.joinRequests))
        #expect(permitted([.createGuildExpressions]).contains(.emoji))
        #expect(!permitted([.manageGuild]).contains(.webhooks))
    }

    @Test func notificationLevelsReplaceOnlyTheirOwnBits() {
        #expect(ThreadNotificationLevel.nothing.applied(to: 0b0011) == 0b1001)
        #expect(ThreadNotificationLevel(flags: 0b0100) == .onlyMentions)
        #expect(ThreadNotificationLevel(flags: 1) == nil)
    }

    @Test func forumReactionFieldReadsIdsAndEmoji() {
        #expect(ForumSettingsDraft.emoji(from: " 123 ") == .custom(123))
        #expect(ForumSettingsDraft.emoji(from: "🔥") == .unicode("🔥"))
        #expect(ForumSettingsDraft.emoji(from: "  ") == nil)
    }
}

@Suite struct SearchDateTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func duringCoversExactlyItsDayAndRoundTrips() throws {
        let query = SearchQuery.parse("during:2026-11-05 hello")
        #expect(query.during == SearchDay(year: 2026, month: 11, day: 5))
        #expect(query.rawValue == "during:2026-11-05 hello")
        let bounds = try query.dateBounds(in: utc)
        #expect(bounds.from == query.during?.start(in: utc))
        #expect(bounds.until == bounds.from?.addingTimeInterval(86_400))
    }

    @Test func choosingADateReplacesWhatItContradicts() throws {
        let day = try #require(SearchDay(year: 2026, month: 3, day: 2))
        let query = SearchQuery.parse("during:2026-11-05 after:2026-01-01 x")
        #expect(query.settingDate(.before(day)).rawValue == "after:2026-01-01 before:2026-03-02 x")
        #expect(query.settingDate(.during(day)).rawValue == "during:2026-03-02 x")
        #expect(query.settingDate(nil).rawValue == "x")
    }
}

@Suite @MainActor struct NavigationAdminModelTests {
    private func bootstrapped(_ service: MockDiscordClient) async -> AppModel {
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        return model
    }

    private func forumGuild(_ model: AppModel) async throws -> Snowflake {
        let forum = try #require(model.channelsByGuild.values.joined().first { $0.kind == .forum })
        await model.select(scope: .guild(forum.guildID))
        return forum.guildID
    }

    @Test func aMoveAppliesAtOnceAndReachesTheService() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let guild = try await forumGuild(model)
        let channels = try #require(model.channelsByGuild[guild])
        let moved = try #require(channels.first { model.canMoveChannel($0.id, up: true, guild: guild) })
        let destination = try #require(ChannelReorder.step(moved.id, up: true, channels: channels))
        let expected = try #require(ChannelReorder.plan(moving: moved.id, to: destination, channels: channels)?.first { $0.id == moved.id })
        let task = model.moveChannel(moved.id, to: destination, guild: guild)
        #expect(model.channelsByGuild[guild]?.first { $0.id == moved.id }?.position == expected.position)
        await task?.value
        #expect(try await service.channels(guild: guild).first { $0.id == moved.id }?.position == expected.position)
    }

    @Test func hiddenAndFavouriteChoicesShapeTheList() async throws {
        let model = await bootstrapped(MockDiscordClient())
        let guild = try await forumGuild(model)
        let listed = model.sidebarSections(guild: guild).flatMap(\.channels)
        let other = try #require(listed.first { $0.id != model.selectedChannelID })
        model.channelList.setRemoved(other.id, guild: guild, true)
        #expect(!model.sidebarSections(guild: guild).flatMap(\.channels).contains { $0.id == other.id })
        model.channelList.showAll(guild: guild)
        #expect(model.sidebarSections(guild: guild).flatMap(\.channels).contains { $0.id == other.id })
        model.channelList.setFavourite(other.id, true)
        #expect(model.favouriteChannels(guild: guild).map(\.id) == [other.id])
        model.channelList.setFavourite(other.id, false)
        #expect(model.favouriteChannels(guild: guild).isEmpty)
    }

    /// The channels of a private category do not reach the account, so all it has is the category.
    @Test func aCategoryWithoutAVisibleChannelIsOnlyForThoseWhoManageChannels() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let guild = try await forumGuild(model)
        let tickets = Channel(id: 880_001, guildID: guild, name: "Tickets", kind: .category, position: 900)
        model.channelsByGuild[guild, default: []].append(tickets)
        func headings(holding flags: PermissionFlag...) async -> [Snowflake] {
            await service.mockSetPermissions(flags, guild: guild)
            await model.refreshMenuState()
            return model.sidebarSections(guild: guild).compactMap(\.category?.id)
        }
        let all = await headings(holding: .manageChannels)
        #expect(all.contains(tickets.id))
        #expect(await headings(holding: .administrator) == all)
        #expect(await headings(holding: .viewChannel) == all.filter { $0 != tickets.id })
        // With a channel in it that only others see, it is not empty but private.
        let secret = Channel(id: 880_003, guildID: guild, name: "staff", kind: .text, parentID: tickets.id, position: 0)
        model.unfilteredChannelsByGuild[guild, default: []].append(secret)
        #expect(await headings(holding: .manageChannels) == all.filter { $0 != tickets.id })
        model.unfilteredChannelsByGuild[guild]?.removeAll { $0.id == secret.id }
        // One channel it sees brings the heading back.
        model.channelsByGuild[guild, default: []].append(Channel(id: 880_002, guildID: guild, name: "ticket-1", kind: .text, parentID: tickets.id, position: 0))
        #expect(await headings(holding: .viewChannel) == all)
    }

    @Test func listChoicesAreKeptPerAccount() throws {
        let name = "NavigationAdminTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = ChannelListPreferences(defaults: defaults)
        first.activate(account: 1)
        first.setFavourite(7, true)
        first.setHidingMuted(true, guild: 2)
        first.activate(account: 3)
        #expect(first.favourites.isEmpty && first.hidingMuted.isEmpty)
        let again = ChannelListPreferences(defaults: defaults)
        again.activate(account: 1)
        #expect(again.favourites == [7] && again.hidingMuted == [2])
    }

    @Test func forumPostModerationUpdatesTheLoadedList() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let guild = try await forumGuild(model)
        let parent = try #require(model.channelsByGuild[guild]?.first { $0.kind == .forum })
        await model.select(channel: parent.id)
        let forum = ForumModel(parent: parent, service: service)
        await forum.load(.active)
        let post = try #require(forum.list.threads.first)

        #expect(await forum.moderate(post, .pin(true), app: model))
        #expect(forum.list.pinnedThreadIDs.contains(post.id))
        #expect(await forum.moderate(post, .lock(true), app: model))
        #expect(forum.list.threads.first { $0.id == post.id }?.threadLocked == true)
        #expect(await forum.moderate(post, .rename("Renamed"), app: model))
        #expect(forum.list.threads.first { $0.id == post.id }?.name == "Renamed")
        #expect(await forum.moderate(post, .close(true), app: model))
        #expect(!forum.list.threads.contains { $0.id == post.id })
    }

    @Test func aLinkOpensAThreadNoListingCarried() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let guild = try await forumGuild(model)
        let parent = try #require(model.channelsByGuild[guild]?.first { $0.kind == .forum })
        let thread = try #require(try await service.activeThreads(guild: guild, parent: parent.id).first)
        #expect(model.guild(owningChannel: thread.id) == nil)
        await model.open(link: .channel(guild: guild, channel: thread.id, message: nil))
        #expect(model.selectedChannelID == thread.id)
        #expect(model.deepLinkError == nil)
        await model.open(link: .channel(guild: guild, channel: 12_345, message: nil))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == thread.id)
    }

    @Test func forumSettingsAreWrittenOnlyAfterTheyWereRead() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let guild = try await forumGuild(model)
        let parent = try #require(model.channelsByGuild[guild]?.first { $0.kind == .forum })
        let draft = ForumSettingsDraft()
        draft.settings.requireTag = true
        #expect(!draft.isDirty)
        await draft.load(channel: parent.id, service: service)
        #expect(!draft.isDirty)
        draft.settings.requireTag = true
        draft.reaction = "🔥"
        #expect(draft.isDirty)
        #expect(await model.saveForumSettings(parent, draft.edited))
        #expect(try await service.forumSettings(channel: parent.id) == draft.edited)
    }

    @Test func searchingDuringADayReturnsOnlyThatDay() async throws {
        let service = MockDiscordClient()
        let model = await bootstrapped(service)
        let channel = try #require(model.channelsByGuild.values.joined().first { $0.kind == .text })
        let newest = try #require(try await service.messages(channel: channel.id, before: nil, limit: 1).last)
        let calendar = Calendar(identifier: .gregorian)
        let day = try #require(SearchDay(newest.timestamp, calendar: calendar))
        let page = try await service.searchMessages(SearchQuery(filters: [.during(day)]), scope: .channel(channel.id))
        #expect(!page.messages.isEmpty)
        #expect(page.messages.allSatisfy { calendar.isDate($0.timestamp, inSameDayAs: newest.timestamp) })
    }
}
