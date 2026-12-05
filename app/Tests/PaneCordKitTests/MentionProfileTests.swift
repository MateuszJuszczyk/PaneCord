import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct MentionProfileTests {
    @Test func onlyUserTokensOpenProfiles() throws {
        let text = MessageContentRenderer.rich("<@12> <@!13> <@&14> <#15> `<@16>` <@0> [custom](panecord-mention://user/17)", [], [], .monochrome)
        let users = Set(text.linkLabels.keys.compactMap { text.mentionedUser(at: $0) })
        #expect(users == [12, 13])
    }

    @Test func concealedMentionBecomesInteractiveAfterDisclosure() throws {
        let text = MessageContentRenderer.rich("before ||<@123>|| after", [], [], .monochrome)
        let url = try #require(URL(string: "panecord-mention://user/123"))
        #expect(text.presentation(revealed: []).mentionedUser(at: url) == nil)
        #expect(text.presentation(revealed: [1]).mentionedUser(at: url) == 123)
    }
}
