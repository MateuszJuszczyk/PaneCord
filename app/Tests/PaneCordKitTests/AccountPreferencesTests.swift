import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose settings writes always fail, so the model's error path is reachable.
private struct FailingSettingsService: DiscordClientService {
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
    func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User {
        try await base.modifyCurrentUser(username: username, globalName: globalName,
                                         avatar: avatar, clearAvatar: clearAvatar)
    }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        throw DiscordServiceError.sendFailed("account writes unavailable")
    }
}

/// Fails the first settings write, then delegates, so a cleared error is observable.
private actor FlakySettingsService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failuresLeft = 1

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
    func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User {
        try await base.modifyCurrentUser(username: username, globalName: globalName,
                                         avatar: avatar, clearAvatar: clearAvatar)
    }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw DiscordServiceError.sendFailed("account writes unavailable")
        }
        try await base.modifyUserSettings(patch)
    }
    func userSettings() async -> UserSettings? { await base.userSettings() }
}

/// Every preference set to a non-default value, so a dropped field is visible.
private let everyPreference = UserSettings(theme: "light", locale: "en-GB", messageDisplayCompact: true,
                                           inlineAttachmentMedia: false, renderEmbeds: false,
                                           gifAutoPlay: false, animateEmoji: false,
                                           explicitContentFilter: 2,
                                           friendSourceFlags: FriendSourceFlags(all: true, mutualGuilds: false,
                                                                                mutualFriends: true),
                                           defaultGuildsRestricted: true, restrictedGuilds: [5, 7],
                                           allowAccessibilityDetection: false, detectPlatformAccounts: true,
                                           passwordless: false, contactSyncEnabled: true,
                                           activityJoiningRestricted: false, viewNsfwGuilds: true,
                                           viewNsfwCommands: false, developerMode: true,
                                           disableGamesTab: false, enableTtsCommand: true,
                                           streamNotificationsEnabled: false, showCurrentGame: true,
                                           filterRequests: nil, unfilteredGuilds: [])

private let everyPreferencePatch = AccountSettingsPatch(theme: "light", locale: "en-GB",
                                                        messageDisplayCompact: true,
                                                        inlineAttachmentMedia: false, renderEmbeds: false,
                                                        gifAutoPlay: false, animateEmoji: false,
                                                        explicitContentFilter: 2,
                                                        friendSourceFlags: FriendSourceFlags(all: true,
                                                                                             mutualGuilds: false,
                                                                                             mutualFriends: true),
                                                        defaultGuildsRestricted: true,
                                                        restrictedGuilds: [5, 7],
                                                        allowAccessibilityDetection: false,
                                                        detectPlatformAccounts: true,
                                                        passwordless: false, contactSyncEnabled: true,
                                                        activityJoiningRestricted: false,
                                                        viewNsfwGuilds: true, viewNsfwCommands: false,
                                                        developerMode: true, disableGamesTab: false,
                                                        enableTtsCommand: true,
                                                        streamNotificationsEnabled: false,
                                                        showCurrentGame: true)

/// The same preferences as the core projects them.
private let everyPreferenceView = UserSettingsView(theme: "light", locale: "en-GB",
                                                   messageDisplayCompact: true,
                                                   inlineAttachmentMedia: false, renderEmbeds: false,
                                                   gifAutoPlay: false, animateEmoji: false,
                                                   explicitContentFilter: 2,
                                                   friendSourceFlags: FriendSourceFlagsView(all: true,
                                                                                            mutualGuilds: false,
                                                                                            mutualFriends: true),
                                                   defaultGuildsRestricted: true,
                                                   restrictedGuilds: [5, 7],
                                                   filterRequests: nil, unfilteredGuilds: [],
                                                   allowAccessibilityDetection: false,
                                                   detectPlatformAccounts: true,
                                                   passwordless: false, contactSyncEnabled: true,
                                                   activityJoiningRestricted: false,
                                                   viewNsfwGuilds: true, viewNsfwCommands: false,
                                                   developerMode: true, disableGamesTab: false,
                                                   enableTtsCommand: true,
                                                   streamNotificationsEnabled: false,
                                                   showCurrentGame: true)

