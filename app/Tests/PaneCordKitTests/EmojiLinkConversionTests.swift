import Testing
@testable import PaneCordKit

@Suite struct EmojiLinkConversionTests {
    @Test func convertsStaticAndAnimatedEmojiInUnicodeDraft() {
        #expect(EmojiLinkConversion.convert("Cześć 😀 <:wave:123> <a:dance:456>") == "Cześć 😀 https://cdn.discordapp.com/emojis/123.png?size=96 https://cdn.discordapp.com/emojis/456.gif?size=96")
    }
    @Test func rejectsInvalidIDsAndPreservesEscapedTokens() {
        #expect(EmojiLinkConversion.convert("<:wave:0> <:wave:18446744073709551616>") == nil)
        #expect(EmojiLinkConversion.convert(#"\<:wave:123>"#) == nil)
        #expect(EmojiLinkConversion.convert(#"\<:wave:123> <:yes:456>"#) == #"\<:wave:123> https://cdn.discordapp.com/emojis/456.png?size=96"#)
        #expect(EmojiLinkConversion.convert("<:x:123> <:bad-name:123>") == nil)
    }
    @Test func leavesProtectedSyntaxUntouched() {
        for value in ["`<:wave:123>`", "||<:wave:123>||", "||<:wave:123>", "[emoji](<:wave:123>)", "```<:wave:123>"] {
            #expect(EmojiLinkConversion.convert(value) == nil)
        }
    }
    @Test func enforcesExpandedMessageLimitWithoutTruncation() {
        #expect(EmojiLinkConversion.convert(String(repeating: "😀", count: 990) + " <:wave:123>") == nil)
        #expect(EmojiLinkConversion.convert("ordinary message") == nil)
        let once = EmojiLinkConversion.convert("<:wave:123>")!
        #expect(EmojiLinkConversion.convert(once) == nil)
    }
}
