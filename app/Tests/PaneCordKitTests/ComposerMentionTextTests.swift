import Foundation
import Testing
@testable import PaneCordKit

/// The composer shows names where the draft has ids, and puts every edit back into the draft.
@Suite struct ComposerMentionTextTests {
    private static let refs: [MentionRef] = [
        MentionRef(kind: .user, id: 1, name: "Ana"), MentionRef(kind: .user, id: 2, name: "Ana Novak"),
        MentionRef(kind: .user, id: 3, name: "žiga 🫶🏽"), MentionRef(kind: .role, id: 1, name: "mods", color: 0xFF0000),
        MentionRef(kind: .channel, id: 1, name: "general"), MentionRef(kind: .user, id: 5, name: "Ana")
    ]

    private func text(_ draft: String) -> ComposerMentionText {
        ComposerMentionText(draft) { kind, id in Self.refs.first { $0.kind == kind && $0.id == id } }
    }

    /// Draft offsets of the only place `part` is at.
    private func range(_ part: String, in text: String) -> Range<Int> {
        let found = text.range(of: part)!
        return found.lowerBound.utf16Offset(in: text)..<found.upperBound.utf16Offset(in: text)
    }

    @Test(arguments: [
        ("", ""), ("no mention < here >", "no mention < here >"),
        ("evo <@1> ", "evo @Ana "), ("<@!1>", "@Ana"), ("<@&1> <#1>", "@mods #general"),
        ("<@1><@2>!", "@Ana@Ana Novak!"), ("🫶 <@3>\nx", "🫶 @žiga 🫶🏽\nx"),
        // Nobody by that id is known, or it is not a mention at all.
        ("<@9>", "<@9>"), ("<@1", "<@1"), ("<@>", "<@>"), ("<:smile:1> <t:1:R>", "<:smile:1> <t:1:R>"),
        ("<<@1>>", "<@Ana>"), ("<@99999999999999999999999999>", "<@99999999999999999999999999>")
    ])
    func aMentionIsShownAsAName(draft: String, shown: String) {
        let text = text(draft)
        #expect(text.shown == shown)
        #expect(text.draft == draft)
        for mention in text.mentions {
            #expect(Array(shown.utf16)[mention.shown].count == mention.ref.name.utf16.count + 1)
            #expect(text.shownRange(mention.draft) == mention.shown)
            #expect(text.draftRange(mention.shown, from: nil, pointing: false) == mention.draft)
        }
    }

