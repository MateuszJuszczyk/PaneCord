import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct MentionProfileTests {
    @Test func onlyUserTokensOpenProfiles() throws {
        let text = MessageContentRenderer.rich("<@12> <@!13> <@&14> <#15> `<@16>` <@0> [custom](panecord-mention://user/17)", [], [], .monochrome)
        let users = Set(text.linkLabels.keys.compactMap { text.mentionedUser(at: $0) })
        #expect(users == [12, 13])
    }

    @Test func onlyChannelTokensOpenChannels() throws {
        let text = MessageContentRenderer.rich("<#15> <@12> <@&14> `<#16>` <#0> [custom](panecord-mention://channel/17)",
                                               [MentionRef(kind: .channel, id: 15, name: "news")], [], .monochrome)
        #expect(Set(text.linkLabels.keys.compactMap { text.mentionedChannel(at: $0) }) == [15])
        let url = try #require(URL(string: "panecord-mention://channel/15"))
        #expect(text.linkLabels[url]?.map { $0.trimmingCharacters(in: .whitespaces) } == ["#news"])
        #expect(text.mentionedUser(at: url) == nil)
    }

    @Test func concealedMentionBecomesInteractiveAfterDisclosure() throws {
        let text = MessageContentRenderer.rich("before ||<@123>|| after", [], [], .monochrome)
        let url = try #require(URL(string: "panecord-mention://user/123"))
        #expect(text.presentation(revealed: []).mentionedUser(at: url) == nil)
        #expect(text.presentation(revealed: [1]).mentionedUser(at: url) == 123)
    }
}
