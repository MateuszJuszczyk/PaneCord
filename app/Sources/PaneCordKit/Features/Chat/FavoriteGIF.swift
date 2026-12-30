import Foundation

struct FavoriteGIF: Identifiable, Hashable, Sendable {
    let link: String
    let name: String
    let host: String
    var source: URL?
    var width: UInt32 = 0
    var height: UInt32 = 0
    var id: String { link }

    /// The bridge has validated both URLs. A video or Discord attachment stays sendable
    /// even when the preview loader cannot display its source.
    init?(accountLink link: String, source: String, width: UInt32, height: UInt32) {
        guard let url = URL(string: link), let host = url.host, let source = URL(string: source) else { return nil }
        self.link = link
        self.host = host
        self.name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
        self.source = source
        self.width = width
        self.height = height
    }

    /// Only offer a chat shortcut for a standalone provider link. Signed attachment
    /// URLs expire, and extracting links from Markdown would expose hidden spoilers.
    init?(messageContent: String, embeds: [Embed] = []) {
        self.init(link: messageContent)
        guard let url = URL(string: link), url.port == nil || url.port == 443,
              Self.pageRoots[host] != nil || GIFSearchPreviewLoader.allowed(url) else { return nil }
        if let embed = embeds.first(where: { $0.url?.absoluteString == link }) {
            takeSource(from: [embed.video, embed.image, embed.thumbnail])
        }
    }

    /// A GIF a message shows: `page` is what Discord knows it by, and the first of the media that
    /// can be shown again is its preview. Nil when neither the account nor this Mac could keep it.
    init?(page: URL?, name: String? = nil, media: [EmbedMedia?]) {
        guard let page = page.map(Self.lasting), page.scheme?.lowercased() == "https", page.user == nil, page.password == nil,
              page.port == nil, page.fragment == nil, let host = page.host?.lowercased(), host.contains("."),
              page.absoluteString.utf8.count <= 2000 else { return nil }
        link = page.absoluteString
        self.host = host
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = String((name.isEmpty ? page.deletingPathExtension().lastPathComponent : name).prefix(80))
        takeSource(from: media)
        guard source != nil || fitsThisMac else { return nil }
    }

    init?(shownBy embed: Embed) {
        let picture = embed.image ?? embed.thumbnail
        guard embed.isGIF || picture?.isAnimated == true else { return nil }
        self.init(page: embed.url ?? picture?.url, name: embed.title, media: [embed.video, embed.image, embed.thumbnail])
    }

    init?(_ media: EmbedMedia) {
        guard media.isAnimated else { return nil }
        self.init(page: media.url, media: [media])
    }

    init?(_ attachment: Attachment) {
        guard attachment.isAnimated, attachment.isImage else { return nil }
        self.init(page: attachment.url, name: (attachment.filename as NSString).deletingPathExtension,
                  media: [EmbedMedia(url: attachment.url, proxyURL: attachment.proxyURL, width: attachment.width, height: attachment.height)])
    }

    /// The list on this Mac keeps only the link and the name, and reads each again with stricter rules.
    var fitsThisMac: Bool { FavoriteGIF(link: link) != nil }

    private mutating func takeSource(from media: [EmbedMedia?]) {
        for media in media.compactMap(\.self) {
            guard let url = [media.url, media.proxyURL].compactMap(\.self).first(where: GIFSearchPreviewLoader.favoriteSource) else { continue }
            source = url
            width = UInt32(exactly: media.width ?? 0) ?? 0
            height = UInt32(exactly: media.height ?? 0) ?? 0
            return
        }
    }

