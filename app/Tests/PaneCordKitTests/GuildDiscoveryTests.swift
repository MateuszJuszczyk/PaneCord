import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose discovery calls fail on demand, so the error path is reachable.
private actor DiscoveryFailingService: DiscordClientService {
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
    func guildDiscovery(guild: Snowflake) async throws -> GuildDiscovery? {
        if failing { throw DiscordServiceError.sendFailed("discovery unavailable") }
        return try await base.guildDiscovery(guild: guild)
    }
    func guildDiscoveryCategories(guild: Snowflake) async throws -> [DiscoveryCategory] {
        if failing { throw DiscordServiceError.sendFailed("discovery unavailable") }
        return try await base.guildDiscoveryCategories(guild: guild)
    }
    func discoveryGuilds(category: Snowflake, offset: Int?, limit: Int?) async throws -> [DiscoveryGuild] {
        if failing { throw DiscordServiceError.sendFailed("discovery unavailable") }
        return try await base.discoveryGuilds(category: category, offset: offset, limit: limit)
    }
    func guildDiscoveryValid(guild: Snowflake) async throws -> Bool {
        if failing { throw DiscordServiceError.sendFailed("discovery unavailable") }
        return try await base.guildDiscoveryValid(guild: guild)
    }
}

/// Implements only the required surface, so the discovery methods fall back to the
/// protocol defaults.
private struct BareDiscoveryService: DiscordClientService {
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

@MainActor @Suite struct GuildDiscoveryTests {
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func mockSeedsAFixedCategoryList() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let categories = try await mock.guildDiscoveryCategories(guild: guild)

        #expect(categories.count == 5)
        #expect(categories.first?.name == "Gaming")
        #expect(categories.first?.isPrimary == true)
        #expect(categories.filter(\.isPrimary).count == 1, "only one category is the primary one")
        #expect(Set(categories.map(\.id)).count == categories.count, "every category has its own id")
        #expect(categories == (try await mock.guildDiscoveryCategories(guild: guild)), "the list is stable")
    }

    @Test func mockPagesThroughACategory() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let category = try #require(try await mock.guildDiscoveryCategories(guild: guild).first).id

        let first = try await mock.discoveryGuilds(category: category, offset: nil, limit: 24)
        #expect(first.count == 24, "a full first page")

