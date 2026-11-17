import Foundation
import Testing
@testable import PaneCordKit

private func member(_ id: Snowflake, _ name: String, username: String? = nil) -> Member {
    Member(user: User(id: id, username: username ?? name.lowercased(), displayName: name, avatarHue: 0, status: .online), roles: [])
}

private func channel(_ id: Snowflake, _ name: String, kind: ChannelKind = .text, thread: ThreadChannelKind? = nil) -> Channel {
    Channel(id: id, guildID: 1, name: name, kind: kind, position: 0, threadKind: thread)
}

@Suite struct ComposerAutocompleteTokenTests {
    private func token(_ text: String, caret: Int? = nil) -> ComposerAutocomplete.Token? {
        ComposerAutocomplete.token(in: text, caret: caret ?? text.utf16.count)
    }

    @Test func detectsMemberAndChannelTokensAtTheCaret() {
        #expect(token("hi @") == .init(kind: .member, query: "", start: 3, end: 4))
        #expect(token("hi @jo") == .init(kind: .member, query: "jo", start: 3, end: 6))
        #expect(token("hi #gen") == .init(kind: .channel, query: "gen", start: 3, end: 7))
        #expect(token("@jo") == .init(kind: .member, query: "jo", start: 0, end: 3))
    }

    @Test func usesTheCaretRatherThanTheEndOfTheBuffer() {
        #expect(token("@john hi", caret: 3) == .init(kind: .member, query: "jo", start: 0, end: 3))
        #expect(token("@john hi", caret: 8) == nil, "the caret is in a plain word")
    }

    @Test func requiresTheSigilToOpenTheWord() {
        #expect(token("mail@example") == nil)
        #expect(token("a#b") == nil)
        #expect(token("hello") == nil)
        #expect(token("", caret: 0) == nil)
    }

    @Test func stopsAtWhitespaceAndRejectsASecondSigil() {
        #expect(token("line1\n@jo") == .init(kind: .member, query: "jo", start: 6, end: 9))
        #expect(token("tab\t#ge") == .init(kind: .channel, query: "ge", start: 4, end: 7))
        #expect(token("@a@b") == nil)
        #expect(token("#a#b") == nil)
    }

    @Test func ignoresQueriesLongerThanTheLimit() {
        let long = "@" + String(repeating: "a", count: ComposerAutocomplete.maxQueryLength + 1)
        #expect(token(long) == nil)
        let atLimit = "@" + String(repeating: "a", count: ComposerAutocomplete.maxQueryLength)
        #expect(token(atLimit)?.query.count == ComposerAutocomplete.maxQueryLength)
    }
}

@Suite struct ComposerAutocompleteSuggestionTests {
    private let members = [
        member(1, "Jordan Lee", username: "jordan"),
        member(2, "Jo Quinn", username: "joquinn"),
        member(3, "Marta", username: "marta"),
        member(4, "Bo", username: "jo_bo"),
    ]
    private let channels = [
        channel(10, "general"),
        channel(11, "General Chat"),
        channel(12, "Voice", kind: .voice),
        channel(13, "Category", kind: .category),
        channel(14, "Thread", thread: .public),
    ]

    private func suggestions(_ text: String, members: [Member] = [], channels: [Channel] = []) -> [ComposerSuggestion] {
        guard let token = ComposerAutocomplete.token(in: text, caret: text.utf16.count) else { return [] }
        return ComposerAutocomplete.suggestions(for: token, members: members, channels: channels)
    }

    @Test func memberPrefixMatchesRankBeforeSubstringMatches() {
        let result = suggestions("@jo", members: members)
        #expect(result.map(\.title) == ["Jordan Lee", "Jo Quinn", "Bo"], "prefix matches first, then the username substring")
        #expect(result.map(\.insert) == ["<@1>", "<@2>", "<@4>"])
    }

    @Test func memberMatchingIsCaseInsensitiveAndCoversTheUsername() {
        #expect(suggestions("@JORDAN", members: members).map(\.title) == ["Jordan Lee"])
        #expect(suggestions("@marta", members: members).map(\.title) == ["Marta"])
        #expect(suggestions("@zzz", members: members).isEmpty)
    }

    @Test func emptyQueryListsCandidatesInCallerOrder() {
        #expect(suggestions("@", members: members).map(\.title) == ["Jordan Lee", "Jo Quinn", "Marta", "Bo"])
        #expect(suggestions("#", channels: channels).map(\.title) == ["general", "General Chat", "Voice", "Thread"])
    }

