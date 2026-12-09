import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@Suite @MainActor struct VoiceChannelChatTests {
    @Test func voiceChannelsCarryATextChat() {
        #expect(ChannelKind.voice.isMessageable)
        #expect(ChannelKind.stage.isMessageable)
        #expect(!ChannelKind.category.isMessageable)
    }

    @Test func openingAVoiceChannelShowsItsTimelineWithoutJoining() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first)
        let voiceChannel = try #require(model.channelsByGuild[guild.id]?.first { $0.kind == .voice })
        await model.open(channel: voiceChannel.id)
        #expect(model.selectedChannelID == voiceChannel.id)
        #expect(!model.voice.isActive)
    }

    @Test func aGuildOpensOnATextChannelEvenWhenVoiceComesFirst() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first)
        await model.select(scope: .guild(guild.id))
        let selected = try #require(model.selectedChannel)
        #expect(selected.kind != .voice)
    }

    @Test func liveStreamsReachTheChannelFromTheProjection() {
        func channel(streams: [StreamView]) -> ProjectedGuildChannel {
            ProjectedGuildChannel(id: 7, guildId: 1, kind: 2, name: "Lounge", position: nil, parentId: nil, topic: nil,
                                  nsfw: nil, rateLimitPerUser: nil, lastMessageId: nil, flags: nil, ownerId: nil,
                                  threadMetadata: nil, threadMember: nil, voiceStartTime: nil, voiceStatus: nil,
                                  liveStreams: streams)
        }
        let stream = StreamView(streamKey: "guild:1:7:30", guildId: 1, channelId: 7, userId: 30, viewerCount: nil, paused: nil)
        let live = CoreDiscordClient.navigationListing(GuildChannelListing(guildId: 1, listReceived: true,
                                                                            channels: [channel(streams: [stream])]))
        #expect(live.channels.first?.liveStreams == [ChannelLiveStream(user: 30, key: "guild:1:7:30")])
        let quiet = CoreDiscordClient.navigationListing(GuildChannelListing(guildId: 1, listReceived: true,
                                                                             channels: [channel(streams: [])]))
        #expect(quiet.channels.first?.liveStreams.isEmpty == true)
    }

    @Test func streamPreviewResolvesThroughTheModel() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        #expect(await model.streamPreview(key: "guild:1:2:3") != nil)
        #expect(await model.streamPreview(key: "nonsense") == nil)
    }
}
