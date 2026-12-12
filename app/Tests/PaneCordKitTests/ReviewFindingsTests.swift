import Foundation
import Testing
@testable import PaneCordKit

/// Regression tests for the app-review findings: stale caches, per-account
/// selection, draft LRU/debounce, optimistic saves, incremental refresh and
/// the spoiler depth cap.
@MainActor
@Suite("Review findings: caches, drafts, saves, refresh")
struct ReviewFindingsCacheTests {
    private func bootstrapped() async throws -> (model: AppModel, client: MockDiscordClient, guild: Snowflake) {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 5)
        let model = AppModel(service: client, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first?.id)
        return (model, client, guild)
    }

    @Test func rolesCacheRefreshesAfterMutationAndClearsOnReset() async throws {
        let (model, client, guild) = try await bootstrapped()
        await model.loadRoles(guild: guild)
        let before = try #require(model.cachedRoles(guild: guild)).count

        _ = try await client.createGuildRole(guild: guild, name: "Fresh Role", color: nil, hoist: false, mentionable: false)
        await model.loadRoles(guild: guild)
        #expect(model.cachedRoles(guild: guild)?.count == before, "the cached list is served until refreshed")

        await model.refreshRoles(guild: guild)
        #expect(model.cachedRoles(guild: guild)?.count == before + 1)
        #expect(model.cachedRoles(guild: guild)?.contains { $0.name == "Fresh Role" } == true)

        model.handleSessionReset()
        #expect(model.cachedRoles(guild: guild) == nil)
    }

    @Test func guildSettingsRefetchOnRequestAndResetClearsCache() async throws {
        let (model, client, guild) = try await bootstrapped()
        let first = try #require(await model.guildSettings(for: guild))
        _ = try await client.modifyGuild(guild: guild, patch: GuildSettingsPatch(name: "Renamed Server"))

        let cached = try #require(await model.guildSettings(for: guild))
        #expect(cached.name == first.name, "without refresh the cached settings are served")

        let refreshed = try #require(await model.guildSettings(for: guild, refresh: true))
        #expect(refreshed.name == "Renamed Server")

        model.handleSessionReset()
        let afterReset = await model.guildSettings(for: guild)
        #expect(afterReset?.name == "Renamed Server", "after a reset the settings are read fresh, not from cache")
    }

    @Test func knownUserUsesTheIndexAndResetEmptiesIt() async throws {
        let (model, _, _) = try await bootstrapped()
        let memberID = try #require(model.currentMembers.first?.user.id)
        #expect(model.knownUser(memberID)?.id == memberID)

        model.handleSessionReset()
        #expect(model.knownUser(memberID) == nil)
    }

    @Test func dmCallsRefetchOnlyWhenCallsChanged() async throws {
        let client = MockDiscordClient()
        let model = AppModel(service: client, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        await client.mockSetDMCall(DiscordCall(channelID: 42, ringing: [7]))

        await model.refreshAccountChanges(ids: [], all: false, privateChanged: false, broad: false)
        #expect(model.dmCalls.isEmpty, "a user-only refresh must not refetch DM calls")

        await model.refreshAccountChanges(ids: [], all: false, privateChanged: false, broad: false, callsChanged: true)
        #expect(model.dmCalls.map(\.channelID) == [42])
    }

    @Test func draftsEvictLeastRecentlyUsedAndDebouncePersistence() async throws {
        // LRU bound: touching channel 1 makes channel 2 the eviction victim.
        let memory = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        for channel in 1...200 { memory.setDraft("draft \(channel)", for: Snowflake(channel)) }
        memory.setDraft("touched", for: 1)
        memory.setDraft("draft 201", for: 201)
        #expect(memory.draft(for: 1) == "touched")
        #expect(memory.draft(for: 2).isEmpty, "the least recently used draft is evicted, not an arbitrary one")
        #expect(memory.draft(for: 201) == "draft 201")

        // Debounced persistence: nothing is written until the flush.
        let name = "review-drafts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        let account = try #require(model.currentUser).id
        model.setDraft("hello", for: 55)
        let key = AppModel.draftsStorageKey(account)
        #expect(defaults.data(forKey: key) == nil, "a keystroke does not encode and write drafts immediately")

        model.flushDrafts()
        let stored = try #require(defaults.data(forKey: key))
        let decoded = try JSONDecoder().decode([String: String].self, from: stored)
        #expect(decoded["55"] == "hello")
    }

    private func poll(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func failedOptimisticSaveDoesNotClobberANewerValue() async throws {
        let client = MockDiscordClient()
        let model = AppModel(service: client, persistsAppearance: false, persistsDrafts: false)
        await model.loadPrivacySettings()
        #expect(model.privacySettings?.filterRequests == true)

        await client.mockGatePrivacySaves()
        await client.mockFailPrivacySaves(true)
        let first = Task { await model.savePrivacySettings(filterRequests: false, unfilteredGuilds: [1]) }
        await poll { model.privacySettings?.unfilteredGuilds == [1] }

        let second = Task { await model.savePrivacySettings(filterRequests: false, unfilteredGuilds: [2]) }
        await poll { model.privacySettings?.unfilteredGuilds == [2] }

        await client.mockReleasePrivacySave()
        await first.value
        #expect(model.privacySettings?.unfilteredGuilds == [2],
                "the first save failing must not restore over the newer optimistic value")

        await client.mockReleasePrivacySave()
        await second.value
        #expect(model.privacySettings?.unfilteredGuilds == [1],
                "the second save failing restores its own previous value")
        #expect(model.privacyError != nil)
    }

    @Test func failedVoiceSaveRestoresPreviousValue() async throws {
        let client = MockDiscordClient()
        let model = AppModel(service: client, persistsAppearance: false, persistsDrafts: false)
        await model.loadVoiceSettings()
        #expect(model.voiceSettings?.idleTimeout == 300)

        await client.mockSetFailVoiceSaves(true)
        await model.saveVoiceIdleTimeout(600)
        #expect(model.voiceSettings?.idleTimeout == 300)
        #expect(model.voiceSettingsError != nil)

        await client.mockSetFailVoiceSaves(false)
        await model.saveVoiceIdleTimeout(600)
        #expect(model.voiceSettings?.idleTimeout == 600)
        #expect(model.voiceSettingsError == nil)
    }
}

