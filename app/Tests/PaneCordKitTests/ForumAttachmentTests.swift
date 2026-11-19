import Foundation
import Testing
@testable import PaneCordKit

@MainActor
struct ForumAttachmentTests {
    private func forum(_ service: MockDiscordClient) async throws -> ForumModel {
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let model = ForumModel(parent: parent, service: service)
        await model.load(.active)
        return model
    }

    private func upload(_ name: String, bytes: Int = 4) -> MessageUpload {
        MessageUpload(filename: name, data: Data(repeating: 7, count: bytes))
    }

    @Test func aPostWithAFileAndNoTextIsAccepted() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.create(title: "Screenshot", content: "", tags: [1], files: [upload("shot.png")])
        let post = try #require(model.created)
        #expect(post.name == "Screenshot")
        #expect(post.appliedTags == [1])
        #expect(model.error == nil)
    }

    @Test func theFirstMessageCarriesTheAttachments() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.create(title: "Two files", content: "Look", tags: [1],
                           files: [upload("a.png"), upload("b.txt", bytes: 9)])
        let post = try #require(model.created)
        let messages = try await service.messages(channel: post.id, before: nil, limit: 50)
        let first = try #require(messages.first)
        #expect(first.attachments.map(\.filename) == ["a.png", "b.txt"])
        #expect(first.attachments.map(\.size) == [4, 9])
    }

    @Test func aPostWithNeitherTextNorAFileIsRefused() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.create(title: "Empty", content: "  ", tags: [1], files: [])
        #expect(model.created == nil)
    }

    @Test func aMissingTitleIsRefusedEvenWithAFile() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.create(title: " ", content: "Look", tags: [1], files: [upload("a.png")])
        #expect(model.created == nil)
    }

    @Test func aModeratorTagIsRefusedEvenWithAFile() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        await model.create(title: "Topic", content: "Look", tags: [2], files: [upload("a.png")])
        #expect(model.created == nil)
    }

    @Test func moreThanTenFilesAreRefused() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service)
        let files = (0..<11).map { upload("f\($0).png") }
        await model.create(title: "Many", content: "Look", tags: [1], files: files)
        #expect(model.created == nil)
    }

    @Test func theMockRefusesAnEmptyFirstMessage() async throws {
        let service = MockDiscordClient()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.createForumPost(parent: parent, title: "Topic", content: "",
                                                  tags: [1], files: [])
        }
        let post = try await service.createForumPost(parent: parent, title: "Topic", content: "",
                                                     tags: [1], files: [upload("a.png")])
        #expect(post.appliedTags == [1])
    }

    @Test func aServiceWithoutUploadSupportFallsBackToTheTextOnlyPath() async throws {
        let service = MockDiscordClient()
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        let parent = try #require(try await service.channels(guild: guild.id).first { $0.kind == .forum })
        let textOnly = TextOnlyForumService(base: service)
        let post = try await textOnly.createForumPost(parent: parent, title: "Topic", content: "Hi",
                                                      tags: [1], files: [])
        #expect(post.name == "Topic")
        await #expect(throws: MessageSearchError.self) {
            _ = try await textOnly.createForumPost(parent: parent, title: "Topic", content: "Hi",
                                                   tags: [1], files: [upload("a.png")])
        }
    }
}

private actor TextOnlyForumService: DiscordClientService, ForumClientService {
    let base: MockDiscordClient
    init(base: MockDiscordClient) { self.base = base }
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        try await base.forumDetails(guild: guild, channel: channel)
    }
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        try await base.createForumPost(parent: parent, title: title, content: content, tags: tags)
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
