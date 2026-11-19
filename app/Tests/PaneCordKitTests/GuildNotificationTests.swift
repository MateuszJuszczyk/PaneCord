import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose guild-notification calls always fail.
private struct FailingGuildNotificationService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func readGuildNotifications(guild: Snowflake) async throws -> GuildNotificationSettings {
        throw DiscordServiceError.sendFailed("settings unavailable")
    }
    func updateGuildNotifications(guild: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow?, clearMuteWindow: Bool, suppressEveryone: Bool?, suppressRoles: Bool?, mobilePush: Bool?) async throws -> GuildNotificationSettings {
        throw DiscordServiceError.sendFailed("settings unavailable")
    }
}

private func firstGuild(_ service: MockDiscordClient) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

@Test func theMockReadsADefaultAndPersistsEveryField() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let initial = try await service.readGuildNotifications(guild: guild)
    #expect(initial.known)
    #expect(initial.messageNotifications == 1)
    #expect(initial.muted == false)
    #expect(initial.mobilePush == true)
    #expect(initial.channelOverrideCount == 0)

    let window = ChannelMuteWindow(selectedTimeWindow: 3_600,
                                   endTime: Date().addingTimeInterval(3_600))
    let saved = try await service.updateGuildNotifications(
        guild: guild, messageNotifications: 2, muted: true, muteWindow: window,
        suppressEveryone: true, suppressRoles: true, mobilePush: false)
    #expect(saved.messageNotifications == 2)
    #expect(saved.muted == true)
    #expect(saved.muteWindow?.selectedTimeWindow == 3_600)
    #expect(saved.suppressEveryone == true)
    #expect(saved.suppressRoles == true)
    #expect(saved.mobilePush == false)

    // A second read returns what was written, not the default.
    let reread = try await service.readGuildNotifications(guild: guild)
    #expect(reread.messageNotifications == 2)
    #expect(reread.muted == true)
}

@Test func aPartialMockWriteLeavesTheOtherFieldsAlone() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    _ = try await service.updateGuildNotifications(
        guild: guild, messageNotifications: 0, muted: nil, muteWindow: nil,
        suppressEveryone: nil, suppressRoles: nil, mobilePush: nil)
    let settings = try await service.readGuildNotifications(guild: guild)
    #expect(settings.messageNotifications == 0)
    #expect(settings.muted == false)
    #expect(settings.mobilePush == true)
}

@Test func theMockRejectsAZeroGuildAndAnUnknownLevel() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.readGuildNotifications(guild: 0)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.updateGuildNotifications(
            guild: 0, messageNotifications: nil, muted: nil, muteWindow: nil,
            suppressEveryone: nil, suppressRoles: nil, mobilePush: nil)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.updateGuildNotifications(
            guild: guild, messageNotifications: 3, muted: nil, muteWindow: nil,
            suppressEveryone: nil, suppressRoles: nil, mobilePush: nil)
    }
}

@MainActor
@Test func loadingAndSavingGuildNotificationsUpdatesTheCache() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    #expect(model.guildNotificationsByGuild[guild] == nil)

    await model.loadGuildNotifications(guild: guild)
    #expect(model.guildNotificationsByGuild[guild]?.known == true)
    #expect(model.guildNotificationError == nil)

    let saved = await model.saveGuildNotifications(guild: guild, level: 2, mobilePush: false)
    #expect(saved?.messageNotifications == 2)
    #expect(model.guildNotificationsByGuild[guild]?.messageNotifications == 2)
    #expect(model.guildNotificationsByGuild[guild]?.mobilePush == false)
    #expect(model.guildNotificationError == nil)
}

@MainActor
@Test func mutingAndUnmutingAGuildWritesTheWindow() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.loadGuildNotifications(guild: guild)

    await model.muteGuild(guild, for: .untilTurnedBackOn)
    #expect(model.guildNotificationsByGuild[guild]?.muted == true)
    #expect(model.guildNotificationsByGuild[guild]?.muteWindow?.selectedTimeWindow == 0)

    await model.muteGuild(guild, for: ChannelMuteDuration.all[1])
    #expect(model.guildNotificationsByGuild[guild]?.muteWindow?.selectedTimeWindow == 3_600)
    #expect(model.guildNotificationsByGuild[guild]?.muteWindow?.endTime != nil)

    await model.unmuteGuild(guild)
    #expect(model.guildNotificationsByGuild[guild]?.muted == false)
    #expect(model.guildNotificationsByGuild[guild]?.muteWindow == nil)
}

