import Foundation
import Testing
@testable import PaneCordKit

/// Places that draw no formatting, such as a post in a forum and the topic in the window's title.
@Suite @MainActor struct PlainMessageTextTests {
    private func plain(_ text: String, _ mentions: [MentionRef] = [], separator: String = " ") -> String {
        MessageContentRenderer.plain(text, mentions: mentions, separator: separator)
    }

    @Test func marksGoAndNamesStay() {
        let mentions = [MentionRef(kind: .role, id: 5, name: "Hiring"), MentionRef(kind: .user, id: 6, name: "Ana_B"),
                        MentionRef(kind: .channel, id: 7, name: "jobs")]
        #expect(plain("# Rules\n**Read** `this` and [ours](https://example.com)", separator: " · ") == "Rules · Read this and ours")
        #expect(plain("<@&5> ask <@6> in <#7>", mentions) == "@Hiring ask @Ana_B in #jobs")
        #expect(plain("1. one\n2. two\n> three\n-# four") == "1. one 2. two three four")
        #expect(plain("```swift\nlet a = 1\n```") == "let a = 1")
        #expect(plain("Hi <:wave:9> there") == "Hi :wave: there")
        #expect(plain("  \n \n").isEmpty)
    }

    @Test func whatASpoilerHidesIsLeftOut() {
        let hidden = "[\(LocalizedString.string("composer.format.spoiler"))]"
        #expect(plain("The end: ||he wins|| ok") == "The end: \(hidden) ok")
        #expect(!plain("||one\ntwo||").contains("two"))
    }

    @Test func aTopicNamesWhatItMentions() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let channel = try #require(model.channelsByGuild.values.joined().first { $0.kind == .text })
        let text = "See <#\(channel.id)> and <#999999>"
        let refs = model.mentionRefs(in: text, guild: channel.guildID)
        #expect(refs == [MentionRef(kind: .channel, id: channel.id, name: channel.name)])
        #expect(RootView.singleLineSubtitle(text, mentions: refs) == "See #\(channel.name) and #unknown")
        // A name that came with the text wins.
        let known = [MentionRef(kind: .channel, id: channel.id, name: "sent")]
        #expect(model.mentionRefs(in: text, guild: channel.guildID, known: known) == known)
    }
}
