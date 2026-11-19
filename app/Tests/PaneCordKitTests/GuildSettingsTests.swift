import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose server-settings writes fail on demand, so the model's error path
/// is reachable without a second service implementation.
private actor SettingsFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true

    func setFailing(_ value: Bool) { failing = value }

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
    func guildSettings(guild: Snowflake) async -> GuildSettings? {
        await base.guildSettings(guild: guild)
    }
    func modifyGuild(guild: Snowflake, patch: GuildSettingsPatch) async throws -> GuildSettings {
        if failing { throw DiscordServiceError.sendFailed("settings writes unavailable") }
        return try await base.modifyGuild(guild: guild, patch: patch)
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

@MainActor @Suite struct GuildSettingsTests {
    @Test func theMockSeedsACommunityServerWithEveryField() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let settings = try #require(await mock.guildSettings(guild: guild))

        #expect(settings.name == "PaneCord", "the first guild in the rail is the community one")
        #expect(settings.ownerID != nil)
        #expect(settings.iconURL != nil)
        #expect(settings.bannerURL != nil)
        #expect(settings.description == "A place to talk about the app.")
        #expect(settings.verificationLevel == 2)
        #expect(settings.defaultMessageNotifications == 1)
        #expect(settings.explicitContentFilter == 2)
        #expect(settings.afkChannelID == 3)
        #expect(settings.afkTimeout == 300)
        #expect(settings.systemChannelID == 2)
        #expect(settings.systemChannelFlags == 1)
        #expect(settings.mfaLevel == 0)
        #expect(settings.preferredLocale == "en-GB")
        #expect(settings.isCommunity)
    }

    @Test func theMockReportsNoSettingsForAnUnknownGuild() async throws {
        let mock = MockDiscordClient()
        #expect(await mock.guildSettings(guild: 0) == nil)
    }

    @Test func theMockFoldsEveryFieldOfAPatch() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let patch = GuildSettingsPatch(
            name: "Renamed", icon: "data:image/png;base64,AAAA", clearIcon: false,
            banner: nil, clearBanner: true,
            splash: "data:image/png;base64,BBBB", clearSplash: false,
            description: "A new description", clearDescription: false,
            verificationLevel: 4, defaultMessageNotifications: 0, explicitContentFilter: 1,
            afkChannelID: 9, clearAFKChannel: false, afkTimeout: 3600,
            systemChannelID: nil, clearSystemChannel: true,
            systemChannelFlags: 3, mfaLevel: 1, preferredLocale: "pl")

        let updated = try await mock.modifyGuild(guild: guild, patch: patch)
        #expect(updated.name == "Renamed")
        #expect(updated.iconURL == URL(string: "data:image/png;base64,AAAA"))
        #expect(updated.bannerURL == nil, "clearBanner wins over the absent banner")
        #expect(updated.splashURL == URL(string: "data:image/png;base64,BBBB"))
        #expect(updated.description == "A new description")
        #expect(updated.verificationLevel == 4)
        #expect(updated.defaultMessageNotifications == 0)
        #expect(updated.explicitContentFilter == 1)
        #expect(updated.afkChannelID == 9)
        #expect(updated.afkTimeout == 3600)
        #expect(updated.systemChannelID == nil, "clearSystemChannel wins over the absent channel")
        #expect(updated.systemChannelFlags == 3)
        #expect(updated.mfaLevel == 1)
        #expect(updated.preferredLocale == "pl")
        #expect(updated.features == ["COMMUNITY", "NEWS"], "a patch never touches the features")
    }

    @Test func theMockKeepsAWriteForTheNextRead() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        _ = try await mock.modifyGuild(guild: guild, patch: GuildSettingsPatch(name: "Persisted"))
        #expect(await mock.guildSettings(guild: guild)?.name == "Persisted")
    }

    @Test func theMockRejectsAnEmptyPatchAndAnUnknownGuild() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.modifyGuild(guild: guild, patch: GuildSettingsPatch())
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.modifyGuild(guild: 0, patch: GuildSettingsPatch(name: "Nope"))
        }
    }

    @Test func anEmptyPatchIsEmptyForEveryField() {
        #expect(GuildSettingsPatch().isEmpty)
        // Each field on its own makes the patch non-empty, including the clear flags.
        let nonEmpty: [GuildSettingsPatch] = [
            GuildSettingsPatch(name: "x"),
            GuildSettingsPatch(icon: "data:image/png;base64,AA"),
            GuildSettingsPatch(clearIcon: true),
            GuildSettingsPatch(banner: "data:image/png;base64,AA"),
            GuildSettingsPatch(clearBanner: true),
            GuildSettingsPatch(splash: "data:image/png;base64,AA"),
            GuildSettingsPatch(clearSplash: true),
            GuildSettingsPatch(description: "x"),
            GuildSettingsPatch(clearDescription: true),
            GuildSettingsPatch(verificationLevel: 0),
            GuildSettingsPatch(defaultMessageNotifications: 0),
            GuildSettingsPatch(explicitContentFilter: 0),
            GuildSettingsPatch(afkChannelID: 1),
            GuildSettingsPatch(clearAFKChannel: true),
            GuildSettingsPatch(afkTimeout: 60),
            GuildSettingsPatch(systemChannelID: 1),
            GuildSettingsPatch(clearSystemChannel: true),
            GuildSettingsPatch(systemChannelFlags: 0),
            GuildSettingsPatch(mfaLevel: 0),
            GuildSettingsPatch(preferredLocale: "en-US"),
        ]
        for patch in nonEmpty {
            #expect(!patch.isEmpty)
        }
    }

    @Test func theNameErrorFollowsTheCoreLengthRule() {
        #expect(GuildSettingsValidation.nameError("ab") == nil)
        #expect(GuildSettingsValidation.nameError(String(repeating: "a", count: 100)) == nil)
        #expect(GuildSettingsValidation.nameError("a") != nil)
        #expect(GuildSettingsValidation.nameError(String(repeating: "a", count: 101)) != nil)
        #expect(GuildSettingsValidation.nameError("") != nil)
    }

    @Test func theDescriptionErrorFollowsTheCoreLengthRule() {
        #expect(GuildSettingsValidation.descriptionError("") == nil)
        #expect(GuildSettingsValidation.descriptionError(String(repeating: "a", count: 300)) == nil)
        #expect(GuildSettingsValidation.descriptionError(String(repeating: "a", count: 301)) != nil)
    }

    @Test func everyAFKTimeoutHasATitle() {
        #expect(GuildSettingsValidation.afkTimeouts == [60, 300, 900, 1800, 3600])
        for seconds in GuildSettingsValidation.afkTimeouts {
            let title = GuildSettingsValidation.timeoutTitle(seconds)
            #expect(!title.isEmpty)
            #expect(title != LocalizedString.string("members.settings.timeout.seconds", Int(seconds)),
                    "a preset never falls back to the seconds format")
        }
        #expect(GuildSettingsValidation.timeoutTitle(120)
                == LocalizedString.string("members.settings.timeout.seconds", 120))
    }

    @Test func theNearestTimeoutSnapsToAPreset() {
        #expect(GuildSettingsValidation.nearestTimeout(nil) == 300)
        #expect(GuildSettingsValidation.nearestTimeout(60) == 60)
        #expect(GuildSettingsValidation.nearestTimeout(90) == 60)
        #expect(GuildSettingsValidation.nearestTimeout(200) == 300)
        #expect(GuildSettingsValidation.nearestTimeout(3_600) == 3_600)
        #expect(GuildSettingsValidation.nearestTimeout(99_999) == 3_600)
    }

    @Test func theModelCachesALoad() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        #expect(model.guildSettingsByGuild[guild] == nil)
        let loaded = try #require(await model.guildSettings(for: guild))
        #expect(loaded.name == "PaneCord")
        #expect(model.guildSettingsByGuild[guild] == loaded)
        #expect(model.guildSettingsError == nil)
    }

    @Test func theModelFoldsAWriteIntoTheCacheAndTheRail() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        _ = await model.guildSettings(for: guild)

        let saved = await model.updateGuildSettings(GuildSettingsPatch(name: "Renamed Server"), guild: guild)
        #expect(saved)
        #expect(model.guildSettingsError == nil)
        #expect(model.guildSettingsByGuild[guild]?.name == "Renamed Server")
        #expect(model.allGuilds.first { $0.id == guild }?.name == "Renamed Server",
                "the rail shows the new name without a refresh")
        #expect(model.isSavingGuildSettings == false)
    }

    @Test func theModelRejectsAnEmptyPatchWithoutCallingTheService() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        let saved = await model.updateGuildSettings(GuildSettingsPatch(), guild: guild)
        #expect(saved == false)
        #expect(model.guildSettingsError != nil)
        #expect(model.guildSettingsByGuild[guild] == nil, "a rejected write caches nothing")
    }

    @Test func theModelSurfacesAWriteErrorAndClearsItOnTheNextSuccess() async throws {
        let service = SettingsFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        let failed = await model.updateGuildSettings(GuildSettingsPatch(name: "Nope"), guild: guild)
        #expect(failed == false)
        #expect(model.guildSettingsError != nil)
        #expect(model.guildSettingsByGuild[guild] == nil)

        await service.setFailing(false)
        let saved = await model.updateGuildSettings(GuildSettingsPatch(name: "Works"), guild: guild)
        #expect(saved)
        #expect(model.guildSettingsError == nil)
        #expect(model.guildSettingsByGuild[guild]?.name == "Works")
    }

    @Test func theProjectionMapsEveryField() throws {
        let settings = CoreDiscordClient.guildSettings(GuildSettingsView(
            id: 42, name: "Mapped", ownerId: 7,
            iconUrl: "https://cdn.discordapp.com/icons/42/a.webp",
            bannerUrl: "https://cdn.discordapp.com/banners/42/b.webp",
            splashUrl: "https://cdn.discordapp.com/splashes/42/c.webp",
            description: "A description",
            verificationLevel: 3, defaultMessageNotifications: 1, explicitContentFilter: 2,
            afkChannelId: 11, afkTimeout: 900, systemChannelId: 12,
            systemChannelFlags: 2, mfaLevel: 1, preferredLocale: "de",
            features: ["COMMUNITY"]))

        #expect(settings.id == 42)
        #expect(settings.name == "Mapped")
        #expect(settings.ownerID == 7)
        #expect(settings.iconURL == URL(string: "https://cdn.discordapp.com/icons/42/a.webp"))
        #expect(settings.bannerURL == URL(string: "https://cdn.discordapp.com/banners/42/b.webp"))
        #expect(settings.splashURL == URL(string: "https://cdn.discordapp.com/splashes/42/c.webp"))
        #expect(settings.description == "A description")
        #expect(settings.verificationLevel == 3)
        #expect(settings.defaultMessageNotifications == 1)
        #expect(settings.explicitContentFilter == 2)
        #expect(settings.afkChannelID == 11)
        #expect(settings.afkTimeout == 900)
        #expect(settings.systemChannelID == 12)
        #expect(settings.systemChannelFlags == 2)
        #expect(settings.mfaLevel == 1)
        #expect(settings.preferredLocale == "de")
        #expect(settings.isCommunity)
    }

    @Test func theProjectionToleratesAnEmptyView() throws {
        let settings = CoreDiscordClient.guildSettings(GuildSettingsView(
            id: 1, name: "Bare", ownerId: nil, iconUrl: nil, bannerUrl: nil, splashUrl: nil,
            description: nil, verificationLevel: nil, defaultMessageNotifications: nil,
            explicitContentFilter: nil, afkChannelId: nil, afkTimeout: nil, systemChannelId: nil,
            systemChannelFlags: nil, mfaLevel: nil, preferredLocale: nil, features: []))

        #expect(settings.iconURL == nil)
        #expect(settings.verificationLevel == nil)
        #expect(settings.afkTimeout == nil)
        #expect(settings.features.isEmpty)
        #expect(settings.isCommunity == false)
    }
}
