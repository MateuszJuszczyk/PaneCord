import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose onboarding and integration calls fail on demand, so the error path
/// is reachable.
private actor OnboardingFailingService: DiscordClientService {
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
    func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? {
        if failing { throw DiscordServiceError.sendFailed("onboarding unavailable") }
        return try await base.guildOnboarding(guild: guild)
    }
    func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                               prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding {
        if failing { throw DiscordServiceError.sendFailed("onboarding unavailable") }
        return try await base.modifyGuildOnboarding(guild: guild, enabled: enabled,
                                                    defaultChannelIDs: defaultChannelIDs,
                                                    prompts: prompts, mode: mode)
    }
    func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration] {
        if failing { throw DiscordServiceError.sendFailed("integrations unavailable") }
        return try await base.guildIntegrations(guild: guild)
    }
}

/// Counts the writes that reach the service, so a rejected draft can be shown to stop
/// before the network.
private actor CountingOnboardingService: DiscordClientService {
    private let base = MockDiscordClient()
    private(set) var writes = 0

    func writeCount() -> Int { writes }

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
    func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? {
        try await base.guildOnboarding(guild: guild)
    }
    func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                               prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding {
        writes += 1
        return try await base.modifyGuildOnboarding(guild: guild, enabled: enabled,
                                                    defaultChannelIDs: defaultChannelIDs,
                                                    prompts: prompts, mode: mode)
    }
    func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration] {
        try await base.guildIntegrations(guild: guild)
    }
}

/// Implements only the required surface, so the onboarding and integration methods fall
/// back to the protocol defaults.
private struct BareOnboardingService: DiscordClientService {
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

@MainActor @Suite struct OnboardingTests {
    private func guilds(_ service: any DiscordClientService) async throws -> [Guild] {
        try await service.guilds().flatMap(\.allGuilds)
    }

    private func option(_ title: String, _ description: String) -> OnboardingPromptOption {
        OnboardingPromptOption(title: title, description: description)
    }

    private func prompt(_ title: String, options: [OnboardingPromptOption]) -> OnboardingPrompt {
        OnboardingPrompt(title: title, singleSelect: true, required: true, options: options)
    }

