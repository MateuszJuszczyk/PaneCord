import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct MessageModerationTests {
    private func firstGuildID(_ model: AppModel) -> Snowflake? {
        for node in model.guildNodes {
            if case .guild(let value) = node { return value.id }
        }
        return nil
    }

    @Test func mockGrantsModerationOnMessageableChannelsOnly() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let channels = model.channelsByGuild[guild] ?? []
        let text = try #require(channels.first { $0.kind == .text })
        let voice = try #require(channels.first { $0.kind == .voice })
        let category = try #require(channels.first { $0.kind == .category })
        await model.select(scope: .guild(guild))
        #expect(model.canModerateMessages(in: text.id))
        // A voice channel has a text chat of its own, so its messages are moderated too.
        #expect(model.canModerateMessages(in: voice.id))
        #expect(model.canModerateMessages(in: category.id) == false)
    }

    @Test func moderationIsNotGrantedOutsideAGuildScope() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let text = try #require((model.channelsByGuild[guild] ?? []).first { $0.kind == .text })
        await model.select(scope: .home)
        #expect(model.canModerateMessages(in: text.id) == false)
    }

    @Test func moderationIsNotGrantedWithoutAProjection() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.canModerateMessages(in: 0) == false)
    }

    @Test func moderateDeleteRemovesAnotherMembersMessage() async throws {
        let model = AppModel(service: MockDiscordClient(messagesPerChannel: 6), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let text = try #require((model.channelsByGuild[guild] ?? []).first { $0.kind == .text })
        await model.select(scope: .guild(guild))
        await model.select(channel: text.id)
        let timeline = model.timeline(for: text.id)
        let me = try #require(model.currentUser)
        let other = try #require(timeline.messages.first { $0.author.id != me.id && $0.delivery == .sent })
        #expect(await timeline.moderateDelete(id: other.id))
        #expect(timeline.messages.contains { $0.id == other.id } == false)
    }

    @Test func moderateDeleteRefusesUnknownAndLocalMessages() async throws {
        let model = AppModel(service: MockDiscordClient(messagesPerChannel: 4), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let text = try #require((model.channelsByGuild[guild] ?? []).first { $0.kind == .text })
        await model.select(scope: .guild(guild))
        await model.select(channel: text.id)
        let timeline = model.timeline(for: text.id)
        #expect(await timeline.moderateDelete(id: 0) == false)
        #expect(await timeline.moderateDelete(id: 9_999_999_999) == false)
    }
}
