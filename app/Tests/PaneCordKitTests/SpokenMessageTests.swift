import Foundation
import Testing
@testable import PaneCordKit

@Suite struct SpokenMessageTests {
    private func message(_ id: Snowflake, content: String = "hello", tts: Bool = true,
                         author: Snowflake = 2, delivery: DeliveryState = .sent) -> Message {
        var value = Message(id: id, channelID: 9,
                            author: User(id: author, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                            content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000))
        value.tts = tts
        value.delivery = delivery
        return value
    }

    @Test func aSpokenMessageFromSomeoneElseIsRead() {
        #expect(SpokenMessage().shouldSpeak(message(1), me: 1, enabled: true))
    }

    @Test func aDisabledCommandSilencesEverything() {
        #expect(!SpokenMessage().shouldSpeak(message(1), me: 1, enabled: false))
    }

    @Test func anOrdinaryMessageIsNotRead() {
        #expect(!SpokenMessage().shouldSpeak(message(1, tts: false), me: 1, enabled: true))
    }

    @Test func yourOwnMessageIsNotReadBackToYou() {
        #expect(!SpokenMessage().shouldSpeak(message(1, author: 1), me: 1, enabled: true))
    }

    @Test func aMessageStillBeingDeliveredIsNotRead() {
        #expect(!SpokenMessage().shouldSpeak(message(1, delivery: .sending), me: 1, enabled: true))
        #expect(!SpokenMessage().shouldSpeak(message(1, delivery: .failed), me: 1, enabled: true))
    }

    @Test func anEmptyBodyIsNotRead() {
        #expect(!SpokenMessage().shouldSpeak(message(1, content: "   "), me: 1, enabled: true))
    }

    @Test func anAlreadySpokenMessageIsNotRepeated() {
        let spoken = SpokenMessage().speaking(1)
        #expect(!spoken.shouldSpeak(message(1), me: 1, enabled: true))
        #expect(spoken.shouldSpeak(message(2), me: 1, enabled: true))
    }

    @Test func speakingTwiceIsTheSameValue() {
        let once = SpokenMessage().speaking(1)
        #expect(once.speaking(1) == once)
    }

    @Test func aMentionTokenIsDroppedRatherThanReadAsDigits() {
        #expect(SpokenMessage.text(for: message(1, content: "hi <@123456789012345678> there")) == "hi there")
        #expect(SpokenMessage.text(for: message(1, content: "hi <@!123456789012345678>")) == "hi")
        #expect(SpokenMessage.text(for: message(1, content: "role <@&123456789012345678>")) == "role")
        #expect(SpokenMessage.text(for: message(1, content: "see <#123456789012345678>")) == "see")
    }

    @Test func aCustomEmojiIsReadByItsName() {
        #expect(SpokenMessage.text(for: message(1, content: "nice <:party:123456789012345678>")) == "nice party")
        #expect(SpokenMessage.text(for: message(1, content: "nice <a:dance:123456789012345678>")) == "nice dance")
    }

    @Test func whitespaceIsCollapsed() {
        #expect(SpokenMessage.text(for: message(1, content: "  a\n\n  b  ")) == "a b")
    }

    @Test func markdownIsLeftAlone() {
        // The synthesizer already ignores punctuation; stripping it would mangle code.
        #expect(SpokenMessage.text(for: message(1, content: "**bold** and `code`")) == "**bold** and `code`")
    }

    @Test func anEmptyBodyHasNoText() {
        #expect(SpokenMessage.text(for: message(1, content: "")) == nil)
        #expect(SpokenMessage.text(for: message(1, content: "<@123456789012345678>")) == nil)
    }
}

@Suite @MainActor struct SpokenMessageModelTests {
    private func message(_ id: Snowflake, content: String = "hello", tts: Bool = true,
                         author: Snowflake = 2) -> Message {
        var value = Message(id: id, channelID: 9,
                            author: User(id: author, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                            content: content, timestamp: Date(timeIntervalSince1970: 1_700_000_000))
        value.tts = tts
        return value
    }

    private func model() -> (AppModel, Recorder) {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        let recorder = Recorder()
        model.speech = SpeechDelivery(speak: { recorder.spoken.append($0) }, stop: {})
        return (model, recorder)
    }

    final class Recorder: @unchecked Sendable {
        var spoken: [String] = []
    }

    @Test func theModelReadsASpokenMessageOnce() {
        let (model, recorder) = model()
        #expect(model.announceSpoken(message(1)))
        #expect(recorder.spoken == ["hello"])
        // A re-delivery or an edit must not speak again.
        #expect(!model.announceSpoken(message(1)))
        #expect(recorder.spoken == ["hello"])
    }

    @Test func theModelSkipsAnOrdinaryMessage() {
        let (model, recorder) = model()
        #expect(!model.announceSpoken(message(1, tts: false)))
        #expect(recorder.spoken.isEmpty)
    }

    @Test func theModelHonoursTheAccountSwitch() async {
        let (model, recorder) = model()
        await model.bootstrap()
        await model.setUserSettings(AccountSettingsPatch(enableTtsCommand: false))
        #expect(!model.announceSpoken(message(1)))
        #expect(recorder.spoken.isEmpty)

        await model.setUserSettings(AccountSettingsPatch(enableTtsCommand: true))
        #expect(model.announceSpoken(message(2)))
        #expect(recorder.spoken == ["hello"])
    }

    @Test func theModelNeverReadsYourOwnMessage() async {
        let (model, recorder) = model()
        await model.bootstrap()
        let me = try? #require(model.currentUser?.id)
        guard let me else { return }
        #expect(!model.announceSpoken(message(1, author: me)))
        #expect(recorder.spoken.isEmpty)
    }
}
