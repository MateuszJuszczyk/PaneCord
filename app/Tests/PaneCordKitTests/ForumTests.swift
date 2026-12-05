import Foundation
import Testing
@testable import PaneCordKit

@Suite @MainActor struct ForumTests {
    @Test func requiredAndModeratedTagsAndLimits() {
        let details = ForumDetails(channel: 1, guild: 2, requireTag: true, tags: [ForumTag(id: 7, name: "Help", moderated: false), ForumTag(id: 8, name: "Staff", moderated: true)])
        #expect(details.valid(title: "Help", content: "Question", selected: [7]))
        #expect(!details.valid(title: "Help", content: "Question", selected: []))
        #expect(!details.valid(title: "Help", content: "Question", selected: [8]))
        #expect(!details.valid(title: "Help", content: "Question", selected: [9]))
        #expect(!details.valid(title: " ", content: "Question", selected: [7]))
        #expect(!details.valid(title: "Help", content: String(repeating: "x", count: 2001), selected: [7]))
    }
    @Test func createdPostAppearsInListAndHasInitialMessage() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let guild = try #require(try await client.guilds().first?.allGuilds.first)
        let parent = try #require(try await client.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: client)
        await forum.load(.active)
        #expect(forum.details?.requireTag == true)
        await forum.create(title: "Question", content: "First message", tags: [1])
        let post = try #require(forum.created)
        #expect(forum.list.threads.contains { $0.id == post.id })
        let messages = try await client.messages(channel: post.id, before: nil, limit: 50)
        #expect(messages.contains { $0.content == "First message" })
        let count = forum.list.threads.count
        await forum.create(title: "Duplicate", content: "Again", tags: [1])
        #expect(forum.list.threads.count == count)
    }
    @Test func forumSelectionDoesNotLoadMessageHistory() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let model = AppModel(service: client, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.channelsByGuild.values.joined().first { $0.kind == .forum })
        await model.select(scope: .guild(parent.guildID))
        await model.select(channel: parent.id)
        #expect(model.selectedChannel?.kind == .forum)
        #expect(model.selectedTimeline?.isLoaded != true)
    }

    @Test func activeForumLoadsMoreWithoutReplacingExistingPosts() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let guild = try #require(try await client.guilds().first?.allGuilds.first)
        let parent = try #require(try await client.channels(guild: guild.id).first { $0.kind == .forum })
        for index in 1...26 {
            _ = try await client.createForumPost(parent: parent, title: "Post \(index)", content: "Opening message", tags: [1])
        }

        let forum = ForumModel(parent: parent, service: client)
        await forum.load(.active)
        let first = forum.visibleThreads.map(\.id)
        #expect(first.count == 25)
        #expect(forum.list.canLoadMore)

        await forum.loadMore(in: .active)
        let all = forum.visibleThreads.map(\.id)
        #expect(Array(all.prefix(25)) == first)
        #expect(all.count == 27)
        #expect(Set(all).count == all.count)
        #expect(!forum.list.canLoadMore)
    }

    @Test func activeForumMetadataFollowsAcceptedPagesAndSurvivesTagEdits() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let author = try await service.currentUser()
        func post(_ id: Snowflake, parentID: Snowflake? = nil) -> Channel {
            Channel(id: id, guildID: guild.id, name: "Post \(id)", kind: .text, parentID: parentID ?? parent.id,
                    position: 0, threadKind: .public, appliedTags: [1])
        }
        func starter(_ id: Snowflake) -> Message {
            Message(id: id, channelID: id, author: author, content: "Opening \(id)", timestamp: Date())
        }
        let first = starter(31), retained = starter(32), second = starter(30)
        await service.setActivePages([
            0: ActiveForumPostPage(threads: [post(33), post(32), post(31), post(98, parentID: 0)], nextOffset: 4,
                                   pinnedThreadIDs: [31, 32, 98], starterMessages: [31: first, 32: retained, 98: starter(98)]),
            4: ActiveForumPostPage(threads: [post(31), post(30)], nextOffset: nil,
                                   pinnedThreadIDs: [30, 33], starterMessages: [30: second, 33: starter(33)]),
        ])

        let forum = ForumModel(parent: parent, service: service)
        await forum.load(.active)
        #expect(forum.visibleThreads.map(\.id) == [32, 31, 33])
        #expect(forum.list.pinnedThreadIDs == [31, 32])
        #expect(forum.list.starterMessages == [31: first, 32: retained])

        await forum.loadMore(in: .active)
        #expect(forum.visibleThreads.map(\.id) == [32, 30, 33, 31])
        #expect(forum.list.pinnedThreadIDs == [30, 32])
        #expect(forum.list.starterMessages == [30: second, 31: first, 32: retained])

        #expect(await forum.setTags(post(32), tags: []))
        forum.toggleTag(1)
        #expect(forum.visibleThreads.map(\.id) == [30, 33, 31])
        forum.clearTags()
        #expect(forum.visibleThreads.first?.id == 32)
        #expect(forum.list.starterMessages[32] == retained)

        await service.setActivePages([0: ActiveForumPostPage(threads: [post(32)], nextOffset: nil)])
        await forum.load(.active)
        #expect(forum.visibleThreads.map(\.id) == [32])
        #expect(forum.list.pinnedThreadIDs.isEmpty)
        #expect(forum.list.starterMessages.isEmpty)

        await service.setActivePages([0: ActiveForumPostPage(threads: [post(32)], nextOffset: nil,
                                                             pinnedThreadIDs: [32], starterMessages: [32: retained])])
        await forum.load(.active)
        await forum.load(.publicArchive)
        #expect(forum.list.kind == .publicArchive)
        #expect(forum.list.pinnedThreadIDs.isEmpty)
        #expect(forum.list.starterMessages.isEmpty)
    }

    @Test func creatingFromTheArchiveKeepsThatTabAndOffersTheNewPost() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let guild = try #require(try await client.guilds().first?.allGuilds.first)
        let parent = try #require(try await client.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: client)
        await forum.load(.publicArchive)
        let archived = forum.visibleThreads.map(\.id)
        try #require(!archived.isEmpty)

        await forum.create(title: "New discussion", content: "Opening message", tags: [1])
        let created = try #require(forum.created)
        #expect(forum.list.kind == .publicArchive)
        #expect(forum.visibleThreads.map(\.id) == archived)

        await forum.load(.active)
        #expect(forum.visibleThreads.contains { $0.id == created.id })
    }
}

