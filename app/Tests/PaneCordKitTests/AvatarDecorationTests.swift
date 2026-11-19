import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@Suite struct AvatarDecorationTests {
    private func view(
        asset: String = "a_0123456789abcdef",
        sku: UInt64 = 7,
        url: String = "https://cdn.discordapp.com/avatar-decoration-presets/a_0123456789abcdef.png",
        animated: Bool = true,
        expiresAt: UInt64? = nil
    ) -> AvatarDecorationView {
        AvatarDecorationView(asset: asset, sku: sku, url: url, animated: animated, expiresAt: expiresAt)
    }

    @Test func a_preset_address_becomes_a_decoration() throws {
        let decoration = try #require(CoreDiscordClient.decoration(view()))
        #expect(decoration.asset == "a_0123456789abcdef")
        #expect(decoration.sku == 7)
        #expect(decoration.isAnimated)
        #expect(decoration.expiresAt == nil)
        #expect(decoration.url.absoluteString == "https://cdn.discordapp.com/avatar-decoration-presets/a_0123456789abcdef.png")
    }

    @Test func an_address_that_is_not_https_is_dropped() {
        #expect(CoreDiscordClient.decoration(view(url: "http://cdn.discordapp.com/a.png")) == nil)
        #expect(CoreDiscordClient.decoration(view(url: "file:///tmp/a.png")) == nil)
        #expect(CoreDiscordClient.decoration(view(url: "not a url")) == nil)
        #expect(CoreDiscordClient.decoration(nil) == nil)
    }

    @Test func a_rented_decoration_stops_being_drawn_when_it_runs_out() throws {
        let expiry: UInt64 = 4_102_444_800
        let decoration = try #require(CoreDiscordClient.decoration(view(expiresAt: expiry)))
        let expiresAt = try #require(decoration.expiresAt)
        #expect(expiresAt == Date(timeIntervalSince1970: TimeInterval(expiry)))
        #expect(decoration.isActive(at: expiresAt.addingTimeInterval(-1)))
        #expect(!decoration.isActive(at: expiresAt))
        #expect(!decoration.isActive(at: expiresAt.addingTimeInterval(1)))
    }

    @Test func a_permanent_decoration_never_expires() throws {
        let decoration = try #require(CoreDiscordClient.decoration(view()))
        #expect(decoration.isActive(at: Date(timeIntervalSince1970: 0)))
        #expect(decoration.isActive(at: Date(timeIntervalSince1970: 4_102_444_800)))
    }

    @Test func the_projected_user_carries_the_decoration() throws {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128",
            status: "online", activities: [], activityViews: [],
            avatarDecoration: view(), nameplate: nil, nameStyle: nil))
        let decoration = try #require(user.avatarDecoration)
        #expect(decoration.asset == "a_0123456789abcdef")
        // The avatar itself is untouched by the decoration.
        #expect(user.avatarURL?.absoluteString == "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
    }

    @Test func a_user_without_a_decoration_reports_none() {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: nil, status: nil, activities: [], activityViews: [],
            avatarDecoration: nil, nameplate: nil, nameStyle: nil))
        #expect(user.avatarDecoration == nil)
    }

    @Test func the_decoration_is_painted_larger_than_the_avatar() {
        #expect(AvatarView.decorationScale == 1.2)
    }
}
