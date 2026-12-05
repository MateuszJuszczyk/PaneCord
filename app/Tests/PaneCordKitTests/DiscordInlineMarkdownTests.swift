import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct DiscordInlineMarkdownTests {
    /// The plain text of a rendered message, with the delimiters the renderer consumed.
    private func plain(_ raw: String) -> String {
        MessageContentRenderer.rich(raw, [], [], .monochrome).parts.map { String($0.characters) }.joined()
    }

    /// The decoration each run carries, as a compact string, so a test can assert on it.
    private func decorations(_ raw: String) -> [String] {
        let parts = MessageContentRenderer.rich(raw, [], [], .monochrome).parts
        var result: [String] = []
        for part in parts {
            for run in part.runs {
                var bits: [String] = []
                if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { bits.append("bold") }
                if run.inlinePresentationIntent?.contains(.emphasized) == true { bits.append("italic") }
                if run.inlinePresentationIntent?.contains(.code) == true { bits.append("code") }
                if run.strikethroughStyle != nil { bits.append("strike") }
                if run.underlineStyle != nil { bits.append("underline") }
                result.append("\(String(part[run.range].characters)):\(bits.joined(separator: "+"))")
            }
        }
        return result
    }

    // MARK: - Strikethrough

    @Test func strikethroughKeepsItsTextAndDropsItsDelimiters() {
        #expect(plain("~~struck~~") == "struck")
        #expect(decorations("~~struck~~") == ["struck:strike"])
    }

    @Test func strikethroughWorksInsideASentence() {
        #expect(plain("a ~~b~~ c") == "a b c")
        #expect(decorations("a ~~b~~ c").contains("b:strike"))
    }

    @Test func aSingleTildeStaysLiteral() {
        #expect(plain("~one~") == "~one~")
        #expect(!decorations("~one~").contains { $0.hasSuffix(":strike") })
    }

    @Test func anUnclosedStrikethroughStaysLiteral() {
        #expect(plain("~~open") == "~~open")
    }

    @Test func aRunOfThreeTildesDoesNotOpenASpan() {
        // Discord has no `~~~` form, so it is not a strikethrough delimiter.
        #expect(plain("~~~x~~~") == "~~~x~~~")
    }

    // MARK: - Underline

    @Test func doubleUnderscoreIsUnderlineNotBold() {
        #expect(plain("__under__") == "under")
        #expect(decorations("__under__") == ["under:underline"])
    }

    @Test func singleUnderscoreStaysItalic() {
        #expect(decorations("_italic_") == ["italic:italic"])
    }

    @Test func doubleAsteriskStaysBold() {
        #expect(decorations("**bold**") == ["bold:bold"])
    }

    @Test func anUnclosedUnderlineStaysLiteral() {
        #expect(plain("__open") == "__open")
    }

    @Test func tripleUnderscoreIsBoldAndUnderline() {
        #expect(plain("___both___") == "both")
        #expect(decorations("___both___") == ["both:bold+underline"])
    }

    @Test func tripleUnderscoreWorksInsideASentence() {
        #expect(plain("a ___b___ c") == "a b c")
        #expect(decorations("a ___b___ c").contains("b:bold+underline"))
    }

    @Test func anUnclosedTripleUnderscoreStaysLiteral() {
        #expect(plain("___open") == "___open")
    }

    @Test func aTripleUnderscoreSpanDoesNotCloseOnADoubleRun() {
        // The closing run must be the same length as the opening one. The scan then falls through
        // to the shorter run, so `___a__` reads as a literal `_` followed by `__a__` underline —
        // never as the bold-and-underline form.
        #expect(!decorations("___a__").contains { $0.hasSuffix(":bold+underline") })
        #expect(decorations("___a__").contains("a:underline"))
    }

    // MARK: - Intra-word emphasis

    @Test func emphasisInsideAWordStaysLiteral() {
        // Discord does not emphasise inside a word, so the asterisks stay visible.
        #expect(plain("un*frigging*believable") == "un*frigging*believable")
        #expect(!decorations("un*frigging*believable").contains { $0.hasSuffix(":italic") })
    }

    @Test func emphasisAtAWordBoundaryStillApplies() {
        #expect(decorations("*italic*") == ["italic:italic"])
        #expect(decorations("a *b* c").contains("b:italic"))
    }

    @Test func intraWordUnderscoresStayLiteral() {
        #expect(plain("snake_case_name") == "snake_case_name")
        #expect(!decorations("snake_case_name").contains { $0.hasSuffix(":italic") })
    }

    @Test func anEscapedDelimiterIsNotReEscaped() {
        // The backslash is consumed by the escape path, leaving one literal asterisk.
        #expect(plain("\\*literal\\*") == "*literal*")
        #expect(!decorations("\\*literal\\*").contains { $0.hasSuffix(":italic") })
    }

    // MARK: - The pure helpers

    @Test func escapeLiteralDelimitersOnlyTouchesTheRunsDiscordRendersLiterally() {
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("a*b*c") == "a\\*b\\*c")
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("*a*") == "*a*")
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("a *b* c") == "a *b* c")
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("a**b**c") == "a\\*\\*b\\*\\*c")
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("no delimiters") == "no delimiters")
        // A single tilde is literal in Discord, but CommonMark reads it as strikethrough.
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("~one~") == "\\~one\\~")
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("~~two~~") == "~~two~~")
    }

    @Test func escapeLiteralDelimitersLeavesAnEscapedDelimiterAlone() {
        #expect(DiscordInlineMarkdown.escapeLiteralDelimiters("a\\*b") == "a\\*b")
    }

    @Test func decorationCloseFindsOnlyARunOfExactlyTheOpeningLength() {
        let text = Substring("a~~b")
        #expect(DiscordInlineMarkdown.decorationClose(text, delimiter: "~", count: 2) == text.index(text.startIndex, offsetBy: 1))
        #expect(DiscordInlineMarkdown.decorationClose(Substring("a~~~b"), delimiter: "~", count: 2) == nil)
        #expect(DiscordInlineMarkdown.decorationClose(Substring("a~b"), delimiter: "~", count: 2) == nil)
        #expect(DiscordInlineMarkdown.decorationClose(Substring("ab"), delimiter: "~", count: 2) == nil)
        let triple = Substring("a___b")
        #expect(DiscordInlineMarkdown.decorationClose(triple, delimiter: "_", count: 3) == triple.index(triple.startIndex, offsetBy: 1))
        #expect(DiscordInlineMarkdown.decorationClose(Substring("a__b"), delimiter: "_", count: 3) == nil)
    }

    @Test func decorationCloseSkipsAnEscapedDelimiter() {
        #expect(DiscordInlineMarkdown.decorationClose(Substring("a\\~~b"), delimiter: "~", count: 2) == nil)
        #expect(DiscordInlineMarkdown.decorationClose(Substring("a\\___b"), delimiter: "_", count: 3) == nil)
    }

    @Test func onlyDoubleTildeAndDoubleOrTripleUnderscoreOpenADecoration() {
        #expect(DiscordInlineMarkdown.opensDecoration("~", count: 2))
        #expect(DiscordInlineMarkdown.opensDecoration("_", count: 2))
        #expect(DiscordInlineMarkdown.opensDecoration("_", count: 3))
        #expect(!DiscordInlineMarkdown.opensDecoration("~", count: 1))
        #expect(!DiscordInlineMarkdown.opensDecoration("_", count: 1))
        #expect(!DiscordInlineMarkdown.opensDecoration("~", count: 3))
        #expect(!DiscordInlineMarkdown.opensDecoration("_", count: 4))
        #expect(!DiscordInlineMarkdown.opensDecoration("*", count: 2))
    }

    // MARK: - Interaction with the rest of the renderer

    @Test func aDecorationSpanKeepsEmphasisInsideIt() {
        // The inner text is parsed recursively, so bold inside a strike still applies.
        let runs = decorations("~~**both**~~")
        #expect(runs.contains("both:bold+strike"))
    }

    @Test func aCodeSpanInsideADecorationStaysLiteral() {
        #expect(plain("~~`code`~~") == "code")
        #expect(decorations("~~`code`~~").contains("code:code+strike"))
    }

    @Test func aDecorationSpanDoesNotSwallowTheRestOfTheMessage() {
        #expect(plain("~~a~~ b") == "a b")
        #expect(plain("~~a~~ ~~b~~") == "a b")
    }

    @Test func aSpoilerStillWinsOverADecoration() {
        // A spoiler is split before the inline parse, so the concealed segment keeps its own
        // rendering and the decoration applies inside it.
        let rich = MessageContentRenderer.rich("||~~hidden~~||", [], [], .monochrome)
        #expect(rich.segments.count == 1)
        #expect(rich.segments.first?.concealed == true)
        #expect(rich.segments.first?.text.parts.map { String($0.characters) }.joined() == "hidden")
    }

    @Test func anEmojiInsideADecorationDoesNotCorruptTheMessage() {
        // The span's parts are joined into one run, so an inline emoji inside it is flattened
        // to its text rather than being rendered as an image. The message must still read
        // correctly and the emoji count must stay consistent with the parts.
        let emoji = CustomEmoji(id: 7, name: "wave", animated: false, url: nil)
        let rich = MessageContentRenderer.rich("~~<:wave:7>~~", [], [emoji], .monochrome)
        #expect(rich.parts.count == rich.emoji.count + 1)
        #expect(rich.parts.map { String($0.characters) }.joined().contains("wave"))
    }
}
