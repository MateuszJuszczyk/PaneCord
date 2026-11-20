import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// The channels that follow an announcement channel. The core validates the route; these tests
/// cover the projection, the app model's list and the unfollow that removes a row.
@MainActor
@Suite struct ChannelFollowerTests {
    private func view(_ webhook: UInt64, channel: UInt64 = 0, guild: UInt64 = 0,
                      name: String? = nil) -> ChannelFollowerView {
        ChannelFollowerView(webhookId: webhook, channelId: channel, guildId: guild, name: name)
    }

    @Test func aFollowerKeepsItsTargetChannel() {
        let follower = CoreDiscordClient.channelFollower(
            view(40, channel: 11, guild: 5, name: "news"))
        #expect(follower.webhookID == 40)
        #expect(follower.channelID == 11)
        #expect(follower.guildID == 5)
        #expect(follower.name == "news")
        #expect(follower.id == 40)
    }

    @Test func anOmittedTargetChannelBecomesNil() {
        // The core reports 0 for an omitted id, so the app model must not treat 0 as a channel.
        let follower = CoreDiscordClient.channelFollower(view(41))
        #expect(follower.webhookID == 41)
        #expect(follower.channelID == nil)
        #expect(follower.guildID == nil)
        #expect(follower.name == nil)
    }

    @Test func aZeroChannelLoadsNothing() async {
        let model = AppModel(service: MockDiscordClient())
        await model.loadChannelFollowers(0)
        #expect(model.channelFollowers.isEmpty)
        #expect(model.channelFollowersError == nil)
    }

    @Test func theListIsFilledFromTheService() async {
        let service = MockDiscordClient()
        await service.seedFollower(ChannelFollower(webhookID: 40, channelID: 11), of: 10)
        await service.seedFollower(ChannelFollower(webhookID: 41, channelID: 12), of: 10)
        let model = AppModel(service: service)
        await model.loadChannelFollowers(10)
        #expect(model.channelFollowers[10]?.map(\.webhookID) == [40, 41])
        #expect(model.channelFollowersError == nil)
        #expect(model.isLoadingChannelFollowers == false)
    }

    @Test func anUnfollowRemovesOnlyThatRow() async {
        let service = MockDiscordClient()
        await service.seedFollower(ChannelFollower(webhookID: 40, channelID: 11), of: 10)
        await service.seedFollower(ChannelFollower(webhookID: 41, channelID: 12), of: 10)
        let model = AppModel(service: service)
        await model.loadChannelFollowers(10)
        #expect(await model.unfollowChannel(10, webhook: 40))
        #expect(model.channelFollowers[10]?.map(\.webhookID) == [41])
        #expect(model.unfollowingWebhooks.isEmpty)
    }

    @Test func aRefusedUnfollowKeepsTheRow() async {
        let service = MockDiscordClient()
        await service.seedFollower(ChannelFollower(webhookID: 40, channelID: 11), of: 10)
        let model = AppModel(service: service)
        await model.loadChannelFollowers(10)
        // A webhook the server never handed out is refused, so the list stays truthful.
        #expect(await model.unfollowChannel(10, webhook: 99) == false)
        #expect(model.channelFollowers[10]?.map(\.webhookID) == [40])
        #expect(model.channelFollowersError != nil)
        #expect(model.unfollowingWebhooks.isEmpty)
    }

    @Test func aZeroIdUnfollowIsRefusedWithoutARequest() async {
        let model = AppModel(service: MockDiscordClient())
        #expect(await model.unfollowChannel(0, webhook: 40) == false)
        #expect(await model.unfollowChannel(10, webhook: 0) == false)
        #expect(model.channelFollowersError == nil)
    }

    @Test func aFollowBecomesAFollowerEntry() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
        let channels = try await service.channels(guild: guild)
        let source = try #require(channels.first { $0.kind == .announcement })
        let target = try #require(channels.first { $0.kind == .text && $0.id != source.id })
        // The mock records a follow as a follower, so the list reflects this session.
        #expect(await model.followAnnouncementChannel(source.id, into: target.id))
        await model.loadChannelFollowers(source.id)
        #expect(model.channelFollowers[source.id]?.count == 1)
        #expect(model.channelFollowers[source.id]?.first?.channelID == target.id)
    }
}
