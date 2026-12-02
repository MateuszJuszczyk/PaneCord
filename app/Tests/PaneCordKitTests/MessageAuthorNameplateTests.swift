import Foundation
import PaneCordCore
import Testing

@testable import PaneCordKit

/// A message row draws the author's nameplate, so the backdrop is not visible in the profile
/// card and missing in the chat.
@Suite struct MessageAuthorNameplateTests {
    private func view(
        asset: String = "nameplates/aurora/",
        sku: UInt64 = 1_400_000_000_000_000_001,
        label: String = "Aurora",
        palette: NameplatePaletteView = .sky,
        url: String = "https://cdn.discordapp.com/assets/collectibles/nameplates/aurora/static.png",
        expiresAt: UInt64? = nil
    ) -> NameplateView {
        NameplateView(asset: asset, sku: sku, label: label, palette: palette, url: url,
                      animatedUrl: nil, expiresAt: expiresAt)
    }

    private func message(_ nameplate: NameplateView?) -> Message {
        CoreDiscordClient.message(MessageView(
            pollJson: nil, id: 999, channelId: 9, guildId: nil, interactionApplicationId: nil,
            author: MessageAuthor(id: 1, username: "ali", displayName: "Ali", avatarUrl: nil,
                                  bot: false, nameStyle: nil, nameplate: nameplate),
            content: "hi", timestampMs: 1000, editedMs: nil, nonce: nil,
            kind: 0, flags: 0, systemText: nil, hideContent: false,
            mentionsEveryone: false, mentionsMe: false,
            attachments: [], embeds: [], reactions: [], stickers: [], reply: nil,
            forward: nil, pinned: false, tts: false, mentions: [], customEmoji: [], components: []))
    }

    @Test func theAuthorKeepsTheEquippedNameplate() throws {
        let nameplate = try #require(message(view()).author.nameplate)
        #expect(nameplate.asset == "nameplates/aurora/")
        #expect(nameplate.sku == 1_400_000_000_000_000_001)
        #expect(nameplate.label == "Aurora")
        #expect(nameplate.palette == .sky)
        #expect(nameplate.isActive())
    }

    @Test func anAuthorWithoutANameplateHasNone() {
        #expect(message(nil).author.nameplate == nil)
    }

    @Test func aNameplateWhoseAddressIsNotHTTPSIsDropped() {
        #expect(message(view(url: "http://cdn.discordapp.com/a.png")).author.nameplate == nil)
        #expect(message(view(url: "not a url")).author.nameplate == nil)
        #expect(message(view(url: "")).author.nameplate == nil)
    }

    @Test func aRentedNameplateThatRanOutIsNotDrawn() throws {
        let expired = try #require(message(view(expiresAt: 1)).author.nameplate)
        #expect(!expired.isActive())
        let live = try #require(message(view(expiresAt: 4_102_444_800)).author.nameplate)
        #expect(live.isActive())
    }

    @Test func anUnknownPaletteKeepsTheArtworkWithoutATint() throws {
        let nameplate = try #require(message(view(palette: .none)).author.nameplate)
        #expect(nameplate.palette == .none)
        #expect(nameplate.palette.colors == nil)
    }
}
