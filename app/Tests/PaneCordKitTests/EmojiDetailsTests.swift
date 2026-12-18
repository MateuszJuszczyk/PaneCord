import Testing
@testable import PaneCordKit

struct EmojiDetailsTests {
    @Test func messageEmojiListDedupesAndCaps() {
        let a = CustomEmoji(id: 1, name: "a", animated: false, url: nil)
        let b = CustomEmoji(id: 2, name: "b", animated: true, url: nil)
        var message = Message(id: 9, channelID: 1, author: User(id: 1, username: "u", displayName: "u", avatarHue: 0), content: "", timestamp: .now)
        message.customEmoji = [a, b, a]
        #expect(MessageEmojiList.emoji(in: message).map(\.id) == [1, 2])
        message.customEmoji = (1...30).map { CustomEmoji(id: Snowflake($0), name: "e\($0)", animated: false, url: nil) }
        #expect(MessageEmojiList.emoji(in: message).count == MessageEmojiList.limit)
        message.customEmoji = []
        #expect(MessageEmojiList.emoji(in: message).isEmpty)
    }

    @MainActor @Test func emojiTokenAndStickerFormatNamesResolve() {
        #expect(CustomEmoji(id: 5, name: "x", animated: true, url: nil).token == "<a:x:5>")
        for format in [Sticker.Format.png, .apng, .lottie, .gif, .unknown] {
            let name = StickerDetailsCard.formatName(format)
            #expect(!name.isEmpty && !name.hasPrefix("sticker.details"))
        }
    }
}