private actor HeldForumService: DiscordClientService, ForumClientService {
    let base = MockDiscordClient(messagesPerChannel: 2)
    private var activePages: [UInt32: ActiveForumPostPage]?
    private var heldOffset: UInt32?
    private var pageRelease: CheckedContinuation<Void, Never>?
    private var pageEntered: CheckedContinuation<Void, Never>?
    private var holdDetails = false
    private var detailsRelease: CheckedContinuation<Void, Never>?
    private var detailsEntered: CheckedContinuation<Void, Never>?
    private var postRelease: CheckedContinuation<ForumPostMetadata, any Error>?
    private var postEntered: CheckedContinuation<Void, Never>?
    private(set) var postReads: [Snowflake] = []
    var releaseCall: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    var calls = 0
    func waitForCreation() async { if releaseCall != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { releaseCall?.resume(); releaseCall = nil }
    func count() -> Int { calls }
    func setActivePages(_ pages: [UInt32: ActiveForumPostPage]) { activePages = pages }
    func holdPage(at offset: UInt32) { heldOffset = offset }
    func waitForPage() async {
        if pageRelease == nil { await withCheckedContinuation { pageEntered = $0 } }
    }
    func releasePage() { pageRelease?.resume(); pageRelease = nil }
    func holdNextDetails() { holdDetails = true }
    func waitForDetails() async {
        if detailsRelease == nil { await withCheckedContinuation { detailsEntered = $0 } }
    }
    func releaseDetails() { detailsRelease?.resume(); detailsRelease = nil }
    func waitForPostRead() async {
        if postRelease == nil { await withCheckedContinuation { postEntered = $0 } }
    }
    func releasePostRead(_ metadata: ForumPostMetadata) { postRelease?.resume(returning: metadata); postRelease = nil }
    func activeForumPosts(guild: Snowflake, parent: Snowflake, offset: UInt32) async throws -> ActiveForumPostPage {
        if let activePages {
            guard let page = activePages[offset] else { throw DiscordServiceError.unknownChannel }
            if heldOffset == offset {
                heldOffset = nil
                await withCheckedContinuation {
                    pageRelease = $0
                    pageEntered?.resume()
                    pageEntered = nil
                }
            }
            return page
        }
        return try await base.activeForumPosts(guild: guild, parent: parent, offset: offset)
    }
    func forumPost(guild: Snowflake, parent: Snowflake, thread: Snowflake) async throws -> ForumPostMetadata {
        postReads.append(thread)
        return try await withCheckedThrowingContinuation {
            postRelease = $0
            postEntered?.resume()
            postEntered = nil
        }
    }
    func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage {
        try await base.archivedThreads(guild: guild, parent: parent, kind: kind, before: before, limit: limit)
    }
    func setForumPostTags(_ post: Channel, guild: Snowflake, tags: Set<UInt64>) async throws -> Channel {
        var updated = post
        updated.appliedTags = tags.sorted()
        return updated
    }
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        if holdDetails {
            holdDetails = false
            await withCheckedContinuation {
                detailsRelease = $0
                detailsEntered?.resume()
                detailsEntered = nil
            }
        }
        return try await base.forumDetails(guild: guild, channel: channel)
    }
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        calls += 1
        await withCheckedContinuation { releaseCall = $0; entered?.resume(); entered = nil }
        return try await base.createForumPost(parent: parent, title: title, content: content, tags: tags)
    }
    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { try await base.messages(channel: channel, before: before, limit: limit) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

extension ForumTests {
    @Test(.timeLimit(.minutes(1))) func activitySurvivesStalePagesWithoutLosingPagination() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        func post(_ id: Snowflake) -> Channel {
            var post = Channel(id: id, guildID: parent.guildID, name: "Post \(id)", kind: .text,
                               parentID: parent.id, position: 0, threadKind: .public, appliedTags: [7])
            post.latestMessageID = 50
            post.threadReplyCount = 8
            return post
        }
        func activity(_ id: Snowflake) -> ForumActivity {
            ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: id)
        }
        let starter = Message(id: 31, channelID: 31, author: try await service.currentUser(),
                              content: "Original", timestamp: Date())
        await service.setActivePages([
            0: ActiveForumPostPage(threads: [post(31), post(32)], nextOffset: 4,
                                   pinnedThreadIDs: [31, 32], starterMessages: [31: starter]),
            4: ActiveForumPostPage(threads: [post(31), post(32), post(33), post(34)],
                                   nextOffset: 8, pinnedThreadIDs: [31, 32, 34]),
            8: ActiveForumPostPage(threads: [post(32), post(34), post(35)], nextOffset: nil),
        ])
        await forum.load(.active)
        await service.holdPage(at: 4)
        let loading = Task { await forum.loadMore(in: .active) }
        await service.waitForPage()

        var updated = activity(31)
        updated.latestMessageID = 80
        updated.replyCount = 0
        updated.pinned = false
        forum.receiveActivity(updated)
        var removed = activity(32)
        removed.removed = true
        forum.receiveActivity(removed)
        var arriving = activity(33)
        arriving.latestMessageID = 90
        arriving.replyCount = 0
        arriving.pinned = true
        forum.receiveActivity(arriving)
        var archived = activity(34)
        archived.archived = true
        forum.receiveActivity(archived)
        var replay = activity(31)
        replay.latestMessageID = 70
        forum.receiveActivity(replay)
        #expect(forum.visibleThreads.map(\.id) == [31])
        #expect(forum.visibleThreads.first?.threadReplyCount == 0)

        await service.releasePage()
        await loading.value
        #expect(forum.visibleThreads.map(\.id) == [33, 31])
        #expect(forum.visibleThreads.map(\.latestMessageID) == [90, 80])
        #expect(forum.visibleThreads.map(\.threadReplyCount) == [0, 0])
        #expect(forum.visibleThreads.map(\.appliedTags) == [[7], [7]])
        #expect(forum.list.pinnedThreadIDs == [33])
        #expect(forum.list.starterMessages == [31: starter])
        #expect(forum.list.canLoadMore)

        await forum.loadMore(in: .active)
        #expect(forum.visibleThreads.map(\.id) == [33, 31, 35])
        #expect(!forum.list.canLoadMore)
        #expect(await service.postReads.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func supersededPaginationLeavesConfirmationWithCurrentRefresh() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        let post = Channel(id: 31, guildID: parent.guildID, name: "Post", kind: .text,
                           parentID: parent.id, position: 0, threadKind: .public)
        let metadata = ForumPostMetadata(channel: post, pinned: nil)
        await service.setActivePages([
            0: ActiveForumPostPage(threads: [post], nextOffset: 4),
            4: ActiveForumPostPage(threads: [post], nextOffset: nil),
        ])
        await forum.load(.active)
        await service.holdPage(at: 4)
        let pagination = Task { await forum.loadMore(in: .active) }
        await service.waitForPage()
        var event = ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31, visible: false)
        forum.receiveActivity(event)
        event.visible = true
        forum.receiveActivity(event)
        await service.waitForPostRead()
        await service.holdNextDetails()
        let refresh = Task { await forum.load(.active) }
        await service.waitForDetails()
        await service.releasePostRead(metadata)
        await service.releasePage()
        await pagination.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(await service.postReads == [31])
        #expect(forum.visibleThreads.isEmpty)
        await service.releaseDetails()
        await refresh.value
        await service.waitForPostRead()
        #expect(await service.postReads == [31, 31])
        await service.releasePostRead(metadata)
    }

    @Test(.timeLimit(.minutes(1))) func restoredPostWaitsForConfirmationBeforeAcceptingStalePage() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        var post = Channel(id: 31, guildID: parent.guildID, name: "Post", kind: .text,
                           parentID: parent.id, position: 0, threadKind: .public)
        post.latestMessageID = 50
        let starter = Message(id: 31, channelID: 31, author: try await service.currentUser(),
                              content: "Before revocation", timestamp: Date())
        await service.setActivePages([0: ActiveForumPostPage(threads: [post], nextOffset: nil,
                                                            starterMessages: [31: starter])])
        await service.holdPage(at: 0)
        let loading = Task { await forum.load(.active) }
        await service.waitForPage()
        var event = ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31, visible: false)
        forum.receiveActivity(event)
        event.visible = true
        event.latestMessageID = 80
        forum.receiveActivity(event)
        await service.waitForPostRead()
        await service.releasePage()
        await loading.value
        #expect(forum.visibleThreads.isEmpty)
        #expect(forum.list.starterMessages.isEmpty)
        await service.holdPage(at: 0)
        let refreshing = Task { await forum.load(.active) }
        await service.waitForPage()
        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            needsRefresh: true))
        await service.releasePostRead(ForumPostMetadata(channel: post, pinned: nil))
        await service.releasePage()
        await refreshing.value
        #expect(forum.visibleThreads.isEmpty)
        #expect(forum.list.starterMessages.isEmpty)
        await service.waitForPostRead()
        await service.releasePostRead(ForumPostMetadata(channel: post, pinned: nil))
        for _ in 0..<100 {
            if !forum.visibleThreads.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(forum.visibleThreads.map(\.id) == [31])
        #expect(forum.visibleThreads.first?.latestMessageID == 50)
        #expect(forum.list.starterMessages.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func forumRestoresVisibilityWithoutReversingDeletion() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let list = ThreadListModel(service: service, guild: parent.guildID, parent: parent.id, usesForumPages: true)
        let post = Channel(id: 31, guildID: parent.guildID, name: "Post", kind: .text,
                           parentID: parent.id, position: 0, threadKind: .public)
        let metadata = ForumPostMetadata(channel: post, pinned: nil)
        var activity = ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31, visible: false)
        _ = list.applyForumActivity(activity)
        list.mergeForumPost(metadata, mayInsert: true, latestMessageID: nil)
        #expect(list.threads.isEmpty)
        activity.visible = true
        _ = list.applyForumActivity(activity)
        list.mergeForumPost(metadata, mayInsert: true, latestMessageID: nil)
        #expect(list.threads.isEmpty)
        list.mergeForumPost(metadata, mayInsert: true, latestMessageID: nil, confirmsVisibility: true)
        #expect(list.threads.map(\.id) == [31])
        activity.removed = true
        activity.visible = nil
        _ = list.applyForumActivity(activity)
        activity.removed = false
        activity.visible = true
        _ = list.applyForumActivity(activity)
        list.mergeForumPost(metadata, mayInsert: true, latestMessageID: nil)
        #expect(list.threads.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func deletionDuringFirstPageReconcilesLoadedPost() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        var post = Channel(id: 31, guildID: parent.guildID, name: "Post", kind: .text,
                           parentID: parent.id, position: 0, threadKind: .public)
        post.latestMessageID = 50
        post.threadReplyCount = 1
        await service.setActivePages([0: ActiveForumPostPage(threads: [post], nextOffset: nil)])
        await service.holdPage(at: 0)
        let loading = Task { await forum.load(.active) }
        await service.waitForPage()
        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            latestMessageID: 51, needsRefresh: true))
        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            needsRefresh: true))
        #expect(await service.postReads.isEmpty)
        await service.releasePage()
        await loading.value
        await service.waitForPostRead()
        #expect(await service.postReads == [31])
        await service.releasePostRead(ForumPostMetadata(channel: post, pinned: nil))
        for _ in 0..<100 {
            if forum.visibleThreads.first?.latestMessageID == 50 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(forum.visibleThreads.first?.latestMessageID == 50)
    }

    @Test(.timeLimit(.minutes(1))) func refreshCoalescesCreatesAndRejectsLateMetadata() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        func post(_ id: Snowflake, latest: Snowflake = 50, replies: UInt32 = 8) -> Channel {
            var post = Channel(id: id, guildID: parent.guildID, name: "Post \(id)", kind: .text,
                               parentID: parent.id, position: 0, threadKind: .public, appliedTags: [7])
            post.latestMessageID = latest
            post.threadReplyCount = replies
            return post
        }
        let forum = ForumModel(parent: parent, service: service)
        func createActivity(_ thread: Snowflake, _ message: Snowflake, forumID: Snowflake? = nil) {
            forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: forumID ?? parent.id,
                                                threadID: thread, latestMessageID: message, needsRefresh: true))
        }
        await service.setActivePages([0: ActiveForumPostPage(threads: [post(31), post(32)], nextOffset: nil)])
        await forum.load(.active)
        createActivity(99, 90)
        createActivity(31, 90, forumID: parent.id + 1)
        createActivity(31, 70)
        createActivity(31, 71)
        createActivity(31, 71)
        #expect(forum.visibleThreads.first?.latestMessageID == 71)
        #expect(forum.visibleThreads.first?.threadReplyCount == 8)

        await service.waitForPostRead()
        #expect(await service.postReads == [31])
        createActivity(31, 72)
        await service.releasePostRead(ForumPostMetadata(channel: post(31, latest: 71, replies: 9), pinned: true))
        await service.waitForPostRead()
        #expect(await service.postReads == [31, 31])
        #expect(forum.visibleThreads.first?.latestMessageID == 72)
        #expect(forum.visibleThreads.first?.threadReplyCount == 8)
        #expect(forum.list.pinnedThreadIDs.isEmpty)

        createActivity(31, 71)
        createActivity(32, 60)
        await service.releasePostRead(ForumPostMetadata(channel: post(31, latest: 72, replies: 10), pinned: nil))
        await service.waitForPostRead()
        #expect(await service.postReads == [31, 31, 32])
        #expect(forum.visibleThreads.first?.threadReplyCount == 10)

        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            needsRefresh: true))
        await service.releasePostRead(ForumPostMetadata(channel: post(32, latest: 60), pinned: nil))
        await service.waitForPostRead()
        createActivity(32, 65)
        await service.releasePostRead(ForumPostMetadata(channel: post(31, latest: 31, replies: 0), pinned: nil))
        await service.waitForPostRead()
        #expect(await service.postReads == [31, 31, 32, 31, 32])
        createActivity(31, 72)
        #expect(forum.visibleThreads.first(where: { $0.id == 31 })?.latestMessageID == 31)
        #expect(forum.visibleThreads.first(where: { $0.id == 31 })?.threadReplyCount == 0)

        await forum.load(.publicArchive)
        let archived = forum.visibleThreads
        createActivity(32, 95)
        await service.releasePostRead(ForumPostMetadata(channel: post(32, latest: 65, replies: 0), pinned: true))
        #expect(forum.visibleThreads == archived)
        #expect(forum.list.pinnedThreadIDs.isEmpty)
        #expect(await service.postReads == [31, 31, 32, 31, 32])
    }

    @Test(.timeLimit(.minutes(1))) func insertionRequiresDetailForTheSameForumAndThread() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        func post(_ id: Snowflake, parentID: Snowflake? = nil) -> Channel {
            Channel(id: id, guildID: parent.guildID, name: "Post \(id)", kind: .text,
                    parentID: parentID ?? parent.id, position: 0, threadKind: .public, appliedTags: [7])
        }
        await service.setActivePages([0: ActiveForumPostPage(threads: [post(31)], nextOffset: nil)])
        await service.holdPage(at: 0)
        let loading = Task { await forum.load(.active) }
        await service.waitForPage()
        for id: Snowflake in [40, 41] {
            forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: id,
                                                archived: false, mayInsert: true, needsRefresh: true))
        }
        #expect(forum.visibleThreads.isEmpty)
        await service.waitForPostRead()
        await service.releasePostRead(ForumPostMetadata(channel: post(40, parentID: parent.id + 1), pinned: true))
        await service.waitForPostRead()
        #expect(forum.visibleThreads.isEmpty)
        await service.releasePostRead(ForumPostMetadata(channel: post(41), pinned: true))
        await service.releasePage()
        await loading.value

        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            needsRefresh: true))
        await service.waitForPostRead()
        #expect(await service.postReads == [40, 41, 31])
        #expect(forum.visibleThreads.map(\.id) == [41, 31])
        #expect(forum.visibleThreads.first?.appliedTags == [7])
        forum.cancel()
        await service.releasePostRead(ForumPostMetadata(channel: post(31), pinned: nil))
    }

    @Test(.timeLimit(.minutes(1))) func creationReloadRepeatsInterruptedReconciliation() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        let post = Channel(id: 31, guildID: parent.guildID, name: "Post", kind: .text,
                           parentID: parent.id, position: 0, threadKind: .public)
        let metadata = ForumPostMetadata(channel: post, pinned: nil)
        await service.setActivePages([0: ActiveForumPostPage(threads: [post], nextOffset: nil)])
        await forum.load(.active)
        let creation = Task { await forum.create(title: "Topic", content: "First", tags: [1]) }
        await service.waitForCreation()
        forum.receiveActivity(ForumActivity(guildID: parent.guildID, forumID: parent.id, threadID: 31,
                                            needsRefresh: true))
        await service.waitForPostRead()
        await service.holdPage(at: 0)
        await service.release()
        await service.waitForPage()
        await service.releasePostRead(metadata)
        await service.releasePage()
        await creation.value
        await service.waitForPostRead()
        #expect(await service.postReads == [31, 31])
        await service.releasePostRead(metadata)
    }

    @Test func pendingCreationDeduplicatesAndCancelRejectsLateResult() async throws {
        let service = HeldForumService()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let forum = ForumModel(parent: parent, service: service)
        await forum.load(.active)
        let creation = Task { await forum.create(title: "Topic", content: "First", tags: [1]) }
        await service.waitForCreation()
        await forum.create(title: "Duplicate", content: "First", tags: [1])
        #expect(await service.count() == 1)
        forum.cancel()
        await service.release()
        await creation.value
        #expect(forum.created == nil)
        #expect(!forum.creating)
    }
}
