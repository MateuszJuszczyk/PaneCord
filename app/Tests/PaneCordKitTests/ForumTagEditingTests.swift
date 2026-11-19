import Testing
@testable import PaneCordKit

@MainActor
struct ForumTagEditingTests {
    private func forum(_ service: MockDiscordClient) async throws -> ForumModel {
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let model = ForumModel(parent: parent, service: service)
        await model.load(.active)
        return model
    }

    @Test func savingReplacesTheTagsInTheLoadedPage() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let post = try #require(model.list.threads.first)
        let count = model.list.threads.count
        #expect(post.appliedTags == [1])
        let ok = await model.setTags(post, tags: [])
        #expect(ok)
        let updated = try #require(model.list.threads.first { $0.id == post.id })
        #expect(updated.appliedTags.isEmpty)
        #expect(model.list.threads.count == count)
    }

    @Test func theRowKeepsItsPosition() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let ids = model.list.threads.map(\.id)
        let post = try #require(model.list.threads.first)
        #expect(await model.setTags(post, tags: []))
        #expect(model.list.threads.map(\.id) == ids)
    }

    @Test func aModeratorOnlyTagIsRefusedBeforeTheService() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let post = try #require(model.list.threads.first)
        #expect(!(await model.setTags(post, tags: [2])))
        #expect(model.list.threads.first { $0.id == post.id }?.appliedTags == [1])
        // A local refusal is silent: the sheet reports it, not the forum banner.
        #expect(model.error == nil)
    }

    @Test func anUnknownTagIsRefused() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let post = try #require(model.list.threads.first)
        #expect(!(await model.setTags(post, tags: [99])))
        #expect(model.list.threads.first { $0.id == post.id }?.appliedTags == [1])
    }

    @Test func moreThanFiveTagsAreRefused() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let post = try #require(model.list.threads.first)
        #expect(!(await model.setTags(post, tags: [1, 2, 3, 4, 5, 6])))
        #expect(model.list.threads.first { $0.id == post.id }?.appliedTags == [1])
    }

    @Test func aServiceFailureLeavesTheRowUntouched() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let post = try #require(model.list.threads.first)
        let failing = FailingForumService(base: service)
        let broken = ForumModel(parent: model.parent, service: failing)
        await broken.load(.active)
        let target = try #require(broken.list.threads.first)
        #expect(!(await broken.setTags(target, tags: [])))
        #expect(broken.list.threads.first { $0.id == target.id }?.appliedTags == [1])
        #expect(broken.error != nil)
    }

    @Test func theMockRefusesATagTheForumDoesNotOffer() async throws {
        let service = MockDiscordClient()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let post = try #require(try await service.activeThreads(guild: guild.id, parent: parent.id).first)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.setForumPostTags(post, guild: guild.id, tags: [99])
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.setForumPostTags(post, guild: guild.id, tags: [2])
        }
        let updated = try await service.setForumPostTags(post, guild: guild.id, tags: [])
        #expect(updated.appliedTags.isEmpty)
    }

    @Test func replacingAThreadThatIsNotInThePageIsIgnored() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let before = model.list.threads.map(\.id)
        model.list.replace(Channel(id: 12345, guildID: 1, name: "ghost", kind: .text, position: 0))
        #expect(model.list.threads.map(\.id) == before)
    }
}

private actor FailingForumService: DiscordClientService, ForumClientService {
    let base: MockDiscordClient
    init(base: MockDiscordClient) { self.base = base }
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        try await base.forumDetails(guild: guild, channel: channel)
    }
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        try await base.createForumPost(parent: parent, title: title, content: content, tags: tags)
    }
    func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        throw DiscordServiceError.unknownChannel
    }
    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] {
        try await base.activeThreads(guild: guild, parent: parent)
    }
    func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage {
        try await base.archivedThreads(guild: guild, parent: parent, kind: kind, before: before, limit: limit)
    }
}
