import Foundation
import Testing
@testable import PaneCordKit

/// Counts the patches that were actually applied, so a rejected patch can be shown never
/// to become a service call.
private actor CountingAccountService: DiscordClientService {
    private let base = MockDiscordClient()
    private(set) var profileCalls = 0
    private(set) var settingsCalls = 0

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
        let user = try await base.modifyCurrentUser(username: username, globalName: globalName,
                                                    avatar: avatar, clearAvatar: clearAvatar)
        profileCalls += 1
        return user
    }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        try await base.modifyUserSettings(patch)
        settingsCalls += 1
    }
}

/// A mock account whose account writes always fail, so the model's error path is reachable.
private struct AccountFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    init() {}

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
        throw DiscordServiceError.sendFailed("account writes unavailable")
    }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        throw DiscordServiceError.sendFailed("account writes unavailable")
    }
}

/// Fails the first account write, then delegates, so a cleared error is observable.
private actor FlakyAccountService: DiscordClientService {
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
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw DiscordServiceError.sendFailed("account writes unavailable")
        }
        return try await base.modifyCurrentUser(username: username, globalName: globalName,
                                                avatar: avatar, clearAvatar: clearAvatar)
    }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        try await base.modifyUserSettings(patch)
    }
}

@MainActor @Suite struct MyAccountTests {
    @Test func mockRoundTripsAProfileUpdate() async throws {
        let mock = MockDiscordClient()
        let seeded = try await mock.currentUser()

        let renamed = try await mock.modifyCurrentUser(username: "jordan.new", globalName: "Jordan New",
                                                       avatar: nil, clearAvatar: false)
        #expect(renamed.id == seeded.id)
        #expect(renamed.username == "jordan.new")
        #expect(renamed.displayName == "Jordan New")
        let afterRename = try await mock.currentUser()
        #expect(afterRename.username == "jordan.new")

        let avatar = "data:image/png;base64,AAAA"
        let uploaded = try await mock.modifyCurrentUser(username: nil, globalName: nil, avatar: avatar, clearAvatar: false)
        #expect(uploaded.avatarURL?.absoluteString == avatar)

        let cleared = try await mock.modifyCurrentUser(username: nil, globalName: nil, avatar: nil, clearAvatar: true)
        #expect(cleared.avatarURL == nil)
        #expect(cleared.username == "jordan.new")
    }

    @Test func mockRoundTripsASettingsUpdate() async throws {
        let mock = MockDiscordClient()
        let seeded = try await mock.currentUser()

        try await mock.modifyUserSettings(AccountSettingsPatch(status: .dnd, customStatusText: "heads down",
                                                               customStatusEmoji: ":hammer:"))
        let stored = await mock.mockAccountSettings()
        #expect(stored.status == .dnd)
        #expect(stored.customStatusText == "heads down")
        #expect(stored.customStatusEmoji == ":hammer:")
        let afterStatus = try await mock.currentUser()
        #expect(afterStatus.status == .dnd)
        #expect(afterStatus.activities == ["heads down"])
        #expect(afterStatus.username == seeded.username)

        try await mock.modifyUserSettings(AccountSettingsPatch(theme: "dark", messageDisplayCompact: true))
        let merged = await mock.mockAccountSettings()
        #expect(merged.theme == "dark")
        #expect(merged.messageDisplayCompact == true)
        #expect(merged.status == .dnd)

        try await mock.modifyUserSettings(AccountSettingsPatch(clearCustomStatus: true))
        let cleared = await mock.mockAccountSettings()
        #expect(cleared.customStatusText == nil)
        #expect(cleared.customStatusEmoji == nil)
        let afterClear = try await mock.currentUser()
        #expect(afterClear.activities.isEmpty)
    }

    @Test func emptyPatchIsRejectedBeforeAnyServiceCall() async throws {
        let service = CountingAccountService()
        await #expect(throws: DiscordServiceError.self) {
            try await service.modifyUserSettings(AccountSettingsPatch())
        }
        let rejected = await service.settingsCalls
        #expect(rejected == 0)

        // The counter is live, so the zero above is a rejection rather than a dead fake.
        try await service.modifyUserSettings(AccountSettingsPatch(status: .idle))
        let applied = await service.settingsCalls
        #expect(applied == 1)

        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.modifyCurrentUser(username: nil, globalName: nil, avatar: nil, clearAvatar: false)
        }
        let untouched = await mock.mockAccountSettings()
        #expect(untouched.isEmpty)
        #expect(AccountSettingsPatch().isEmpty)
        #expect(!AccountSettingsPatch(clearCustomStatus: true).isEmpty)
        #expect(!AccountSettingsPatch(status: .invisible).isEmpty)
    }

    @Test func usernameValidationRejectsInvalidNames() {
        #expect(AccountProfileValidation.usernameError("jordan") == nil)
        #expect(AccountProfileValidation.usernameError("jordan.lee_2") == nil)
        #expect(AccountProfileValidation.usernameError("j") != nil)
        #expect(AccountProfileValidation.usernameError(String(repeating: "a", count: 33)) != nil)
        #expect(AccountProfileValidation.usernameError("Jordan") != nil)
        #expect(AccountProfileValidation.usernameError("jordan lee") != nil)
        #expect(AccountProfileValidation.usernameError("jordan!") != nil)
        #expect(AccountProfileValidation.displayNameError("J") == nil)
        #expect(AccountProfileValidation.displayNameError("") != nil)
        #expect(AccountProfileValidation.displayNameError(String(repeating: "a", count: 33)) != nil)
    }

    @Test func currentUserIsReplacedOnSuccess() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let seeded = try #require(model.currentUser)

        await model.updateProfile(username: "jordan.new", globalName: "Jordan New", avatar: nil, clearAvatar: false)
        #expect(model.currentUser?.username == "jordan.new")
        #expect(model.currentUser?.displayName == "Jordan New")
        #expect(model.currentUser?.id == seeded.id)
        #expect(model.accountSettingsError == nil)

        await model.updateAccountSettings(AccountSettingsPatch(status: .invisible))
        #expect(model.currentUser?.status == .offline)
        #expect(model.currentUser?.username == "jordan.new")
        #expect(model.accountSettingsError == nil)
    }

    @Test func accountSettingsErrorIsSetThenCleared() async throws {
        let failing = AppModel(service: AccountFailingService(), persistsAppearance: false)
        await failing.bootstrap()
        let seeded = try #require(failing.currentUser)

        await failing.updateProfile(username: "jordan.new", globalName: nil, avatar: nil, clearAvatar: false)
        #expect(failing.accountSettingsError != nil)
        #expect(failing.currentUser?.username == seeded.username)

        await failing.updateAccountSettings(AccountSettingsPatch(status: .idle))
        #expect(failing.accountSettingsError != nil)

        let flaky = AppModel(service: FlakyAccountService(), persistsAppearance: false)
        await flaky.bootstrap()
        await flaky.updateProfile(username: "jordan.new", globalName: nil, avatar: nil, clearAvatar: false)
        #expect(flaky.accountSettingsError != nil)
        await flaky.updateProfile(username: "jordan.new", globalName: nil, avatar: nil, clearAvatar: false)
        #expect(flaky.accountSettingsError == nil)
        #expect(flaky.currentUser?.username == "jordan.new")
    }
}
