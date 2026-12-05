import Foundation
import Testing
@testable import PaneCordKit

/// A `<t:…:R>` token is worded against the current time, so the row re-renders such a body
/// on a timer and never serves it from the parse cache.
@MainActor @Suite struct LiveTimestampTests {
    @Test func aRelativeTokenIsDetected() {
        #expect(MessageContentRenderer.hasRelativeTimestamp("<t:1700000000:R>"))
        #expect(MessageContentRenderer.hasRelativeTimestamp("starts <t:1700000000:R> sharp"))
        #expect(MessageContentRenderer.hasRelativeTimestamp("<t:1700000000:R> and <t:1700000001:f>"))
    }

    @Test func theOtherStylesAreNotRelative() {
        for style in ["t", "T", "d", "D", "F", "f"] {
            #expect(!MessageContentRenderer.hasRelativeTimestamp("<t:1700000000:\(style)>"))
        }
        // A bare token defaults to the `f` style, which is absolute.
        #expect(!MessageContentRenderer.hasRelativeTimestamp("<t:1700000000>"))
    }

    @Test func plainTextAndMalformedTokensAreNotRelative() {
        #expect(!MessageContentRenderer.hasRelativeTimestamp(""))
        #expect(!MessageContentRenderer.hasRelativeTimestamp("no timestamps here"))
        #expect(!MessageContentRenderer.hasRelativeTimestamp("<t:1700000000:R"))
        // The seconds must parse, or the token is not a timestamp at all.
        #expect(!MessageContentRenderer.hasRelativeTimestamp("<t:abc:R>"))
        #expect(!MessageContentRenderer.hasRelativeTimestamp("<t::R>"))
        // An unclosed token swallows the next one, so neither is a relative timestamp.
        #expect(!MessageContentRenderer.hasRelativeTimestamp("<t:1700000000:R <t:1700000001:R>"))
    }

    @Test func aRelativeBodyStillRendersItsWording() {
        let past = 1_700_000_000
        let blocks = MessageContentRenderer.blocks("<t:\(past):R>", mentions: [], emoji: [], accent: .monochrome)
        let expected = Date(timeIntervalSince1970: TimeInterval(past)).formatted(.relative(presentation: .named))
        #expect(blocks.count == 1)
        guard case .paragraph(let rich) = blocks[0] else {
            Issue.record("expected a paragraph")
            return
        }
        #expect(rich.parts.map { String($0.characters) }.joined().contains(expected))
    }

    @Test func anAbsoluteBodyRendersItsAbsoluteWording() {
        let stamp = 1_700_000_000
        let blocks = MessageContentRenderer.blocks("<t:\(stamp):d>", mentions: [], emoji: [], accent: .monochrome)
        let expected = Date(timeIntervalSince1970: TimeInterval(stamp)).formatted(date: .numeric, time: .omitted)
        guard case .paragraph(let rich) = blocks.first else {
            Issue.record("expected a paragraph")
            return
        }
        #expect(rich.parts.map { String($0.characters) }.joined().contains(expected))
    }
}
