import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose tag writes fail on demand, so the error path is reachable.
private actor ForumTagFailingService: DiscordClientService, ForumClientService {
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
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        try await base.forumDetails(guild: guild, channel: channel)
    }
    func createForumPost(parent: Channel, title: String, content: String,
                         tags: Set<UInt64>) async throws -> Channel {
        try await base.createForumPost(parent: parent, title: title, content: content, tags: tags)
    }
    func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        try await base.setForumPostTags(post, guild: guild, tags: tags)
    }
    func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag] {
        if failing { throw DiscordServiceError.sendFailed("tags unavailable") }
        return try await base.setForumTags(guild: guild, channel: channel, tags: tags)
    }
}

/// Implements only the required surface, so the tag write falls back to the protocol default.
private struct BareForumTagService: DiscordClientService, ForumClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        throw MessageSearchError.notImplemented
    }
    func createForumPost(parent: Channel, title: String, content: String,
                         tags: Set<UInt64>) async throws -> Channel {
        throw MessageSearchError.notImplemented
    }
    func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        throw MessageSearchError.notImplemented
    }
}

@MainActor @Suite struct ForumTagManagementTests {
    /// The first forum channel of the first guild, which is where the mock seeds its tags.
    private func firstForum(_ service: any DiscordClientService) async throws -> Channel {
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        return try #require(try await service.channels(guild: guild).first { $0.kind == .forum })
    }

