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
}

private actor HeldForumService: DiscordClientService, ForumClientService {
    let base = MockDiscordClient(messagesPerChannel: 2)
    var releaseCall: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    var calls = 0
    func waitForCreation() async { if releaseCall != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { releaseCall?.resume(); releaseCall = nil }
    func count() -> Int { calls }
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails { try await base.forumDetails(guild: guild, channel: channel) }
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
