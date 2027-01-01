import AppKit
import SwiftUI

/// Size limits (points), following the official client.
enum MediaMetrics {
    static let attachmentMax = CGSize(width: 550, height: 350)
    static let embedImageMax = CGSize(width: 400, height: 300)
    static let embedWidth: CGFloat = 520
    static let thumbnail: CGFloat = 80
    static let sticker: CGFloat = 160
    static let radius: CGFloat = 8
}

// MARK: - Attachments

struct AttachmentsView: View {
    var attachments: [Attachment]
    /// Draw image and video attachments inline. Other attachments keep their own cards.
    var showsInlineMedia = true
    /// Let animated images play; when false the first frame is drawn.
    var playsGIFs = true

    var body: some View {
        let visual = showsInlineMedia ? attachments.filter { $0.kind == .image || $0.kind == .video } : []
        let others = showsInlineMedia ? attachments.filter { $0.kind != .image && $0.kind != .video } : attachments
        VStack(alignment: .leading, spacing: 6) {
            if visual.count == 1, let only = visual.first {
                VisualAttachment(attachment: only, grid: false, playsGIFs: playsGIFs)
            } else if visual.count > 1 {
                MediaGridLayout(maxWidth: MediaMetrics.attachmentMax.width) {
                    ForEach(visual) { VisualAttachment(attachment: $0, grid: true, playsGIFs: playsGIFs, siblings: visual) }
                }
            }
            ForEach(others) { attachment in
                SpoilerCover(isSpoiler: attachment.isSpoiler, cornerRadius: MediaMetrics.radius, identity: attachment) {
                    switch attachment.kind {
                    case .voice:
                        VoiceMessageView(attachment: attachment)
                            .attachmentMenu(attachment.url ?? attachment.proxyURL, filename: attachment.filename, isImage: false)
                    default: FileCard(attachment: attachment)
                    }
                }
                .id(attachment)
            }
        }
    }
}

private struct VisualAttachment: View {
    var attachment: Attachment
    var grid: Bool
    var playsGIFs = true
    /// The attachments shown together with this one, which the viewer can step to.
    var siblings: [Attachment] = []

    /// An animated attachment is only requested as animated when the account allows it;
    /// otherwise the pipeline hands back the first frame.
    private var animates: Bool { attachment.isAnimated && playsGIFs }

    private var natural: CGSize { CGSize(width: attachment.width ?? 400, height: attachment.height ?? 300) }
    private var source: URL? { attachment.proxyURL ?? attachment.url }

    var body: some View {
        SpoilerCover(isSpoiler: attachment.isSpoiler, cornerRadius: MediaMetrics.radius, identity: attachment) {
            if attachment.kind == .video {
                VideoBox(poster: posterRequest, video: attachment.url ?? attachment.proxyURL, natural: natural,
                         maxSize: grid ? CGSize(width: 10_000, height: 10_000) : MediaMetrics.attachmentMax)
                    .attachmentMenu(attachment.url ?? attachment.proxyURL, filename: attachment.filename, isImage: false)
            } else if grid {
                imageButton
            } else {
                AspectFitLayout(natural: natural, maxSize: MediaMetrics.attachmentMax) {
                    imageButton
                }
            }
        }
        .id(attachment)
    }

    private var imageButton: some View {
        Button(action: openViewer) {
            RemoteImage(request: request, cornerRadius: MediaMetrics.radius, playsOnce: true)
                .accessibilityHidden(true)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handPointer(source != nil)
        .disabled(source == nil)
        .attachmentMenu(attachment.url ?? source, filename: attachment.filename, isImage: true)
        .gifStar(FavoriteGIF(attachment))
        .help(attachment.altText ?? attachment.filename)
        .accessibilityLabel(LocalizedString.string("chat.attachment.openImage", attachment.altText ?? attachment.filename))
    }

    /// Box the image is requested for: the fitted size (or tile) at screen scale.
    private var pixelBox: CGSize {
        let box = grid ? CGSize(width: 275, height: 275) : AspectFitLayout.fit(natural, in: MediaMetrics.attachmentMax)
        return CGSize(width: box.width * mediaScale, height: box.height * mediaScale)
    }
    private var request: MediaRequest? {
        guard let source else { return nil }
        let target: CGSize
        if grid {
            // Aspect-fill a square tile: the shorter side must cover it.
            let side = 275 * mediaScale
            let scale = min(1, side / max(1, min(natural.width, natural.height)))
            target = CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        } else {
            target = pixelBox
        }
        let url = MediaPipeline.resized(source, width: Int(target.width), height: Int(target.height), animated: animates)
        return MediaRequest(url: url, maxPixel: Int(max(target.width, target.height)), animated: animates)
    }
    private var posterRequest: MediaRequest? {
        guard let source = attachment.proxyURL ?? attachment.url else { return nil }
        let box = pixelBox
        let url = source.scheme == MediaPipeline.mockScheme ? source : MediaPipeline.resized(source, width: Int(box.width), height: Int(box.height), format: "webp")
        return MediaRequest(url: url, maxPixel: Int(max(box.width, box.height)), animated: false)
    }
    private func openViewer() {
        let opened = AttachmentGallery.images(opening: attachment, among: siblings)
        MediaViewer.shared.show(ViewerGallery(opened.compactMap(AttachmentGallery.item), index: opened.firstIndex(of: attachment) ?? 0))
    }
}

/// What the image viewer shows for a message's attachments.
@MainActor
enum AttachmentGallery {
    /// The images the viewer steps through. One still hidden behind its spoiler cover is left out,
    /// so stepping never reveals it; the opened image is always there.
    static func images(opening opened: Attachment, among siblings: [Attachment]) -> [Attachment] {
        let images = siblings.filter {
            $0.kind == .image && ($0.proxyURL ?? $0.url) != nil && ($0 == opened || !$0.isSpoiler)
        }
        return images.contains(opened) ? images : [opened]
    }

