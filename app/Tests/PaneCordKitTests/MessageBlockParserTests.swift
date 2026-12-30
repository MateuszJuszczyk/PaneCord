import Testing
@testable import PaneCordKit

@Suite struct MessageBlockParserTests {
    // MARK: - Paragraphs

    @Test func plainTextIsOneParagraph() {
        #expect(MessageBlockParser.parse("hello there") == [.paragraph("hello there")])
    }

    @Test func blankLinesStayInsideOneParagraph() {
        // Discord keeps a blank line in the paragraph rather than splitting it.
        #expect(MessageBlockParser.parse("one\n\ntwo") == [.paragraph("one\n\ntwo")])
    }

    @Test func emptyLinesBesideOtherBlocksStay() {
        #expect(MessageBlockParser.parse("1. one\n\n## Title\n\n\ntext\n\n> quoted\n\n- two") == [
            .listItem(marker: "1.", depth: 0, text: "one"), .blank(lines: 1), .heading(level: 2, text: "Title"), .blank(lines: 2),
            .paragraph("text"), .blank(lines: 1), .quote(depth: 1, text: "quoted"), .blank(lines: 1), .listItem(marker: "•", depth: 0, text: "two"),
        ])
    }

    @Test func theLineOfAFenceIsNotAnEmptyOne() {
        #expect(MessageBlockParser.parse("one\n```a```\ntwo") == [.paragraph("one"), .code(language: "", body: "a"), .paragraph("two")])
        #expect(MessageBlockParser.parse("one\n\n```a```\n\ntwo") == [
            .paragraph("one"), .blank(lines: 1), .code(language: "", body: "a"), .blank(lines: 1), .paragraph("two"),
        ])
        #expect(MessageBlockParser.parse("```a```\n```b```") == [.code(language: "", body: "a"), .code(language: "", body: "b")])
    }

    @Test func emptyLinesAroundTheMessageGo() {
        #expect(MessageBlockParser.parse("\n\n- one\n\n") == [.listItem(marker: "•", depth: 0, text: "one")])
        #expect(MessageBlockParser.parse("\n```a```\n\n") == [.code(language: "", body: "a")])
    }

    @Test func anEmptyMessageHasNoBlocks() {
        #expect(MessageBlockParser.parse("") == [])
        #expect(MessageBlockParser.parse("\n\n") == [])
    }

    // MARK: - Headings and subtext

    @Test func everyHeadingLevelIsRecognised() {
        #expect(MessageBlockParser.parse("# one") == [.heading(level: 1, text: "one")])
        #expect(MessageBlockParser.parse("## two") == [.heading(level: 2, text: "two")])
        #expect(MessageBlockParser.parse("### three") == [.heading(level: 3, text: "three")])
        #expect(MessageBlockParser.parse("-# small") == [.subtext("small")])
    }

    @Test func aHeadingNeedsItsSpace() {
        #expect(MessageBlockParser.parse("#one") == [.paragraph("#one")])
        #expect(MessageBlockParser.parse("#### four") == [.paragraph("#### four")])
    }

    @Test func aHeadingEndsTheParagraphBeforeIt() {
        #expect(MessageBlockParser.parse("intro\n# Title") == [
            .paragraph("intro"), .heading(level: 1, text: "Title"),
        ])
    }

    // MARK: - Quotes

    @Test func aQuoteLineIsOneQuote() {
        #expect(MessageBlockParser.parse("> quoted") == [.quote(depth: 1, text: "quoted")])
        #expect(MessageBlockParser.parse(">") == [.quote(depth: 1, text: "")])
    }

    @Test func consecutiveQuoteLinesMerge() {
        #expect(MessageBlockParser.parse("> one\n> two") == [.quote(depth: 1, text: "one\ntwo")])
    }

    @Test func nestedQuotesCarryTheirDepth() {
        #expect(MessageBlockParser.parse("> > deep") == [.quote(depth: 2, text: "deep")])
        #expect(MessageBlockParser.parse(">>deep") == [.quote(depth: 2, text: "deep")])
        #expect(MessageBlockParser.parse("> > > deeper") == [.quote(depth: 3, text: "deeper")])
    }

    @Test func aDepthChangeStartsANewQuote() {
        #expect(MessageBlockParser.parse("> one\n> > two") == [
            .quote(depth: 1, text: "one"), .quote(depth: 2, text: "two"),
        ])
    }

    @Test func quoteDepthIsCapped() {
        let line = String(repeating: "> ", count: 9) + "deep"
        #expect(MessageBlockParser.parse(line) == [
            .quote(depth: MessageBlockParser.maximumDepth, text: "deep"),
        ])
    }

    @Test func tripleArrowQuotesTheRestOfTheMessage() {
        #expect(MessageBlockParser.parse(">>> one\ntwo\n# not a heading") == [
            .quote(depth: 1, text: "one\ntwo\n# not a heading"),
        ])
    }

    @Test func tripleArrowEndsTheParagraphBeforeIt() {
        #expect(MessageBlockParser.parse("intro\n>>> quoted") == [
            .paragraph("intro"), .quote(depth: 1, text: "quoted"),
        ])
    }

    @Test func aQuoteEndsAtTheFirstUnquotedLine() {
        #expect(MessageBlockParser.parse("> one\nafter") == [
            .quote(depth: 1, text: "one"), .paragraph("after"),
        ])
    }

    // MARK: - Lists

    @Test func everyBulletMarkerIsRecognised() {
        #expect(MessageBlockParser.parse("- one") == [.listItem(marker: "•", depth: 0, text: "one")])
        #expect(MessageBlockParser.parse("* one") == [.listItem(marker: "•", depth: 0, text: "one")])
        #expect(MessageBlockParser.parse("+ one") == [.listItem(marker: "•", depth: 0, text: "one")])
    }

    @Test func anOrderedMarkerKeepsTheNumberTyped() {
        #expect(MessageBlockParser.parse("1. one") == [.listItem(marker: "1.", depth: 0, text: "one")])
        #expect(MessageBlockParser.parse("12. twelve") == [.listItem(marker: "12.", depth: 0, text: "twelve")])
        #expect(MessageBlockParser.parse("999. many") == [.listItem(marker: "999.", depth: 0, text: "many")])
    }

    @Test func anOrderedMarkerNeedsOneToThreeDigitsAndASpace() {
        #expect(MessageBlockParser.parse("1000. too many") == [.paragraph("1000. too many")])
        #expect(MessageBlockParser.parse("1.one") == [.paragraph("1.one")])
        #expect(MessageBlockParser.parse("1) one") == [.paragraph("1) one")])
    }

    @Test func indentationNestsAListItem() {
        #expect(MessageBlockParser.parse("  - two") == [.listItem(marker: "•", depth: 1, text: "two")])
        #expect(MessageBlockParser.parse("    - three") == [.listItem(marker: "•", depth: 2, text: "three")])
        #expect(MessageBlockParser.parse("   - odd") == [.listItem(marker: "•", depth: 1, text: "odd")])
    }

    @Test func listDepthIsCapped() {
        let line = String(repeating: " ", count: 40) + "- deep"
        #expect(MessageBlockParser.parse(line) == [
            .listItem(marker: "•", depth: MessageBlockParser.maximumDepth, text: "deep"),
        ])
    }

    @Test func eachListItemIsItsOwnBlock() {
        #expect(MessageBlockParser.parse("- one\n- two\n1. three") == [
            .listItem(marker: "•", depth: 0, text: "one"),
            .listItem(marker: "•", depth: 0, text: "two"),
            .listItem(marker: "1.", depth: 0, text: "three"),
        ])
    }

    @Test func aListItemEndsTheParagraphBeforeIt() {
        #expect(MessageBlockParser.parse("intro\n- one") == [
            .paragraph("intro"), .listItem(marker: "•", depth: 0, text: "one"),
        ])
    }

    @Test func aMarkerInsideAParagraphIsNotAListItem() {
        #expect(MessageBlockParser.parse("see - one") == [.paragraph("see - one")])
        #expect(MessageBlockParser.parse("see\n- one") == [
            .paragraph("see"), .listItem(marker: "•", depth: 0, text: "one"),
        ])
    }

    // MARK: - Code

    @Test func aFenceNamesItsLanguageAndKeepsItsBody() {
        #expect(MessageBlockParser.parse("```swift\nlet x = 1\n```") == [
            .code(language: "swift", body: "let x = 1"),
        ])
    }

    @Test func aFenceWithoutALanguageHasAnEmptyName() {
        #expect(MessageBlockParser.parse("```\nplain\n```") == [.code(language: "", body: "plain")])
    }

    @Test func aFenceKeepsMarkdownLiteral() {
        #expect(MessageBlockParser.parse("```\n# not a heading\n- not a list\n```") == [
            .code(language: "", body: "# not a heading\n- not a list"),
        ])
    }

    @Test func textAroundAFenceBecomesItsOwnBlocks() {
        #expect(MessageBlockParser.parse("before\n```\ncode\n```\nafter") == [
            .paragraph("before"), .code(language: "", body: "code"), .paragraph("after"),
        ])
    }

    @Test func anUnclosedFenceStillProducesACodeBlock() {
        #expect(MessageBlockParser.parse("```js\nlet x = 1") == [
            .code(language: "js", body: "let x = 1"),
        ])
    }

    // MARK: - Mixed

    @Test func aRealisticMessageKeepsItsOrder() {
        let source = """
        # Rules
        Read these first.
        - be kind
        - stay on topic
        > quoted from the handbook
        1. first
        2. second
        ```swift
        print("hi")
        ```
        """
        #expect(MessageBlockParser.parse(source) == [
            .heading(level: 1, text: "Rules"),
            .paragraph("Read these first."),
            .listItem(marker: "•", depth: 0, text: "be kind"),
            .listItem(marker: "•", depth: 0, text: "stay on topic"),
            .quote(depth: 1, text: "quoted from the handbook"),
            .listItem(marker: "1.", depth: 0, text: "first"),
            .listItem(marker: "2.", depth: 0, text: "second"),
            .code(language: "swift", body: "print(\"hi\")"),
        ])
    }

    @Test func aQuoteInsideAListItemStaysAQuote() {
        // Discord has no lazy continuation, so the quote ends the list item.
        #expect(MessageBlockParser.parse("- one\n> two") == [
            .listItem(marker: "•", depth: 0, text: "one"), .quote(depth: 1, text: "two"),
        ])
    }
}
