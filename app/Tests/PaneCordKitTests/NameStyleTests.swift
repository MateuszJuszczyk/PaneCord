import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@Suite struct NameStyleTests {
    private func view(
        font: UInt32 = 3,
        effect: NameEffectView = .gradient,
        colors: [UInt32] = [0xFF0000, 0x00FF00]
    ) -> NameStyleView {
        NameStyleView(font: font, effect: effect, colors: colors)
    }

    @Test func a_styled_name_becomes_a_style() throws {
        let style = try #require(CoreDiscordClient.nameStyle(view()))
        #expect(style.font == 3)
        #expect(style.effect == .gradient)
        #expect(style.colors == [0xFF0000, 0x00FF00])
        #expect(style.paintsGradient)
    }

    @Test func a_style_without_a_usable_colour_is_dropped() {
        #expect(CoreDiscordClient.nameStyle(view(colors: [])) == nil)
        #expect(CoreDiscordClient.nameStyle(view(colors: [1, 2, 3, 4, 5])) == nil)
        #expect(CoreDiscordClient.nameStyle(view(colors: [0x100_0000])) == nil)
        #expect(CoreDiscordClient.nameStyle(nil) == nil)
    }

    @Test func a_single_colour_is_not_a_gradient() throws {
        let style = try #require(CoreDiscordClient.nameStyle(view(colors: [0xFF0000])))
        #expect(!style.paintsGradient)
        #expect(style.gradientColors == nil)
        #expect(style.solidColor != nil)
    }

    @Test func a_solid_effect_is_not_a_gradient() throws {
        let style = try #require(CoreDiscordClient.nameStyle(
            view(effect: .solid, colors: [0xFF0000, 0x00FF00])))
        #expect(!style.paintsGradient)
        #expect(style.gradientColors == nil)
        // A solid effect paints its first colour, not the whole list.
        #expect(style.solidColor != nil)
    }

    @Test func a_gradient_paints_every_colour() throws {
        let style = try #require(CoreDiscordClient.nameStyle(
            view(colors: [0xFF0000, 0x00FF00, 0x0000FF])))
        #expect(style.gradientColors?.count == 3)
        #expect(style.solidColor == nil)
    }

    @Test func every_effect_reaches_the_projection() {
        let pairs: [(NameEffectView, NameEffect)] = [
            (.solid, .solid), (.gradient, .gradient), (.neon, .neon), (.toon, .toon),
            (.pop, .pop), (.glow, .glow), (.prism, .prism), (.gummy, .gummy),
        ]
        for (view, expected) in pairs {
            #expect(CoreDiscordClient.effect(view) == expected)
        }
        #expect(NameEffect.allCases.count == 8)
        #expect(!NameEffect.solid.isGradient)
        for effect in NameEffect.allCases where effect != .solid {
            #expect(effect.isGradient, "\(effect)")
        }
    }

    @Test func the_projected_user_carries_the_style() throws {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128",
            status: "online", activities: [], activityViews: [],
            avatarDecoration: nil, nameplate: nil, nameStyle: view()))
        let style = try #require(user.nameStyle)
        #expect(style.effect == .gradient)
        // The avatar itself is untouched by the style.
        #expect(user.avatarURL?.absoluteString == "https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
    }

    @Test func a_user_without_a_style_reports_none() {
        let user = CoreDiscordClient.user(AccountUser(
            id: 1, username: "fixture", displayName: "Fixture User", bot: false,
            avatarUrl: nil, status: nil, activities: [], activityViews: [],
            avatarDecoration: nil, nameplate: nil, nameStyle: nil))
        #expect(user.nameStyle == nil)
    }
}