    static func item(_ attachment: Attachment) -> ViewerItem? {
        guard let source = attachment.proxyURL ?? attachment.url else { return nil }
        let natural = CGSize(width: attachment.width ?? 400, height: attachment.height ?? 300)
        let screen = (NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900))
        let box = AspectFitLayout.fit(natural, in: CGSize(width: screen.width * 0.8 * mediaScale, height: screen.height * 0.8 * mediaScale), minSide: 1)
        let url = MediaPipeline.resized(source, width: Int(box.width), height: Int(box.height), animated: attachment.isAnimated)
        return ViewerItem(request: MediaRequest(url: url, maxPixel: Int(max(box.width, box.height)), animated: attachment.isAnimated),
                          original: attachment.url, natural: natural, title: attachment.filename)
    }
}

/// Poll expiry timestamps, parsed by formatters built once rather than per render.
enum PollExpiry {
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static func date(from string: String) -> Date? {
        plain.date(from: string) ?? fractional.date(from: string)
    }
}

struct FileCard: View {
    var attachment: Attachment

    private var downloadURL: URL? { attachment.url ?? attachment.proxyURL }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.filename).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(attachment.size.localizedFileSize)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            DownloadButton(url: downloadURL, filename: attachment.filename) {
                guard let url = downloadURL else { return }
                if MediaPipeline.allowed(url) {
                    AttachmentActions.save(url, filename: attachment.filename, owner: MediaPipeline.shared.sessionID)
                } else {
                    ExternalURLRouter.shared.open(url)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
        .frame(maxWidth: 432, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MediaMetrics.radius, style: .continuous).fill(.primary.opacity(0.05)))
        .hairline(cornerRadius: MediaMetrics.radius)
        .attachmentMenu(downloadURL, filename: attachment.filename, isImage: false)
    }

    private var symbol: String {
        let type = attachment.contentType ?? ""
        let ext = (attachment.filename as NSString).pathExtension.lowercased()
        if attachment.kind == .image { return "photo" }
        if attachment.kind == .video { return "film" }
        if type.hasPrefix("audio/") { return "waveform" }
        if type == "application/pdf" || ext == "pdf" { return "doc.richtext" }
        if ["zip", "gz", "tar", "7z", "rar"].contains(ext) { return "doc.zipper" }
        if type.hasPrefix("text/") || ["txt", "md", "json", "swift", "rs", "log"].contains(ext) { return "doc.text" }
        return "doc"
    }
}

// MARK: - Stickers & reactions

struct StickersView: View {
    var stickers: [Sticker]
    var animatesEmoji = true
    @State private var detail: Sticker?
    var body: some View {
        HStack(spacing: 8) {
            ForEach(stickers) { sticker in
                Group {
                    if let url = sticker.url {
                        RemoteImage(request: MediaRequest(url: url, maxPixel: Int(MediaMetrics.sticker * mediaScale), animated: sticker.format != .png && animatesEmoji),
                                    fill: false, placeholder: .clear)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "seal").font(.system(size: 34, weight: .light))
                            Text(sticker.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))
                    }
                }
                .frame(width: MediaMetrics.sticker, height: MediaMetrics.sticker)
                .help(sticker.pluginNote.map { "\(sticker.name) — \($0)" } ?? sticker.name)
                .accessibilityLabel(LocalizedString.string("chat.attachment.sticker", sticker.name))
                .accessibilityAction { detail = sticker }
                .contentShape(Rectangle())
                .onTapGesture { detail = sticker }
                .handPointer()
                .accessibilityAddTraits(.isButton)
                .popover(isPresented: Binding(get: { detail?.id == sticker.id },
                                              set: { if !$0, detail?.id == sticker.id { detail = nil } })) {
                    StickerDetailsCard(sticker: sticker, animates: animatesEmoji)
                }
            }
        }
    }
}

