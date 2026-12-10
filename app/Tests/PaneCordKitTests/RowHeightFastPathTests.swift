import AppKit
import Foundation
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor struct RowHeightFastPathTests {
    private static let author = User(id: 1, username: "alice", displayName: "Alice Smith", avatarHue: 0)

    private func message(_ content: String, id: Snowflake = 10) -> Message {
        Message(id: id, channelID: 5, author: Self.author, content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private static let texts = [
        "Hi",
        "Short plain message that fits on one line",
        String(repeating: "This sentence wraps across a couple of lines in the body. ", count: 2),
        String(repeating: "Medium wrapping text should land on three or so lines here. ", count: 4),
        String(repeating: "A long paragraph keeps going so that it wraps over five or more lines at any width. ", count: 12),
        "First line\nSecond line\nThird line after an explicit newline",
        "Zażółć gęślą jaźń — こんにちは世界、これは日本語のテキストです 你好 😀🎉 mixed text 한국어",
        String(repeating: "日本語の長い文章が折り返されるかどうかを確認します。", count: 6),
        String(repeating: "emoji 😀 in 🎉 running 👍🏽 text ", count: 8),
    ]

    @Test(arguments: [Density.cozy, .compact])
    func fastPathMatchesSwiftUISizer(density: Density) {
        let controller = MessageListController()
        let context = RowContext(density: density, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        var worst: (under: CGFloat, over: CGFloat) = (0, 0)
        for width: CGFloat in [400, 700, 1000] {
            for text in Self.texts {
                for groupStart in [true, false] {
                    let item = TimelineItem.message(message(text), groupStart: groupStart)
                    let fast = controller.fastHeight(item, context: context, width: width)
                    let swift = controller.swiftUIHeight(item, context: context, width: width)
                    guard let fast else { Issue.record("not eligible: \(text.prefix(20))"); continue }
                    #expect(fast >= swift - 0.5, "clips \(density) w=\(width) g=\(groupStart) \(text.prefix(24)): fast=\(fast) swiftUI=\(swift)")
                    #expect(fast <= swift + 6, "gap \(density) w=\(width) g=\(groupStart) \(text.prefix(24)): fast=\(fast) swiftUI=\(swift)")
                    worst.under = min(worst.under, fast - swift); worst.over = max(worst.over, fast - swift)
                }
            }
        }
        print("ROW_FAST_CALIBRATION density=\(density) minDelta=\(worst.under) maxDelta=\(worst.over)")
    }

    @Test func richRowsFallBack() {
        let controller = MessageListController()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        var reacted = message("hello"); reacted.reactions = [Reaction(emoji: "👍", count: 1, me: false)]
        var edited = message("hello"); edited.editedAt = .now
        var sending = message("hello"); sending.delivery = .sending
        let cases = [reacted, edited, sending, message("**bold**"), message("> quote"), message("# heading"),
                     message("- item"), message("see https://example.com"), message("||spoiler||"),
                     message("join discord.gg/abc"), message("<@1> hi"), message("`code`"), message("😀")]
        for item in cases {
            #expect(controller.fastHeight(.message(item, groupStart: true), context: context, width: 700) == nil, "\(item.content)")
        }
        #expect(controller.fastHeight(.day(.now), context: context, width: 700) == nil)
    }
}
