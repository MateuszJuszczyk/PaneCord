import Foundation

/// FakeNitro's settings, resolved to concrete values. Defaults match Vencord's plugin.
struct FakeNitroSettings: Equatable, Sendable {
    var enableEmojiBypass = true
    var emojiSize = 48
    var transformEmojis = true
    var enableStickerBypass = true
    var stickerSize = 160
    var transformStickers = true
    var transformCompoundSentence = false
    var enableStreamQualityBypass = true
    var useHyperLinks = true
    var hyperLinkText = "{{NAME}}"
    var disableEmbedPermissionCheck = false

    static let mediaSizes = [16, 32, 48, 56, 64, 96, 128, 160, 256, 512, 1024]

    @MainActor init(runtime: PluginRuntime) {
        enableEmojiBypass = runtime.bool("enableEmojiBypass")
        emojiSize = runtime.int("emojiSize")
        transformEmojis = runtime.bool("transformEmojis")
        enableStickerBypass = runtime.bool("enableStickerBypass")
        stickerSize = runtime.int("stickerSize")
        transformStickers = runtime.bool("transformStickers")
        transformCompoundSentence = runtime.bool("transformCompoundSentence")
        enableStreamQualityBypass = runtime.bool("enableStreamQualityBypass")
        useHyperLinks = runtime.bool("useHyperLinks")
        hyperLinkText = runtime.string("hyperLinkText")
        disableEmbedPermissionCheck = runtime.bool("disableEmbedPermissionCheck")
    }

    init() {}
}

/// The rules of FakeNitro, kept pure so they can be tested without the host.
///
/// Sending: an emoji or sticker the account cannot use in the channel is replaced with a
/// link to its image. Drawing: a message whose content is such a link is drawn as the
/// emoji or sticker again, and the duplicate image preview is hidden.
enum FakeNitroRules {
    // MARK: What the account may use

    /// Discord's own rule: Unicode emoji always; an unavailable emoji never; with Nitro any
    /// emoji of this server, or of another one when the channel allows external emoji;
    /// without Nitro only this server's still images.
    static func canUse(_ emoji: KnownEmoji, in channel: PluginChannelContext) -> Bool {
        guard emoji.emoji.available else { return false }
        let sameGuild = emoji.guildID == channel.guildID
        if channel.premiumType > 0 {
            return sameGuild || channel.permissions.contains(.useExternalEmojis)
        }
        return !emoji.emoji.animated && sameGuild
    }

    /// Standard pack stickers are free. A server sticker needs that server, or full Nitro
    /// and the external sticker permission.
    static func canUse(_ sticker: KnownSticker, in channel: PluginChannelContext) -> Bool {
        guard let guild = sticker.guildID else { return true }
        return guild == channel.guildID || (channel.premiumType > 1 && channel.permissions.contains(.useExternalStickers))
    }

    // MARK: Links

    static func emojiURL(id: Snowflake, animated: Bool, name: String, size: Int) -> String {
        "https://cdn.discordapp.com/emojis/\(id).\(animated ? "gif" : "webp")?size=\(size)&name=\(queryEscaped(name))&lossless=true"
    }

    static func stickerURL(_ sticker: Sticker, size: Int) -> String {
        "https://media.discordapp.net/stickers/\(sticker.id).\(sticker.format == .gif ? "gif" : "png")?size=\(size)&name=\(queryEscaped(sticker.name))&lossless=true"
    }

    static func link(_ url: String, name: String, settings: FakeNitroSettings) -> String {
        guard settings.useHyperLinks else { return url }
        var text = settings.hyperLinkText.replacingOccurrences(of: "{{NAME}}", with: name)
        // Brackets would end the label early; an empty label would hide the link.
        text = text.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
        if text.trimmingCharacters(in: .whitespaces).isEmpty { text = name }
        return "[\(text)](\(url))"
    }

