import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose template calls fail on demand, so the error path is reachable.
private actor TemplateFailingService: DiscordClientService {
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
    func guildTemplate(code: String) async throws -> GuildTemplate {
        if failing { throw DiscordServiceError.sendFailed("templates unavailable") }
        return try await base.guildTemplate(code: code)
    }
    func guildTemplates(guild: Snowflake) async throws -> [GuildTemplate] {
        if failing { throw DiscordServiceError.sendFailed("templates unavailable") }
        return try await base.guildTemplates(guild: guild)
    }
    func createGuildFromTemplate(code: String, name: String, icon: String?) async throws -> Snowflake {
        if failing { throw DiscordServiceError.sendFailed("templates unavailable") }
        return try await base.createGuildFromTemplate(code: code, name: name, icon: icon)
    }
}

/// Implements only the required surface, so the template methods fall back to the protocol
/// defaults.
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

@MainActor @Suite struct GuildTemplateTests {
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func mockSeedsADeterministicTemplateList() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let templates = try await mock.guildTemplates(guild: guild)

        #expect(templates.count == 3)
        #expect(Set(templates.map(\.code)).count == 3, "every template has its own code")

        let community = try #require(templates.first { $0.code == "community" })
        #expect(community.name == "Community Hub")
        #expect(community.description != nil)
        #expect(community.usageCount == 1_284)
        #expect(community.sourceGuildID == guild)
        #expect(community.createdAt != nil)
        #expect(community.rawCreatedAt.isEmpty == false)
        #expect(community.isDirty == false)

