import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose widget writes always fail, so the model's error path is reachable.
private struct FailingWidgetService: DiscordClientService {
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
    func guildWidgetSettings(guild: Snowflake) async throws -> GuildWidgetSettings {
        throw DiscordServiceError.sendFailed("widget writes unavailable")
    }
    func modifyGuildWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async throws -> GuildWidgetSettings {
        throw DiscordServiceError.sendFailed("widget writes unavailable")
    }
}

@Test func theMockStartsDisabledAndDropsTheChannelWhenDisabled() async throws {
    let service = MockDiscordClient()
    let guild = try await service.guilds().first?.allGuilds.first?.id
    let id = try #require(guild)
    #expect(try await service.guildWidgetSettings(guild: id) == GuildWidgetSettings())
    let enabled = try await service.modifyGuildWidget(guild: id, enabled: true, channel: 5)
    #expect(enabled == GuildWidgetSettings(enabled: true, channelID: 5))
    let disabled = try await service.modifyGuildWidget(guild: id, enabled: false, channel: 5)
    #expect(disabled == GuildWidgetSettings(enabled: false, channelID: nil))
}

@Test func theMockServesNoPublicPayloadWhileDisabled() async throws {
    let service = MockDiscordClient()
    let id = try #require(try await service.guilds().first?.allGuilds.first?.id)
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.guildWidget(guild: id)
    }
    _ = try await service.modifyGuildWidget(guild: id, enabled: true, channel: 5)
    let widget = try await service.guildWidget(guild: id)
    #expect(!widget.name.isEmpty)
    #expect(widget.instantInvite != nil)
    #expect(widget.presenceCount == widget.members.count)
    #expect(widget.channels.allSatisfy { !$0.name.isEmpty })
}

@Test func theMockRejectsAZeroGuildAndAZeroChannel() async {
    let service = MockDiscordClient()
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.guildWidgetSettings(guild: 0)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.modifyGuildWidget(guild: 9, enabled: true, channel: 0)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.guildWidget(guild: 0)
    }
}

@MainActor
@Test func loadingAWidgetCachesSettingsAndThePreview() async throws {
    let service = MockDiscordClient()
    let id = try #require(try await service.guilds().first?.allGuilds.first?.id)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.loadWidget(guild: id)
    #expect(model.widgetSettingsByGuild[id] == GuildWidgetSettings())
    // A disabled widget has no public payload, so the preview stays empty rather than
    // reporting a failure.
    #expect(model.widgetByGuild[id] == nil)
    #expect(model.widgetError == nil)
}

@MainActor
@Test func savingAWidgetEnablesItAndReloadsThePreview() async throws {
    let service = MockDiscordClient()
    let id = try #require(try await service.guilds().first?.allGuilds.first?.id)
    let model = AppModel(service: service, persistsAppearance: false)
    #expect(await model.saveWidget(guild: id, enabled: true, channel: 5))
    #expect(model.widgetSettingsByGuild[id] == GuildWidgetSettings(enabled: true, channelID: 5))
    #expect(model.widgetByGuild[id] != nil)
    #expect(model.widgetError == nil)
    #expect(await model.saveWidget(guild: id, enabled: false, channel: 5))
    #expect(model.widgetSettingsByGuild[id] == GuildWidgetSettings())
    #expect(model.widgetByGuild[id] == nil)
}

@MainActor
@Test func aFailedWidgetWriteReportsTheErrorAndKeepsTheOldSettings() async {
    let model = AppModel(service: FailingWidgetService(), persistsAppearance: false)
    #expect(await model.saveWidget(guild: 9, enabled: true, channel: 5) == false)
    #expect(model.widgetSettingsByGuild[9] == nil)
    #expect(model.widgetError != nil)
    await model.loadWidget(guild: 9)
    #expect(model.widgetError != nil)
}

@MainActor
@Test func aZeroGuildIsRejectedWithoutCallingTheService() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    #expect(await model.saveWidget(guild: 0, enabled: true, channel: 5) == false)
    #expect(model.widgetError != nil)
    await model.loadWidget(guild: 0)
    #expect(model.widgetError != nil)
}

@Test func theProjectionMapsSettingsAndThePublicPayload() {
    let settings = CoreDiscordClient.widgetSettings(
        GuildWidgetSettingsView(enabled: true, channelId: 5))
    #expect(settings == GuildWidgetSettings(enabled: true, channelID: 5))
    #expect(CoreDiscordClient.widgetSettings(GuildWidgetSettingsView(enabled: false, channelId: nil))
            == GuildWidgetSettings())

    let widget = CoreDiscordClient.widget(GuildWidgetView(
        name: "PaneCord",
        instantInvite: "https://discord.gg/panecord",
        presenceCount: 3,
        channels: [WidgetChannelView(id: 5, name: "general", position: 2)],
        members: [WidgetMemberView(username: "jordan", status: "online", avatarUrl: nil),
                  WidgetMemberView(username: "sam", status: "not-a-status", avatarUrl: nil),
                  WidgetMemberView(username: "kim", status: nil, avatarUrl: nil)]))
    #expect(widget.name == "PaneCord")
    #expect(widget.instantInvite?.host == "discord.gg")
    #expect(widget.presenceCount == 3)
    #expect(widget.channels == [WidgetChannel(id: 5, name: "general", position: 2)])
    // An unrecognised or absent status reads as unknown rather than taking a default.
    #expect(widget.members.map(\.status) == [.online, .unknown, .unknown])
}

@Test func theProjectionDropsAnUnparseableInviteAndAvatar() {
    let widget = CoreDiscordClient.widget(GuildWidgetView(
        name: "PaneCord", instantInvite: "", presenceCount: 0, channels: [],
        members: [WidgetMemberView(username: "jordan", status: nil, avatarUrl: "http://[")]))
    #expect(widget.instantInvite == nil)
    #expect(widget.members[0].avatarURL == nil)
}

@Test func presenceTextReadsAsASentence() {
    #expect(GuildWidget(presenceCount: 1).presenceText == "1 member online")
    #expect(GuildWidget(presenceCount: 12).presenceText == "12 members online")
    #expect(GuildWidget(presenceCount: 0).presenceText == "0 members online")
}
