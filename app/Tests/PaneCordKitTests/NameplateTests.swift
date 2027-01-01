import AppKit
import Foundation
import PaneCordCore
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct NameplateTests {
    private func view(
        asset: String = "nameplates/nameplates_v3/bonsai/",
        sku: UInt64 = 12,
        label: String = "Bonsai",
        palette: NameplatePaletteView = .bubbleGum,
        url: String = "https://cdn.discordapp.com/assets/collectibles/nameplates/nameplates_v3/bonsai/static.png",
        animatedUrl: String? = "https://cdn.discordapp.com/media/v1/collectibles-shop/12/animated",
        expiresAt: UInt64? = nil
    ) -> NameplateView {
        NameplateView(asset: asset, sku: sku, label: label, palette: palette, url: url,
                      animatedUrl: animatedUrl, expiresAt: expiresAt)
    }

    @Test func a_folder_asset_becomes_a_nameplate() throws {
        let nameplate = try #require(CoreDiscordClient.nameplate(view()))
        #expect(nameplate.asset == "nameplates/nameplates_v3/bonsai/")
        #expect(nameplate.sku == 12)
        #expect(nameplate.label == "Bonsai")
        #expect(nameplate.palette == .bubbleGum)
        #expect(nameplate.expiresAt == nil)
        #expect(nameplate.url.absoluteString
            == "https://cdn.discordapp.com/assets/collectibles/nameplates/nameplates_v3/bonsai/static.png")
        #expect(nameplate.animatedURL?.absoluteString
            == "https://cdn.discordapp.com/media/v1/collectibles-shop/12/animated")
    }

    @Test func an_artwork_address_that_is_not_https_is_dropped() {
        #expect(CoreDiscordClient.nameplate(view(url: "http://cdn.discordapp.com/a.png")) == nil)
        #expect(CoreDiscordClient.nameplate(view(url: "file:///tmp/a.png")) == nil)
        #expect(CoreDiscordClient.nameplate(view(url: "not a url")) == nil)
        #expect(CoreDiscordClient.nameplate(nil) == nil)
    }

    @Test func a_bad_animated_address_only_loses_the_animation() throws {
        for bad in ["http://cdn.discordapp.com/a", "file:///tmp/a", "not a url", "/relative"] {
            let nameplate = try #require(CoreDiscordClient.nameplate(view(animatedUrl: bad)))
            #expect(nameplate.animatedURL == nil, "\(bad)")
            // The still artwork is unaffected, so the nameplate is still drawn.
            #expect(nameplate.url.scheme == "https")
        }
    }

    @Test func a_nameplate_without_an_animated_address_still_draws() throws {
        let nameplate = try #require(CoreDiscordClient.nameplate(view(sku: 0, animatedUrl: nil)))
        #expect(nameplate.sku == 0)
        #expect(nameplate.animatedURL == nil)
    }

    @Test func a_rented_nameplate_stops_being_drawn_when_it_runs_out() throws {
        let expiry: UInt64 = 4_102_444_800
        let nameplate = try #require(CoreDiscordClient.nameplate(view(expiresAt: expiry)))
        let expiresAt = try #require(nameplate.expiresAt)
        #expect(expiresAt == Date(timeIntervalSince1970: TimeInterval(expiry)))
        #expect(nameplate.isActive(at: expiresAt.addingTimeInterval(-1)))
        #expect(!nameplate.isActive(at: expiresAt))
        #expect(!nameplate.isActive(at: expiresAt.addingTimeInterval(1)))
    }

    @Test func a_permanent_nameplate_never_expires() throws {
        let nameplate = try #require(CoreDiscordClient.nameplate(view()))
        #expect(nameplate.isActive(at: Date(timeIntervalSince1970: 0)))
        #expect(nameplate.isActive(at: Date(timeIntervalSince1970: 4_102_444_800)))
    }

    @Test func the_projected_user_carries_the_nameplate() throws {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128",
            status: "online", activities: [], activityViews: [],
            avatarDecoration: nil, nameplate: view(), nameStyle: nil))
        let nameplate = try #require(user.nameplate)
        #expect(nameplate.asset == "nameplates/nameplates_v3/bonsai/")
        // The avatar itself is untouched by the nameplate.
        #expect(user.avatarURL?.absoluteString == "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
    }

    @Test func a_user_without_a_nameplate_reports_none() {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: nil, status: nil, activities: [], activityViews: [],
            avatarDecoration: nil, nameplate: nil, nameStyle: nil))
        #expect(user.nameplate == nil)
    }

    @Test func every_palette_reaches_the_projection() {
        let pairs: [(NameplatePaletteView, NameplatePalette)] = [
            (.none, .none), (.crimson, .crimson), (.berry, .berry), (.sky, .sky),
            (.teal, .teal), (.forest, .forest), (.bubbleGum, .bubbleGum),
            (.violet, .violet), (.cobalt, .cobalt), (.clover, .clover),
            (.lemon, .lemon), (.white, .white), (.black, .black),
        ]
        for (view, expected) in pairs {
            #expect(CoreDiscordClient.palette(view) == expected)
        }
    }

    @Test func only_the_none_palette_draws_no_tint() {
        for palette in NameplatePalette.allCases {
            #expect((palette.colors != nil) == (palette != .none), "\(palette)")
        }
        #expect(NameplatePalette.allCases.count == 13)
    }

    @Test func the_palette_wire_names_match_the_core() {
        // The core parses these exact strings, so a rename here would silently drop the tint.
        #expect(NameplatePalette.bubbleGum.rawValue == "bubble_gum")
        #expect(NameplatePalette.crimson.rawValue == "crimson")
        #expect(NameplatePalette.black.rawValue == "black")
    }

    // `NameplateBackdrop` is a View, so its static constants are main-actor isolated.
    @MainActor @Test func the_artwork_is_wider_than_it_is_tall() {
        // Discord right-aligns the artwork at row height with a 16:3 ratio. The comparison is
        // widened to Double: a CGFloat and a Double literal do not compare equal directly.
        #expect(Double(NameplateBackdrop.aspect) == 16.0 / 3.0)
    }

    /// The artwork is wider than a short row, so the backdrop has to stay as wide as the row.
    @MainActor @Test func the_backdrop_never_draws_outside_its_row() throws {
        let url = try #require(URL(string: "https://cdn.discordapp.com/static.png"))
        let plate = Nameplate(asset: "wide", sku: 0, label: "", palette: .white, url: url)
        let row = Color.clear.frame(width: 60, height: 40).background { NameplateBackdrop(nameplate: plate) }
        let renderer = ImageRenderer(content: row.frame(width: 300, height: 40, alignment: .trailing))
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let drawn = (0..<image.pixelsWide).filter { (image.colorAt(x: $0, y: 20)?.alphaComponent ?? 0) > 0.01 }
        #expect(try #require(drawn.last) > 240, "the tint is drawn in the row")
        #expect(try #require(drawn.first) >= 240, "nothing is drawn left of the row")
    }
}
