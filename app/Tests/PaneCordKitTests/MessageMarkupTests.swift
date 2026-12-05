import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor
struct MessageMarkupTests {
    @Test func codeAndEscapesDoNotActivateTokens() {
        let result = MessageContentRenderer.rich(#"`<@1> <:wave:9> https://example.com` \<@1> <@1>"#, [], [], .monochrome)
        #expect(result.emoji.isEmpty)
        let text = result.parts.map { String($0.characters) }.joined()
        #expect(text.contains("<@1> <:wave:9> https://example.com"))
        #expect(text.contains("<@1>"))
        #expect(text.contains("@unknown-user"))
        let links = result.parts[0].runs.compactMap { run in
            run.link.map { (String(result.parts[0][run.range].characters), result.mentionedUser(at: $0)) }
        }
        #expect(links.count == 1)
        #expect(links.first?.0.trimmingCharacters(in: .whitespaces) == "@unknown-user")
        #expect(links.first?.1 == 1)
    }

    @Test func listsAndHeadingsAreRendered() {
        let blocks = MessageContentRenderer.blocks("# Title\n- one\n  * **two**\n1. three", mentions: [], emoji: [], accent: .monochrome)
        guard blocks.count == 4 else {
            Issue.record("Expected a heading and three list items, got \(blocks.count) blocks"); return
        }
        guard case .heading(_, let level) = blocks[0] else {
            Issue.record("Expected a heading first"); return
        }
        #expect(level == 1)

        guard case .listItem(let one, let bullet, let firstDepth) = blocks[1] else {
            Issue.record("Expected a bullet second"); return
        }
        #expect(bullet == "•")
        #expect(firstDepth == 0)
        #expect(Self.text(one) == "one")

        guard case .listItem(let two, let nestedBullet, let nestedDepth) = blocks[2] else {
            Issue.record("Expected a nested bullet third"); return
        }
        #expect(nestedBullet == "•")
        #expect(nestedDepth == 1)
        #expect(Self.text(two) == "two")

        guard case .listItem(let three, let number, let numberDepth) = blocks[3] else {
            Issue.record("Expected an ordered item fourth"); return
        }
        #expect(number == "1.")
        #expect(numberDepth == 0)
        #expect(Self.text(three) == "three")
    }

    private static func text(_ rich: RichText) -> String {
        rich.parts.map { String($0.characters) }.joined()
    }
}