    private static func queryEscaped(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// A space when the character at `offset` is text, so a link never fuses with a word.
    static func boundary(_ text: NSString, at offset: Int) -> String {
        guard offset >= 0, offset < text.length else { return "" }
        let scalar = UnicodeScalar(text.character(at: offset)).map(Character.init)
        return scalar?.isWhitespace == true ? "" : " "
    }

    // MARK: Sending

    private static let emojiToken = try! NSRegularExpression(pattern: #"(?<!\\)<(a?):(\w+):(\d+)>"#)
    private static let codeSpan = try! NSRegularExpression(pattern: "```[\\s\\S]*?```|`[^`]*`")

    static func codeRanges(_ text: String) -> [NSRange] {
        codeSpan.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
    }

    /// Replaces every emoji the account cannot use with a link. Emoji whose origin is not
    /// known are left alone, as are tokens inside code. Returns whether anything changed.
    static func rewriteEmoji(_ content: inout String, in channel: PluginChannelContext, settings: FakeNitroSettings) -> Bool {
        let text = content as NSString
        let code = codeRanges(content)
        var result = ""
        var cursor = 0
        var changed = false
        for match in emojiToken.matches(in: content, range: NSRange(location: 0, length: text.length)) {
            guard !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let id = Snowflake(text.substring(with: match.range(at: 3))),
                  let known = channel.emoji[id], !canUse(known, in: channel) else { continue }
            let url = emojiURL(id: id, animated: known.emoji.animated, name: known.emoji.name, size: settings.emojiSize)
            result += text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += boundary(text, at: match.range.location - 1)
            result += link(url, name: known.emoji.name, settings: settings)
            result += boundary(text, at: NSMaxRange(match.range))
            cursor = NSMaxRange(match.range)
            changed = true
        }
        guard changed else { return false }
        result += text.substring(from: cursor)
        content = result
        return true
    }

    // MARK: Drawing

    /// One link in a message body: masked `[text](url)` or bare.
    struct LinkItem {
        enum Kind: Equatable { case emoji(id: Snowflake, animated: Bool), sticker(id: Snowflake, ext: String), other }
        var range: NSRange
        var url: URL
        var kind: Kind
    }

    private static let linkPattern = try! NSRegularExpression(
        pattern: #"\[[^\[\]\n]+?\]\((https?://[^\s)]+)\)|(?<![<\w(])(https?://[^\s<>]+)"#)
    private static let emojiPath = try! NSRegularExpression(pattern: #"/emojis/(\d+)\.(png|webp|gif)"#)
    private static let stickerPath = try! NSRegularExpression(pattern: #"/stickers/(\d+)\.(\w+)"#)

    static func classify(_ url: URL) -> LinkItem.Kind {
        guard let host = url.host?.lowercased(), host == "cdn.discordapp.com" || host == "media.discordapp.net" else { return .other }
        let path = url.path
        let range = NSRange(location: 0, length: (path as NSString).length)
        if let match = emojiPath.firstMatch(in: path, range: range), let id = Snowflake((path as NSString).substring(with: match.range(at: 1))) {
            let animated = (path as NSString).substring(with: match.range(at: 2)) == "gif" || query(url, "animated") == "true"
            return .emoji(id: id, animated: animated)
        }
        if let match = stickerPath.firstMatch(in: path, range: range), let id = Snowflake((path as NSString).substring(with: match.range(at: 1))) {
            return .sticker(id: id, ext: (path as NSString).substring(with: match.range(at: 2)).lowercased())
        }
        return .other
    }

    static func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    static func links(in content: String) -> [LinkItem] {
        let text = content as NSString
        let code = codeRanges(content)
        return linkPattern.matches(in: content, range: NSRange(location: 0, length: text.length)).compactMap { match in
            guard !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return nil }
            let urlRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard let url = URL(string: text.substring(with: urlRange)) else { return nil }
            return LinkItem(range: match.range, url: url, kind: classify(url))
        }
    }

    static let emojiNote = "plugins.fakeNitro.emojiNote"
    static let stickerNote = "plugins.fakeNitro.stickerNote"

    /// Rewrites a message for drawing. A body made only of FakeNitro links (and spaces) is
    /// always transformed; a longer sentence only with `transformCompoundSentence`.
    static func transformForDisplay(_ message: inout Message, known: PluginKnownMedia, settings: FakeNitroSettings) -> Bool {
        guard settings.transformEmojis || settings.transformStickers else { return false }
        var changed = false
        var stickerIDs: Set<Snowflake> = []
        var emojiIDs: Set<Snowflake> = []
        let content = message.content
        if content.contains("/emojis/") || content.contains("/stickers/") {
            let items = links(in: content).filter { item in
                switch item.kind {
                case .emoji: settings.transformEmojis
                case .sticker: settings.transformStickers
                case .other: false
                }
            }
            let text = content as NSString
            var rest = text.mutableCopy() as! NSMutableString
            for item in items.reversed() { rest.replaceCharacters(in: item.range, with: "") }
            let compound = !items.isEmpty && (rest as String).contains { !$0.isWhitespace }
            if !items.isEmpty, !compound || settings.transformCompoundSentence {
                rest = text.mutableCopy() as! NSMutableString
                for item in items.reversed() {
                    switch item.kind {
                    case .emoji(let id, let animated):
                        let emoji = displayEmoji(id: id, animated: animated, url: item.url, known: known)
                        rest.replaceCharacters(in: item.range, with: "<\(emoji.animated ? "a" : ""):\(emoji.name):\(id)>")
                        if !message.customEmoji.contains(where: { $0.id == id }) { message.customEmoji.append(emoji) }
                        emojiIDs.insert(id)
                    case .sticker(let id, let ext):
                        rest.replaceCharacters(in: item.range, with: "")
                        if !stickerIDs.contains(id) {
                            message.stickers.append(displaySticker(id: id, ext: ext, url: item.url, known: known))
                            stickerIDs.insert(id)
                        }
                    case .other:
                        break
                    }
                }
                message.content = (rest as String).trimmingCharacters(in: .whitespacesAndNewlines)
                message.hideContent = false
                changed = true
            }
        }
        // An animated sticker sent by FakeNitro arrives as `<sticker id>.gif`.
        if settings.transformStickers {
            message.attachments.removeAll { attachment in
                guard attachment.filename.lowercased().hasSuffix(".gif"),
                      let id = Snowflake(attachment.filename.dropLast(4)),
                      let sticker = known.stickers[id]?.sticker, !stickerIDs.contains(id) else { return false }
                var shown = sticker
                shown.pluginNote = LocalizedString.string(stickerNote)
                message.stickers.append(shown)
                stickerIDs.insert(id)
                changed = true
                return true
            }
        }
        guard changed else { return false }
        message.embeds.removeAll { embed in
            guard let url = embed.url ?? embed.image?.url ?? embed.thumbnail?.url else { return false }
            switch classify(url) {
            case .emoji(let id, _): return emojiIDs.contains(id)
            case .sticker(let id, _): return stickerIDs.contains(id)
            case .other: return false
            }
        }
        return true
    }

    private static func displayEmoji(id: Snowflake, animated: Bool, url: URL, known: PluginKnownMedia) -> CustomEmoji {
        let source = known.emoji[id]?.emoji.name ?? query(url, "name") ?? ""
        var name = String(source.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }.map(Character.init))
        if name.isEmpty { name = "FakeNitroEmoji" }
        let image = "https://cdn.discordapp.com/emojis/\(id).webp?size=96\(animated ? "&animated=true" : "")"
        var emoji = CustomEmoji(id: id, name: name, animated: animated, url: URL(string: image))
        emoji.pluginNote = LocalizedString.string(emojiNote)
        return emoji
    }

    private static func displaySticker(id: Snowflake, ext: String, url: URL, known: PluginKnownMedia) -> Sticker {
        var sticker = known.stickers[id]?.sticker ?? Sticker(
            id: id, name: query(url, "name") ?? "FakeNitroSticker", format: ext == "gif" ? .gif : .png,
            url: URL(string: "https://media.discordapp.net/stickers/\(id).\(ext == "gif" ? "gif" : "png")?size=160"))
        sticker.pluginNote = LocalizedString.string(stickerNote)
        return sticker
    }
}

/// Vencord's FakeNitro, rebuilt natively: send emoji and stickers the account cannot use
/// as links, draw such links as the real thing, and unlock the high screen-share presets.
/// Off by default; enabling it warns that it breaks Discord's Terms of Service.
@MainActor
final class FakeNitroPlugin: PaneCordPlugin {
    nonisolated static let id = "fakeNitro"
    private var runtime: PluginRuntime?
    /// Downloads an animated sticker and returns it as GIF data. Tests replace it.
    var convertAnimatedSticker: @Sendable (Sticker, Int) async throws -> Data = AnimatedStickerConverter.fetchAndConvert

    private(set) var manifest = makeManifest()
    func languageChanged() { manifest = Self.makeManifest() }

    private static func makeManifest() -> PluginManifest {
        func text(_ key: String) -> String { LocalizedString.string("plugins.fakeNitro.\(key)") }
        let sizes = FakeNitroSettings.mediaSizes.map { PluginSetting.Option(value: .int($0), label: "\($0) px") }
        let defaults = FakeNitroSettings()
        return PluginManifest(
            id: FakeNitroPlugin.id, name: "FakeNitro", summary: text("summary"), author: "PaneCord (after Vencord)",
            version: "1.0",
            settings: [
                PluginSetting(key: "enableEmojiBypass", title: text("enableEmojiBypass"), kind: .bool, defaultValue: .bool(defaults.enableEmojiBypass)),
                PluginSetting(key: "emojiSize", title: text("emojiSize"), kind: .choice(sizes), defaultValue: .int(defaults.emojiSize)),
                PluginSetting(key: "transformEmojis", title: text("transformEmojis"), kind: .bool, defaultValue: .bool(defaults.transformEmojis)),
                PluginSetting(key: "enableStickerBypass", title: text("enableStickerBypass"), kind: .bool, defaultValue: .bool(defaults.enableStickerBypass)),
                PluginSetting(key: "stickerSize", title: text("stickerSize"), kind: .choice(sizes), defaultValue: .int(defaults.stickerSize)),
                PluginSetting(key: "transformStickers", title: text("transformStickers"), kind: .bool, defaultValue: .bool(defaults.transformStickers)),
                PluginSetting(key: "transformCompoundSentence", title: text("transformCompoundSentence"), detail: text("transformCompoundSentenceDetail"),
                              kind: .bool, defaultValue: .bool(defaults.transformCompoundSentence)),
                PluginSetting(key: "enableStreamQualityBypass", title: text("enableStreamQualityBypass"), kind: .bool, defaultValue: .bool(defaults.enableStreamQualityBypass)),
                PluginSetting(key: "useHyperLinks", title: text("useHyperLinks"), kind: .bool, defaultValue: .bool(defaults.useHyperLinks)),
                PluginSetting(key: "hyperLinkText", title: text("hyperLinkText"), detail: text("hyperLinkTextDetail"),
                              kind: .string, defaultValue: .string(defaults.hyperLinkText)),
                PluginSetting(key: "disableEmbedPermissionCheck", title: text("disableEmbedPermissionCheck"), kind: .bool,
                              defaultValue: .bool(defaults.disableEmbedPermissionCheck)),
            ],
            enableWarning: PluginConfirmation(title: text("warningTitle"), message: text("warningMessage"),
                                              confirmTitle: LocalizedString.string("plugins.alert.continue")),
            isBuiltIn: true)
    }

    private var settings: FakeNitroSettings { runtime.map(FakeNitroSettings.init(runtime:)) ?? FakeNitroSettings() }

    var capabilities: PluginCapabilities {
        let settings = settings
        var result: PluginCapabilities = []
        if settings.enableStreamQualityBypass { result.insert(.unlockStreamQuality) }
        if settings.enableEmojiBypass || settings.enableStickerBypass { result.insert(.pickAnyEmoji) }
        return result
    }

    func start(runtime: PluginRuntime) { self.runtime = runtime }
    func stop() { runtime = nil }

    func allowsPicking(_ emoji: CustomEmoji) -> Bool { settings.enableEmojiBypass }
    func allowsPicking(_ sticker: Sticker) -> Bool { settings.enableStickerBypass }

    private func embedConfirmation() -> PluginConfirmation {
        PluginConfirmation(title: LocalizedString.string("plugins.fakeNitro.embedTitle"),
                           message: LocalizedString.string("plugins.fakeNitro.embedMessage"),
                           confirmTitle: LocalizedString.string("plugins.fakeNitro.sendAnyway"),
                           suppressionSetting: "disableEmbedPermissionCheck")
    }

    func willSend(_ message: inout OutgoingMessage, in channel: PluginChannelContext) async -> PluginHookOutcome {
        let settings = settings
        var bypassed = false
        if settings.enableStickerBypass, let id = message.stickerIDs.first, let known = channel.stickers[id], !FakeNitroRules.canUse(known, in: channel) {
            switch known.sticker.format {
            case .apng:
                guard channel.permissions.contains(.attachFiles) else {
                    return .cancel(reason: LocalizedString.string("plugins.fakeNitro.noAttachPermission"))
                }
                guard message.attachments.count < 10 else {
                    return .cancel(reason: LocalizedString.string("plugins.fakeNitro.tooManyAttachments"))
                }
                do {
                    let gif = try await convertAnimatedSticker(known.sticker, settings.stickerSize)
                    message.attachments.append(MessageUpload(filename: "\(id).gif", data: gif))
                } catch {
                    return .cancel(reason: LocalizedString.string("plugins.fakeNitro.conversionFailed"))
                }
                message.stickerIDs = []
            case .lottie:
                // Lottie stickers only exist in the standard packs, which are free to send.
                break
            default:
                let text = message.content as NSString
                message.content += FakeNitroRules.boundary(text, at: text.length - 1)
                    + FakeNitroRules.link(FakeNitroRules.stickerURL(known.sticker, size: settings.stickerSize),
                                          name: known.sticker.name, settings: settings)
                message.stickerIDs = []
                bypassed = true
            }
        }
        if settings.enableEmojiBypass, FakeNitroRules.rewriteEmoji(&message.content, in: channel, settings: settings) {
            bypassed = true
        }
        return outcome(bypassed: bypassed, channel: channel, settings: settings)
    }

    func willEdit(_ content: inout String, in channel: PluginChannelContext) async -> PluginHookOutcome {
        let settings = settings
        guard settings.enableEmojiBypass else { return .proceed }
        let bypassed = FakeNitroRules.rewriteEmoji(&content, in: channel, settings: settings)
        return outcome(bypassed: bypassed, channel: channel, settings: settings)
    }

    private func outcome(bypassed: Bool, channel: PluginChannelContext, settings: FakeNitroSettings) -> PluginHookOutcome {
        if bypassed, !settings.disableEmbedPermissionCheck, !channel.permissions.contains(.embedLinks) {
            return .confirm(embedConfirmation())
        }
        return .proceed
    }

    func transformForDisplay(_ message: inout Message, known: PluginKnownMedia) -> Bool {
        FakeNitroRules.transformForDisplay(&message, known: known, settings: settings)
    }
}
