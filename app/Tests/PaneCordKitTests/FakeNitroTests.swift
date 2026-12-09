import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PaneCordKit

@MainActor @Suite struct FakeNitroTests {
    // Guild 100 is where the message goes; guild 200 is another server.
    static let local = KnownEmoji(emoji: CustomEmoji(id: 1, name: "local", animated: false, url: nil), guildID: 100)
    static let localAnimated = KnownEmoji(emoji: CustomEmoji(id: 2, name: "dance", animated: true, url: nil), guildID: 100)
    static let foreign = KnownEmoji(emoji: CustomEmoji(id: 3, name: "kek", animated: false, url: nil), guildID: 200)
    static let unavailable = KnownEmoji(emoji: CustomEmoji(id: 4, name: "gone", animated: false, url: nil, available: false), guildID: 100)
    static let packSticker = KnownSticker(sticker: Sticker(id: 10, name: "Wave", format: .png, url: nil), guildID: nil)
    static let foreignSticker = KnownSticker(sticker: Sticker(id: 11, name: "Big Cat", format: .png, url: nil), guildID: 200)
    static let foreignAPNG = KnownSticker(sticker: Sticker(id: 12, name: "Spin", format: .apng, url: nil), guildID: 200)

    func channel(premium: Int = 0, guild: Snowflake? = 100, permissions: PluginPermissions = .all) -> PluginChannelContext {
        PluginChannelContext(channelID: 5, guildID: guild, premiumType: premium, permissions: permissions,
                             emoji: [1: Self.local, 2: Self.localAnimated, 3: Self.foreign, 4: Self.unavailable],
                             stickers: [10: Self.packSticker, 11: Self.foreignSticker, 12: Self.foreignAPNG])
    }