struct ReactionsRow: View {
    var reactions: [Reaction]
    var accent: Color
    var onToggle: ((Reaction) -> Void)? = nil
    /// Adds or removes the account's super reaction on a pill. Nil hides the menu entry.
    var onToggleBurst: ((Reaction) -> Void)? = nil
    var isPending: (Reaction) -> Bool = { _ in false }
    /// One page of the users behind a reaction, read from `after`. Nil hides the "Who
    /// reacted" entry.
    var users: ((Reaction, Snowflake?) async -> [User])? = nil
    /// The signed-in member, so the popover can mark their own row.
    var me: Snowflake? = nil
    @State private var listing: Reaction?
    @State private var emojiDetail: CustomEmoji?
    @State private var listed: [User] = []
    @State private var hasMore = false
    @State private var loadingMore = false
    @State private var listingFailed = false
    var body: some View {
        WrapLayout(spacing: 4, lineSpacing: 4) {
            ForEach(reactions, id: \.key) { reaction in
                Button { onToggle?(reaction) } label: { HStack(spacing: 5) {
                    if let custom = reaction.custom, let url = custom.url {
                        RemoteImage(request: MediaRequest(url: url, maxPixel: 96, animated: custom.animated), fill: false, placeholder: .clear)
                            .frame(width: 18, height: 18)
                    } else {
                        EmojiGlyph(emoji: reaction.emoji, size: 18)
                    }
                    if isPending(reaction) { ProgressView().controlSize(.mini).frame(width: 14, height: 14) }
                    if reaction.burstCount > 0 {
                        Image(systemName: "sparkles").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(reaction.meBurst ? accent : .secondary)
                    }
                    Text("\(reaction.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(mine(reaction) ? accent : .secondary)
                }
                .padding(.leading, 5).padding(.trailing, 10)
                .frame(height: 26)
                .background(Capsule().fill(mine(reaction) ? accent.opacity(0.16) : Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(mine(reaction) ? accent.opacity(0.7) : .clear, lineWidth: 1))
                .help(reaction.custom.map { ":\($0.name):" } ?? reaction.emoji)
                .accessibilityLabel(LocalizedString.string(mine(reaction) ? "chat.reaction.labelMine" : "chat.reaction.label",
                                                           reaction.custom?.name ?? reaction.emoji, reaction.count))
                }
                .buttonStyle(.plain)
                .handPointer(onToggle != nil && !isPending(reaction))
                .disabled(onToggle == nil || isPending(reaction))
                .accessibilityAddTraits(reaction.me ? .isSelected : [])
                .accessibilityActions {
                    if users != nil {
                        Button(LocalizedString.string("chat.reaction.whoReacted")) { load(reaction) }
                    }
                }
                .contextMenu {
                    if let custom = reaction.custom {
                        Button(LocalizedString.string("chat.reaction.emojiDetails"), systemImage: "info.circle") { emojiDetail = custom }
                    }
                    if let onToggleBurst {
                        Button(LocalizedString.string(reaction.meBurst ? "chat.reaction.removeSuper" : "chat.reaction.addSuper"),
                               systemImage: "sparkles") { onToggleBurst(reaction) }
                            .disabled(isPending(reaction))
                    }
                    if users != nil {
                        Button(LocalizedString.string("chat.reaction.whoReacted")) { load(reaction) }
                    }
                }
                .popover(isPresented: Binding(get: { emojiDetail != nil && emojiDetail?.id == reaction.custom?.id },
                                              set: { if !$0 { emojiDetail = nil } })) {
                    if let custom = reaction.custom { EmojiDetailsCard(emoji: custom) }
                }
                .popover(isPresented: Binding(get: { listing?.key == reaction.key },
                                              set: { if !$0, listing?.key == reaction.key { listing = nil } })) {
                    ReactionUsersList(reaction: reaction, users: listed, failed: listingFailed,
                                      hasMore: hasMore, loadingMore: loadingMore, me: me,
                                      onLoadMore: { loadMore(reaction) })
                }
            }
        }
        .padding(.top, 2)
    }

    /// A normal or a super reaction of the account's own lights the pill.
    private func mine(_ reaction: Reaction) -> Bool { reaction.me || reaction.meBurst }

    private func load(_ reaction: Reaction) {
        guard let users else { return }
        listing = reaction
        listed = []
        hasMore = false
        loadingMore = false
        listingFailed = false
        Task {
            let result = await users(reaction, nil)
            guard listing?.key == reaction.key else { return }
            let page = ReactionUserPage.page(result)
            listed = page.users
            hasMore = page.hasMore
            listingFailed = result.isEmpty
        }
    }

    /// Reads the next page from the last user already shown, so the popover can walk a
    /// reaction with more than one page of people.
    private func loadMore(_ reaction: Reaction) {
        guard let users, let after = listed.last?.id, !loadingMore else { return }
        loadingMore = true
        Task {
            let result = await users(reaction, after)
            guard listing?.key == reaction.key else { return }
            let page = ReactionUserPage.page(result)
            listed = ReactionUserPage.append(page, to: listed)
            hasMore = page.hasMore
            loadingMore = false
        }
    }
}

/// The people behind one reaction, as a popover anchored to its pill.
private struct ReactionUsersList: View {
    var reaction: Reaction
    var users: [User]
    var failed: Bool
    var hasMore: Bool
    var loadingMore: Bool
    var me: Snowflake?
    var onLoadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(reaction.custom.map { ":\($0.name):" } ?? reaction.emoji)
                .font(.system(size: 13, weight: .semibold))
            Divider()
            if users.isEmpty {
                Text(LocalizedString.string(failed ? "chat.reaction.whoFailed" : "chat.reaction.whoLoading"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SheetScrollView(margin: 12) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(users) { user in
                            HStack(spacing: 6) {
                                Text(user.displayName)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                if user.id == me {
                                    Text(LocalizedString.string("chat.reaction.you"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                if user.isBot {
                                    Image(systemName: "gearshape.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .help(LocalizedString.string("chat.reaction.botHelp"))
                                }
                            }
                        }
                        if hasMore {
                            Button(loadingMore
                                   ? LocalizedString.string("chat.reaction.loadingMore")
                                   : LocalizedString.string("chat.reaction.loadMore")) { onLoadMore() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .disabled(loadingMore)
                                .padding(.top, 2)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(12)
        .frame(width: 220)
    }
}

// MARK: - Embeds

struct EmbedsView: View {
    var embeds: [Embed]
    var playsGIFs = true
    var sourceContent: String = ""
    var mentions: [MentionRef]
    var emoji: [CustomEmoji]
    var accent: AccentChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(embeds.enumerated()), id: \.offset) { _, embed in
                SpoilerCover(isSpoiler: SpoilerParser.concealsPreviews(sourceContent), cornerRadius: MediaMetrics.radius, identity: embed) {
                    EmbedCard(embed: embed, playsGIFs: playsGIFs, mentions: mentions, emoji: emoji, accent: accent)
                }.id(embed)
            }
        }
    }
}

private struct EmbedCard: View {
    @Environment(\.openDiscordLink) private var openDiscordLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gifFailed = false
    var embed: Embed
    var playsGIFs: Bool
    var mentions: [MentionRef]
    var emoji: [CustomEmoji]
    var accent: AccentChoice

    private var isBareMedia: Bool {
        embed.kind == "image" && embed.title == nil && embed.description == nil && embed.fields.isEmpty && embed.authorName == nil
    }

    var body: some View {
        if embed.isGIF { gif } else if isBareMedia, let media = embed.image ?? embed.thumbnail {
            // An image embed without text shows only the media.
            mediaImage(media, max: MediaMetrics.embedImageMax)
        } else { card }
    }

    /// Only the GIF, which plays once and then under the pointer. Its video when it has one that loads, or else its animated picture.
    private var gif: some View {
        let still = embed.thumbnail ?? embed.image
        let natural = CGSize(width: embed.video?.width ?? still?.width ?? 400, height: embed.video?.height ?? still?.height ?? 300)
        let box = AspectFitLayout.fit(natural, in: MediaMetrics.embedImageMax)
        let video = gifFailed ? nil : embed.video?.loadURL
        let moves = playsGIFs && !reduceMotion
        return AspectFitLayout(natural: natural, maxSize: MediaMetrics.embedImageMax) {
            ZStack {
                RemoteImage(request: request(still, box: box, animated: video == nil && moves), cornerRadius: MediaMetrics.radius, playsOnce: true)
                if let video {
                    if !moves {
                        VideoBox(poster: request(still, box: box), video: video, natural: natural, maxSize: MediaMetrics.embedImageMax)
                    } else {
                        LoopingVideo(url: video, cornerRadius: MediaMetrics.radius, waitsForSight: true) { gifFailed = true }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                Text(LocalizedString.string("chat.embed.gif")).font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.5))).padding(6)
            }
            .gifStar(FavoriteGIF(shownBy: embed))
        }
        .help(embed.title ?? "")
        .accessibilityLabel([LocalizedString.string("chat.embed.gif"), embed.title].compactMap(\.self).joined(separator: ", "))
    }

    private var card: some View {
        HStack(spacing: 0) {
            Rectangle().fill(embed.color.map { Color(rgb: $0) } ?? Color.primary.opacity(0.2)).frame(width: 4)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) { textContent }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if showsSideThumbnail, let thumbnail = embed.thumbnail {
                        RemoteImage(request: request(thumbnail, box: CGSize(width: MediaMetrics.thumbnail, height: MediaMetrics.thumbnail),
                                                     animated: plays(thumbnail)), cornerRadius: 6, playsOnce: true)
                            .frame(width: MediaMetrics.thumbnail, height: MediaMetrics.thumbnail)
                    }
                }
                largeMedia
                footer
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: MediaMetrics.embedWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: MediaMetrics.radius, style: .continuous))
        .hairline(cornerRadius: MediaMetrics.radius)
    }

    private var isVideo: Bool { embed.kind == "video" || (embed.video != nil && embed.kind != "gifv") }
    private var showsSideThumbnail: Bool { embed.image == nil && !isVideo && embed.thumbnail != nil && embed.kind != "image" }

    @ViewBuilder private var textContent: some View {
        if let provider = embed.providerName {
            Text(provider).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        if let author = embed.authorName {
            HStack(spacing: 6) {
                if let icon = embed.authorIconURL {
                    RemoteImage(request: MediaRequest(url: icon, maxPixel: 48, animated: false)).frame(width: 20, height: 20).clipShape(Circle())
                }
                link(author, embed.authorURL, font: .system(size: 13, weight: .semibold), color: .primary)
            }
        }
        if let title = embed.title {
            link(title, embed.url, font: .system(size: 14.5, weight: .semibold), color: embed.url == nil ? .primary : accent.color)
        }
        if let description = embed.description {
            MarkdownBlocks(blocks: MessageContentRenderer.blocks(description, mentions: mentions, emoji: emoji, accent: accent), size: 13.5)
        }
        if !embed.fields.isEmpty { fields }
    }

    private func link(_ text: String, _ url: URL?, font: Font, color: Color) -> some View {
        Group {
            if let url { Button { ExternalURLRouter.shared.open(url, labels: [text], inApp: openDiscordLink) } label: { Text(text).multilineTextAlignment(.leading) }
                .buttonStyle(.plain).foregroundStyle(color).handPointer() }
            else { Text(text).foregroundStyle(color) }
        }
        .font(font)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(fieldRows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, field in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(field.name).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            MarkdownBlocks(blocks: MessageContentRenderer.blocks(field.value, mentions: mentions, emoji: emoji, accent: accent), size: 13)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
    /// Inline fields share rows of up to three; others take a full row.
    private var fieldRows: [[EmbedField]] {
        var rows: [[EmbedField]] = []
        for field in embed.fields {
            if field.inline, let last = rows.last, last.count < 3, last.allSatisfy(\.inline) { rows[rows.count - 1].append(field) }
            else { rows.append([field]) }
        }
        return rows
    }

    @ViewBuilder private var largeMedia: some View {
        if let audio = embed.audio {
            EmbedAudioPlayer(source: VoiceAttachmentPlayback.Source(embedAudio: audio))
        } else if isVideo, let thumbnail = embed.thumbnail ?? embed.image {
            let natural = CGSize(width: thumbnail.width ?? 16, height: thumbnail.height ?? 9)
            let box = AspectFitLayout.fit(natural, in: MediaMetrics.embedImageMax)
            let external = embed.url.map { !MediaPipeline.allowed($0) && $0.scheme != MediaPipeline.mockScheme } ?? false
            let direct = external ? nil : embed.video?.proxyURL.flatMap { MediaPipeline.allowed($0) ? $0 : nil }
            VideoBox(poster: request(thumbnail, box: box), video: direct, natural: natural,
                     maxSize: MediaMetrics.embedImageMax, openExternally: direct == nil ? embed.url : nil)
                .attachmentMenu(direct, filename: direct?.lastPathComponent ?? "video", isImage: false)
        } else if embed.images.count > 1 {
            MediaGridLayout(maxWidth: MediaMetrics.embedWidth - 28) {
                ForEach(Array(embed.images.enumerated()), id: \.offset) { index, media in
                    imageButton(media, box: CGSize(width: 250, height: 250), cornerRadius: 6, index: index)
                }
            }
        } else if let image = embed.image {
            mediaImage(image, max: CGSize(width: MediaMetrics.embedWidth - 28, height: MediaMetrics.embedImageMax.height))
        }
    }

    @ViewBuilder private var footer: some View {
        if embed.footerText != nil || embed.timestamp != nil {
            HStack(spacing: 6) {
                if let icon = embed.footerIconURL {
                    RemoteImage(request: MediaRequest(url: icon, maxPixel: 40, animated: false)).frame(width: 18, height: 18).clipShape(Circle())
                }
                Text([embed.footerText, embed.timestamp?.localized(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " • "))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func mediaImage(_ media: EmbedMedia, max: CGSize) -> some View {
        let natural = CGSize(width: media.width ?? 400, height: media.height ?? 300)
        return AspectFitLayout(natural: natural, maxSize: max) {
            imageButton(media, box: AspectFitLayout.fit(natural, in: max), cornerRadius: MediaMetrics.radius)
        }
    }

    /// `index` is the image's place among the embed's own images, when it shows several.
    private func imageButton(_ media: EmbedMedia, box: CGSize, cornerRadius: CGFloat, index: Int? = nil) -> some View {
        Button { open(media, index: index) } label: {
            RemoteImage(request: request(media, box: box, animated: plays(media)), cornerRadius: cornerRadius, playsOnce: true)
                .accessibilityHidden(true)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handPointer(media.loadURL != nil)
        .disabled(media.loadURL == nil)
        .attachmentMenu(media.url ?? media.loadURL, filename: (media.url ?? media.loadURL)?.lastPathComponent ?? "image", isImage: true)
        .gifStar(isBareMedia ? FavoriteGIF(shownBy: embed) : FavoriteGIF(media))
        .accessibilityLabel(LocalizedString.string("chat.attachment.openImage", embed.title ?? media.loadURL?.lastPathComponent ?? LocalizedString.string("chat.attachment.imageFallback")))
    }

    private func plays(_ media: EmbedMedia) -> Bool { media.isAnimated && playsGIFs && !reduceMotion }

    private func request(_ media: EmbedMedia?, box: CGSize, animated: Bool = false) -> MediaRequest? {
        guard let source = media?.loadURL else { return nil }
        let w = Int(box.width * mediaScale), h = Int(box.height * mediaScale)
        return MediaRequest(url: MediaPipeline.resized(source, width: w, height: h, animated: animated), maxPixel: max(w, h), animated: animated)
    }
    private func open(_ media: EmbedMedia, index: Int?) {
        guard let index else {
            if let item = viewerItem(media) { MediaViewer.shared.show(item) }
            return
        }
        let items = embed.images.map(viewerItem)
        MediaViewer.shared.show(ViewerGallery(items.compactMap(\.self), index: items[..<index].compactMap(\.self).count))
    }
    private func viewerItem(_ media: EmbedMedia) -> ViewerItem? {
        guard let source = media.loadURL else { return nil }
        let natural = CGSize(width: media.width ?? 1200, height: media.height ?? 900)
        let box = AspectFitLayout.fit(natural, in: CGSize(width: 2400, height: 1600), minSide: 1)
        return ViewerItem(request: MediaRequest(url: MediaPipeline.resized(source, width: Int(box.width), height: Int(box.height), animated: media.isAnimated),
                                                maxPixel: Int(max(box.width, box.height)), animated: media.isAnimated),
                          original: media.url ?? embed.url, natural: natural, title: embed.title ?? source.lastPathComponent)
    }
}

// MARK: - Forwarded

struct ForwardedView: View {
    var forward: ForwardedMessage
    var mentions: [MentionRef]
    var emoji: [CustomEmoji]
    var accent: AccentChoice
    var display = MessageDisplayPreferences()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.22)).frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                Label(LocalizedString.string("chat.forward.label"), systemImage: "arrowshape.turn.up.right")
                    .font(.system(size: 12, weight: .medium).italic())
                    .foregroundStyle(.secondary)
                if !forward.content.isEmpty {
                    MarkdownBlocks(blocks: MessageContentRenderer.blocks(forward.content, mentions: mentions, emoji: emoji, accent: accent))
                }
                if let poll = forward.poll { PollView(poll: poll) }
                if !forward.attachments.isEmpty {
                    AttachmentsView(attachments: forward.attachments,
                                    showsInlineMedia: display.showsInlineMedia, playsGIFs: display.playsGIFs)
                }
                if !forward.stickers.isEmpty { StickersView(stickers: forward.stickers, animatesEmoji: display.animatesEmoji) }
                if !forward.embeds.isEmpty && display.showsEmbeds {
                    EmbedsView(embeds: forward.embeds, playsGIFs: display.playsGIFs, sourceContent: forward.content, mentions: mentions, emoji: emoji, accent: accent)
                }
                if let timestamp = forward.timestamp {
                    Text(timestamp.localized(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Components v2

struct ComponentsView: View {
    var message: Message
    var accent: AccentChoice
    var options: MessageSelectOptions
    /// Let animated images play; when false the first frame is drawn.
    var playsGIFs = true
    var send: (@MainActor (ComponentInteraction) async -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(children(of: nil), id: \.self) { node($0) }
        }
    }

    private func children(of parent: Int?) -> [Int] {
        message.components.indices.filter { message.components[$0].parent == parent && !message.components[$0].isAccessory }
    }
    private func accessory(of parent: Int) -> Int? {
        message.components.indices.first { message.components[$0].parent == parent && message.components[$0].isAccessory }
    }

    private struct ComponentIdentity: Hashable {
        var index: Int
        var components: [MessageComponent]
        var attachments: [Attachment]
    }

    private func node(_ index: Int) -> AnyView {
        let identity = ComponentIdentity(index: index, components: message.components, attachments: message.attachments)
        return AnyView(SpoilerCover(isSpoiler: message.components[index].spoiler, cornerRadius: MediaMetrics.radius, identity: identity) {
            uncoveredNode(index)
        }.id(message.components[index]))
    }

    private func uncoveredNode(_ index: Int) -> AnyView {
        let c = message.components[index]
        let mentions = MessageContentRenderer.mentionTable(message)
        switch c.kind {
        case 17: // container
            return AnyView(HStack(spacing: 0) {
                Rectangle().fill(c.accentColor.map { Color(rgb: $0) } ?? .clear).frame(width: c.accentColor == nil ? 0 : 4)
                VStack(alignment: .leading, spacing: 8) { ForEach(children(of: index), id: \.self) { node($0) } }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: MediaMetrics.embedWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: MediaMetrics.radius, style: .continuous))
            .hairline(cornerRadius: MediaMetrics.radius))
        case 10: // text display
            return AnyView(MarkdownBlocks(blocks: MessageContentRenderer.blocks(c.content ?? "", mentions: mentions, emoji: message.customEmoji, accent: accent)))
        case 9: // section
            return AnyView(HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) { ForEach(children(of: index), id: \.self) { node($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let accessory = accessory(of: index) { node(accessory) }
            })
        case 11: // thumbnail
            let media = c.media.first?.media
            return AnyView(SpoilerCover(isSpoiler: false, cornerRadius: 6, identity: c) {
                RemoteImage(request: media.flatMap { request($0, CGSize(width: MediaMetrics.thumbnail, height: MediaMetrics.thumbnail)) }, cornerRadius: 6, playsOnce: true)
            }
            .frame(width: MediaMetrics.thumbnail, height: MediaMetrics.thumbnail))
        case 12: // media gallery
            let items = c.media
            if items.count == 1, let item = items.first {
                let natural = CGSize(width: item.media.width ?? 400, height: item.media.height ?? 300)
                let box = AspectFitLayout.fit(natural, in: MediaMetrics.embedImageMax)
                return AnyView(AspectFitLayout(natural: natural, maxSize: MediaMetrics.embedImageMax) {
                    SpoilerCover(isSpoiler: item.spoiler, cornerRadius: MediaMetrics.radius, identity: item) {
                        RemoteImage(request: request(item.media, box), cornerRadius: MediaMetrics.radius, playsOnce: true)
                            .gifStar(FavoriteGIF(item.media))
                    }
                })
            }
            return AnyView(MediaGridLayout(maxWidth: MediaMetrics.embedWidth - 28) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    SpoilerCover(isSpoiler: item.spoiler, cornerRadius: 6, identity: item) {
                        RemoteImage(request: request(item.media, CGSize(width: 250, height: 250)), cornerRadius: 6, playsOnce: true)
                            .gifStar(FavoriteGIF(item.media))
                    }
                }
            })
        case 13: // file
            if let i = c.attachmentIndex, message.attachments.indices.contains(i) {
                let attachment = message.attachments[i]
                return AnyView(SpoilerCover(isSpoiler: attachment.isSpoiler, cornerRadius: MediaMetrics.radius, identity: attachment) {
                    FileCard(attachment: attachment)
                }.id(attachment))
            }
            return AnyView(EmptyView())
        case 14: // separator
            let gap: CGFloat = c.spacing >= 2 ? 16 : 6
            return AnyView(Group {
                if c.divider { Divider().padding(.vertical, gap / 2) } else { Color.clear.frame(height: gap) }
            })
        case 1: // action row
            return AnyView(HStack(spacing: 8) { ForEach(children(of: index), id: \.self) { node($0) } })
        case 2, 3, 5, 6, 7, 8:
            guard let control = MessageComponents.control(c) else { return AnyView(EmptyView()) }
            let row = MessageActionRow(id: index, controls: [control])
            return AnyView(MessageComponentsView(components: MessageComponents(rows: [row]), message: message,
                                                 options: options, send: send).fixedSize(horizontal: true, vertical: false))
        default:
            return AnyView(EmptyView())
        }
    }
    private func request(_ media: EmbedMedia, _ box: CGSize) -> MediaRequest? {
        media.loadURL.map {
            let w = Int(box.width * mediaScale), h = Int(box.height * mediaScale), moves = media.isAnimated && playsGIFs && !reduceMotion
            return MediaRequest(url: MediaPipeline.resized($0, width: w, height: h, animated: moves), maxPixel: max(w, h), animated: moves)
        }
    }
}

struct PollView: View {
    let poll: Poll
    var canEnd = false
    var vote: (@MainActor ([UInt64]) async throws -> Void)? = nil
    var end: (@MainActor () async throws -> Void)? = nil
    @State private var selected: Set<UInt64> = []
    @State private var initialized = false
    @State private var pending = false
    @State private var error: String?
    private var ended: Bool {
        if poll.results?.isFinalized == true { return true }
        guard let expiry = poll.expiry else { return false }
        return PollExpiry.date(from: expiry).map { $0 <= Date() } == true
    }
    /// The end of the poll as a date in the reader's own format; Discord sends an ISO 8601 string.
    static func expiryText(_ expiry: String) -> String {
        PollExpiry.date(from: expiry)?.localized(date: .abbreviated, time: .shortened) ?? expiry
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text([poll.question.emoji?.name, poll.question.text].compactMap { $0 }.joined(separator: " ")).font(.headline)
            Text(poll.layoutType == 1
                 ? (poll.allowMultiselect ? LocalizedString.string("chat.poll.multipleAnswers") : LocalizedString.string("chat.poll.singleAnswer"))
                 : LocalizedString.string("chat.poll.layout", poll.layoutType)).font(.caption).foregroundStyle(.secondary)
            ForEach(poll.answers, id: \.answerID) { answer in
                Button {
                    if poll.allowMultiselect { if !selected.insert(answer.answerID).inserted { selected.remove(answer.answerID) } }
                    else { selected = [answer.answerID] }
                } label: {
                    HStack {
                        if vote != nil && !ended { Image(systemName: selected.contains(answer.answerID) ? "checkmark.circle.fill" : "circle") }
                        Text([answer.media.emoji?.name, answer.media.text].compactMap { $0 }.joined(separator: " "))
                        Spacer()
                        if let count = poll.count(for: answer) { if count.meVoted { Image(systemName: "checkmark.circle.fill").accessibilityLabel(LocalizedString.string("chat.poll.youVoted")) }; Text("\(count.count)").monospacedDigit() }
                        else { Text(LocalizedString.string("chat.poll.resultsUnavailable")).foregroundStyle(.secondary) }
                    }.padding(8).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius))
                }.buttonStyle(.plain).handPointer(vote != nil && !ended && !pending && poll.layoutType == 1)
                    .disabled(vote == nil || ended || pending || poll.layoutType != 1)
            }
            if ended { Text(LocalizedString.string("chat.poll.ended")).foregroundStyle(.secondary) } else if let expiry = poll.expiry { Text(LocalizedString.string("chat.poll.expires", Self.expiryText(expiry))).foregroundStyle(.secondary) }
            if let vote, !ended, poll.layoutType == 1 {
                HStack {
                    Button(LocalizedString.string("chat.poll.vote")) { perform { try await vote(selected.sorted()) } }.disabled(selected.isEmpty || pending)
                    if poll.results?.answerCounts.contains(where: \.meVoted) == true { Button(LocalizedString.string("chat.poll.withdraw")) { perform { try await vote([]); selected.removeAll() } }.disabled(pending) }
                    if canEnd, let end { Button(LocalizedString.string("chat.poll.end"), role: .destructive) { perform { try await end() } }.disabled(pending) }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.font(.callout).frame(maxWidth: 400, alignment: .leading)
        .onAppear { if !initialized { selected = Set(poll.results?.answerCounts.filter(\.meVoted).map(\.id) ?? []); initialized = true } }
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        pending = true; error = nil
        Task { do { try await action() } catch { self.error = ServiceErrorMessage.text(error) }; pending = false }
    }
}