        #expect(templates == (try await mock.guildTemplates(guild: guild)), "the list is deterministic")
        #expect(try await mock.guildTemplate(code: "community") == community)
    }

    @Test func mockLeavesEveryOtherGuildWithoutTemplates() async throws {
        let mock = MockDiscordClient()
        let guilds = try await mock.guilds().flatMap(\.allGuilds)
        let other = try #require(guilds.dropFirst().first)

        #expect(try await mock.guildTemplates(guild: other.id).isEmpty,
                "the empty state is reachable")
    }

    @Test func mockCreateReturnsAFreshGuildAndAddsItToTheRail() async throws {
        let mock = MockDiscordClient()
        let before = try await mock.guilds().flatMap(\.allGuilds).count

        let created = try await mock.createGuildFromTemplate(code: "project", name: "Fresh Server", icon: nil)
        #expect(created != 0)
        let rail = try await mock.guilds().flatMap(\.allGuilds)
        #expect(rail.count == before + 1)
        #expect(rail.contains { $0.id == created })
        #expect(rail.first { $0.id == created }?.name == "Fresh Server")
        #expect(try await mock.guildTemplates(guild: created).isEmpty, "a new guild has no templates")

        let second = try await mock.createGuildFromTemplate(code: "project", name: "Second Server", icon: nil)
        #expect(second != created, "each create gets its own id")
        #expect(try await mock.guilds().flatMap(\.allGuilds).count == before + 2)
    }

    @Test func mockRejectsAnEmptyCodeAZeroGuildAndAnUnknownCode() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildTemplate(code: "")
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildTemplate(code: "missing")
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildTemplates(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildFromTemplate(code: "", name: "Nope", icon: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildFromTemplate(code: "community", name: "", icon: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildFromTemplate(code: "missing", name: "Nope", icon: nil)
        }
        #expect(try await mock.guilds().flatMap(\.allGuilds).contains { $0.id == guild },
                "a rejected create leaves the rail alone")
    }

    @Test func modelCachesALoad() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        #expect(model.guildTemplatesByGuild[guild] == nil)
        await model.guildTemplates(for: guild)
        #expect(model.templateError == nil)
        let cached = try #require(model.guildTemplatesByGuild[guild])
        #expect(cached.count == 3)
        #expect(cached == (try await mock.guildTemplates(guild: guild)))
    }

    @Test func modelFoldsACreatedGuildIntoTheRailAndSelectsIt() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let before = model.allGuilds.count

        let created = try #require(await model.createGuildFromTemplate(code: "community", name: "Fresh Server"))
        #expect(model.templateError == nil)
        #expect(model.allGuilds.count == before + 1)
        #expect(model.allGuilds.first { $0.id == created }?.name == "Fresh Server")
        #expect(model.scope == .guild(created), "the new guild is selected")
        #expect(try await mock.guilds().flatMap(\.allGuilds).contains { $0.id == created },
                "the service reports the same guild")
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = TemplateFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.guildTemplates(for: guild)
        #expect(model.templateError != nil)
        #expect(model.guildTemplatesByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.guildTemplates(for: guild)
        #expect(model.templateError == nil)
        #expect(model.guildTemplatesByGuild[guild]?.count == 3)

        await service.setFailing(true)
        let failed = await model.createGuildFromTemplate(code: "community", name: "Nope")
        #expect(failed == nil)
        #expect(model.templateError != nil)
        #expect(model.allGuilds.contains { $0.name == "Nope" } == false, "a failed create adds nothing")

        await service.setFailing(false)
        let created = await model.createGuildFromTemplate(code: "community", name: "Fresh Server")
        #expect(created != nil)
        #expect(model.templateError == nil)
    }

    @Test func modelRejectsAnEmptyCodeOrNameWithoutCallingTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        #expect(await model.createGuildFromTemplate(code: "  ", name: "Fresh") == nil)
        #expect(model.templateError != nil)
        #expect(await model.createGuildFromTemplate(code: "community", name: " ") == nil)
        #expect(model.templateError != nil)
        #expect(model.allGuilds.isEmpty)
    }

    @Test func mockCreatesABlankGuildAndAddsItToTheRail() async throws {
        let mock = MockDiscordClient()
        let before = try await mock.guilds().flatMap(\.allGuilds).count

        let created = try await mock.createGuild(name: "  Blank Server  ", icon: nil)
        #expect(created != 0)
        let rail = try await mock.guilds().flatMap(\.allGuilds)
        #expect(rail.count == before + 1)
        // The name is trimmed before it reaches the rail.
        #expect(rail.first { $0.id == created }?.name == "Blank Server")

        let second = try await mock.createGuild(name: "Another", icon: nil)
        #expect(second != created, "each create gets its own id")
        #expect(try await mock.guilds().flatMap(\.allGuilds).count == before + 2)
    }

    @Test func mockRejectsAGuildNameOutsideTwoToAHundredCharacters() async throws {
        let mock = MockDiscordClient()
        let before = try await mock.guilds().flatMap(\.allGuilds).count
        for name in ["", " ", "a", "  a  ", String(repeating: "a", count: 101)] {
            await #expect(throws: DiscordServiceError.unknownChannel) {
                _ = try await mock.createGuild(name: name, icon: nil)
            }
        }
        #expect(try await mock.guilds().flatMap(\.allGuilds).count == before,
                "a rejected create leaves the rail alone")
    }

    @Test func modelCreatesABlankGuildAndSelectsIt() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()

        let created = await model.createGuild(name: "Fresh Server")
        let id = try #require(created)
        #expect(model.templateError == nil)
        #expect(model.allGuilds.contains { $0.id == id })
        #expect(model.selectedGuild?.id == id, "a new server is selected")
    }

    @Test func modelRejectsAShortNameWithoutCallingTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        let before = model.allGuilds.count

        #expect(await model.createGuild(name: "a") == nil)
        #expect(model.templateError != nil)
        #expect(await model.createGuild(name: "   ") == nil)
        #expect(model.templateError != nil)
        #expect(model.allGuilds.count == before)
    }

    @Test func theCreateSheetHandsOverFromTheJoinSheet() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        model.presentJoinServer(code: "abc")
        #expect(model.isJoinServerPresented)
        model.presentCreateServer()
        #expect(!model.isJoinServerPresented, "only one sheet is open at a time")
        #expect(model.isCreateServerPresented)
    }

    @Test func projectionMapsEveryField() throws {
        let template = CoreDiscordClient.guildTemplate(GuildTemplateView(
            code: "community", name: "Community Hub", description: "A hub for everyone",
            usageCount: 1_284, creatorId: 7, createdAt: "2026-05-01T18:00:00Z",
            sourceGuildId: 9, isDirty: true,
            rolesJson: "[{\"name\":\"Admin\"}]", channelsJson: "[]"))
        #expect(template.code == "community")
        #expect(template.name == "Community Hub")
        #expect(template.description == "A hub for everyone")
        #expect(template.usageCount == 1_284)
        #expect(template.creatorID == 7)
        #expect(template.createdAt?.timeIntervalSince1970 == 1_777_658_400)
        #expect(template.rawCreatedAt == "2026-05-01T18:00:00Z")
        #expect(template.sourceGuildID == 9)
        #expect(template.isDirty)
        #expect(template.rolesJSON == "[{\"name\":\"Admin\"}]")
        #expect(template.channelsJSON == "[]")
        #expect(template.usageText.hasSuffix(" uses"), "a count above one reads as plural")

        let bare = CoreDiscordClient.guildTemplate(GuildTemplateView(
            code: "study", name: "Study Group", description: nil, usageCount: 1,
            creatorId: 0, createdAt: "not a date", sourceGuildId: 0, isDirty: nil,
            rolesJson: "[]", channelsJson: "[]"))
        #expect(bare.description == nil)
        #expect(bare.createdAt == nil, "an unparseable timestamp stays nil")
        #expect(bare.rawCreatedAt == "not a date", "the row shows the raw string instead")
        #expect(bare.isDirty == false, "an unreported flag reads as false")
        #expect(bare.usageText == "1 use")
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildTemplate(code: "community")
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildTemplates(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createGuildFromTemplate(code: "community", name: "Nope", icon: nil)
        }
    }
}
