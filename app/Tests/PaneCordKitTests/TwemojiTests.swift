import Testing
@testable import PaneCordKit

struct TwemojiTests {
    @Test func keysFollowTwemojiFileNames() {
        #expect(Twemoji.key(for: "🔥") == "1f525")
        #expect(Twemoji.key(for: "❤️") == "2764")
        #expect(Twemoji.key(for: "👍🏽") == "1f44d-1f3fd")
        #expect(Twemoji.key(for: "🏳️‍🌈") == "1f3f3-fe0f-200d-1f308")
    }

    @Test func bundledArtworkCoversCommonReactions() {
        for emoji in ["🔥", "❤️", "👍", "😂", "👍🏽", "🏳️‍🌈", "🇵🇱", "☺️"] {
            #expect(Twemoji.image(for: emoji) != nil, "\(emoji)")
        }
        #expect(Twemoji.image(for: "a") == nil)
    }
}
