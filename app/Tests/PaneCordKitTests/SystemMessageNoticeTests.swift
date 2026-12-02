import Foundation
import Testing
@testable import PaneCordKit

@MainActor struct SystemMessageNoticeTests {
    @Test func profileLinksUseEventIdentitiesAndTreatNamesAndContentLiterally() {
        let author = User(id: 7, username: "alice", displayName: "Alice", avatarHue: 0)
        var message = Message(id: 81, channelID: 9, author: author, content: "{actor} https://discord.gg/example",
                              timestamp: .now, kind: 1, systemText: "fallback")
        message.systemRecipient = MentionRef(kind: .user, id: 8, name: "{actor}")
        let names: [Snowflake: String] = [7: "{target}"]
        let notice = SystemMessageNotice.text(message, names: names, links: true)
        let links = notice.runs.compactMap { run in
            run.link.map { url in (String(notice[run.range].characters), url.absoluteString) }
        }
        #expect(links.contains { $0 == ("{target}", "panecord-mention://user/7") })
        #expect(links.contains { $0 == ("{actor}", "panecord-mention://user/8") })
        message.kind = 4
        let rename = SystemMessageNotice.text(message, names: names, links: true)
        #expect(String(rename.characters).contains(message.content))
        #expect(rename.runs.compactMap(\.link).count == 1)
        #expect(SystemMessageNotice.text(message, names: names, links: false).runs.compactMap(\.link).isEmpty)
    }
}
