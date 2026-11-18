import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose AutoMod calls fail on demand, so the error path is reachable.
private actor AutoModFailingService: DiscordClientService {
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
    func automodRules(guild: Snowflake) async throws -> [AutoModRule] {
        if failing { throw DiscordServiceError.sendFailed("automod unavailable") }
        return try await base.automodRules(guild: guild)
    }
    func modifyAutomodRule(guild: Snowflake, rule: Snowflake, enabled: Bool?, name: String?) async throws -> AutoModRule {
        if failing { throw DiscordServiceError.sendFailed("automod unavailable") }
        return try await base.modifyAutomodRule(guild: guild, rule: rule, enabled: enabled, name: name)
    }
    func deleteAutomodRule(guild: Snowflake, rule: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("automod unavailable") }
        try await base.deleteAutomodRule(guild: guild, rule: rule)
    }
}

/// Implements only the required surface, so the AutoMod methods fall back to the protocol defaults.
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

@MainActor @Suite struct AutoModerationTests {
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func mockSeedsAKeywordMentionAndPresetRule() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let rules = try await mock.automodRules(guild: guild)

        #expect(rules.count == 3)
        let keyword = try #require(rules.first { $0.triggerType == .keyword })
        #expect(keyword.enabled)
        #expect(keyword.eventType == .messageSend)
        #expect(keyword.keywordCount == 3)
        #expect(keyword.actionTitles == ["Block message", "Send alert"])
        #expect(keyword.exemptRoleCount == 1)
        #expect(keyword.exemptChannelCount == 2)

        let mention = try #require(rules.first { $0.triggerType == .mentionSpam })
        #expect(mention.enabled == false)
        #expect(mention.mentionLimit == 5)

        #expect(rules.contains { $0.triggerType == .keywordPreset })
        #expect(Set(rules.map(\.id)).count == rules.count, "every rule has its own id")
    }

    @Test func mockEnableAndDisableRoundTrip() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let rule = try #require(try await mock.automodRules(guild: guild).first { $0.triggerType == .keyword })

        let disabled = try await mock.modifyAutomodRule(guild: guild, rule: rule.id, enabled: false, name: nil)
        #expect(disabled.enabled == false)
        #expect(disabled.name == rule.name, "an omitted field keeps its value")
        let afterDisable = try await mock.automodRules(guild: guild)
        #expect(afterDisable.first { $0.id == rule.id }?.enabled == false)

        let enabled = try await mock.modifyAutomodRule(guild: guild, rule: rule.id, enabled: true, name: nil)
        #expect(enabled.enabled)
        let afterEnable = try await mock.automodRules(guild: guild)
        #expect(afterEnable.first { $0.id == rule.id }?.enabled == true)
    }

    @Test func mockRenameRoundTrips() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let rule = try #require(try await mock.automodRules(guild: guild).first)

        let renamed = try await mock.modifyAutomodRule(guild: guild, rule: rule.id, enabled: nil, name: "Renamed rule")
        #expect(renamed.name == "Renamed rule")
        #expect(renamed.enabled == rule.enabled, "an omitted field keeps its value")
        let after = try await mock.automodRules(guild: guild)
        #expect(after.first { $0.id == rule.id }?.name == "Renamed rule")
    }

    @Test func mockDeleteRemovesTheRow() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let rule = try #require(try await mock.automodRules(guild: guild).first)

        try await mock.deleteAutomodRule(guild: guild, rule: rule.id)
        let after = try await mock.automodRules(guild: guild)
        #expect(after.contains { $0.id == rule.id } == false)
        #expect(after.count == 2)
    }

    @Test func mockRejectsAnUnknownRule() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyAutomodRule(guild: guild, rule: 42, enabled: false, name: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteAutomodRule(guild: guild, rule: 42)
        }
        let after = try await mock.automodRules(guild: guild)
        #expect(after.count == 3, "a rejected call changes nothing")
    }

    @Test func mockRejectsZeroIDsAndAnEmptyPatch() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let rule = try #require(try await mock.automodRules(guild: guild).first)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.automodRules(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyAutomodRule(guild: 0, rule: rule.id, enabled: true, name: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyAutomodRule(guild: guild, rule: 0, enabled: true, name: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteAutomodRule(guild: guild, rule: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyAutomodRule(guild: guild, rule: rule.id, enabled: nil, name: nil)
        }
    }

    @Test func modelCacheFollowsEveryMutation() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadAutoModRules(guild: guild)
        #expect(model.autoModError == nil)
        let seeded = try #require(model.autoModRulesByGuild[guild])
        #expect(seeded.count == 3)
        let rule = try #require(seeded.first { $0.triggerType == .keyword })

        await model.setAutoModRuleEnabled(rule.id, enabled: false)
        #expect(model.autoModRulesByGuild[guild]?.first { $0.id == rule.id }?.enabled == false)
        #expect(model.autoModError == nil)

        await model.renameAutoModRule(rule.id, name: "Renamed rule")
        #expect(model.autoModRulesByGuild[guild]?.first { $0.id == rule.id }?.name == "Renamed rule")
        #expect(model.autoModError == nil)

        await model.deleteAutoModRule(rule.id)
        #expect(model.autoModRulesByGuild[guild]?.contains { $0.id == rule.id } == false)
        #expect(model.autoModRulesByGuild[guild]?.count == 2)
        #expect(model.autoModError == nil)
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = AutoModFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadAutoModRules(guild: guild)
        #expect(model.autoModError != nil)
        #expect(model.autoModRulesByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadAutoModRules(guild: guild)
        #expect(model.autoModError == nil)
        let rule = try #require(model.autoModRulesByGuild[guild]?.first)

        await service.setFailing(true)
        await model.setAutoModRuleEnabled(rule.id, enabled: false)
        #expect(model.autoModError != nil)
        #expect(model.autoModRulesByGuild[guild]?.first { $0.id == rule.id }?.enabled == rule.enabled,
                "a failed call changes nothing")

        await service.setFailing(false)
        await model.setAutoModRuleEnabled(rule.id, enabled: false)
        #expect(model.autoModError == nil)
        #expect(model.autoModRulesByGuild[guild]?.first { $0.id == rule.id }?.enabled == false)
    }

    @Test func modelRejectsARuleItNeverLoaded() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.setAutoModRuleEnabled(42, enabled: false)
        #expect(model.autoModError != nil)
        await model.deleteAutoModRule(42)
        #expect(model.autoModError != nil)
    }

    @Test func summarySkipsThePartsThatDoNotApply() {
        let rule = AutoModRule(id: 1, name: "Block banned words", enabled: true,
                               eventType: .messageSend, triggerType: .keyword, keywordCount: 3,
                               actionTitles: ["Block message"], exemptRoleCount: 2)
        #expect(rule.summary == "3 keywords · Block message · 2 exempt roles")

        let bare = AutoModRule(id: 2, name: "Presets", enabled: true,
                               eventType: .messageSend, triggerType: .keywordPreset,
                               actionTitles: ["Block message"])
        #expect(bare.summary == "Block message")

        let single = AutoModRule(id: 3, name: "One", enabled: false, eventType: .memberUpdate,
                                 triggerType: .memberProfile, keywordCount: 1,
                                 actionTitles: ["Timeout"], exemptChannelCount: 1)
        #expect(single.summary == "1 keyword · Timeout · 1 exempt channel")
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.automodRules(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyAutomodRule(guild: 1, rule: 2, enabled: true, name: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteAutomodRule(guild: 1, rule: 2)
        }
    }
}
