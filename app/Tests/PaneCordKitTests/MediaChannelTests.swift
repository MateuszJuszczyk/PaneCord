import Foundation
import Testing
@testable import PaneCordKit

@MainActor
struct MediaChannelTests {
    private func mediaChannel(_ service: MockDiscordClient) async throws -> Channel {
        let guild = try #require(try await service.guilds().first?.allGuilds.first)
        return try await service.createGuildChannel(guild: guild.id, name: "gallery", kind: .media,
                                                    parent: nil, topic: nil, region: nil)
    }

    private func forum(_ service: MockDiscordClient, moderator: Bool) async throws -> ForumModel {
        let parent = try await mediaChannel(service)
        for flag in [PermissionFlag.manageThreads, .manageChannels] {
            await service.setChannelPermission(flag, channel: parent.id, state: .denied)
        }
        if moderator { await service.setChannelPermission(.manageThreads, channel: parent.id, state: .allowed) }
        let model = ForumModel(parent: parent, service: service)
        await model.load(.active)
        return model
    }

    @Test func typeSixteenIsAMediaChannelWithItsOwnIcon() {
        #expect(CoreDiscordClient.channelKind(15) == .forum)
        #expect(CoreDiscordClient.channelKind(16) == .media)
        #expect(ChannelKind.media.holdsPosts)
        #expect(!ChannelKind.media.isMessageable)
        #expect(ChannelKind.media.symbol != ChannelKind.forum.symbol)
    }

    @Test func aMemberCannotAddOrRemoveAModeratorTag() {
        let details = ForumDetails(channel: 1, guild: 2, requireTag: false,
                                   tags: [ForumTag(id: 1, name: "a"), ForumTag(id: 2, name: "staff", moderated: true)])
        #expect(!details.allowsTags([2], moderator: false))
        #expect(!details.allowsTags([1], applied: [2], moderator: false))
        // A staff tag already on the post stays, so its author can still change the other tags.
        #expect(details.allowsTags([1, 2], applied: [2], moderator: false))
        #expect(details.allowsTags([2], moderator: true))
        #expect(details.allowsTags([], applied: [2], moderator: true))
        #expect(!details.allowsTags([3], moderator: true))
    }

    @Test func aModeratorPublishesAndRetagsWithAModeratorTag() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service, moderator: true)
        #expect(model.canModerateTags)
        await model.create(title: "Picture", content: "hello", tags: [2])
        let post = try #require(model.created)
        #expect(post.appliedTags == [2])
        #expect(await model.setTags(post, tags: [1]))
    }

    @Test func aMemberIsRefusedAModeratorTag() async throws {
        let service = MockDiscordClient()
        let model = try await forum(service, moderator: false)
        #expect(!model.canModerateTags)
        await model.create(title: "Picture", content: "hello", tags: [2])
        #expect(model.created == nil)
    }

    @Test func manageChannelsAloneUnlocksModeratorTags() async throws {
        let service = MockDiscordClient()
        let parent = try await mediaChannel(service)
        await service.setChannelPermission(.manageThreads, channel: parent.id, state: .denied)
        await service.setChannelPermission(.manageChannels, channel: parent.id, state: .allowed)
        #expect(await service.canApplyModeratorTags(channel: parent.id))
        await service.setChannelPermission(.manageChannels, channel: parent.id, state: .unknown)
        #expect(!(await service.canApplyModeratorTags(channel: parent.id)))
    }

    @Test func aChannelOnlyThreadModeratorCanRetagAnyPost() async throws {
        #expect(try await forum(MockDiscordClient(), moderator: true).canRetagAnyPost)
        #expect(!(try await forum(MockDiscordClient(), moderator: false).canRetagAnyPost))
    }

    @Test func thumbnailsKeepTheirShapeAndNeverRevealASpoiler() throws {
        let display = MessageDisplayPreferences()
        let proxy = try #require(URL(string: "https://media.discordapp.net/attachments/1/2/clip.mp4"))
        func message(_ attachment: PaneCordKit.Attachment) -> Message {
            Message(id: 1, channelID: 1, author: User(id: 9, username: "a", displayName: "a", avatarHue: 0), content: "",
                    timestamp: Date(), attachments: [attachment])
        }
        var video = PaneCordKit.Attachment(id: 2, filename: "clip.mp4", width: 1920, height: 1080, placeholderHue: 0,
                               url: proxy, proxyURL: proxy, contentType: "video/mp4")
        let request = try #require(MediaPostCard.request(message(video), display: display, reduceMotion: false))
        let query = try #require(request.url.query)
        #expect(query.contains("width=640") && query.contains("height=360") && query.contains("format=webp"))
        video.isSpoiler = true
        #expect(MediaPostCard.request(message(video), display: display, reduceMotion: false) == nil)
    }
}
