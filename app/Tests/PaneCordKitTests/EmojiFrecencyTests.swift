import Foundation
import Testing
@testable import PaneCordKit

/// The emoji rankings are read and written through the settings blob, so the model is
/// checked against the mock rather than against a live account.
@MainActor
@Suite("Emoji frecency")
struct EmojiFrecencyTests {
    private func bootstrapped(_ mock: MockDiscordClient) async -> AppModel {
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theSeededRankingIsReadFromTheBlob() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadEmojiFrecency()
        let ranking = try #require(model.emojiFrecency)
        #expect(ranking.messages == ["joy", "wave"])
        #expect(ranking.reactions == ["tada"])
        #expect(ranking.version == 1)
    }

    @Test func aUseMovesTheKeyToTheFrontOfItsRanking() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadEmojiFrecency()

        await model.recordEmojiUse("wave", reaction: false)

        let ranking = try #require(model.emojiFrecency)
        #expect(ranking.messages == ["wave", "joy"])
        #expect(ranking.version == 2)
        #expect(await mock.savedEmojiFrecency.count == 1)
    }

    @Test func aReactionUseLandsInTheReactionRanking() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadEmojiFrecency()

        await model.recordEmojiUse("rocket", reaction: true)

        let ranking = try #require(model.emojiFrecency)
        #expect(ranking.reactions == ["rocket", "tada"])
        #expect(ranking.messages == ["joy", "wave"])
    }

    @Test func aKeyNeverAppearsInBothRankings() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadEmojiFrecency()

        // "joy" is a message key; using it as a reaction moves it rather than copying it.
        await model.recordEmojiUse("joy", reaction: true)

        let ranking = try #require(model.emojiFrecency)
        #expect(ranking.reactions.first == "joy")
        #expect(!ranking.messages.contains("joy"))
    }

    @Test func aFailedReadLeavesTheRankingAlone() async {
        let model = AppModel(service: BareFrecencyService(), persistsAppearance: false)
        await model.loadEmojiFrecency()
        #expect(model.emojiFrecency == nil)
    }

    @Test func aFailedSaveLeavesTheRankingAlone() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        await model.loadEmojiFrecency()
        let before = try #require(model.emojiFrecency)

        // An empty key is refused by the mock, exactly as the core refuses one.
        await model.recordEmojiUse("", reaction: false)

        #expect(model.emojiFrecency == before)
        #expect(await mock.savedEmojiFrecency.isEmpty)
    }

    @Test func theDisplayListPutsMessagesFirstWithoutRepeats() {
        let ranking = EmojiFrecency(messages: ["joy", "wave"], reactions: ["wave", "tada"])
        #expect(ranking.displayKeys == ["joy", "wave", "tada"])
    }

    @Test func theDisplayListIsBounded() {
        let keys = (0..<100).map { "key\($0)" }
        let ranking = EmojiFrecency(messages: keys, reactions: [])
        #expect(ranking.displayKeys.count == EmojiFrecency.displayLimit)
        #expect(ranking.displayKeys.first == "key0")
    }

    @Test func aShortcodeResolvesToACatalogueEntry() throws {
        let entry = try #require(UnicodeEmoji.entry(named: "joy"))
        #expect(entry.character == "😂")
        #expect(UnicodeEmoji.entry(named: "no_such_emoji") == nil)
    }
}

/// Implements only the required surface, so the frecency methods fall back to the protocol
/// defaults and the failure path is reachable.
private struct BareFrecencyService: DiscordClientService {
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
