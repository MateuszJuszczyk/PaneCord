import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct SlowmodeTests {
    private func firstGuildID(_ model: AppModel) -> Snowflake? {
        for node in model.guildNodes {
            if case .guild(let value) = node { return value.id }
        }
        return nil
    }

    private func channel(_ model: AppModel, guild: Snowflake, named name: String) -> Channel? {
        (model.channelsByGuild[guild] ?? []).first { $0.name == name }
    }

    @Test func mockChannelsCarrySlowmode() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let announcements = try #require(channel(model, guild: guild, named: "announcements"))
        let general = try #require(channel(model, guild: guild, named: "general"))
        #expect(announcements.slowmode == 5)
        #expect(general.slowmode == 0)
    }

    @Test func cooldownStartsOnlyForChannelsWithSlowmode() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let announcements = try #require(channel(model, guild: guild, named: "announcements"))
        let general = try #require(channel(model, guild: guild, named: "general"))
        await model.select(scope: .guild(guild))
        await model.select(channel: announcements.id)
        #expect(model.slowmodeSeconds(for: announcements.id) == 5)

        await model.selectFriends() // The send may finish after the user leaves the guild.
        let now = Date()
        model.noteSent(to: general.id, now: now)
        #expect(model.slowmodeRemaining(for: general.id, now: now) == 0)

        model.noteSent(to: announcements.id, now: now)
        #expect(model.slowmodeRemaining(for: announcements.id, now: now) == 5)
        #expect(model.slowmodeRemaining(for: announcements.id, now: now.addingTimeInterval(3)) == 2)
        #expect(model.slowmodeRemaining(for: announcements.id, now: now.addingTimeInterval(5)) == 0)
        #expect(model.slowmodeRemaining(for: announcements.id, now: now.addingTimeInterval(60)) == 0)
    }

    @Test func unknownChannelHasNoSlowmode() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.slowmodeSeconds(for: 0) == 0)
        #expect(model.slowmodeRemaining(for: 0) == 0)
    }

    @Test func editChannelAppliesSlowmodeAndRejectsOversize() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let general = try #require(channel(model, guild: guild, named: "general"))
        #expect(await model.editChannel(general, name: nil, topic: nil, clearTopic: false, slowmode: 30, nsfw: nil))
        let updated = try #require(channel(model, guild: guild, named: "general"))
        #expect(updated.slowmode == 30)
        #expect(await model.editChannel(general, name: nil, topic: nil, clearTopic: false, slowmode: 21_601, nsfw: nil) == false)
    }

    @Test func slowmodeLabelsMatchTheDiscordChoices() {
        #expect(ChannelEditView.slowmodeLabel(0) == "Off")
        #expect(ChannelEditView.slowmodeLabel(5) == "5 seconds")
        #expect(ChannelEditView.slowmodeLabel(60) == "1 minute")
        #expect(ChannelEditView.slowmodeLabel(300) == "5 minutes")
        #expect(ChannelEditView.slowmodeLabel(3600) == "1 hour")
        #expect(ChannelEditView.slowmodeLabel(21600) == "6 hours")
    }
}
