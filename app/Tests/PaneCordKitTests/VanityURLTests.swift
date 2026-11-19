import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose vanity writes fail on demand, so the model's error path is
/// reachable without a second service implementation.
private actor VanityFailingService: DiscordClientService {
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
    func guildVanityURL(guild: Snowflake) async throws -> GuildVanityURL {
        try await base.guildVanityURL(guild: guild)
    }
    func modifyGuildVanityURL(guild: Snowflake, code: String) async throws -> GuildVanityURL {
        if failing { throw DiscordServiceError.sendFailed("vanity writes unavailable") }
        return try await base.modifyGuildVanityURL(guild: guild, code: code)
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

private func secondGuild(_ service: DiscordClientService) async throws -> Snowflake {
    let all = try await service.guilds().flatMap(\.allGuilds)
    try #require(all.count > 1)
    return all[1].id
}

@MainActor @Suite struct VanityURLTests {
    @Test func theMockSeedsAClaimedCodeOnTheFirstGuild() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let vanity = try await mock.guildVanityURL(guild: guild)

        #expect(vanity.code == "panecord")
        #expect(vanity.uses == 42)
        #expect(vanity.isClaimed)
        #expect(vanity.url == URL(string: "https://discord.gg/panecord"))
    }

    @Test func theMockReportsNoCodeForAnotherGuild() async throws {
        let mock = MockDiscordClient()
        let guild = try await secondGuild(mock)
        let vanity = try await mock.guildVanityURL(guild: guild)

        #expect(vanity.code == nil)
        #expect(vanity.uses == 0)
        #expect(vanity.isClaimed == false)
        #expect(vanity.url == nil)
    }

    @Test func theMockRejectsAnUnknownGuild() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildVanityURL(guild: 0)
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.modifyGuildVanityURL(guild: 0, code: "panecord")
        }
    }

    @Test func theMockKeepsAWriteForTheNextRead() async throws {
        let mock = MockDiscordClient()
        let guild = try await secondGuild(mock)

        let written = try await mock.modifyGuildVanityURL(guild: guild, code: "new-code")
        #expect(written.code == "new-code")
        #expect(written.uses == 0, "a fresh claim starts at zero uses")
        #expect(try await mock.guildVanityURL(guild: guild).code == "new-code")
    }

    @Test func theMockKeepsTheUseCountAcrossACodeChange() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        let written = try await mock.modifyGuildVanityURL(guild: guild, code: "renamed")
        #expect(written.code == "renamed")
        #expect(written.uses == 42, "the use count belongs to the guild, not the code")
    }

    @Test func theMockRejectsAnInvalidCode() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        for code in ["", "ab", "Upper", "-lead", "trail-", "two--hyphens", "under_score"] {
            await #expect(throws: DiscordServiceError.self) {
                _ = try await mock.modifyGuildVanityURL(guild: guild, code: code)
            }
        }
        #expect(try await mock.guildVanityURL(guild: guild).code == "panecord",
                "a rejected write leaves the seeded code alone")
    }

    @Test func theCodeErrorFollowsTheCoreRule() {
        #expect(GuildVanityValidation.codeError("abc") == nil)
        #expect(GuildVanityValidation.codeError("a1-b2") == nil)
        #expect(GuildVanityValidation.codeError(String(repeating: "a", count: 32)) == nil)

        #expect(GuildVanityValidation.codeError("") != nil)
        #expect(GuildVanityValidation.codeError("ab") != nil)
        #expect(GuildVanityValidation.codeError(String(repeating: "a", count: 33)) != nil)
        #expect(GuildVanityValidation.codeError("-abc") != nil)
        #expect(GuildVanityValidation.codeError("abc-") != nil)
        #expect(GuildVanityValidation.codeError("a--b") != nil)
        #expect(GuildVanityValidation.codeError("Abc") != nil)
        #expect(GuildVanityValidation.codeError("a_b") != nil)
        #expect(GuildVanityValidation.codeError("a b") != nil)
    }

    @Test func theModelCachesALoad() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        #expect(model.vanityURLByGuild[guild] == nil)
        let loaded = try #require(await model.vanityURL(for: guild))
        #expect(loaded.code == "panecord")
        #expect(model.vanityURLByGuild[guild] == loaded)
        #expect(model.vanityError == nil)
    }

    @Test func theModelFoldsAWriteIntoTheCache() async throws {
        let mock = MockDiscordClient()
        let guild = try await secondGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        let saved = await model.updateVanityURL(code: "claimed", guild: guild)
        #expect(saved)
        #expect(model.vanityError == nil)
        #expect(model.vanityURLByGuild[guild]?.code == "claimed")
        #expect(model.isSavingVanity == false)
    }

    @Test func theModelLowercasesAndTrimsTheCode() async throws {
        let mock = MockDiscordClient()
        let guild = try await secondGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        let saved = await model.updateVanityURL(code: "  Mixed-Case  ", guild: guild)
        #expect(saved)
        #expect(model.vanityURLByGuild[guild]?.code == "mixed-case")
    }

    @Test func theModelRejectsAnInvalidCodeWithoutCallingTheService() async throws {
        let mock = MockDiscordClient()
        let guild = try await secondGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        let saved = await model.updateVanityURL(code: "ab", guild: guild)
        #expect(saved == false)
        #expect(model.vanityError != nil)
        #expect(model.vanityURLByGuild[guild] == nil, "a rejected write caches nothing")
    }

    @Test func theModelSurfacesAWriteErrorAndClearsItOnTheNextSuccess() async throws {
        let service = VanityFailingService()
        let guild = try await secondGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        let failed = await model.updateVanityURL(code: "claimed", guild: guild)
        #expect(failed == false)
        #expect(model.vanityError != nil)
        #expect(model.vanityURLByGuild[guild] == nil)

        await service.setFailing(false)
        let saved = await model.updateVanityURL(code: "claimed", guild: guild)
        #expect(saved)
        #expect(model.vanityError == nil)
        #expect(model.vanityURLByGuild[guild]?.code == "claimed")
    }

    @Test func theCoreProjectionMapsTheView() {
        let claimed = CoreDiscordClient.guildVanityURL(GuildVanityUrlView(code: "panecord", uses: 7))
        #expect(claimed.code == "panecord")
        #expect(claimed.uses == 7)
        #expect(claimed.isClaimed)

        let unclaimed = CoreDiscordClient.guildVanityURL(GuildVanityUrlView(code: nil, uses: 0))
        #expect(unclaimed.code == nil)
        #expect(unclaimed.uses == 0)
        #expect(unclaimed.isClaimed == false)
        #expect(unclaimed.url == nil)
    }
}
