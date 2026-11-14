import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor
struct MessageMarkupTests {
    @Test func codeAndEscapesDoNotActivateTokens() {
        let result = MessageContentRenderer.rich(#"`<@1> <:wave:9> https://example.com` \<@1> <@1>"#, [], [], .system)
        #expect(result.emoji.isEmpty)
        let text = result.parts.map { String($0.characters) }.joined()
        #expect(text.contains("<@1> <:wave:9> https://example.com"))
        #expect(text.contains("<@1>"))
        #expect(text.contains("@unknown-user"))
        #expect(!result.parts[0].runs.contains { $0.link != nil })
    }

    @Test func listsAndHeadingsAreRendered() {
        let blocks = MessageContentRenderer.blocks("# Title\n- one\n  * **two**\n1. three", mentions: [], emoji: [], accent: .system)
        guard blocks.count == 2, case .paragraph(let rich) = blocks[1] else {
            Issue.record("Expected heading and list paragraph"); return
        }
        let text = rich.parts.map { String($0.characters) }.joined()
        #expect(text == "• one\n  • two\n1. three")
    }
}
