import Foundation
import Testing
@testable import PaneCordKit

private func apply(_ style: ComposerFormatStyle, _ text: String, _ selection: Range<Int>) -> ComposerFormatResult? {
    ComposerFormatting.apply(style, to: text, selection: selection)
}

@Test func formattingWrapsTheSelectionAndKeepsIt() {
    #expect(apply(.bold, "say hello now", 4..<9) == .init(text: "say **hello** now", selection: 6..<11))
    #expect(apply(.italic, "x", 0..<1) == .init(text: "*x*", selection: 1..<2))
    #expect(apply(.underline, "ab", 0..<2)?.text == "__ab__")
    #expect(apply(.strikethrough, "ab", 0..<2)?.text == "~~ab~~")
    #expect(apply(.code, "ab", 0..<2)?.text == "`ab`")
    #expect(apply(.spoiler, "ab", 0..<2)?.text == "||ab||")
    #expect(apply(.codeBlock, "let x", 0..<5) == .init(text: "```\nlet x\n```", selection: 4..<9))
}

@Test func formattingAnEmptySelectionPutsTheCaretBetweenTheMarkers() {
    #expect(apply(.bold, "hi ", 3..<3) == .init(text: "hi ****", selection: 5..<5))
}

@Test func formattingTogglesOffWhenAlreadyWrapped() {
    #expect(apply(.bold, "say **hello** now", 4..<13) == .init(text: "say hello now", selection: 4..<9))
    #expect(apply(.bold, "say **hello** now", 6..<11) == .init(text: "say hello now", selection: 4..<9))
    #expect(apply(.spoiler, "||x||", 0..<5) == .init(text: "x", selection: 0..<1))
}

@Test func formattingCountsUTF16OffsetsAroundEmoji() {
    // 👍 is two UTF-16 units.
    #expect(apply(.bold, "a👍b", 1..<3) == .init(text: "a**👍**b", selection: 3..<5))
}

@Test func quoteWorksPerLine() {
    #expect(apply(.quote, "one\ntwo\nthree", 4..<7)?.text == "one\n> two\nthree")
    #expect(apply(.quote, "one\ntwo", 0..<7)?.text == "> one\n> two")
    #expect(apply(.quote, "> one\n> two", 0..<11)?.text == "one\ntwo")
    #expect(apply(.quote, "> one\ntwo", 0..<9)?.text == "> > one\n> two")
    #expect(apply(.quote, "", 0..<0) == .init(text: "> ", selection: 2..<2))
}

@Test func formattingRefusesToPassTheMessageLimit() {
    let full = String(repeating: "a", count: 2000)
    #expect(apply(.bold, full, 0..<2000) == nil)
}