/// Every field the core has not reported.
private let unreportedPreferenceView = UserSettingsView(theme: nil, locale: nil,
                                                        messageDisplayCompact: nil,
                                                        inlineAttachmentMedia: nil, renderEmbeds: nil,
                                                        gifAutoPlay: nil, animateEmoji: nil,
                                                        explicitContentFilter: nil,
                                                        friendSourceFlags: nil,
                                                        defaultGuildsRestricted: nil,
                                                        restrictedGuilds: [],
                                                        filterRequests: nil, unfilteredGuilds: [],
                                                        allowAccessibilityDetection: nil,
                                                        detectPlatformAccounts: nil,
                                                        passwordless: nil, contactSyncEnabled: nil,
                                                        activityJoiningRestricted: nil,
                                                        viewNsfwGuilds: nil, viewNsfwCommands: nil,
                                                        developerMode: nil, disableGamesTab: nil,
                                                        enableTtsCommand: nil,
                                                        streamNotificationsEnabled: nil,
                                                        showCurrentGame: nil)

@MainActor @Suite struct AccountPreferencesTests {
    @Test func mockReflectsAPreferenceWrite() async throws {
        let mock = MockDiscordClient()
        let seeded = await mock.userSettings()
        #expect(seeded == UserSettings())

        try await mock.modifyUserSettings(everyPreferencePatch)
        let stored = try #require(await mock.userSettings())
        #expect(stored == everyPreference)

        // A later write leaves the preferences it does not supply alone.
        try await mock.modifyUserSettings(AccountSettingsPatch(theme: "dark"))
        let merged = try #require(await mock.userSettings())
        #expect(merged.theme == "dark")
        #expect(merged.locale == "en-GB")
        #expect(merged.messageDisplayCompact == true)
        #expect(merged.animateEmoji == false)
    }

    @Test func modelFoldsTheWriteIntoTheProjection() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.userSettings == UserSettings())

        await model.setUserSettings(everyPreferencePatch)
        #expect(model.accountSettingsError == nil)
        #expect(model.userSettings == everyPreference)
    }

    @Test func preferenceWriteFailureSurfacesAndClears() async throws {
        let failing = AppModel(service: FailingSettingsService(), persistsAppearance: false)
        await failing.bootstrap()
        await failing.setUserSettings(AccountSettingsPatch(theme: "light"))
        #expect(failing.accountSettingsError != nil)
        #expect(failing.userSettings == nil)

        let flaky = AppModel(service: FlakySettingsService(), persistsAppearance: false)
        await flaky.bootstrap()
        await flaky.setUserSettings(AccountSettingsPatch(theme: "light"))
        #expect(flaky.accountSettingsError != nil)
        await flaky.setUserSettings(AccountSettingsPatch(theme: "light"))
        #expect(flaky.accountSettingsError == nil)
        #expect(flaky.userSettings?.theme == "light")
    }

    @Test func projectionMapsEveryPreference() {
        let snapshot = AccountProjection(user: nil, guilds: [], folders: [], privateChannels: [],
                                         applicationIds: [],
                                         settings: everyPreferenceView, notes: [])
        #expect(CoreDiscordClient.userSettings(snapshot) == everyPreference)

        // A preference the core has not reported stays nil rather than taking a default.
        let unreported = AccountProjection(user: nil, guilds: [], folders: [], privateChannels: [],
                                           applicationIds: [],
                                           settings: unreportedPreferenceView, notes: [])
        #expect(CoreDiscordClient.userSettings(unreported) == UserSettings())
    }

    @Test func privacyWriteRoundTripsThroughTheMock() async throws {
        let mock = MockDiscordClient()
        try await mock.modifyUserSettings(AccountSettingsPatch(
            explicitContentFilter: 1,
            friendSourceFlags: FriendSourceFlags(all: false, mutualGuilds: true, mutualFriends: false),
            defaultGuildsRestricted: true,
            restrictedGuilds: [7, 5],
            developerMode: true))
        let stored = try #require(await mock.userSettings())
        #expect(stored.explicitContentFilter == 1)
        #expect(stored.friendSourceFlags == FriendSourceFlags(all: false, mutualGuilds: true,
                                                              mutualFriends: false))
        #expect(stored.defaultGuildsRestricted == true)
        #expect(stored.restrictedGuilds == [7, 5])
        #expect(stored.developerMode == true)
        // A field the write did not supply keeps its default.
        #expect(stored.viewNsfwGuilds == nil)
    }

    @Test func aPrivacyOnlyPatchIsNotEmpty() {
        #expect(!AccountSettingsPatch(explicitContentFilter: 0).isEmpty)
        #expect(!AccountSettingsPatch(restrictedGuilds: []).isEmpty)
        #expect(!AccountSettingsPatch(friendSourceFlags: FriendSourceFlags()).isEmpty)
        #expect(!AccountSettingsPatch(showCurrentGame: false).isEmpty)
        #expect(AccountSettingsPatch().isEmpty)
    }

    @Test func mergingFoldsEveryPrivacyField() {
        let merged = UserSettings().merging(everyPreferencePatch)
        #expect(merged == everyPreference)
    }
}