    /// A host with only FakeNitro, enabled, so the plugin reads real settings.
    func enabledPlugin(_ configure: (PluginHost) -> Void = { _ in }) -> (PluginHost, FakeNitroPlugin) {
        let plugin = FakeNitroPlugin()
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [plugin] })
        host.setEnabled(FakeNitroPlugin.id, true)
        configure(host)
        // The plugin reads settings through a weak host; keep it for the whole test run.
        Self.retained.append(host)
        return (host, plugin)
    }
    static var retained: [PluginHost] = []

    // MARK: Usability

    @Test func emojiUsabilityFollowsNitroAndPermissions() {
        let none = channel()
        #expect(FakeNitroRules.canUse(Self.local, in: none))
        #expect(!FakeNitroRules.canUse(Self.localAnimated, in: none))
        #expect(!FakeNitroRules.canUse(Self.foreign, in: none))
        #expect(!FakeNitroRules.canUse(Self.unavailable, in: none))
        let nitro = channel(premium: 2)
        #expect(FakeNitroRules.canUse(Self.localAnimated, in: nitro))
        #expect(FakeNitroRules.canUse(Self.foreign, in: nitro))
        #expect(!FakeNitroRules.canUse(Self.unavailable, in: nitro))
        #expect(!FakeNitroRules.canUse(Self.foreign, in: channel(premium: 2, permissions: [.embedLinks])))
        // A direct message has every permission but no guild of its own.
        #expect(FakeNitroRules.canUse(Self.foreign, in: channel(premium: 1, guild: nil)))
        #expect(!FakeNitroRules.canUse(Self.local, in: channel(guild: nil)))
    }

    @Test func stickerUsabilityFollowsPacksNitroAndPermissions() {
        #expect(FakeNitroRules.canUse(Self.packSticker, in: channel()))
        #expect(!FakeNitroRules.canUse(Self.foreignSticker, in: channel(premium: 1)))
        #expect(FakeNitroRules.canUse(Self.foreignSticker, in: channel(premium: 2)))
        #expect(!FakeNitroRules.canUse(Self.foreignSticker, in: channel(premium: 2, permissions: [.embedLinks])))
        #expect(FakeNitroRules.canUse(KnownSticker(sticker: Self.foreignSticker.sticker, guildID: 100), in: channel()))
    }

    // MARK: Sending

    @Test func unusableEmojiBecomeMaskedLinksWithWordBoundaries() {
        var content = "hi<:kek:3>there <:local:1> <a:dance:2>"
        #expect(FakeNitroRules.rewriteEmoji(&content, in: channel(), settings: FakeNitroSettings()))
        #expect(content == "hi [kek](https://cdn.discordapp.com/emojis/3.webp?size=48&name=kek&lossless=true) there <:local:1> "
                + "[dance](https://cdn.discordapp.com/emojis/2.gif?size=48&name=dance&lossless=true)")
    }

    @Test func bareLinksCustomTextAndSizeFollowSettings() {
        var settings = FakeNitroSettings()
        settings.useHyperLinks = false
        settings.emojiSize = 96
        var bare = "<:kek:3>"
        #expect(FakeNitroRules.rewriteEmoji(&bare, in: channel(), settings: settings))
        #expect(bare == "https://cdn.discordapp.com/emojis/3.webp?size=96&name=kek&lossless=true")

        settings.useHyperLinks = true
        settings.hyperLinkText = ":{{NAME}}:"
        var masked = "<:kek:3>"
        #expect(FakeNitroRules.rewriteEmoji(&masked, in: channel(), settings: settings))
        #expect(masked.hasPrefix("[:kek:](https://cdn.discordapp.com/emojis/3.webp"))
    }

    @Test func usableEscapedUnknownAndCodeEmojiStayTokens() {
        for original in ["<:local:1>", #"\<:kek:3>"#, "<:mystery:999>", "`<:kek:3>`", "```\n<:kek:3>\n```"] {
            var content = original
            #expect(!FakeNitroRules.rewriteEmoji(&content, in: channel(), settings: FakeNitroSettings()))
            #expect(content == original)
        }
        var nitro = "<:kek:3>"
        #expect(!FakeNitroRules.rewriteEmoji(&nitro, in: channel(premium: 2), settings: FakeNitroSettings()))
    }

    @Test func missingEmbedPermissionAsksFirstUnlessTurnedOff() async {
        let (_, plugin) = enabledPlugin()
        var message = OutgoingMessage(content: "<:kek:3>")
        let outcome = await plugin.willSend(&message, in: channel(permissions: [.attachFiles]))
        guard case .confirm(let confirmation) = outcome else { Issue.record("expected confirmation"); return }
        #expect(confirmation.suppressionSetting == "disableEmbedPermissionCheck")
        #expect(message.content.contains("/emojis/3.webp"))

        var usable = OutgoingMessage(content: "<:local:1>")
        #expect(await plugin.willSend(&usable, in: channel(permissions: [])) == .proceed)
        var direct = OutgoingMessage(content: "<:kek:3>")
        #expect(await plugin.willSend(&direct, in: channel(guild: nil)) == .proceed)

        let (_, quiet) = enabledPlugin { $0.setSetting(pluginID: FakeNitroPlugin.id, key: "disableEmbedPermissionCheck", value: .bool(true)) }
        var again = OutgoingMessage(content: "<:kek:3>")
        #expect(await quiet.willSend(&again, in: channel(permissions: [])) == .proceed)
    }

    @Test func editPathRewritesAndCanBeTurnedOff() async {
        let (host, plugin) = enabledPlugin()
        var content = "edited <a:dance:2>"
        #expect(await plugin.willEdit(&content, in: channel()) == .proceed)
        #expect(content == "edited [dance](https://cdn.discordapp.com/emojis/2.gif?size=48&name=dance&lossless=true)")
        host.setSetting(pluginID: FakeNitroPlugin.id, key: "enableEmojiBypass", value: .bool(false))
        var untouched = "edited <a:dance:2>"
        #expect(await plugin.willEdit(&untouched, in: channel()) == .proceed)
        #expect(untouched == "edited <a:dance:2>")
    }

    @Test func stillStickerBecomesALink() async {
        let (_, plugin) = enabledPlugin()
        var message = OutgoingMessage(content: "look", stickerIDs: [11])
        #expect(await plugin.willSend(&message, in: channel()) == .proceed)
        #expect(message.stickerIDs.isEmpty)
        #expect(message.content == "look [Big Cat](https://media.discordapp.net/stickers/11.png?size=160&name=Big%20Cat&lossless=true)")

        var pack = OutgoingMessage(content: "", stickerIDs: [10])
        #expect(await plugin.willSend(&pack, in: channel()) == .proceed)
        #expect(pack.stickerIDs == [10])
    }

    @Test func animatedStickerIsUploadedAsGIFWhenAllowed() async {
        let (_, plugin) = enabledPlugin()
        plugin.convertAnimatedSticker = { sticker, size in Data("\(sticker.id)@\(size)".utf8) }
        var message = OutgoingMessage(content: "", stickerIDs: [12])
        #expect(await plugin.willSend(&message, in: channel()) == .proceed)
        #expect(message.stickerIDs.isEmpty)
        #expect(message.attachments == [MessageUpload(filename: "12.gif", data: Data("12@160".utf8))])

        var blocked = OutgoingMessage(content: "", stickerIDs: [12])
        guard case .cancel(let reason?) = await plugin.willSend(&blocked, in: channel(permissions: [.embedLinks])) else {
            Issue.record("expected cancel"); return
        }
        #expect(!reason.isEmpty)
        var full = OutgoingMessage(content: "", stickerIDs: [12],
                                   attachments: Array(repeating: MessageUpload(filename: "a", data: Data()), count: 10))
        guard case .cancel = await plugin.willSend(&full, in: channel()) else { Issue.record("expected cancel"); return }
        plugin.convertAnimatedSticker = { _, _ in throw AnimatedStickerConverter.Failure.encode }
        var failing = OutgoingMessage(content: "", stickerIDs: [12])
        guard case .cancel = await plugin.willSend(&failing, in: channel()) else { Issue.record("expected cancel"); return }
    }

    @Test func pickerUnlocksAndStreamFlagFollowSettings() {
        let (host, _) = enabledPlugin()
        #expect(host.allowsPicking(Self.unavailable.emoji))
        #expect(host.unlocks(.pickAnyEmoji))
        #expect(host.isStreamQualityUnlocked)
        host.setSetting(pluginID: FakeNitroPlugin.id, key: "enableStreamQualityBypass", value: .bool(false))
        #expect(!host.isStreamQualityUnlocked)
        host.setEnabled(FakeNitroPlugin.id, false)
        #expect(!host.allowsPicking(Self.unavailable.emoji))
    }

    // MARK: Drawing

    func message(_ content: String, embeds: [Embed] = [], attachments: [PaneCordKit.Attachment] = []) -> Message {
        Message(id: 1, channelID: 5, author: User(id: 9, username: "u", displayName: "u", avatarHue: 0),
                content: content, timestamp: Date(), attachments: attachments, hideContent: true, embeds: embeds)
    }

    @Test func emojiLinkMessageDrawsAsEmojiAndHidesTheEmbed() {
        let url = "https://cdn.discordapp.com/emojis/3.webp?size=48&name=kek&lossless=true"
        var shown = message("[kek](\(url))", embeds: [Embed(kind: "image", url: URL(string: url))])
        #expect(FakeNitroRules.transformForDisplay(&shown, known: PluginKnownMedia(), settings: FakeNitroSettings()))
        #expect(shown.content == "<:kek:3>")
        #expect(shown.embeds.isEmpty)
        #expect(!shown.hideContent)
        #expect(shown.customEmoji.first?.pluginNote != nil)
        #expect(shown.customEmoji.first?.url?.absoluteString == "https://cdn.discordapp.com/emojis/3.webp?size=96")
        #expect(MessageContentRenderer.jumbo(shown.content, emoji: shown.customEmoji) != nil)

        var animated = message("https://cdn.discordapp.com/emojis/7.gif?size=48&name=party  [x](https://media.discordapp.net/emojis/8.webp?animated=true)")
        #expect(FakeNitroRules.transformForDisplay(&animated, known: PluginKnownMedia(), settings: FakeNitroSettings()))
        #expect(animated.content == "<a:party:7>  <a:FakeNitroEmoji:8>")
    }

    @Test func compoundSentencesNeedTheSetting() {
        let original = "look at this [kek](https://cdn.discordapp.com/emojis/3.webp?name=kek)"
        var shown = message(original)
        #expect(!FakeNitroRules.transformForDisplay(&shown, known: PluginKnownMedia(), settings: FakeNitroSettings()))
        #expect(shown.content == original)
        var settings = FakeNitroSettings()
        settings.transformCompoundSentence = true
        #expect(FakeNitroRules.transformForDisplay(&shown, known: PluginKnownMedia(), settings: settings))
        #expect(shown.content == "look at this <:kek:3>")
    }

    @Test func knownNamesWinAndOtherLinksStayLinks() {
        let known = PluginKnownMedia(emoji: [3: Self.foreign])
        var shown = message("https://cdn.discordapp.com/emojis/3.png")
        #expect(FakeNitroRules.transformForDisplay(&shown, known: known, settings: FakeNitroSettings()))
        #expect(shown.content == "<:kek:3>")
        for content in ["https://example.com/emojis/3.png", "<https://cdn.discordapp.com/emojis/3.png>", "`https://cdn.discordapp.com/emojis/3.png`"] {
            var other = message(content)
            #expect(!FakeNitroRules.transformForDisplay(&other, known: known, settings: FakeNitroSettings()))
        }
        var off = message("https://cdn.discordapp.com/emojis/3.png")
        var settings = FakeNitroSettings()
        settings.transformEmojis = false
        #expect(!FakeNitroRules.transformForDisplay(&off, known: known, settings: settings))
    }

    @Test func stickerLinksAndGIFAttachmentsDrawAsStickers() {
        let link = "https://media.discordapp.net/stickers/11.png?size=160&name=Big%20Cat&lossless=true"
        var shown = message("[Big Cat](\(link))", embeds: [Embed(kind: "image", url: URL(string: link))])
        #expect(FakeNitroRules.transformForDisplay(&shown, known: PluginKnownMedia(), settings: FakeNitroSettings()))
        #expect(shown.content.isEmpty)
        #expect(shown.embeds.isEmpty)
        #expect(shown.stickers.map(\.id) == [11])
        #expect(shown.stickers.first?.name == "Big Cat")
        #expect(shown.stickers.first?.pluginNote != nil)

        let gif = PaneCordKit.Attachment(id: 50, filename: "12.gif", width: 160, height: 160, placeholderHue: 0, contentType: "image/gif")
        let other = PaneCordKit.Attachment(id: 51, filename: "999.gif", width: 160, height: 160, placeholderHue: 0, contentType: "image/gif")
        var uploaded = message("", attachments: [gif, other])
        #expect(FakeNitroRules.transformForDisplay(&uploaded, known: PluginKnownMedia(stickers: [12: Self.foreignAPNG]),
                                                   settings: FakeNitroSettings()))
        #expect(uploaded.attachments.map(\.id) == [51])
        #expect(uploaded.stickers.map(\.id) == [12])
    }

    @Test func hostCachesAndInvalidatesTheDrawnCopy() {
        let (host, _) = enabledPlugin()
        let original = message("https://cdn.discordapp.com/emojis/3.png?name=kek")
        #expect(host.displayMessage(original).content == "<:kek:3>")
        host.setSetting(pluginID: FakeNitroPlugin.id, key: "transformEmojis", value: .bool(false))
        #expect(host.displayMessage(original).content == original.content)
    }

    // MARK: Animated stickers

    /// Builds a small three-frame APNG in memory.
    static func makeAPNG(frames: Int, size: Int) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, frames, nil))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: CGFloat(index) / CGFloat(frames), green: 0.5, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size / 2, height: size))
            let image = try #require(context.makeImage())
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func apngConvertsToALoopingGIFAtTheStickerSize() throws {
        let apng = try Self.makeAPNG(frames: 3, size: 40)
        let gif = try AnimatedStickerConverter.gif(fromAPNG: apng, size: 64)
        let source = try #require(CGImageSourceCreateWithData(gif as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.gif.identifier)
        #expect(CGImageSourceGetCount(source) == 3)
        let frame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(frame.width == 64 && frame.height == 64)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [CFString: Any]
        let delay = (properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFDelayTime] as? Double
        #expect(abs((delay ?? 0) - 0.1) < 0.011)
        #expect(throws: (any Error).self) { try AnimatedStickerConverter.gif(fromAPNG: Data("nope".utf8), size: 64) }
    }

    // MARK: Profile themes

    @Test func profileThemeCodeRoundTripsAndHides() {
        let code = ProfileThemeCode.encode(primary: 0xFF0000, accent: 0x00FF7F)
        #expect(code.unicodeScalars.dropFirst().allSatisfy { (0xE0000...0xE007F).contains($0.value) })
        #expect(ProfileThemeCode.decode("hello" + code) == [0xFF0000, 0x00FF7F])
        #expect(ProfileThemeCode.decode("plain bio [#ff0000,#00ff00]") == nil)
    }
}
