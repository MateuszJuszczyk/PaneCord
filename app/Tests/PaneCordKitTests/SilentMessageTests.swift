import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct SilentMessageTests {
    @Test func thePrefixOnlyCountsAsAWholeWordAtTheStart() {
        #expect(MessageDraft.splitSilentPrefix("@silent hello").content == "hello")
        #expect(MessageDraft.splitSilentPrefix("@silent hello").silent)
        #expect(MessageDraft.splitSilentPrefix("@silent").content == "")
        #expect(MessageDraft.splitSilentPrefix("@silent").silent)
        #expect(MessageDraft.splitSilentPrefix("@silent\nhello").content == "hello")
        #expect(MessageDraft.splitSilentPrefix("@silent\nhello").silent)
        // A longer word is text, not a prefix.
        #expect(MessageDraft.splitSilentPrefix("@silentfoo").content == "@silentfoo")
        #expect(!MessageDraft.splitSilentPrefix("@silentfoo").silent)
        // Only the start counts.
        #expect(MessageDraft.splitSilentPrefix("hello @silent").content == "hello @silent")
        #expect(!MessageDraft.splitSilentPrefix("hello @silent").silent)
        #expect(!MessageDraft.splitSilentPrefix("hello").silent)
    }

    @Test func aSilentSendReachesTheServiceWithoutThePrefix() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("@silent quiet please", author: me))
        #expect(await service.silentSends == ["quiet please"])
        #expect(timeline.messages.last?.content == "quiet please")
    }

    @Test func aNormalSendIsNotSilent() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("normal", author: me))
        #expect(await service.silentSends.isEmpty)
    }

    @Test func aSilentPrefixAloneSendsNothing() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        _ = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(!(await timeline.send("@silent", author: me)))
        #expect(await service.silentSends.isEmpty)
    }
}