@MainActor
@Suite("Review findings: per-account last channel")
struct ReviewFindingsSelectionTests {
    private func suite() -> UserDefaults {
        let name = "review-selection-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func selectionIsKeyedByAccountAndMigratesLegacyOnce() {
        let defaults = suite()
        let first = ChannelSelection(guild: 10, channel: 11)
        AppSession.storeSelection(first, for: 1, defaults: defaults)
        #expect(AppSession.loadSelection(for: 1, defaults: defaults) == first)
        #expect(AppSession.loadSelection(for: 2, defaults: defaults) == nil,
                "another account never inherits the first account's selection")

        defaults.set(["guild": "20", "channel": "21"], forKey: "PaneCordLastChannelV1")
        let migrated = AppSession.loadSelection(for: 3, defaults: defaults)
        #expect(migrated == ChannelSelection(guild: 20, channel: 21))
        #expect(defaults.object(forKey: "PaneCordLastChannelV1") == nil, "the legacy key is migrated away")
        #expect(AppSession.loadSelection(for: 3, defaults: defaults) == migrated)
        #expect(AppSession.loadSelection(for: 4, defaults: defaults) == nil,
                "the migrated selection belongs to one account only")

        AppSession.deleteSelection(for: 1, defaults: defaults)
        #expect(AppSession.loadSelection(for: 1, defaults: defaults) == nil)
    }
}

@MainActor
@Suite("Review findings: spoiler depth")
struct ReviewFindingsSpoilerTests {
    private func spoilerDepth(_ blocks: [MessageBlock]) -> Int {
        blocks.map { block -> Int in
            if case .spoiler(let inner) = block { return 1 + spoilerDepth(inner) }
            return 0
        }.max() ?? 0
    }

    @Test func deeplyNestedSpoilersStopAtTheDepthCap() {
        #expect(spoilerDepth(MessageContentRenderer.blocks(
            "||a\nb||", mentions: [], emoji: [], accent: .monochrome)) == 1)

        var nested = "core\nsecond line"
        for _ in 0..<60 { nested = "||" + nested + "||" }
        let blocks = MessageContentRenderer.blocks(nested, mentions: [], emoji: [], accent: .monochrome)
        #expect(spoilerDepth(blocks) <= MessageContentRenderer.maxSpoilerDepth + 1)

        // At the cap the recursive spoiler branch is not taken: the same multi-line
        // spoiler that wraps at depth 0 parses as ordinary blocks at the cap.
        let sample = "||hidden\n# heading\n```swift\nsecret\n```\n||"
        let shallow = MessageContentRenderer.blocks(sample, mentions: [], emoji: [], accent: .monochrome)
        #expect(spoilerDepth(shallow) == 1)
        let capped = MessageContentRenderer.blocks(sample, mentions: [], emoji: [], accent: .monochrome,
                                                   spoilerDepth: MessageContentRenderer.maxSpoilerDepth)
        #expect(spoilerDepth(capped) == 0)
    }
}
