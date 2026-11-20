import Foundation
import Testing
@testable import PaneCordKit

/// The messaging privacy is read and written through the settings blob, so the model is
/// checked against the mock's version guard rather than against a live account.
@MainActor
@Suite("Privacy settings model")
struct PrivacySettingsModelTests {
    private func bootstrapped(_ mock: MockDiscordClient) async -> AppModel {
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theSeededShapeIsReadFromTheBlob() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadPrivacySettings()
        let settings = try #require(model.privacySettings)
        #expect(settings.filterRequests == true)
        #expect(settings.unfilteredGuilds.isEmpty)
        #expect(settings.version == 1)
        #expect(model.privacyError == nil)
    }

    @Test func savingTogglesTheFilterAndBumpsTheVersion() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadPrivacySettings()

        await model.savePrivacySettings(filterRequests: false, unfilteredGuilds: [])

        #expect(model.privacyError == nil)
        let saved = try #require(model.privacySettings)
        #expect(saved.filterRequests == false)
        #expect(saved.version == 2)
        #expect(await mock.savedPrivacySettings.count == 1)
    }

    @Test func savingExemptsServersInSortedOrder() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadPrivacySettings()
        let guilds = model.allGuilds.map(\.id).sorted()
        try #require(guilds.count >= 2)

        await model.savePrivacySettings(filterRequests: true,
                                        unfilteredGuilds: [guilds[1], guilds[0]])

        let saved = try #require(model.privacySettings)
        #expect(saved.unfilteredGuilds == [guilds[0], guilds[1]])
    }

    @Test func aRefusedSaveRestoresTheShapeThePaneHad() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadPrivacySettings()
        let before = try #require(model.privacySettings)
        // A save from elsewhere moves the version, so the next one is built on a stale base.
        _ = try await mock.savePrivacySettings(base: before, filterRequests: false,
                                               unfilteredGuilds: [])

        await model.savePrivacySettings(filterRequests: true, unfilteredGuilds: [])

        #expect(model.privacyError != nil)
        #expect(model.privacySettings == before)
    }

    @Test func savingBeforeTheFirstReadIsRefusedWithoutARequest() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        #expect(model.privacySettings == nil)

        await model.savePrivacySettings(filterRequests: false, unfilteredGuilds: [])

        #expect(model.privacyError != nil)
        #expect(await mock.savedPrivacySettings.isEmpty)
    }

    @Test func aBareServiceSurfacesTheReadFailure() async {
        let model = AppModel(service: BarePrivacyService(), persistsAppearance: false)
        await model.loadPrivacySettings()
        #expect(model.privacySettings == nil)
        #expect(model.privacyError != nil)
    }
}

/// Implements only the required surface, so the privacy methods fall back to the protocol
/// defaults and the failure path is reachable.
private struct BarePrivacyService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}
