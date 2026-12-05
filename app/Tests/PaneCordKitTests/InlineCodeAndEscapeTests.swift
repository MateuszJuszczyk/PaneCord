import Foundation
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor
struct InlineCodeAndEscapeTests {
    private func text(_ raw: String, emoji: [CustomEmoji] = []) -> String {
        MessageContentRenderer.rich(raw, [], emoji, .monochrome).parts.map { String($0.characters) }.joined()
    }

    /// Text of every run the renderer marks as inline code.
    private func codeRuns(_ raw: String) -> [String] {
        var result: [String] = []
        for part in MessageContentRenderer.rich(raw, [], [], .monochrome).parts {
            for run in part.runs where run.inlinePresentationIntent?.contains(.code) == true {
                result.append(String(part[run.range].characters))
            }
        }
        return result
    }

    private func emphasisRuns(_ raw: String) -> [String] {
        var result: [String] = []
        for part in MessageContentRenderer.rich(raw, [], [], .monochrome).parts {
            for run in part.runs where run.inlinePresentationIntent != nil {
                result.append(String(part[run.range].characters))
            }
        }
        return result
    }

    @Test func inlineCodeSpanDropsBackticksAndRendersMonospaced() {
        #expect(text("use `cargo fmt` here") == "use cargo fmt here")
        #expect(codeRuns("use `cargo fmt` here") == ["cargo fmt"])
        #expect(text("`a` `b`") == "a b")
        #expect(codeRuns("`a` `b`") == ["a", "b"])
    }

    @Test func doubleBacktickSpanContainsSingleBacktick() {
        #expect(text("``a ` b``") == "a ` b")
        #expect(codeRuns("``a ` b``") == ["a ` b"])
        #expect(text("`` ` ``") == "`")
        #expect(codeRuns("`` ` ``") == ["`"])
    }

    @Test func unclosedSpanStaysLiteral() {
        #expect(text("unclosed `span") == "unclosed `span")
        #expect(codeRuns("unclosed `span").isEmpty)
        #expect(text("``a`") == "``a`")
        #expect(codeRuns("``a`").isEmpty)
        #expect(text("`") == "`")
        #expect(codeRuns("`").isEmpty)
    }

    @Test func inlineCodeSuppressesBoldEmojiMentionAndLink() {
        let emoji = CustomEmoji(id: 9, name: "wave", animated: false, url: nil)
        let rich = MessageContentRenderer.rich("`**bold** <:wave:9> <@1> [a](https://example.com)` <:wave:9>", [], [emoji], .monochrome)
        // Only the emoji outside the span is substituted.
        #expect(rich.emoji == [emoji])
        #expect(rich.parts.count == 2)
        #expect(rich.parts.map { String($0.characters) }.joined()
                == "**bold** <:wave:9> <@1> [a](https://example.com) ")
        #expect(rich.linkLabels.isEmpty)
        // The span keeps only the code intent, so no bold survives inside it.
        let code = rich.parts[0].runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
        #expect(code.count == 1)
        #expect(code.allSatisfy { $0.inlinePresentationIntent == .code })
        #expect(codeRuns("`**bold**`") == ["**bold**"])
        #expect(emphasisRuns("`**bold**`") == ["**bold**"])
    }

    @Test func escapesRenderLiterally() {
        let cases: [(String, String)] = [
            (#"\*not italic\*"#, "*not italic*"),
            (#"\_not italic\_"#, "_not italic_"),
            (#"\~not struck\~"#, "~not struck~"),
            (#"\`not code\`"#, "`not code`"),
            (#"\>not a quote"#, ">not a quote"),
            (##"\#not a heading"##, "#not a heading"),
            (#"\-not a list"#, "-not a list"),
            (#"\|not a spoiler\|"#, "|not a spoiler|"),
            (#"\[not a link\]\(x\)"#, "[not a link](x)"),
            (#"\\"#, #"\"#),
        ]
        for (raw, expected) in cases {
            #expect(text(raw) == expected, "\(raw)")
            #expect(emphasisRuns(raw).isEmpty, "\(raw)")
        }
        // A backslash before a non-escapable character is kept.
        #expect(text(#"a\b"#) == #"a\b"#)
        #expect(text(#"trailing\"#) == #"trailing\"#)
    }

    @Test func escapesSurviveBlockParsing() {
        let blocks = MessageContentRenderer.blocks("\\# not a heading\n\\> not a quote\n\\- not a list",
                                                  mentions: [], emoji: [], accent: .monochrome)
        guard blocks.count == 1, case .paragraph(let rich) = blocks[0] else {
            Issue.record("Expected one paragraph, got \(blocks)"); return
        }
        #expect(rich.parts.map { String($0.characters) }.joined() == "# not a heading\n> not a quote\n- not a list")
    }

    @Test func escapeInsideCodeSpanStaysLiteral() {
        #expect(text(#"`\*not italic\*`"#) == #"\*not italic\*"#)
        #expect(codeRuns(#"`\*not italic\*`"#) == [#"\*not italic\*"#])
        #expect(text(#"`\`"#) == #"\"#)
    }

    @Test func fencedBlockStillRendersUnchanged() {
        #expect(MessageContentRenderer.blocks("```swift\nlet a = `1`\n```", mentions: [], emoji: [], accent: .monochrome)
                == [.code(language: "swift", body: "let a = `1`")])
        // Escapes do not fire inside a fenced block.
        #expect(MessageContentRenderer.blocks("```\n\\*a\\*\n```", mentions: [], emoji: [], accent: .monochrome)
                == [.code(language: "", body: #"\*a\*"#)])
    }
}