    @Test func validationTrimsAndRejectsBadSets() throws {
        let trimmed = try ForumTagRules.validate([
            ForumTagDraft(id: 1, name: "  Help  "),
            ForumTagDraft(name: "Staff", moderated: true),
        ])
        #expect(trimmed.map(\.name) == ["Help", "Staff"])
        #expect(trimmed[1].id == nil)
        #expect(trimmed[1].moderated)

        #expect(throws: ForumTagRules.Failure.nameEmpty) {
            try ForumTagRules.validate([ForumTagDraft(name: "   ")])
        }
        #expect(throws: ForumTagRules.Failure.nameTooLong) {
            try ForumTagRules.validate([ForumTagDraft(name: String(repeating: "n", count: 21))])
        }
        #expect(throws: ForumTagRules.Failure.duplicateName("Help")) {
            try ForumTagRules.validate([ForumTagDraft(name: "Help"), ForumTagDraft(name: " Help ")])
        }
        #expect(throws: ForumTagRules.Failure.duplicateID) {
            try ForumTagRules.validate([ForumTagDraft(id: 7, name: "A"), ForumTagDraft(id: 7, name: "B")])
        }
        #expect(throws: ForumTagRules.Failure.tooMany) {
            try ForumTagRules.validate((0...ForumTagRules.maxTags).map { ForumTagDraft(name: "t\($0)") })
        }
        #expect(try ForumTagRules.validate([]).isEmpty, "an empty set is how every tag is removed")
    }

    @Test func mockReplacesTheWholeSetAndAssignsNewIDs() async throws {
        let mock = MockDiscordClient()
        let forum = try await firstForum(mock)
        let seeded = try await mock.forumDetails(guild: forum.guildID, channel: forum.id)
        #expect(seeded.tags.count == 2)

        let written = try await mock.setForumTags(
            guild: forum.guildID, channel: forum.id,
            tags: [ForumTagDraft(id: seeded.tags[0].id, name: "Renamed"),
                   ForumTagDraft(name: "New", moderated: true)])
        #expect(written.count == 2)
        #expect(written[0].id == seeded.tags[0].id, "an existing tag keeps its id")
        #expect(written[0].name == "Renamed")
        #expect(written[1].id != 0)
        #expect(written[1].moderated)

        let after = try await mock.forumDetails(guild: forum.guildID, channel: forum.id)
        #expect(after.tags == written, "the read reflects the write")
        #expect(after.tags.contains { $0.id == seeded.tags[1].id } == false, "a dropped tag is gone")
    }

    @Test func mockRejectsAnUnknownTagChannelAndGuild() async throws {
        let mock = MockDiscordClient()
        let forum = try await firstForum(mock)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.setForumTags(guild: forum.guildID, channel: 0, tags: [])
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.setForumTags(guild: 0, channel: forum.id, tags: [])
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.setForumTags(guild: forum.guildID, channel: forum.id,
                                            tags: [ForumTagDraft(id: 999, name: "Ghost")])
        }
    }

    @Test func modelReplacesTheSetAndPrunesTheFilter() async throws {
        let mock = MockDiscordClient()
        let forum = try await firstForum(mock)
        let model = ForumModel(parent: forum, service: mock)
        await model.load(.active)
        let seeded = try #require(model.details?.tags)
        #expect(seeded.count == 2)
        model.toggleTag(seeded[1].id)
        #expect(model.isFiltering)

        let saved = await model.replaceTags([ForumTagDraft(id: seeded[0].id, name: "Kept")])
        #expect(saved)
        #expect(model.error == nil)
        let after = try #require(model.details?.tags)
        #expect(after.count == 1)
        #expect(after[0].name == "Kept")
        #expect(model.isFiltering == false, "a filter on a dropped tag is pruned")
    }

    @Test func modelFailureLeavesTheSetUntouched() async throws {
        let service = ForumTagFailingService()
        let forum = try await firstForum(service)
        let model = ForumModel(parent: forum, service: service)
        await model.load(.active)
        let seeded = try #require(model.details?.tags)

        let saved = await model.replaceTags([ForumTagDraft(name: "Nope")])
        #expect(saved == false)
        #expect(model.error != nil)
        #expect(model.details?.tags == seeded, "a failed write changes nothing")

        await service.setFailing(false)
        #expect(await model.replaceTags([ForumTagDraft(name: "Nope")]))
        #expect(model.error == nil)
        #expect(model.details?.tags.map(\.name) == ["Nope"])
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareForumTagService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.setForumTags(guild: 1, channel: 2, tags: [])
        }
    }

    @Test func rowsRoundTripThroughDrafts() {
        let rows = [ForumTagRow(tagID: 7, name: "Help", moderated: false),
                    ForumTagRow(tagID: nil, name: "Staff", moderated: true)]
        #expect(rows.map(\.draft) == [ForumTagDraft(id: 7, name: "Help", moderated: false),
                                      ForumTagDraft(id: nil, name: "Staff", moderated: true)])
        #expect(rows[0].id != rows[1].id, "each row has its own identity for the list")
    }

    // MARK: - Tag emoji

    @Test func anEmojiFieldReadsAsUnicodeOrAsACustomID() throws {
        #expect(try ForumTagRules.parseEmoji("") == nil)
        #expect(try ForumTagRules.parseEmoji("   ") == nil)
        #expect(try ForumTagRules.parseEmoji("🎉") == .unicode("🎉"))
        #expect(try ForumTagRules.parseEmoji("  🎉  ") == .unicode("🎉"))
        #expect(try ForumTagRules.parseEmoji("99") == .custom(99))
        #expect(try ForumTagRules.parseEmoji(" 99 ") == .custom(99))
        // A mixed string is a unicode emoji, not a malformed id.
        #expect(try ForumTagRules.parseEmoji("99a") == .unicode("99a"))
    }

    @Test func anEmojiFieldRejectsAZeroIDAndAnOverlongName() throws {
        #expect(throws: ForumTagRules.Failure.emojiIDZero) {
            try ForumTagRules.parseEmoji("0")
        }
        #expect(throws: ForumTagRules.Failure.emojiNameTooLong) {
            try ForumTagRules.parseEmoji(String(repeating: "e", count: ForumTagRules.maxEmojiNameLength + 1))
        }
        let longest = String(repeating: "e", count: ForumTagRules.maxEmojiNameLength)
        #expect(try ForumTagRules.parseEmoji(longest) == .unicode(longest))
    }

    @Test func validationRejectsBothEmojiFormsAtOnce() {
        #expect(throws: ForumTagRules.Failure.bothEmojiForms("Help")) {
            try ForumTagRules.validate([ForumTagDraft(name: "Help", emojiID: 99, emojiName: "🎉")])
        }
        #expect(throws: ForumTagRules.Failure.emojiIDZero) {
            try ForumTagRules.validate([ForumTagDraft(name: "Help", emojiID: 0)])
        }
        #expect(throws: ForumTagRules.Failure.emojiNameTooLong) {
            try ForumTagRules.validate([ForumTagDraft(name: "Help", emojiName: "   ")])
        }
    }

    @Test func validationTrimsTheEmojiName() throws {
        let trimmed = try ForumTagRules.validate([ForumTagDraft(name: "Help", emojiName: "  🎉  ")])
        #expect(trimmed[0].emojiName == "🎉")
        #expect(trimmed[0].emojiID == nil)
    }

    @Test func aRowCarriesItsEmojiIntoTheDraft() {
        let unicode = ForumTagRow(tagID: 7, name: "Help", moderated: false, emoji: "🎉")
        #expect(unicode.draft.emojiName == "🎉")
        #expect(unicode.draft.emojiID == nil)
        let custom = ForumTagRow(tagID: 7, name: "Help", moderated: false, emoji: "99")
        #expect(custom.draft.emojiID == 99)
        #expect(custom.draft.emojiName == nil)
        let none = ForumTagRow(tagID: 7, name: "Help", moderated: false)
        #expect(none.draft.emojiID == nil)
        #expect(none.draft.emojiName == nil)
        // A malformed field is dropped from the draft rather than crashing the row.
        let broken = ForumTagRow(tagID: 7, name: "Help", moderated: false, emoji: "0")
        #expect(broken.draft.emojiID == nil)
        #expect(broken.draft.emojiName == nil)
    }

    @Test func aTagExposesItsEmojiForDisplay() {
        #expect(ForumTag(id: 1, name: "A").emoji == nil)
        #expect(ForumTag(id: 1, name: "A", emojiName: "🎉").emoji == .unicode("🎉"))
        #expect(ForumTag(id: 1, name: "A", emojiID: 99).emoji == .custom(99))
        // A custom emoji wins over a stray name, which Discord never sends but a fixture might.
        #expect(ForumTag(id: 1, name: "A", emojiID: 99, emojiName: "🎉").emoji == .custom(99))
        #expect(ForumTag(id: 1, name: "A", emojiName: "").emoji == nil)
    }

    @Test func anEmojiRoundTripsThroughItsFieldText() {
        #expect(ForumTagEmoji.unicode("🎉").fieldText == "🎉")
        #expect(ForumTagEmoji.custom(99).fieldText == "99")
        #expect(ForumTagEmoji.unicode("🎉").imageURL == nil)
        #expect(ForumTagEmoji.custom(99).imageURL?.absoluteString
                == "https://cdn.discordapp.com/emojis/99.png?size=32")
    }

    @Test func theMockKeepsATagEmoji() async throws {
        let mock = MockDiscordClient()
        let forum = try await firstForum(mock)
        let written = try await mock.setForumTags(
            guild: forum.guildID, channel: forum.id,
            tags: [ForumTagDraft(name: "Help", emojiName: "🎉"),
                   ForumTagDraft(name: "Staff", moderated: true, emojiID: 99)])
        #expect(written[0].emoji == .unicode("🎉"))
        #expect(written[1].emoji == .custom(99))
        let reread = try await mock.forumDetails(guild: forum.guildID, channel: forum.id)
        #expect(reread.tags.map(\.emoji) == [.unicode("🎉"), .custom(99)])
    }

    @Test func movingARowReordersTheSet() {
        let rows = ["a", "b", "c", "d"]
        #expect(ForumTagOrder.move(rows, from: 0, to: 2) == ["b", "c", "a", "d"])
        #expect(ForumTagOrder.move(rows, from: 3, to: 0) == ["d", "a", "b", "c"])
        #expect(ForumTagOrder.move(rows, from: 1, to: 2) == ["a", "c", "b", "d"])
        // A move onto itself and an index outside the list both leave the order alone.
        #expect(ForumTagOrder.move(rows, from: 1, to: 1) == rows)
        #expect(ForumTagOrder.move(rows, from: -1, to: 2) == rows)
        #expect(ForumTagOrder.move(rows, from: 0, to: 4) == rows)
        #expect(ForumTagOrder.move([String](), from: 0, to: 0) == [])
    }

    @Test func aDragMovesTheRowItCarriesById() {
        let rows = [ForumTagRow(tagID: 1, name: "a", moderated: false),
                    ForumTagRow(tagID: 2, name: "b", moderated: false),
                    ForumTagRow(tagID: 3, name: "c", moderated: false)]
        let moved = ForumTagOrder.move(rows, id: rows[0].id, to: 2)
        #expect(moved.map(\.name) == ["b", "c", "a"])
        // The id survives the move, so a second drag still finds the same row.
        #expect(moved[2].id == rows[0].id)
        // Dropping a row onto itself, an unknown id and an out-of-range target all leave
        // the order alone.
        #expect(ForumTagOrder.move(rows, id: rows[1].id, to: 1).map(\.name) == ["a", "b", "c"])
        #expect(ForumTagOrder.move(rows, id: UUID(), to: 0).map(\.name) == ["a", "b", "c"])
        #expect(ForumTagOrder.move(rows, id: rows[0].id, to: 3).map(\.name) == ["a", "b", "c"])
        #expect(ForumTagOrder.move([ForumTagRow](), id: UUID(), to: 0).isEmpty)
    }

    @Test func theEndsOfTheListCannotMoveFurther() {
        #expect(!ForumTagOrder.canMove(0, in: 3, up: true))
        #expect(ForumTagOrder.canMove(1, in: 3, up: true))
        #expect(ForumTagOrder.canMove(1, in: 3, up: false))
        #expect(!ForumTagOrder.canMove(2, in: 3, up: false))
        // A single row can move nowhere, and an out-of-range index is never movable.
        #expect(!ForumTagOrder.canMove(0, in: 1, up: true))
        #expect(!ForumTagOrder.canMove(0, in: 1, up: false))
        #expect(!ForumTagOrder.canMove(5, in: 3, up: true))
        #expect(!ForumTagOrder.canMove(-1, in: 3, up: false))
    }

    @Test func aReorderedSetSavesInTheNewOrder() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await mock.channels(guild: guild).first { $0.kind == .forum })
        let before = try await mock.forumDetails(guild: guild, channel: channel.id).tags
        #expect(before.count >= 2)
        let drafts = before.map { ForumTagDraft(id: $0.id, name: $0.name, moderated: $0.moderated) }
        let reordered = ForumTagOrder.move(drafts, from: 0, to: drafts.count - 1)
        let saved = try await mock.setForumTags(guild: guild, channel: channel.id, tags: reordered)
        #expect(saved.map(\.id) == reordered.map(\.id))
        #expect(saved.first?.id == before[1].id)
        #expect(saved.last?.id == before[0].id)
    }
}