    @Test func channelSuggestionsSkipCategoriesAndKeepThreadsAndVoice() {
        let result = suggestions("#", channels: channels)
        #expect(result.contains { $0.title == "Category" } == false)
        #expect(result.first { $0.title == "Voice" }?.symbol == "speaker.wave.2.fill")
        #expect(result.first { $0.title == "Thread" }?.subtitle == "Thread")
        #expect(result.first { $0.title == "general" }?.insert == "<#10>")
    }

    @Test func resultsAreBounded() {
        let many = (1...40).map { member(Snowflake($0), "User \($0)") }
        #expect(suggestions("@user", members: many).count == ComposerAutocomplete.limit)
    }
}

@Suite struct ComposerAutocompleteRoleAndEmojiTests {
    private let members = [member(1, "Jordan Lee", username: "jordan"), member(2, "Moderator Bot", username: "modbot")]
    private let roles = [
        Role(id: 50, name: "Moderator", color: 0x23A55A, position: 4, isHoisted: true),
        Role(id: 51, name: "Contributor", color: nil, position: 2, isHoisted: false),
    ]
    private let emojis = [
        CustomEmoji(id: 900, name: "blobheart", animated: false, url: nil),
        CustomEmoji(id: 901, name: "partyblob", animated: true, url: nil),
        CustomEmoji(id: 902, name: "gone", animated: false, url: nil, available: false),
    ]

    private func suggestions(_ text: String) -> [ComposerSuggestion] {
        guard let token = ComposerAutocomplete.token(in: text, caret: text.utf16.count) else { return [] }
        return ComposerAutocomplete.suggestions(for: token, members: members, channels: [],
                                                roles: roles, emojis: emojis)
    }

    @Test func rolesShareTheAtListAndInsertTheRoleToken() {
        let result = suggestions("@mod")
        #expect(result.map(\.title) == ["Moderator Bot", "Moderator"], "members keep their order, then roles")
        let role = result.first { $0.kind == .role }
        #expect(role?.insert == "<@&50>")
        #expect(role?.subtitle == "Role")
        #expect(role?.color == 0x23A55A)
    }

    @Test func roleWithoutAColorStillAppears() {
        let result = suggestions("@contrib")
        #expect(result.map(\.title) == ["Contributor"])
        #expect(result.first?.color == nil)
    }

    @Test func emojiTokenNeedsTwoCharactersAndRejectsASecondColon() {
        #expect(ComposerAutocomplete.token(in: ":b", caret: 2) == nil)
        #expect(ComposerAutocomplete.token(in: ":bl", caret: 3) == .init(kind: .emoji, query: "bl", start: 0, end: 3))
        #expect(ComposerAutocomplete.token(in: ":blob:", caret: 6) == nil, "the closing colon ends the token")
        #expect(ComposerAutocomplete.token(in: "https://x", caret: 9) == nil, "the sigil must open the word")
        #expect(ComposerAutocomplete.token(in: "12:30", caret: 5) == nil)
    }

    @Test func emojiSuggestionsSkipUnavailableAndInsertTheToken() {
        let result = suggestions(":bl")
        #expect(result.first?.title == "blobheart", "server emoji rank ahead of unicode shortcodes")
        #expect(result.first?.insert == "<:blobheart:900>")
        #expect(suggestions(":party").first?.insert == "<a:partyblob:901>")
        #expect(suggestions(":party").first?.subtitle == "Animated")
        #expect(suggestions(":gone").isEmpty, "unavailable emoji cannot be sent")
    }

    @Test func unicodeShortcodesInsertTheCharacter() {
        let result = suggestions(":shrug")
        #expect(result.first?.title == "shrug")
        #expect(result.first?.insert == "🤷")
        #expect(result.first?.preview == "🤷")
        #expect(result.first?.avatarURL == nil)
        #expect(suggestions(":thumbsup").first?.insert == "👍")
        #expect(suggestions(":fire").first?.insert == "🔥")
    }

    @Test func unicodeShortcodesRankPrefixBeforeSubstring() {
        let result = suggestions(":cat")
        #expect(result.first?.title == "cat", "an exact prefix outranks `cactus` and the `_cat` names")
        #expect(result.contains { $0.title == "crying_cat_face" }, "a substring match still appears")
        #expect(result.count <= ComposerAutocomplete.limit)
    }

    @Test func unknownShortcodeProducesNoSuggestion() {
        #expect(suggestions(":zzzznotanemoji").isEmpty)
    }

    @Test func emojiPrefixRanksBeforeSubstring() {
        let result = suggestions(":blob")
        #expect(result.map(\.title) == ["blobheart", "partyblob"])
    }
}