    /// The link of a file on Discord without its signature, which is only valid for a day. Discord
    /// signs such a link again wherever it is shown.
    private static func lasting(_ url: URL) -> URL {
        guard MediaPipeline.isAttachment(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.query = nil
        return parts.url ?? url
    }

    /// The same for every link to one file: Discord serves it from two hosts, with a new signature each time.
    var file: String {
        guard let url = URL(string: link), MediaPipeline.isAttachment(url) else { return link }
        return url.path
    }

    private static let pageRoots = [
        "tenor.com": "view", "www.tenor.com": "view", "klipy.com": "gifs", "www.klipy.com": "gifs",
        "giphy.com": "gifs", "www.giphy.com": "gifs",
    ]

    /// Whether the link is a GIF's own page at a provider, with or without a language in its path.
    static func isProviderPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), let root = pageRoots[host],
              let index = url.pathComponents.firstIndex(of: root) else { return false }
        return index <= 2 && url.pathComponents.count == index + 2
    }

    init?(link: String, name: String = "") {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.utf8.count <= ComposerInput.limit,
              let url = URL(string: link, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let path = url.pathComponents
        let providerPage = path.count == 3 && Self.pageRoots[host] == path[1]
        let format = url.pathExtension.lowercased()
        let isMediaFile = format == "gif" || (format == "webp" && GIFSearchPreviewLoader.klipyMediaHosts.contains(host))
        guard isMediaFile || providerPage else { return nil }

        self.link = link
        self.host = host
        self.source = GIFSearchPreviewLoader.favoriteSource(url) ? url : nil
        let filename = (isMediaFile ? url.deletingPathExtension() : url).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = filename.isEmpty ? host : filename
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = String((name.isEmpty ? fallbackName : name).prefix(80))
    }
}

/// Local favorites are stored per Discord account and contain only link and name metadata.
struct FavoriteGIFLibrary: RawRepresentable {
    private struct Entry: Codable {
        let link: String
        let name: String
    }

    static let limit = 100
    private(set) var favorites: [FavoriteGIF] = []

    static func storageKey(for account: Snowflake) -> String { "PaneCordFavoriteGIFs.\(account)" }

    init() {}

    init?(rawValue: String) {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: Data(rawValue.utf8)) else { return nil }
        var seen = Set<String>()
        for entry in entries {
            guard let favorite = FavoriteGIF(link: entry.link, name: entry.name), seen.insert(favorite.id).inserted else { continue }
            favorites.append(favorite)
            if favorites.count == Self.limit { break }
        }
    }

    var rawValue: String {
        let entries = favorites.map { Entry(link: $0.link, name: $0.name) }
        guard let data = try? JSONEncoder().encode(entries) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    func matching(_ query: String) -> [FavoriteGIF] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return favorites }
        return favorites.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.link.localizedCaseInsensitiveContains(query) }
    }

    mutating func save(_ favorite: FavoriteGIF) -> Bool {
        if let index = favorites.firstIndex(where: { $0.id == favorite.id }) {
            favorites.remove(at: index)
        } else if favorites.count == Self.limit {
            return false
        }
        favorites.insert(favorite, at: 0)
        return true
    }

    mutating func remove(_ favorite: FavoriteGIF) {
        favorites.removeAll { $0.id == favorite.id }
    }
}

extension AppModel {
    /// Send the link as a normal chat message so optimistic delivery, embeds, and retry use the timeline.
    func sendFavoriteGIF(_ favorite: FavoriteGIF, channel: Snowflake, account: Snowflake, replyTo: Snowflake?,
                         onEnqueued: (() -> Void)? = nil) async -> Bool {
        guard let author = currentUser, author.id == account, selectedChannelID == channel,
              !isMessageRequest(channel), slowmodeRemaining(for: channel) == 0 else { return false }
        if let selectedChannel, needsAgeConfirmation(selectedChannel) { return false }
        let sent = await timeline(for: channel).send(favorite.link, author: author, replyTo: replyTo, onEnqueued: onEnqueued)
        if sent, currentUser?.id == account { noteSent(to: channel) }
        return sent
    }
}

extension Embed {
    /// A GIF, which is shown playing instead of as a link card. Discord marks one as `gifv`, and
    /// may add a title and the provider's name. A provider's page sent as another kind counts too.
    var isGIF: Bool {
        guard (video ?? image ?? thumbnail) != nil else { return false }
        return kind == "gifv" || (url.map(FavoriteGIF.isProviderPage) == true && description == nil && fields.isEmpty)
    }

    /// Whether a message is only the link of its GIF, so the GIF alone is shown.
    static func isOnlyGIF(content: String, embeds: [Embed]) -> Bool {
        guard embeds.count == 1, embeds[0].isGIF, let url = embeds[0].url else { return false }
        return content.trimmingCharacters(in: .whitespacesAndNewlines) == url.absoluteString
    }
}
