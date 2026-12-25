import SwiftUI

/// One post in a media channel's grid: the first picture of its starter message, then the title.
struct MediaPostCard: View {
    let post: Channel
    let tags: [ForumTag]
    let isPinned: Bool
    let starter: Message?
    let display: MessageDisplayPreferences

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Long side of the requested thumbnail. A card is at most 280 pt wide, so this covers Retina.
    private static let pixels = 640

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.secondary.opacity(0.12)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .overlay { thumbnail }
                .clipShape(.rect(cornerRadius: MediaMetrics.radius))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if isPinned {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(LocalizedString.string("forum.post.pinned"))
                }
                Text(post.name).font(.headline).lineLimit(2, reservesSpace: true)
            }
            if let count = post.threadReplyCount {
                Text(LocalizedString.string("forum.post.replyCount", count.formatted()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !tags.isEmpty {
                WrapLayout(spacing: 6) { ForEach(tags) { tag in ForumTagChip(tag: tag) } }
                    .font(.caption)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.quaternary, in: .rect(cornerRadius: LayoutMetrics.rowRadius))
        .contentShape(.rect(cornerRadius: LayoutMetrics.rowRadius))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var thumbnail: some View {
        if let request = starter.flatMap({ Self.request($0, display: display, reduceMotion: reduceMotion) }) {
            RemoteImage(request: request)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LocalizedString.string("chat.attachment.imageFallback"))
        } else {
            Image(systemName: "photo").font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    /// Asks the proxy for the source's own aspect ratio; a box of another shape would stretch it.
    static func request(_ starter: Message, display: MessageDisplayPreferences, reduceMotion: Bool) -> MediaRequest? {
        guard let source = ForumPostPreview.source(starter, display: display, reduceMotion: reduceMotion,
                                                   videoPosters: true) else { return nil }
        var url = source.url
        if let size = source.size, size.width > 0, size.height > 0 {
            let scale = min(1, CGFloat(pixels) / max(size.width, size.height))
            url = MediaPipeline.resized(url, width: Int(size.width * scale), height: Int(size.height * scale),
                                        format: source.animated ? nil : "webp", animated: source.animated)
        }
        return MediaRequest(url: url, maxPixel: pixels, animated: source.animated)
    }
}