    /// Every way to change `shown` into `value` at a caret ends in `draft`.
    private func expect(_ before: String, selecting: Range<Int>? = nil, _ value: String, caret: Int?,
                        gives draft: String, caretAt: String? = nil, names: ComposerMentionText.Names = [:],
                        sourceLocation: SourceLocation = #_sourceLocation) {
        let edit = text(before).edited(to: value, replacing: selecting, caret: caret, names: names)
        #expect(edit.draft == draft, sourceLocation: sourceLocation)
        if let caretAt { #expect(edit.caret == caretAt.utf16.count, sourceLocation: sourceLocation) }
    }

    @Test func typingAroundANameKeepsTheMention() {
        expect("evo <@1> ", "evo @Ana x", caret: 10, gives: "evo <@1> x", caretAt: "evo <@1> x")
        expect("evo <@1> ", "xevo @Ana ", caret: 1, gives: "xevo <@1> ", caretAt: "x")
        expect("<@1>", "@Ana,", caret: 5, gives: "<@1>,", caretAt: "<@1>,")
        expect("<@1>", "a@Ana", caret: 1, gives: "a<@1>", caretAt: "a")
        // The same characters before the name as in it.
        expect("<@1>", "@@Ana", caret: 1, gives: "@<@1>", caretAt: "@")
        expect("<@1><@2>", "@Ana @Ana Novak", caret: 5, gives: "<@1> <@2>", caretAt: "<@1> ")
        expect("🫶 <@3>", "🫶🏽 @žiga 🫶🏽", caret: 4, gives: "🫶🏽 <@3>", caretAt: "🫶🏽")
    }

    @Test func deletingIntoANameTakesAllOfIt() {
        expect("evo <@1> yo", "evo @An yo", caret: 7, gives: "evo  yo", caretAt: "evo ")
        expect("evo <@1> yo", "evo Ana yo", caret: 4, gives: "evo  yo", caretAt: "evo ")
        // ⌥⌫ takes a word.
        expect("evo <@2>", "evo @Ana ", caret: 9, gives: "evo ", caretAt: "evo ")
        expect("a <@1>b<@2> c", "a @An Novak c", caret: 5, gives: "a  c", caretAt: "a ")
        // One of two equal names: the one at the caret.
        expect("<@1><@1><&>", "@An@Ana<&>", caret: 3, gives: "<@1><&>", caretAt: "")
    }

    @Test func typingOverASelectionReplacesJustThat() {
        let draft = "evo <@1> yo"
        expect(draft, selecting: range("<@1>", in: draft), "evo @ yo", caret: 5, gives: "evo @ yo", caretAt: "evo @")
        expect(draft, selecting: range("<@1>", in: draft), "evo a yo", caret: 5, gives: "evo a yo", caretAt: "evo a")
        expect(draft, selecting: range("evo <@1>", in: draft), "x yo", caret: 1, gives: "x yo", caretAt: "x")
        expect(draft, selecting: range("yo", in: draft), "evo @Ana y", caret: 10, gives: "evo <@1> y", caretAt: "evo <@1> y")
        expect(draft, selecting: 0..<11, "", caret: 0, gives: "", caretAt: "")
    }

    @Test func textTypedIntoANameStaysAsTheFieldShowsIt() {
        // Only something other than the keyboard gets there, such as a spelling correction.
        expect("evo <@1> yo", "evo @Anka yo", caret: nil, gives: "evo @Anka yo", caretAt: "evo @Anka")
        expect("evo <@1> yo", "evo @Una yo", caret: nil, gives: "evo @Una yo", caretAt: "evo @Una")
    }

    @Test func aNameThatComesBackIsAMentionAgain() {
        let names = text("<@1> <@2>").names
        #expect(names == ["@Ana": ["<@1>"], "@Ana Novak": ["<@2>"]])
        expect("evo ", "evo @Ana Novak", caret: 14, gives: "evo <@2>", caretAt: "evo <@2>", names: names)
        expect("evo ", "evo @Ana, @Ana", caret: 14, gives: "evo <@1>, <@1>", names: names)
        expect("evo ", "evo @Anamarija", caret: 14, gives: "evo @Anamarija", names: names)
        expect("evo ", "evo @Ana", caret: 8, gives: "evo @Ana")
        // A copy of a name that is still there.
        expect("<@1> ", "@Ana @Ana", caret: 9, gives: "<@1> <@1>")
    }

    @Test func aPastedWordIsOnlyAMentionWhenItIsTheNameAlone() {
        let names = text("<#1> <@1>").names
        expect("x ", "x https://example.com/#general", caret: 30, gives: "x https://example.com/#general", names: names)
        expect("x ", "x #general-chat mail@Ana", caret: 24, gives: "x #general-chat mail@Ana", names: names)
        expect("x ", "x (#general) **@Ana**", caret: 21, gives: "x (<#1>) **<@1>**", names: names)
    }

    /// Both are shown as `@Ana`. Which of them a pasted `@Ana` was cannot be known.
    @Test func aNameTwoPeopleHaveIsNotGuessed() {
        let both = text("<@1> <@5>")
        #expect(both.shown == "@Ana @Ana")
        expect("", "@Ana @Ana", caret: 9, gives: "@Ana @Ana", names: both.names)
        expect("<@1> <@5>", "@Ana @Ana!", caret: 10, gives: "<@1> <@5>!")
        expect("<@1> <@5>", "@Ana ", caret: 5, gives: "<@1> ")
    }

    /// 😀 and 😁 begin with the same half.
    @Test func anEmojiIsNeverTakenApart() {
        expect("😀", "😁", caret: 2, gives: "😁", caretAt: "😁")
        expect("😀", "😁", caret: nil, gives: "😁")
        expect("<@1> 😀", "@Ana 😁", caret: 7, gives: "<@1> 😁", caretAt: "<@1> 😁")
        expect("<@1> 😀 x", "@Ana 😁 x", caret: nil, gives: "<@1> 😁 x")
        // 🀀 and 😀 end with the same half.
        expect("<@1>🀀", "@Ana😀", caret: nil, gives: "<@1>😀")
    }

    @Test func anIDPastedIntoTheFieldIsAMention() {
        let edit = text("evo ").edited(to: "evo <@1>", replacing: nil, caret: 8)
        #expect(text(edit.draft).shown == "evo @Ana")
    }

    @Test func theCaretNeverStopsInsideAName() {
        let draft = "a <@1> b", text = text(draft), name = range("<@1>", in: draft)
        func caret(_ offset: Int, from previous: Int, pointing: Bool = false) -> Range<Int> {
            text.draftRange(offset..<offset, from: previous..<previous, pointing: pointing)
        }
        #expect(caret(3, from: name.lowerBound) == name.upperBound..<name.upperBound)
        #expect(caret(5, from: name.upperBound) == name.lowerBound..<name.lowerBound)
        #expect(caret(3, from: 8, pointing: true) == name.lowerBound..<name.lowerBound)
        #expect(caret(5, from: 0, pointing: true) == name.upperBound..<name.upperBound)
        #expect(caret(2, from: 0) == 2..<2)
        #expect(caret(8, from: 0) == 8..<8)
    }

    @Test func aSelectionTakesInAWholeNameOrNoneOfIt() {
        let draft = "a <@1> b", text = text(draft), name = range("<@1>", in: draft)
        func select(_ range: Range<Int>, from previous: Range<Int>?) -> Range<Int> { text.draftRange(range, from: previous, pointing: false) }
        #expect(select(3..<6, from: nil) == name)
        #expect(select(5..<6, from: 6..<6) == name)
        #expect(select(2..<3, from: 2..<2) == name)
        // ⇧← and ⇧→ back out of it again.
        #expect(select(0..<5, from: 0..<6) == 0..<2)
        #expect(select(3..<8, from: 2..<8) == 6..<8)
        #expect(select(0..<7, from: nil) == 0..<7)
        // A drag from the end through the name takes it in and keeps it.
        var dragged = 8..<8
        for lower in [7, 5, 4, 3] {
            dragged = text.draftRange(lower..<8, from: dragged, pointing: true)
            #expect(dragged == (lower == 7 ? 7..<8 : 2..<8))
        }
    }

    @Test func theDraftAlwaysFollowsTheField() {
        // Any edit that stays clear of the names gives back exactly what the field shows.
        let draft = "<@1> b <@&1>c <#1>", text = text(draft), units = Array(text.shown.utf16)
        for lower in 0...units.count {
            for upper in lower...units.count where !text.mentions.contains(where: {
                $0.shown.overlaps(lower..<upper) && !(lower..<upper).contains($0.shown) || ($0.shown.lowerBound < lower && upper < $0.shown.upperBound)
            }) {
                for added in ["", "x", "@", "@Una", " #", "🫶🏽"] {
                    let value = String(decoding: units[..<lower] + Array(added.utf16) + units[upper...], as: UTF16.self)
                    let caret = lower + added.utf16.count
                    let selected = text.draftRange(lower..<upper, from: nil, pointing: false)
                    let edit = text.edited(to: value, replacing: selected, caret: caret)
                    let next = self.text(edit.draft)
                    #expect(next.shown == value)
                    #expect(next.shownRange(edit.caret..<edit.caret) == caret..<caret)
                }
            }
        }
    }
}
