import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose AutoMod calls fail on demand, so the create error path is reachable.
private actor AutoModCreateFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = false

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
    func automodRules(guild: Snowflake) async throws -> [AutoModRule] {
        if failing { throw DiscordServiceError.sendFailed("automod unavailable") }
        return try await base.automodRules(guild: guild)
    }
    func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async throws -> AutoModRule {
        if failing { throw DiscordServiceError.sendFailed("automod unavailable") }
        return try await base.createAutoModRule(draft, guild: guild)
    }
}

/// Implements only the required surface, so the create method falls back to the protocol default.
private struct BareCreateService: DiscordClientService {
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

@MainActor @Suite struct AutoModCreationTests {
    private static let keywordDraft = AutoModRuleDraft(name: "No spam", triggerType: .keyword,
                                                      keywords: ["bad"])

    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func draftRejectsAMissingOrOverlongName() {
        #expect(AutoModRuleDraft(name: "", keywords: ["bad"]).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "   ", keywords: ["bad"]).validationFailure != nil)
        #expect(AutoModRuleDraft(name: String(repeating: "a", count: 100), keywords: ["bad"])
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: String(repeating: "a", count: 101), keywords: ["bad"])
            .validationFailure != nil)
    }

    @Test func draftRejectsAnUnknownEventOrTrigger() {
        #expect(AutoModRuleDraft(name: "Rule", eventType: .unknown, keywords: ["bad"])
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .unknown, keywords: ["bad"])
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", eventType: .memberUpdate, triggerType: .memberProfile)
            .validationFailure == nil)
    }

    @Test func draftRequiresAKeywordOrPatternForAKeywordRule() {
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .keyword).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .keyword, keywords: ["bad"])
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .keyword, regexPatterns: ["^bad$"])
            .validationFailure == nil)
    }

    @Test func draftRejectsOverlongKeywordsPatternsAndAllowListEntries() {
        let longKeyword = String(repeating: "k", count: 61)
        let longPattern = String(repeating: "p", count: 261)
        #expect(AutoModRuleDraft(name: "Rule", keywords: [longKeyword]).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: [String(repeating: "k", count: 60)])
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", regexPatterns: [longPattern]).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", regexPatterns: [String(repeating: "p", count: 260)])
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], allowList: [longKeyword])
            .validationFailure != nil)
    }

    @Test func draftRequiresAMentionLimitForAMentionSpamRule() {
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .mentionSpam).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .mentionSpam, mentionLimit: 0)
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .mentionSpam, mentionLimit: 101)
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .mentionSpam, mentionLimit: 1)
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .mentionSpam, mentionLimit: 100)
            .validationFailure == nil)
    }

    @Test func draftRequiresAPresetForAKeywordPresetRule() {
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .keywordPreset).validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", triggerType: .keywordPreset, presets: [.slurs])
            .validationFailure == nil)
    }

    @Test func draftRequiresAtLeastOneAction() {
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], blockMessage: false)
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], blockMessage: false, alertChannel: 9)
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], blockMessage: false, timeoutSeconds: 60)
            .validationFailure == nil)
    }

    @Test func draftRejectsATimeoutOutOfRange() {
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], timeoutSeconds: 59)
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], timeoutSeconds: 2_419_201)
            .validationFailure != nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], timeoutSeconds: 60)
            .validationFailure == nil)
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], timeoutSeconds: 2_419_200)
            .validationFailure == nil)
    }

    @Test func draftAcceptsOneValidDraftPerTriggerType() {
        let drafts: [AutoModRuleDraft] = [
            AutoModRuleDraft(name: "Keywords", triggerType: .keyword, keywords: ["bad"]),
            AutoModRuleDraft(name: "Spam", triggerType: .spam),
            AutoModRuleDraft(name: "Presets", triggerType: .keywordPreset, presets: [.profanity]),
            AutoModRuleDraft(name: "Mentions", triggerType: .mentionSpam, mentionLimit: 5),
            AutoModRuleDraft(name: "Profiles", eventType: .memberUpdate, triggerType: .memberProfile),
        ]
        for draft in drafts {
            #expect(draft.validationFailure == nil, "\(draft.triggerType.title) should validate")
        }
    }

    @Test func draftListsTheActionsInCoreOrder() {
        let draft = AutoModRuleDraft(name: "Rule", keywords: ["bad"], blockMessage: true,
                                     alertChannel: 9, timeoutSeconds: 60)
        #expect(draft.actionTitles == ["Block message", "Send alert", "Timeout"])
        #expect(AutoModRuleDraft(name: "Rule", keywords: ["bad"], blockMessage: false,
                                 timeoutSeconds: 60).actionTitles == ["Timeout"])
    }

    @Test func mockCreateAppendsTheRule() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let before = try await mock.automodRules(guild: guild)
        let draft = AutoModRuleDraft(name: "No links", triggerType: .keyword, keywords: ["http"],
                                     blockMessage: true, timeoutSeconds: 600,
                                     exemptRoles: [7], exemptChannels: [8, 9])

        let created = try await mock.createAutoModRule(draft, guild: guild)
        #expect(created.name == "No links")
        #expect(created.eventType == .messageSend)
        #expect(created.triggerType == .keyword)
        #expect(created.keywordCount == 1)
        #expect(created.actionTitles == ["Block message", "Timeout"])
        #expect(created.exemptRoleCount == 1)
        #expect(created.exemptChannelCount == 2)
        #expect(created.enabled)

        let after = try await mock.automodRules(guild: guild)
        #expect(after.count == before.count + 1)
        #expect(after.contains { $0.id == created.id })

        let second = try await mock.createAutoModRule(Self.keywordDraft, guild: guild)
        #expect(second.id != created.id, "each created rule gets its own id")
        #expect(try await mock.automodRules(guild: guild).count == before.count + 2)
    }

    @Test func mockCreateRejectsAZeroGuild() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createAutoModRule(Self.keywordDraft, guild: 0)
        }
    }

    @Test func modelFoldsTheCreatedRuleIntoTheCache() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadAutoModRules(guild: guild)
        let seeded = try #require(model.autoModRulesByGuild[guild]).count

        await model.createAutoModRule(Self.keywordDraft, guild: guild)
        #expect(model.autoModError == nil)
        let cached = try #require(model.autoModRulesByGuild[guild])
        #expect(cached.count == seeded + 1)
        #expect(cached.last?.name == "No spam")
    }

    @Test func modelSurfacesACreateFailureAndClearsItOnTheNextSuccess() async throws {
        let service = AutoModCreateFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadAutoModRules(guild: guild)
        #expect(model.autoModError == nil)
        let seeded = try #require(model.autoModRulesByGuild[guild]).count

        await service.setFailing(true)
        await model.createAutoModRule(Self.keywordDraft, guild: guild)
        #expect(model.autoModError != nil)
        #expect(model.autoModRulesByGuild[guild]?.count == seeded, "a failed create changes nothing")

        await service.setFailing(false)
        await model.createAutoModRule(Self.keywordDraft, guild: guild)
        #expect(model.autoModError == nil)
        #expect(model.autoModRulesByGuild[guild]?.count == seeded + 1)
    }

    @Test func modelRejectsAZeroGuildCreate() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.createAutoModRule(Self.keywordDraft, guild: 0)
        #expect(model.autoModError != nil)
        #expect(model.autoModRulesByGuild[0] == nil)
    }

    @Test func unimplementedServiceThrowsOnCreate() async throws {
        let service = BareCreateService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createAutoModRule(Self.keywordDraft, guild: 1)
        }
    }
}
