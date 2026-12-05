import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct QuickEditTests {
    @Test func upChoosesLastSentEditableTextFromTheCurrentChannelAndAuthor() {
        let me = User(id: 1, username: "me", displayName: "Me", avatarHue: 0)
        let other = User(id: 2, username: "other", displayName: "Other", avatarHue: 0)
        func message(_ id: Snowflake, _ author: User, channel: Snowflake = 5, kind: Int = 0) -> Message {
            Message(id: id, channelID: channel, author: author, content: "message \(id)", timestamp: Date(), kind: kind)
        }
        var failed = message(5, me)
        failed.delivery = .failed
        var photo = message(7, me)
        photo.content = ""
        #expect(photo.isEditable(by: me.id))
        var voice = message(8, me)
        voice.flags = MessageFlags.voiceMessage
        #expect(!voice.isEditable(by: me.id))
        let rows = [message(1, me), message(2, me, kind: 19), message(3, other),
                    message(4, me, kind: 7), failed, message(6, me, channel: 9), photo, voice]
        let state = EditComposerState()
        state.switchChannel(5)
        #expect(state.selectLatest(in: rows, author: me.id, channel: 5))
        #expect(state.message?.id == 2)
        #expect(state.draft == "message 2")
        state.draft = "editing"
        #expect(!state.selectLatest(in: rows, author: me.id, channel: 5))
        #expect(state.draft == "editing")
        state.cancel()
        #expect(!state.selectLatest(in: rows, author: me.id, channel: 9))
    }
}
