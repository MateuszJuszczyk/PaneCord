import Foundation
import Testing
@testable import PaneCordKit

/// Implements only the required members, so the announcement calls resolve to the protocol defaults.
private actor AnnouncementFixture: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct AnnouncementTests {
    private func client() -> MockDiscordClient {
        MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 10)
    }

    /// The first announcement channel of the first guild, with its newest message.
    private func announcement(_ client: MockDiscordClient) async throws -> (channel: Channel, message: Message) {
        let guild = try #require(try await client.guilds().first?.allGuilds.first?.id)
        let channel = try #require(try await client.channels(guild: guild).first { $0.kind == .announcement })
        let history = try await client.messages(channel: channel.id, before: nil, limit: 10)
        return (channel, try #require(history.last))
    }

    /// A text channel of the same guild, which a follow can post into.
    private func textChannel(_ client: MockDiscordClient, guild: Snowflake, excluding source: Snowflake) async throws -> Channel {
        try #require(try await client.channels(guild: guild).first { $0.kind == .text && $0.id != source })
    }

    @Test func mockCrosspostMarksTheMessagePublished() async throws {
        let client = client()
        let (channel, target) = try await announcement(client)
        #expect(target.isCrossposted == false)
        let published = try await client.crosspostMessage(channel: channel.id, message: target.id)
        #expect(published.id == target.id)
        #expect(published.isCrossposted)
        let reread = try await client.messages(channel: channel.id, before: nil, limit: 10)
        #expect(reread.first { $0.id == target.id }?.isCrossposted == true)
    }

    @Test func mockCrosspostRejectsUnknownAndZeroIDs() async throws {
        let client = client()
        let (channel, target) = try await announcement(client)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.crosspostMessage(channel: channel.id, message: 999_999_999)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.crosspostMessage(channel: 0, message: target.id)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.crosspostMessage(channel: channel.id, message: 0)
        }
    }

    @Test func mockFollowRecordsTheFollow() async throws {
        let client = client()
        let (channel, _) = try await announcement(client)
        let target = try await textChannel(client, guild: channel.guildID, excluding: channel.id)
        let followed = try await client.followAnnouncementChannel(channel: channel.id, webhookChannel: target.id)
        #expect(followed.channelID == channel.id)
        #expect(followed.webhookID != 0)
        #expect(await client.mockFollowedChannel(channel.id) == followed)
    }

    @Test func mockFollowRejectsFollowingAChannelIntoItself() async throws {
        let client = client()
        let (channel, _) = try await announcement(client)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.followAnnouncementChannel(channel: channel.id, webhookChannel: channel.id)
        }
        #expect(await client.mockFollowedChannel(channel.id) == nil)
    }

    @Test func mockFollowRejectsZeroIDs() async throws {
        let client = client()
        let (channel, _) = try await announcement(client)
        let target = try await textChannel(client, guild: channel.guildID, excluding: channel.id)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.followAnnouncementChannel(channel: 0, webhookChannel: target.id)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.followAnnouncementChannel(channel: channel.id, webhookChannel: 0)
        }
    }

    @Test func crosspostFoldsThePublishedMessageIntoTheTimeline() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, target) = try await announcement(client)
        let timeline = model.timeline(for: channel.id)
        await timeline.refreshLatest()
        #expect(timeline.messages.first { $0.id == target.id }?.isCrossposted == false)
        #expect(await model.crosspostMessage(target))
        #expect(model.announcementError == nil)
        #expect(timeline.messages.first { $0.id == target.id }?.isCrossposted == true)
    }

    @Test func followRecordsTheFollowedChannel() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, _) = try await announcement(client)
        let target = try await textChannel(client, guild: channel.guildID, excluding: channel.id)
        #expect(await model.followAnnouncementChannel(channel.id, into: target.id))
        #expect(model.announcementError == nil)
        #expect(model.followedChannels[channel.id]?.channelID == channel.id)
    }

    @Test func announcementErrorIsSetOnFailureAndClearedByTheNextSuccess() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, target) = try await announcement(client)
        let unknown = Message(id: 999_999_999, channelID: channel.id, author: target.author,
                              content: "", timestamp: target.timestamp)
        #expect(await model.crosspostMessage(unknown) == false)
        #expect(model.announcementError != nil)
        #expect(await model.crosspostMessage(target))
        #expect(model.announcementError == nil)

        #expect(await model.followAnnouncementChannel(channel.id, into: channel.id) == false)
        #expect(model.announcementError != nil)
        let destination = try await textChannel(client, guild: channel.guildID, excluding: channel.id)
        #expect(await model.followAnnouncementChannel(channel.id, into: destination.id))
        #expect(model.announcementError == nil)
    }

    @Test func protocolDefaultsThrow() async throws {
        let fixture = AnnouncementFixture()
        await #expect(throws: MessageSearchError.notImplemented) {
            try await fixture.crosspostMessage(channel: 1, message: 2)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await fixture.followAnnouncementChannel(channel: 1, webhookChannel: 2)
        }
    }
}