    @Test func mockSeedsOnboardingOnTheFirstGuildOnly() async throws {
        let mock = MockDiscordClient()
        let all = try await guilds(mock)
        let first = try #require(all.first)
        let other = try #require(all.dropFirst().first)

        let configuration = try #require(try await mock.guildOnboarding(guild: first.id))
        #expect(configuration.guildID == first.id)
        #expect(configuration.enabled)
        #expect(configuration.mode == 0)
        #expect(configuration.prompts.count == 2)
        #expect(configuration.prompts.allSatisfy { !$0.options.isEmpty })
        #expect(configuration.prompts.allSatisfy { prompt in
            prompt.options.allSatisfy { !$0.title.isEmpty && !$0.description.isEmpty }
        })
        #expect(configuration.validationFailure == nil, "the seeded configuration passes the core's checks")
        #expect(try await mock.guildOnboarding(guild: other.id) == nil,
                "a guild without onboarding reads as nil")
    }

    @Test func mockRoundTripsASavedConfiguration() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await guilds(mock).first).id
        let saved = try await mock.modifyGuildOnboarding(
            guild: guild, enabled: false, defaultChannelIDs: [],
            prompts: [prompt("What brings you here?", options: [option("Gaming", "Find a squad")])],
            mode: 1)

        #expect(saved.enabled == false)
        #expect(saved.mode == 1)
        #expect(saved.prompts.count == 1)
        #expect(saved.prompts[0].options[0].title == "Gaming")
        #expect(try await mock.guildOnboarding(guild: guild) == saved,
                "a save is observable through the next read")
    }

    @Test func mockRejectsAnInvalidConfigurationAndZeroIDs() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await guilds(mock).first).id

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildOnboarding(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildIntegrations(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildOnboarding(guild: guild, enabled: true,
                                                      defaultChannelIDs: [],
                                                      prompts: [prompt("No options", options: [])],
                                                      mode: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildOnboarding(guild: guild, enabled: true,
                                                      defaultChannelIDs: [],
                                                      prompts: [prompt("No description",
                                                                       options: [OnboardingPromptOption(title: "Gaming")])],
                                                      mode: 0)
        }
    }

    @Test func mockSeedsTwoIntegrationsOnTheFirstGuild() async throws {
        let mock = MockDiscordClient()
        let all = try await guilds(mock)
        let first = try #require(all.first)
        let other = try #require(all.dropFirst().first)

        let integrations = try await mock.guildIntegrations(guild: first.id)
        #expect(integrations.count == 2)
        #expect(integrations.map(\.kind) == ["twitch", "youtube"])
        #expect(integrations[0].enabled)
        #expect(integrations[0].syncing)
        #expect(integrations[1].roleConnections)
        #expect(integrations.allSatisfy { $0.account != nil })
        #expect(try await mock.guildIntegrations(guild: other.id).isEmpty,
                "a guild without integrations lists none")
    }

    @Test func modelLoadsAndSavesOnboarding() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await guilds(mock).first).id
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadOnboarding(guild: guild)
        #expect(model.onboardingError == nil)
        #expect(model.isLoadingOnboarding == false)
        let loaded = try #require(model.onboardingByGuild[guild])
        #expect(loaded.prompts.count == 2)

        await model.saveOnboarding(guild, enabled: false, defaultChannelIDs: [],
                                   prompts: [prompt("What brings you here?",
                                                    options: [option("Gaming", "Find a squad")])],
                                   mode: 1)
        #expect(model.onboardingError == nil)
        let saved = try #require(model.onboardingByGuild[guild])
        #expect(saved.enabled == false, "the save folds the response into the cache")
        #expect(saved.mode == 1)
        #expect(saved.prompts.count == 1)
    }

    @Test func modelRejectsAPromptWithoutOptionsBeforeAnyCall() async throws {
        let service = CountingOnboardingService()
        let guild = try #require(try await guilds(service).first).id
        let model = AppModel(service: service, persistsAppearance: false)

        await model.saveOnboarding(guild, enabled: true, defaultChannelIDs: [],
                                   prompts: [prompt("No options", options: [])], mode: 0)
        #expect(model.onboardingError == GuildOnboarding.ValidationFailure.promptWithoutOptions.message)
        #expect(model.onboardingByGuild[guild] == nil, "a rejected save caches nothing")
        #expect(await service.writeCount() == 0, "a rejected save never reaches the service")
    }

    @Test func modelRejectsAnOptionWithoutADescription() async throws {
        let service = CountingOnboardingService()
        let guild = try #require(try await guilds(service).first).id
        let model = AppModel(service: service, persistsAppearance: false)

        await model.saveOnboarding(guild, enabled: true, defaultChannelIDs: [],
                                   prompts: [prompt("Pick one", options: [OnboardingPromptOption(title: "Gaming")])],
                                   mode: 0)
        #expect(model.onboardingError == GuildOnboarding.ValidationFailure.optionDescriptionRequired.message)
        #expect(await service.writeCount() == 0)

        await model.saveOnboarding(guild, enabled: true, defaultChannelIDs: [],
                                   prompts: [prompt("Pick one", options: [option("Gaming", "   ")])],
                                   mode: 0)
        #expect(model.onboardingError == GuildOnboarding.ValidationFailure.optionDescriptionRequired.message)
        #expect(await service.writeCount() == 0)
    }

    @Test func modelSurfacesAServiceFailureAndClearsIt() async throws {
        let service = OnboardingFailingService()
        let guild = try #require(try await guilds(service).first).id
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadOnboarding(guild: guild)
        #expect(model.onboardingError != nil)
        #expect(model.onboardingByGuild[guild] == nil, "a failed load caches nothing")

        await model.loadIntegrations(guild: guild)
        #expect(model.integrationsError != nil)
        #expect(model.integrationsByGuild[guild] == nil)

        await service.setFailing(false)
        await model.loadOnboarding(guild: guild)
        #expect(model.onboardingError == nil)
        #expect(model.onboardingByGuild[guild] != nil)

        await model.loadIntegrations(guild: guild)
        #expect(model.integrationsError == nil)
        #expect(model.integrationsByGuild[guild]?.count == 2)

        await service.setFailing(true)
        await model.saveOnboarding(guild, enabled: true, defaultChannelIDs: [],
                                   prompts: [prompt("Pick one", options: [option("Gaming", "Find a squad")])],
                                   mode: 0)
        #expect(model.onboardingError != nil)
    }

    @Test func modelRejectsZeroIDs() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadOnboarding(guild: 0)
        #expect(model.onboardingError != nil)
        await model.saveOnboarding(0, enabled: true, defaultChannelIDs: [],
                                   prompts: [prompt("Pick one", options: [option("Gaming", "Find a squad")])],
                                   mode: 0)
        #expect(model.onboardingError != nil)
        await model.loadIntegrations(guild: 0)
        #expect(model.integrationsError != nil)
        #expect(model.onboardingByGuild.isEmpty)
        #expect(model.integrationsByGuild.isEmpty)
    }

    @Test func validationReportsTheFirstLimitBroken() {
        let tooManyPrompts = GuildOnboarding(
            guildID: 1,
            prompts: (0...GuildOnboarding.Limits.promptCount).map { index in
                prompt("Prompt \(index)", options: [option("Gaming", "Find a squad")])
            })
        #expect(tooManyPrompts.validationFailure == .tooManyPrompts)

        let tooManyOptions = GuildOnboarding(
            guildID: 1,
            prompts: [prompt("Pick one", options: (0...GuildOnboarding.Limits.optionCount).map { index in
                option("Option \(index)", "Description")
            })])
        #expect(tooManyOptions.validationFailure == .tooManyOptions)

        let tooManyChannels = GuildOnboarding(
            guildID: 1,
            defaultChannelIDs: (1...GuildOnboarding.Limits.defaultChannelCount + 1).map { Snowflake($0) })
        #expect(tooManyChannels.validationFailure == .tooManyDefaultChannels)

        let missingTitle = GuildOnboarding(guildID: 1, prompts: [prompt("  ", options: [option("Gaming", "Find a squad")])])
        #expect(missingTitle.validationFailure == .promptTitleRequired)

        let missingOptionTitle = GuildOnboarding(guildID: 1, prompts: [prompt("Pick one", options: [option("", "Find a squad")])])
        #expect(missingOptionTitle.validationFailure == .optionTitleRequired)

        let controlCharacter = GuildOnboarding(
            guildID: 1, prompts: [prompt("Pick\u{7}one", options: [option("Gaming", "Find a squad")])])
        #expect(controlCharacter.validationFailure == .controlCharacter)

        let valid = GuildOnboarding(
            guildID: 1, defaultChannelIDs: [1],
            prompts: [prompt("Pick one", options: [option("Gaming", "Find a squad")])], mode: 1)
        #expect(valid.validationFailure == nil)
    }

    @Test func validationMessagesResolveThroughTheCatalog() {
        let failures: [GuildOnboarding.ValidationFailure] = [
            .promptTitleRequired, .promptTitleTooLong, .promptWithoutOptions, .tooManyPrompts,
            .tooManyOptions, .optionTitleRequired, .optionTitleTooLong,
            .optionDescriptionRequired, .optionDescriptionTooLong, .tooManyDefaultChannels,
            .controlCharacter,
        ]
        for failure in failures {
            #expect(!failure.message.isEmpty)
            #expect(!failure.message.contains("members.onboarding."))
        }
    }

    @Test func integrationLabelsResolveThroughTheCatalog() {
        let integration = GuildIntegration(id: 1, name: "Twitch", kind: "twitch",
                                           enabled: true, syncing: true, roleConnections: true)
        #expect(integration.kindLabel == LocalizedString.string("members.integrations.type.twitch"))
        #expect(integration.badges.count == 3)
        #expect(!integration.badges.contains { $0.contains("members.integrations.") })

        let unknown = GuildIntegration(id: 2, kind: "custom")
        #expect(unknown.kindLabel == "custom", "a type the client does not know keeps its raw value")
        #expect(GuildIntegration(id: 3).kindLabel == LocalizedString.string("members.integrations.type.unknown"))
        #expect(GuildIntegration(id: 4).badges == [LocalizedString.string("members.integrations.disabled")])
    }

    @Test func protocolDefaultsThrow() async throws {
        let service = BareOnboardingService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildOnboarding(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildOnboarding(guild: 1, enabled: true, defaultChannelIDs: [],
                                                        prompts: [], mode: 0)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildIntegrations(guild: 1)
        }
    }
}
