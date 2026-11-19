import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor
@Suite struct GuildPreviewTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    private func firstGuild(_ model: AppModel) -> Snowflake? {
        model.guildNodes.flatMap(\.allGuilds).first?.id
    }

    @Test func emojiDisplayUsesColonsOnlyWhenItHasAnId() {
        #expect(GuildPreviewEmoji(id: 1, name: "wave").display == ":wave:")
        // A unicode emoji carries no id, so it is shown as its name alone.
        #expect(GuildPreviewEmoji(name: "smile").display == "smile")
        #expect(GuildPreviewEmoji(id: 1).display == "?")
        #expect(GuildPreviewEmoji(name: "").display == "?")
    }

    @Test func stickerFormatNamesCoverTheFourKnownValues() {
        func sticker(_ type: Int?) -> GuildPreviewSticker {
            GuildPreviewSticker(id: 1, name: "s", formatType: type)
        }
        #expect(sticker(1).formatName == "PNG")
        #expect(sticker(2).formatName == "APNG")
        #expect(sticker(3).formatName == "Lottie")
        #expect(sticker(4).formatName == "GIF")
        #expect(sticker(9).formatName == nil)
        #expect(sticker(nil).formatName == nil)
    }

    @Test func countsSkipAValueTheCoreDidNotReport() {
        let both = GuildPreview(id: 1, name: "G", memberCount: 1_284, presenceCount: 96)
        // The grouping separator is locale-dependent, so only the shape is asserted.
        #expect(both.counts.contains("members"))
        #expect(both.counts.contains("online"))
        #expect(both.counts.contains(" · "))
        let membersOnly = GuildPreview(id: 1, name: "G", memberCount: 1)
        #expect(membersOnly.counts == "1 member")
        let presenceOnly = GuildPreview(id: 1, name: "G", presenceCount: 2)
        #expect(presenceOnly.counts == "2 online")
        #expect(GuildPreview(id: 1, name: "G").counts.isEmpty)
    }

    @Test func initialsTakeUpToThreeWords() {
        #expect(GuildPreview(id: 1, name: "Discord Testers").initials == "DT")
        #expect(GuildPreview(id: 1, name: "A B C D").initials == "ABC")
        #expect(GuildPreview(id: 1, name: "  ").initials.isEmpty)
    }

    @Test func notableFeaturesKeepOnlyTheRecognisableOnes() {
        let preview = GuildPreview(id: 1, name: "G",
                                   features: ["COMMUNITY", "SOME_INTERNAL_FLAG", "NEWS", "VERIFIED"])
        #expect(preview.notableFeatures == ["Community", "Announcement channels", "Verified"])
        #expect(GuildPreview(id: 1, name: "G").notableFeatures.isEmpty)
    }

    @Test func readingAPreviewCachesIt() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.guildPreview(for: guild)
        let preview = model.guildPreviews[guild]
        #expect(preview != nil)
        #expect(preview?.memberCount == 1_284)
        #expect(preview?.presenceCount == 96)
        #expect(preview?.emojis.count == 2)
        #expect(preview?.stickers.count == 1)
        #expect(model.guildPreviewLoading == nil)
        #expect(!model.guildPreviewUnavailable.contains(guild))
        #expect(model.discoveryError == nil)
    }

    @Test func aGuildWithoutAPreviewIsRecordedAsUnavailable() async {
        let model = await model()
        let guilds = model.guildNodes.flatMap(\.allGuilds)
        guard guilds.count > 1 else {
            Issue.record("the mock seeds fewer than two guilds")
            return
        }
        let other = guilds[1].id
        await model.guildPreview(for: other)
        #expect(model.guildPreviews[other] == nil)
        #expect(model.guildPreviewUnavailable.contains(other))
        #expect(model.guildPreviewLoading == nil)
    }

    @Test func aZeroGuildReportsAnErrorAndReadsNothing() async {
        let model = await model()
        await model.guildPreview(for: 0)
        #expect(model.discoveryError != nil)
        #expect(model.guildPreviews.isEmpty)
        #expect(model.guildPreviewLoading == nil)
    }

    @Test func readingAnUnavailableGuildTwiceStaysUnavailable() async {
        let model = await model()
        let guilds = model.guildNodes.flatMap(\.allGuilds)
        guard guilds.count > 1 else {
            Issue.record("the mock seeds fewer than two guilds")
            return
        }
        let other = guilds[1].id
        await model.guildPreview(for: other)
        await model.guildPreview(for: other)
        #expect(model.guildPreviews[other] == nil)
        #expect(model.guildPreviewUnavailable.contains(other))
        #expect(model.discoveryError == nil)
    }

    @Test func theCoreClientMapsEveryPreviewField() {
        let view = GuildPreviewView(
            id: 7,
            name: "Discord Testers",
            icon: "icon-hash",
            splash: nil,
            discoverySplash: "splash-hash",
            description: "A place to report bugs.",
            features: ["COMMUNITY"],
            emojis: [
                PreviewEmojiView(id: 1, name: "wave", animated: true, available: true),
                PreviewEmojiView(id: nil, name: "smile", animated: false, available: false),
            ],
            stickers: [
                PreviewStickerView(id: 2, name: "hello", description: "A wave", tags: "wave",
                                   formatType: 1, available: true),
            ],
            approximateMemberCount: 60_814,
            approximatePresenceCount: 20_005)
        let preview = CoreDiscordClient.guildPreview(view)
        #expect(preview.id == 7)
        #expect(preview.name == "Discord Testers")
        #expect(preview.iconHash == "icon-hash")
        #expect(preview.splashHash == nil)
        #expect(preview.discoverySplashHash == "splash-hash")
        #expect(preview.description == "A place to report bugs.")
        #expect(preview.features == ["COMMUNITY"])
        #expect(preview.memberCount == 60_814)
        #expect(preview.presenceCount == 20_005)
        #expect(preview.emojis.first?.isAnimated == true)
        #expect(preview.emojis.last?.id == nil)
        #expect(preview.stickers.first?.formatName == "PNG")
    }

    @Test func anAbsentCountStaysNilRatherThanZero() {
        let view = GuildPreviewView(
            id: 7, name: "Bare", icon: nil, splash: nil, discoverySplash: nil, description: nil,
            features: [], emojis: [], stickers: [], approximateMemberCount: nil,
            approximatePresenceCount: nil)
        let preview = CoreDiscordClient.guildPreview(view)
        #expect(preview.memberCount == nil)
        #expect(preview.presenceCount == nil)
        #expect(preview.counts.isEmpty)
    }
}
