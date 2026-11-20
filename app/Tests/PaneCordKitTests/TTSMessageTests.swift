import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct TTSMessageTests {
    @Test func thePrefixOnlyCountsAsAWholeWordAtTheStart() {
        #expect(MessageDraft.splitTTSPrefix("/tts hello").content == "hello")
        #expect(MessageDraft.splitTTSPrefix("/tts hello").tts)
        #expect(MessageDraft.splitTTSPrefix("/tts").content == "")
        #expect(MessageDraft.splitTTSPrefix("/tts").tts)
        #expect(MessageDraft.splitTTSPrefix("/tts\nhello").content == "hello")
        #expect(MessageDraft.splitTTSPrefix("/tts\nhello").tts)
        // A longer word is text, not a prefix.
        #expect(MessageDraft.splitTTSPrefix("/ttsfoo").content == "/ttsfoo")
        #expect(!MessageDraft.splitTTSPrefix("/ttsfoo").tts)
        // Only the start counts.
        #expect(MessageDraft.splitTTSPrefix("hello /tts").content == "hello /tts")
        #expect(!MessageDraft.splitTTSPrefix("hello /tts").tts)
        #expect(!MessageDraft.splitTTSPrefix("hello").tts)
    }

    @Test func theSilentAndTTSPrefixesCompose() {
        let (content, silent) = MessageDraft.splitSilentPrefix("@silent /tts hello")
        #expect(silent)
        let (spoken, tts) = MessageDraft.splitTTSPrefix(content)
        #expect(tts)
        #expect(spoken == "hello")
    }

    @Test func aTTSSendReachesTheServiceWithoutThePrefix() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("/tts speak this", author: me))
        #expect(await service.ttsSends == ["speak this"])
        #expect(timeline.messages.last?.content == "speak this")
    }

    @Test func aNormalSendIsNotSpoken() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("normal", author: me))
        #expect(await service.ttsSends.isEmpty)
    }

    @Test func aDisabledCommandLeavesThePrefixAsText() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("/tts speak this", author: me, ttsAllowed: false))
        #expect(await service.ttsSends.isEmpty)
        #expect(timeline.messages.last?.content == "/tts speak this")
    }

    @Test func aTTSPrefixAloneSendsNothing() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(!(await timeline.send("/tts", author: me)))
        #expect(await service.ttsSends.isEmpty)
    }

    @Test func aTTSSendWithFilesKeepsTheFlag() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        let file = MessageUpload(filename: "note.txt", data: Data("hi".utf8))
        #expect(await timeline.send("/tts with a file", author: me, files: [file]))
        #expect(await service.ttsSends == ["with a file"])
    }
}
