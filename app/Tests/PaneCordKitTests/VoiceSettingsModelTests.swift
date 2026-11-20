import Foundation
import Testing
@testable import PaneCordKit

/// The voice idle timeout is read and written through the settings blob, so the model is
/// checked against the mock's version guard rather than against a live account.
@MainActor
@Suite("Voice settings model")
struct VoiceSettingsModelTests {
    private func bootstrapped(_ mock: MockDiscordClient) async -> AppModel {
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theSeededTimeoutIsReadFromTheBlob() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadVoiceSettings()
        let settings = try #require(model.voiceSettings)
        #expect(settings.idleTimeout == 300)
        #expect(settings.version == 1)
        #expect(model.voiceSettingsError == nil)
    }

    @Test func savingReplacesTheTimeoutAndBumpsTheVersion() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadVoiceSettings()

        await model.saveVoiceIdleTimeout(900)

        #expect(model.voiceSettingsError == nil)
        let saved = try #require(model.voiceSettings)
        #expect(saved.idleTimeout == 900)
        #expect(saved.version == 2)
        #expect(await mock.savedVoiceSettings.count == 1)
    }

    @Test func aRefusedSaveRestoresTheShapeThePaneHad() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadVoiceSettings()
        let before = try #require(model.voiceSettings)
        // A save from elsewhere moves the timeout, so the next one is built on a stale base.
        _ = try await mock.saveVoiceIdleTimeout(base: before.idleTimeout, seconds: 60)

        await model.saveVoiceIdleTimeout(3600)

        #expect(model.voiceSettingsError != nil)
        #expect(model.voiceSettings == before)
    }

    @Test func savingBeforeTheFirstReadIsRefusedWithoutARequest() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        #expect(model.voiceSettings == nil)

        await model.saveVoiceIdleTimeout(900)

        #expect(model.voiceSettingsError != nil)
        #expect(await mock.savedVoiceSettings.isEmpty)
    }

    @Test func aTimeoutOutsideTheRangeIsRefused() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadVoiceSettings()
        let before = try #require(model.voiceSettings)

        await model.saveVoiceIdleTimeout(30)

        #expect(model.voiceSettingsError != nil)
        #expect(model.voiceSettings == before)
        #expect(await mock.savedVoiceSettings.isEmpty)
    }

    @Test func aBareServiceSurfacesTheReadFailure() async {
        let model = AppModel(service: BareVoiceService(), persistsAppearance: false)
        await model.loadVoiceSettings()
        #expect(model.voiceSettings == nil)
        #expect(model.voiceSettingsError != nil)
    }

    @Test func theRangeMatchesWhatThePaneOffers() {
        // The pane offers whole minutes, so the range has to contain them all.
        #expect(VoiceSettings.idleTimeoutRange == 60...3600)
        for minutes in [1, 5, 15, 30, 60] {
            #expect(VoiceSettings.idleTimeoutRange.contains(UInt32(minutes * 60)))
        }
    }
}

/// Implements only the required surface, so the voice methods fall back to the protocol
/// defaults and the failure path is reachable.
private struct BareVoiceService: DiscordClientService {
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
