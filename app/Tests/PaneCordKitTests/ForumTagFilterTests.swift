import Testing
@testable import PaneCordKit

@MainActor
struct ForumTagFilterTests {
    private func post(_ id: Snowflake, tags: [Snowflake]) -> Channel {
        Channel(id: id, guildID: 1, name: "post \(id)", kind: .text, parentID: 9, position: 0, appliedTags: tags)
    }

    private func tag(_ id: Snowflake, _ name: String, moderated: Bool = false) -> ForumTag {
        ForumTag(id: id, name: name, moderated: moderated)
    }

    @Test func anEmptySelectionShowsEveryPost() {
        let filter = ForumTagFilter()
        #expect(!filter.isActive)
        #expect(filter.matches(post(1, tags: [])))
        #expect(filter.apply([post(1, tags: []), post(2, tags: [7])]).count == 2)
    }

    @Test func oneTagKeepsOnlyPostsCarryingIt() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        #expect(filter.isActive)
        #expect(filter.matches(post(1, tags: [7])))
        #expect(filter.matches(post(2, tags: [7, 8])))
        #expect(!filter.matches(post(3, tags: [8])))
        #expect(!filter.matches(post(4, tags: [])))
    }

    @Test func twoTagsWidenTheListRatherThanNarrowIt() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        filter.toggle(8)
        #expect(filter.count == 2)
        let kept = filter.apply([post(1, tags: [7]), post(2, tags: [8]), post(3, tags: [9]), post(4, tags: [])])
        #expect(kept.map(\.id) == [1, 2])
    }

    @Test func togglingTwiceClearsTheTag() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        filter.toggle(7)
        #expect(!filter.isActive)
        #expect(filter.selected.isEmpty)
    }

    @Test func clearDropsEverySelection() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        filter.toggle(8)
        filter.clear()
        #expect(!filter.isActive)
    }

    @Test func applyKeepsTheOriginalOrder() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        let kept = filter.apply([post(5, tags: [7]), post(3, tags: [7]), post(9, tags: [7])])
        #expect(kept.map(\.id) == [5, 3, 9])
    }

    @Test func pruneDropsTagsTheForumNoLongerOffers() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        filter.toggle(8)
        filter.prune(available: [tag(8, "help"), tag(9, "showcase")])
        #expect(filter.selected == [8])
    }

    @Test func pruneToNothingShowsEveryPostAgain() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        filter.prune(available: [tag(9, "showcase")])
        #expect(!filter.isActive)
        #expect(filter.apply([post(1, tags: []), post(2, tags: [9])]).count == 2)
    }

    @Test func pruneWithNoSelectionIsANoOp() {
        var filter = ForumTagFilter()
        filter.prune(available: [])
        #expect(!filter.isActive)
    }

    @Test func aPostWithRepeatedTagsStillMatchesOnce() {
        var filter = ForumTagFilter()
        filter.toggle(7)
        let kept = filter.apply([post(1, tags: [7, 7, 7])])
        #expect(kept.map(\.id) == [1])
    }
}

@MainActor
struct ForumModelTagFilterTests {
    private func forum(_ service: MockDiscordClient) async throws -> ForumModel {
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        return ForumModel(parent: parent, service: service)
    }

    @Test func loadingPrunesSelectionsTheForumNoLongerOffers() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        model.toggleTag(4242)
        #expect(model.isFiltering)
        await model.load(.active)
        #expect(!model.isFiltering)
    }

    @Test func visibleThreadsFollowTheSelection() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.load(.active)
        let all = model.list.threads
        #expect(!all.isEmpty)
        #expect(model.visibleThreads.count == all.count)
        guard let tagged = all.first(where: { !$0.appliedTags.isEmpty }), let tag = tagged.appliedTags.first else {
            Issue.record("the mock forum seeds no tagged post")
            return
        }
        model.toggleTag(tag)
        #expect(model.visibleThreads.allSatisfy { $0.appliedTags.contains(tag) })
        #expect(model.visibleThreads.contains { $0.id == tagged.id })
        model.clearTags()
        #expect(model.visibleThreads.count == all.count)
    }

    @Test func activePostsUseRecentActivityAndArchivesKeepTheirOrder() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        var first = try await service.createForumPost(parent: model.parent, title: "First", content: "Post", tags: [1], files: [])
        var second = try await service.createForumPost(parent: model.parent, title: "Second", content: "Post", tags: [1], files: [])
        var third = try await service.createForumPost(parent: model.parent, title: "Third", content: "Post", tags: [1], files: [])
        let created = Set([first.id, second.id, third.id])
        await model.load(.active)

        first.latestMessageID = third.id + 1
        second.latestMessageID = first.latestMessageID
        first.threadReplyCount = 0
        second.threadReplyCount = 4
        third.appliedTags = []
        for post in [first, second, third] { model.list.replace(post) }
        #expect(model.list.threads.map(\.id).filter { created.contains($0) } == [third.id, second.id, first.id])
        #expect(model.visibleThreads.map(\.id).filter { created.contains($0) } == [second.id, first.id, third.id])

        model.toggleTag(1)
        #expect(model.visibleThreads.map(\.id).filter { created.contains($0) } == [second.id, first.id])
        model.clearTags()

        #expect(await model.setTags(first, tags: []))
        #expect(await model.setTags(second, tags: [1]))
        #expect(await model.setTags(third, tags: []))
        #expect(model.visibleThreads.map(\.id).filter { created.contains($0) } == [second.id, first.id, third.id])
        #expect(model.visibleThreads.filter { created.contains($0.id) }.map(\.threadReplyCount) == [4, 0, nil])

        for post in [first, second, third] {
            _ = try await service.editThread(post, parent: model.parent.id, guild: model.parent.guildID, name: nil, archived: true)
        }
        await model.load(.publicArchive)
        #expect(model.visibleThreads.map(\.id).filter { created.contains($0) } == [first.id, second.id, third.id])
    }
}