        let second = try await mock.discoveryGuilds(category: category, offset: 24, limit: 24)
        #expect(second.count == 6, "a short second page ends the list")
        #expect(Set((first + second).map(\.id)).count == 30, "every guild has its own id")
        #expect(try await mock.discoveryGuilds(category: category, offset: 30, limit: 24).isEmpty,
                "an offset past the end lists nothing")
        #expect(first == (try await mock.discoveryGuilds(category: category, offset: nil, limit: 24)),
                "paging is deterministic")
    }

    @Test func mockListsOnlyTheFirstGuildAndFindsItEligible() async throws {
        let mock = MockDiscordClient()
        let guilds = try await mock.guilds().flatMap(\.allGuilds)
        let first = try #require(guilds.first)
        let other = try #require(guilds.dropFirst().first)

        let listed = try #require(try await mock.guildDiscovery(guild: first.id))
        #expect(listed.isListed)
        #expect(listed.primaryCategoryID == 1)
        #expect(listed.keywords == ["panecord", "swift", "rust"])
        #expect(try await mock.guildDiscoveryValid(guild: first.id))

        let unlisted = try #require(try await mock.guildDiscovery(guild: other.id))
        #expect(unlisted.isListed == false)
        #expect(unlisted.keywords.isEmpty)
        #expect(try await mock.guildDiscoveryValid(guild: other.id) == false)
    }

    @Test func mockRejectsZeroIDsAndAnOutOfRangeLimit() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let category = try #require(try await mock.guildDiscoveryCategories(guild: guild).first).id

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildDiscovery(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildDiscoveryCategories(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildDiscoveryValid(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.discoveryGuilds(category: 0, offset: nil, limit: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.discoveryGuilds(category: 99, offset: nil, limit: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.discoveryGuilds(category: category, offset: nil, limit: 25)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.discoveryGuilds(category: category, offset: nil, limit: 0)
        }
    }

    @Test func modelCachesADiscoveryLoad() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.guildDiscovery(for: guild)
        #expect(model.discoveryError == nil)
        #expect(model.guildDiscoveryByGuild[guild]?.isListed == true)
        #expect(model.guildDiscoveryEligibility[guild] == true)

        await model.discoveryCategories(guild: guild)
        #expect(model.discoveryError == nil)
        let categories = try #require(model.discoveryCategoriesByGuild[guild])
        #expect(categories.count == 5)

        let category = try #require(categories.first).id
        #expect(model.discoveryHasMore(category) == false, "a category with no list offers no Load More")

        await model.discoveryGuilds(for: category)
        #expect(model.discoveryError == nil)
        #expect(model.discoveryGuildsByCategory[category]?.count == 24)
        #expect(model.discoveryHasMore(category), "a full page offers Load More")

        await model.loadMoreDiscoveryGuilds(for: category)
        #expect(model.discoveryError == nil)
        #expect(model.discoveryGuildsByCategory[category]?.count == 30)
        #expect(model.discoveryHasMore(category) == false, "a short page ends the list")

        await model.loadMoreDiscoveryGuilds(for: category)
        #expect(model.discoveryGuildsByCategory[category]?.count == 30, "an exhausted category loads nothing more")
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = DiscoveryFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.discoveryCategories(guild: guild)
        #expect(model.discoveryError != nil)
        #expect(model.discoveryCategoriesByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.discoveryCategories(guild: guild)
        #expect(model.discoveryError == nil)
        let category = try #require(model.discoveryCategoriesByGuild[guild]?.first).id

        await service.setFailing(true)
        await model.discoveryGuilds(for: category)
        #expect(model.discoveryError != nil)
        #expect(model.discoveryGuildsByCategory[category] == nil)

        await service.setFailing(false)
        await model.discoveryGuilds(for: category)
        #expect(model.discoveryError == nil)
        #expect(model.discoveryGuildsByCategory[category]?.count == 24)

        await service.setFailing(true)
        await model.guildDiscovery(for: guild)
        #expect(model.discoveryError != nil)
        #expect(model.guildDiscoveryByGuild[guild] == nil)

        await service.setFailing(false)
        await model.guildDiscovery(for: guild)
        #expect(model.discoveryError == nil)
        #expect(model.guildDiscoveryEligibility[guild] == true)
    }

    @Test func modelRejectsZeroIDs() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.guildDiscovery(for: 0)
        #expect(model.discoveryError != nil)
        await model.guildDiscoveryValid(for: 0)
        #expect(model.discoveryError != nil)
        await model.discoveryCategories(guild: 0)
        #expect(model.discoveryError != nil)
        await model.discoveryGuilds(for: 0)
        #expect(model.discoveryError != nil)
        await model.loadMoreDiscoveryGuilds(for: 0)
        #expect(model.discoveryError != nil)
        #expect(model.discoveryGuildsByCategory.isEmpty)
    }

    @Test func coreProjectionCarriesEveryDiscoveryField() {
        let discovery = CoreDiscordClient.guildDiscovery(GuildDiscoveryView(
            guildId: 5, primaryCategoryId: 1, keywords: ["gaming", "friends"],
            emojiDiscoverable: true, customBrowseEnabled: true,
            customBrowseDescription: "A place", customBrowsePrimaryColor: "#5865F2",
            customBrowseSecondaryColor: "#23272A", customBrowseBanner: "banner_hash",
            customBrowseEmoji: "emoji_hash", customBrowseEmojiId: 7,
            customBrowseEmojiName: "wave", customBrowseEmojiAnimated: true))
        #expect(discovery.guildID == 5)
        #expect(discovery.primaryCategoryID == 1)
        #expect(discovery.keywords == ["gaming", "friends"])
        #expect(discovery.emojiDiscoverable)
        #expect(discovery.isListed)
        #expect(discovery.customBrowseDescription == "A place")
        #expect(discovery.customBrowsePrimaryColor == "#5865F2")
        #expect(discovery.customBrowseSecondaryColor == "#23272A")
        #expect(discovery.customBrowseBanner == "banner_hash")
        #expect(discovery.customBrowseEmoji == "emoji_hash")
        #expect(discovery.customBrowseEmojiID == 7)
        #expect(discovery.customBrowseEmojiName == "wave")
        #expect(discovery.customBrowseEmojiAnimated)

        let bare = CoreDiscordClient.guildDiscovery(GuildDiscoveryView(
            guildId: 6, primaryCategoryId: nil, keywords: [], emojiDiscoverable: false,
            customBrowseEnabled: false, customBrowseDescription: nil, customBrowsePrimaryColor: nil,
            customBrowseSecondaryColor: nil, customBrowseBanner: nil, customBrowseEmoji: nil,
            customBrowseEmojiId: nil, customBrowseEmojiName: nil, customBrowseEmojiAnimated: false))
        #expect(bare.isListed == false)
        #expect(bare.primaryCategoryID == nil)

        let category = CoreDiscordClient.discoveryCategory(DiscoveryCategoryView(id: 3, name: "Music", primary: false))
        #expect(category.id == 3)
        #expect(category.name == "Music")
        #expect(category.isPrimary == false)

        let guild = CoreDiscordClient.discoveryGuild(DiscoveryGuildView(
            id: 9, name: "Pixel Forge", icon: "icon_hash", description: "A community",
            approximateMemberCount: 1_200, approximatePresenceCount: 90,
            verified: true, partnered: false, primaryCategoryId: 1))
        #expect(guild.id == 9)
        #expect(guild.name == "Pixel Forge")
        #expect(guild.iconHash == "icon_hash")
        #expect(guild.description == "A community")
        #expect(guild.memberCount == 1_200)
        #expect(guild.presenceCount == 90)
        #expect(guild.isVerified)
        #expect(guild.isPartnered == false)
        #expect(guild.primaryCategoryID == 1)
        #expect(guild.initials == "PF")
        #expect(guild.counts.contains("member"))
        #expect(guild.counts.contains("online"))

        let bareGuild = CoreDiscordClient.discoveryGuild(DiscoveryGuildView(
            id: 10, name: "Night Owls", icon: nil, description: nil,
            approximateMemberCount: nil, approximatePresenceCount: nil,
            verified: false, partnered: false, primaryCategoryId: nil))
        #expect(bareGuild.memberCount == nil, "an unreported count stays nil rather than reading as zero")
        #expect(bareGuild.presenceCount == nil)
        #expect(bareGuild.counts.isEmpty)
        #expect(bareGuild.initials == "NO")
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareDiscoveryService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildDiscovery(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildDiscoveryCategories(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.discoveryGuilds(category: 1, offset: nil, limit: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildDiscoveryValid(guild: 1)
        }
    }
}
