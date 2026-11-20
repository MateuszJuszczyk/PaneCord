import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct StageInvitePermissionTests {
    private func stageChannel(_ model: AppModel) async throws -> Channel {
        let guild = try #require(model.guildNodes.first?.allGuilds.first)
        let channels = try #require(model.channelsByGuild[guild.id])
        return try #require(channels.first { $0.kind == .stage })
    }

    /// A model whose account holds `MUTE_MEMBERS` in the seeded guild.
    private func moderator() async throws -> (MockDiscordClient, AppModel, Channel) {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let stage = try await stageChannel(model)
        await service.mockGrantMuteMembers(guild: stage.guildID)
        return (service, model, stage)
    }

    @Test func theRoleBitfieldGrantsTheMicrophoneWhenNoOverwriteSaysOtherwise() async throws {
        let (_, model, stage) = try await moderator()
        #expect(await model.canInviteToSpeak(channel: stage.id))
    }

    @Test func anAccountWithoutTheBitIsDenied() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let stage = try await stageChannel(model)
        #expect(!(await model.canInviteToSpeak(channel: stage.id)))
    }

    @Test func aChannelOverwriteCanTakeTheMicrophoneAway() async throws {
        let (service, model, stage) = try await moderator()
        #expect(await model.canInviteToSpeak(channel: stage.id))
        await service.setChannelPermission(.muteMembers, channel: stage.id, state: .denied)
        #expect(!(await model.canInviteToSpeak(channel: stage.id)))
    }

    @Test func anIncompleteProjectionIsNeverReadAsGranted() async throws {
        let (service, model, stage) = try await moderator()
        await service.setChannelPermission(.muteMembers, channel: stage.id, state: .unknown)
        #expect(!(await model.canInviteToSpeak(channel: stage.id)))
        // A channel the account cannot see has no answer either.
        #expect(!(await model.canInviteToSpeak(channel: 999)))
    }

    @Test func theAnswerIsScopedToOneChannel() async throws {
        let (service, model, stage) = try await moderator()
        let guild = try #require(model.guildNodes.first?.allGuilds.first)
        let other = try #require(model.channelsByGuild[guild.id]?.first { $0.kind == .voice })
        await service.setChannelPermission(.muteMembers, channel: stage.id, state: .denied)
        // Denying one channel must not deny another.
        #expect(!(await model.canInviteToSpeak(channel: stage.id)))
        #expect(await model.canInviteToSpeak(channel: other.id))
    }
}

@MainActor @Suite struct ForumTagPermissionTests {
    private func forumChannel(_ model: AppModel) async throws -> Channel {
        let guild = try #require(model.guildNodes.first?.allGuilds.first)
        let channels = try #require(model.channelsByGuild[guild.id])
        return try #require(channels.first { $0.kind == .forum })
    }

    @Test func managingTagsNeedsManageChannelsInThatChannel() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let forum = try await forumChannel(model)
        // The seeded account holds no MANAGE_CHANNELS.
        #expect(!(await model.canManageForumTags(channel: forum.id)))
        await service.setChannelPermission(.manageChannels, channel: forum.id, state: .allowed)
        #expect(await model.canManageForumTags(channel: forum.id))
    }

    @Test func anOverwriteCanTakeManageChannelsAway() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let forum = try await forumChannel(model)
        await service.setChannelPermission(.manageChannels, channel: forum.id, state: .allowed)
        #expect(await model.canManageForumTags(channel: forum.id))
        await service.setChannelPermission(.manageChannels, channel: forum.id, state: .denied)
        #expect(!(await model.canManageForumTags(channel: forum.id)))
    }

    @Test func anUnknownChannelIsNeverReadAsGranted() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        #expect(!(await model.canManageForumTags(channel: 999)))
    }
}