@MainActor
@Test func aFailedGuildNotificationCallReportsTheErrorAndKeepsTheCache() async {
    let model = AppModel(service: FailingGuildNotificationService(), persistsAppearance: false)
    await model.loadGuildNotifications(guild: 5)
    #expect(model.guildNotificationError != nil)
    #expect(model.guildNotificationsByGuild[5] == nil)
    #expect(await model.saveGuildNotifications(guild: 5, level: 1) == nil)
    #expect(model.guildNotificationError != nil)
    #expect(model.guildNotificationsByGuild[5] == nil)
}

@MainActor
@Test func aZeroGuildIsRejectedForNotifications() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    await model.loadGuildNotifications(guild: 0)
    #expect(model.guildNotificationError != nil)
    #expect(model.guildNotificationsByGuild[0] == nil)
    #expect(await model.saveGuildNotifications(guild: 0, level: 1) == nil)
    #expect(model.guildNotificationError != nil)
}

@Test func theProjectionMapsEveryFieldAndTheWindow() {
    let settings = CoreDiscordClient.guildNotificationSettings(GuildNotificationSettingsView(
        known: true,
        messageNotifications: 2,
        muted: true,
        muteConfig: ChannelMuteConfig(selectedTimeWindow: 3_600, endTime: "2026-11-19T11:00:00Z"),
        suppressEveryone: true,
        suppressRoles: false,
        mobilePush: false,
        channelOverrideCount: 4))
    #expect(settings.known)
    #expect(settings.messageNotifications == 2)
    #expect(settings.muted == true)
    #expect(settings.muteWindow?.selectedTimeWindow == 3_600)
    #expect(settings.muteWindow?.endTime != nil)
    #expect(settings.suppressEveryone == true)
    #expect(settings.suppressRoles == false)
    #expect(settings.mobilePush == false)
    #expect(settings.channelOverrideCount == 4)
}

@Test func theProjectionKeepsAnUnparseableWindowDateNil() {
    let settings = CoreDiscordClient.guildNotificationSettings(GuildNotificationSettingsView(
        known: false, messageNotifications: nil, muted: nil,
        muteConfig: ChannelMuteConfig(selectedTimeWindow: 0, endTime: "not a date"),
        suppressEveryone: nil, suppressRoles: nil, mobilePush: nil,
        channelOverrideCount: 0))
    #expect(!settings.known)
    #expect(settings.muteWindow?.selectedTimeWindow == 0)
    #expect(settings.muteWindow?.endTime == nil)
    #expect(settings.messageNotifications == nil)
}

@Test func anUnreportedMuteFlagReadsAsNotMuted() {
    #expect(!GuildNotificationSettings(known: true).isMuted)
    #expect(GuildNotificationSettings(known: true, muted: true).isMuted)
    #expect(!GuildNotificationSettings(known: true, muted: false).isMuted)
}

@Test func theOverrideSummaryReadsAsASentence() {
    #expect(GuildNotificationSettings(known: true, channelOverrideCount: 0).overrideSummary
            == "No channel has its own settings.")
    #expect(GuildNotificationSettings(known: true, channelOverrideCount: 3).overrideSummary
            == "3 channels have their own settings.")
}

@Test func theLevelsCoverTheThreeGuildChoices() {
    #expect(GuildNotificationLevel.allCases.map(\.rawValue) == [0, 1, 2])
    #expect(GuildNotificationLevel.named(0) == .allMessages)
    #expect(GuildNotificationLevel.named(1) == .onlyMentions)
    #expect(GuildNotificationLevel.named(2) == .nothing)
    #expect(GuildNotificationLevel.named(3) == nil)
    #expect(GuildNotificationLevel.named(nil) == nil)
    #expect(GuildNotificationLevel.allMessages.title == "All messages")
    #expect(GuildNotificationLevel.onlyMentions.title == "@mentions only")
    #expect(GuildNotificationLevel.nothing.title == "Nothing")
}

@Test func theMuteDurationsIncludeTheIndefiniteWindow() {
    #expect(ChannelMuteDuration.all.contains(ChannelMuteDuration.untilTurnedBackOn))
    #expect(ChannelMuteDuration.untilTurnedBackOn.seconds == 0)
    #expect(ChannelMuteDuration.untilTurnedBackOn.window(from: Date()).endTime == nil)
    #expect(ChannelMuteDuration.all[1].window(from: Date()).endTime != nil)
}
