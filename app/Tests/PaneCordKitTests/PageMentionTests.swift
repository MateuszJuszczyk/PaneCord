import Foundation
import Testing
@testable import PaneCordKit

/// Commands and pages of a server that a message mentions like a channel.
@Suite @MainActor struct PageMentionTests {
    private func rich(_ text: String) -> RichText { MessageContentRenderer.rich(text, [], [], .monochrome) }
    /// Without the thin spaces that pad a mention.
    private func words(_ text: String) -> String {
        rich(text).parts.map { String($0.characters) }.joined().replacing("\u{2009}", with: "")
    }

    @Test func commandsAndPagesAreNamed() {
        #expect(words("Use </job_offer create:8> here") == "Use /job_offer create here")
        #expect(words("<id:customize> <id:browse> <id:guide> <id:home> <id:linked-roles:42>")
            == ["chat.mention.channelsAndRoles", "sidebar.browse.title", "chat.mention.serverGuide", "chat.mention.serverGuide", "chat.mention.linkedRoles"]
                .map(LocalizedString.string).joined(separator: " "))
        // Anything else stays as it was typed.
        for text in ["</:12>", "</name>", "</name:x>"] { #expect(words(text) == text) }
    }

    @Test func onlyAPageTheAppHasIsALink() throws {
        let text = rich("Go to <id:browse>")
        #expect(text.mentionedPage(at: try #require(text.linkLabels.keys.first)) == .browse)
        #expect(rich("<id:guide> </ping:3>").linkLabels.isEmpty)
        // A link somebody wrote does not count as one of ours.
        #expect(rich("[x](panecord-mention://page/browse)").linkLabels.isEmpty)
    }

    @Test func aMentionedPageOpensForTheServerShown() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(model.channelsByGuild.values.joined().first).guildID
        await model.select(scope: .guild(guild))
        await model.open(link: .guildPage(.browse))
        guard case .browseChannels(guild)? = model.menuRequest else { Issue.record("The channel browser did not open"); return }
    }

    @Test func aCommandIsSpokenByItsName() {
        let message = Message(id: 1, channelID: 1, author: User(id: 1, username: "a", displayName: "A", avatarHue: 0), content: "try </ping:3>", timestamp: Date())
        #expect(SpokenMessage.text(for: message) == "try ping")
    }
}
