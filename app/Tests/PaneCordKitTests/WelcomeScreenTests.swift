import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose welcome-screen calls fail on demand and count how often the
/// service was reached, so a client-side rejection is distinguishable from a failed call.
private actor WelcomeScreenService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true
    private(set) var modifyCalls = 0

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
    func welcomeScreen(guild: Snowflake) async throws -> WelcomeScreen {
        if failing { throw DiscordServiceError.sendFailed("welcome screen unavailable") }
        return try await base.welcomeScreen(guild: guild)
    }
    func modifyWelcomeScreen(guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async throws -> WelcomeScreen {
        modifyCalls += 1
        if failing { throw DiscordServiceError.sendFailed("welcome screen unavailable") }
        return try await base.modifyWelcomeScreen(guild: guild, description: description, channels: channels, enabled: enabled)
    }
}

/// Implements only the required surface, so the welcome-screen methods fall back to the
/// protocol defaults.
private struct BareService: DiscordClientService {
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

@MainActor @Suite struct WelcomeScreenTests {
    private func guilds(_ service: any DiscordClientService) async throws -> [Snowflake] {
        try await service.guilds().flatMap(\.allGuilds).map(\.id)
    }

    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await guilds(service).first)
    }

    @Test func mockSeedsAScreenForTheFirstGuildOnly() async throws {
        let mock = MockDiscordClient()
        let ids = try await guilds(mock)
        let guild = try #require(ids.first)

        let screen = try await mock.welcomeScreen(guild: guild)
        #expect(screen.guildID == guild)
        #expect(screen.description?.isEmpty == false)
        #expect(screen.channels.count == 2)
        #expect(screen.isEnabled)
        #expect(screen.channels.contains { $0.emojiName == "wave" })
        #expect(screen.channels.allSatisfy { $0.channelID != 0 })
        #expect(Set(screen.channels.map(\.channelID)).count == 2, "the seeded rows use distinct channels")

        let other = try #require(ids.dropFirst().first)
        let empty = try await mock.welcomeScreen(guild: other)
        #expect(empty.guildID == other)
        #expect(empty.description == nil)
        #expect(empty.channels.isEmpty)
        #expect(empty.isEnabled == false)
    }

    @Test func mockRejectsAnUnknownGuild() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.welcomeScreen(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.welcomeScreen(guild: 42)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWelcomeScreen(guild: 0, description: "Hi", channels: [], enabled: true)
        }
    }

    @Test func mockSaveRoundTripIsVisibleThroughTheRead() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channels = try await mock.channels(guild: guild).filter(\.kind.isMessageable).prefix(2)
        let first = try #require(channels.first)
        let second = try #require(channels.dropFirst().first)

        let saved = try await mock.modifyWelcomeScreen(
            guild: guild, description: "Start here",
            channels: [WelcomeChannel(channelID: first.id, description: "Read the rules", emojiName: "wave"),
                       WelcomeChannel(channelID: second.id, description: "Say hello")],
            enabled: true)
        #expect(saved.description == "Start here")
        #expect(saved.channels.count == 2)
        #expect(saved.channels.first?.emojiName == "wave")
        #expect(saved.isEnabled)

        let read = try await mock.welcomeScreen(guild: guild)
        #expect(read == saved, "a read reflects the save")

        let cleared = try await mock.modifyWelcomeScreen(guild: guild, description: nil, channels: [], enabled: false)
        #expect(cleared.isEnabled == false)
        #expect(try await mock.welcomeScreen(guild: guild).isEnabled == false)
    }

    @Test func mockRejectsAScreenTheCoreWouldReject() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channels = try await mock.channels(guild: guild).filter(\.kind.isMessageable)
        let six = Array(channels.prefix(6)).map { WelcomeChannel(channelID: $0.id, description: "Hi") }
        #expect(six.count == 6)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWelcomeScreen(guild: guild, description: nil, channels: six, enabled: true)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWelcomeScreen(
                guild: guild, description: nil,
                channels: [WelcomeChannel(channelID: channels[0].id, description: "Hi"),
                           WelcomeChannel(channelID: channels[0].id, description: "Again")],
                enabled: true)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyWelcomeScreen(
                guild: guild, description: String(repeating: "a", count: 141), channels: [], enabled: true)
        }
        #expect(try await mock.welcomeScreen(guild: guild).channels.count == 2, "a rejected save changes nothing")
    }

    @Test func fiveChannelsAreAcceptedAndSixAreRejectedBeforeAnyCall() async throws {
        let service = WelcomeScreenService()
        await service.setFailing(false)
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)
        let channels = try await service.channels(guild: guild).filter(\.kind.isMessageable)
        let five = Array(channels.prefix(5)).map { WelcomeChannel(channelID: $0.id, description: "Hi") }
        let six = Array(channels.prefix(6)).map { WelcomeChannel(channelID: $0.id, description: "Hi") }

        #expect(WelcomeScreen(guildID: guild, channels: five).validationFailure == nil)
        #expect(WelcomeScreen(guildID: guild, channels: six).validationFailure == .tooManyChannels)

        await model.saveWelcomeScreen(guild, description: nil, channels: six, enabled: true)
        #expect(model.welcomeScreenError != nil)
        #expect(await service.modifyCalls == 0, "an over-long list never reaches the service")
        #expect(model.welcomeScreensByGuild[guild] == nil)

        await model.saveWelcomeScreen(guild, description: nil, channels: five, enabled: true)
        #expect(model.welcomeScreenError == nil)
        #expect(await service.modifyCalls == 1)
        #expect(model.welcomeScreensByGuild[guild]?.channels.count == 5)
    }

    @Test func aDuplicateChannelIsRejectedBeforeAnyCall() async throws {
        let service = WelcomeScreenService()
        await service.setFailing(false)
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)
        let channel = try #require(try await service.channels(guild: guild).first(where: \.kind.isMessageable))
        let duplicated = [WelcomeChannel(channelID: channel.id, description: "One"),
                          WelcomeChannel(channelID: channel.id, description: "Two")]

        #expect(WelcomeScreen(guildID: guild, channels: duplicated).validationFailure == .duplicateChannel(channel.id))

        await model.saveWelcomeScreen(guild, description: nil, channels: duplicated, enabled: true)
        #expect(model.welcomeScreenError != nil)
        #expect(await service.modifyCalls == 0, "a duplicate never reaches the service")
    }

    @Test func descriptionLengthLimitsMirrorTheCore() async throws {
        let guild: Snowflake = 7
        let atLimit = String(repeating: "a", count: WelcomeScreen.Limits.descriptionLength)
        let overLimit = atLimit + "a"

        #expect(WelcomeScreen(guildID: guild, description: atLimit).validationFailure == nil)
        #expect(WelcomeScreen(guildID: guild, description: overLimit).validationFailure == .descriptionTooLong)
        #expect(WelcomeScreen(guildID: guild, description: "line one\nline two").validationFailure == nil,
                "a newline is allowed")
        #expect(WelcomeScreen(guildID: guild, description: "tab\there").validationFailure == .controlCharacter)

        let channelAtLimit = String(repeating: "b", count: WelcomeScreen.Limits.channelDescriptionLength)
        let channelOverLimit = channelAtLimit + "b"
        #expect(WelcomeScreen(guildID: guild, channels: [WelcomeChannel(channelID: 1, description: channelAtLimit)])
            .validationFailure == nil)
        #expect(WelcomeScreen(guildID: guild, channels: [WelcomeChannel(channelID: 1, description: channelOverLimit)])
            .validationFailure == .channelDescriptionTooLong(1))
        #expect(WelcomeScreen(guildID: guild, channels: [WelcomeChannel(channelID: 1, description: "two\nlines")])
            .validationFailure == .controlCharacter, "a channel description is single-line")
        #expect(WelcomeScreen(guildID: guild, channels: [WelcomeChannel(channelID: 0, description: "Hi")])
            .validationFailure == .missingChannel)
    }

    @Test func isEnabledFollowsTheContent() {
        #expect(WelcomeScreen(guildID: 1).isEnabled == false)
        #expect(WelcomeScreen(guildID: 1, description: "").isEnabled == false)
        #expect(WelcomeScreen(guildID: 1, description: "Hi").isEnabled)
        #expect(WelcomeScreen(guildID: 1, channels: [WelcomeChannel(channelID: 2, description: "")]).isEnabled)
    }

    @Test func modelCacheFollowsASave() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadWelcomeScreen(guild: guild)
        #expect(model.welcomeScreenError == nil)
        #expect(model.welcomeScreensByGuild[guild]?.channels.count == 2)

        let channel = try #require(try await mock.channels(guild: guild).first(where: \.kind.isMessageable))
        await model.saveWelcomeScreen(guild, description: "New message",
                                      channels: [WelcomeChannel(channelID: channel.id, description: "Start here")],
                                      enabled: true)
        #expect(model.welcomeScreenError == nil)
        #expect(model.welcomeScreensByGuild[guild]?.description == "New message")
        #expect(model.welcomeScreensByGuild[guild]?.channels.count == 1)
        #expect(model.welcomeScreensByGuild[guild]?.channels.first?.channelID == channel.id)
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = WelcomeScreenService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadWelcomeScreen(guild: guild)
        #expect(model.welcomeScreenError != nil)
        #expect(model.welcomeScreensByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadWelcomeScreen(guild: guild)
        #expect(model.welcomeScreenError == nil)
        #expect(model.welcomeScreensByGuild[guild]?.channels.count == 2)

        await service.setFailing(true)
        await model.saveWelcomeScreen(guild, description: "Nope", channels: [], enabled: true)
        #expect(model.welcomeScreenError != nil)
        #expect(model.welcomeScreensByGuild[guild]?.description != "Nope", "a failed save changes nothing")

        await service.setFailing(false)
        await model.saveWelcomeScreen(guild, description: "Nope", channels: [], enabled: true)
        #expect(model.welcomeScreenError == nil)
        #expect(model.welcomeScreensByGuild[guild]?.description == "Nope")
    }

    @Test func modelRejectsGuildZero() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadWelcomeScreen(guild: 0)
        #expect(model.welcomeScreenError != nil)
        await model.saveWelcomeScreen(0, description: "Hi", channels: [], enabled: true)
        #expect(model.welcomeScreenError != nil)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.welcomeScreen(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyWelcomeScreen(guild: 1, description: "Hi", channels: [], enabled: true)
        }
    }
}