@MainActor @Suite struct ComposerAutocompleteRoleLoadingTests {
    @Test func openingAGuildChannelLoadsRolesHighestFirst() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let guild = model.guildNodes.compactMap({ node -> Snowflake? in
            if case .guild(let value) = node { return value.id }
            return nil
        }).first,
              let channel = model.channelsByGuild[guild]?.first(where: { $0.kind == .text }) else {
            Issue.record("mock account has no guild text channel")
            return
        }
        await model.open(channel: channel.id)
        let roles = model.mentionableRoles
        #expect(!roles.isEmpty)
        #expect(roles.map(\.position) == roles.map(\.position).sorted(by: >))
        #expect(roles.contains { $0.name == "Moderator" })
    }

    @Test func homeScopeHasNoRoles() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .home)
        #expect(model.mentionableRoles.isEmpty)
    }
}

@MainActor @Suite struct ComposerAutocompleteModelTests {
    private let members = [member(1, "Jordan Lee"), member(2, "Jo Quinn")]
    private let channels = [channel(10, "general")]

    @Test func updateShowsSuggestionsAndResetsTheHighlight() {
        let model = ComposerAutocompleteModel()
        model.update(text: "@", caret: 1, members: members, channels: channels)
        #expect(model.isVisible)
        #expect(model.selected == 0)
        #expect(model.suggestions.count == 2)
    }

    @Test func moveWrapsInBothDirections() {
        let model = ComposerAutocompleteModel()
        model.update(text: "@", caret: 1, members: members, channels: channels)
        model.move(-1)
        #expect(model.selected == 1)
        model.move(1)
        #expect(model.selected == 0)
        model.move(1)
        #expect(model.selected == 1)
    }

    @Test func narrowingKeepsTheHighlightedCandidate() {
        let model = ComposerAutocompleteModel()
        model.update(text: "@", caret: 1, members: members, channels: channels)
        model.move(1)
        #expect(model.suggestions[model.selected].title == "Jo Quinn")
        model.update(text: "@jo", caret: 3, members: members, channels: channels)
        #expect(model.suggestions[model.selected].title == "Jo Quinn")
    }

    @Test func acceptReturnsTheTokenAndRangeThenClears() {
        let model = ComposerAutocompleteModel()
        model.update(text: "hi @jo", caret: 6, members: members, channels: channels)
        let accepted = model.accept()
        #expect(accepted?.insert == "<@1> ", "a trailing space keeps typing outside the token")
        #expect(accepted?.start == 3)
        #expect(accepted?.end == 6)
        #expect(!model.isVisible)
        #expect(model.accept() == nil)
    }

    @Test func missingCaretOrPlainTextClearsTheList() {
        let model = ComposerAutocompleteModel()
        model.update(text: "@", caret: 1, members: members, channels: channels)
        model.update(text: "@", caret: nil, members: members, channels: channels)
        #expect(!model.isVisible)
        model.update(text: "@", caret: 1, members: members, channels: channels)
        model.update(text: "hello", caret: 5, members: members, channels: channels)
        #expect(!model.isVisible)
    }

    @Test func dismissClearsWithoutAccepting() {
        let model = ComposerAutocompleteModel()
        model.update(text: "@", caret: 1, members: members, channels: channels)
        model.dismiss()
        #expect(!model.isVisible)
        #expect(model.accept() == nil)
    }
}

@MainActor @Suite struct ComposerAutocompleteInsertionTests {
    @Test func acceptingReplacesTheTypedQueryAndPlacesTheCaret() {
        var input = ComposerInput()
        var compose = "hi @jo there"
        var edit = ""
        #expect(input.replace(3..<6, with: "<@1>", compose: &compose, edit: &edit, editing: false, context: "session"))
        #expect(compose == "hi <@1> there")
        let selection = input.selection(in: compose, context: "session")
        guard case let .selection(range) = selection?.indices else { Issue.record("Expected caret"); return }
        #expect(range.isEmpty)
        #expect(compose.distance(from: compose.startIndex, to: range.lowerBound) == 7)
    }

    @Test func outOfBoundsAndOversizeReplacementsAreRefused() {
        var input = ComposerInput()
        var compose = "short"
        var edit = ""
        #expect(!input.replace(0..<99, with: "<@1>", compose: &compose, edit: &edit, editing: false, context: "session"))
        #expect(compose == "short")
        compose = String(repeating: "a", count: ComposerInput.limit - 2)
        #expect(!input.replace(0..<0, with: "<@1>", compose: &compose, edit: &edit, editing: false, context: "session"))
        #expect(compose.count == ComposerInput.limit - 2)
    }

    @Test func replacementTargetsTheEditingBuffer() {
        var input = ComposerInput()
        var compose = "untouched"
        var edit = "fix @jo"
        #expect(input.replace(4..<7, with: "<@2>", compose: &compose, edit: &edit, editing: true, context: "session"))
        #expect(edit == "fix <@2>")
        #expect(compose == "untouched")
    }
}
