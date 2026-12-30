import SwiftUI

/// The first row of a conversation: whose it is, and that nothing comes before it.
struct ChannelStartRow: View {
    var start: ChannelStart

    var body: some View {
        let type = Typography.shared.style
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch start.kind {
                case .direct(let user): AvatarView(user: user, size: 64)
                case .channel(let symbol): badge(symbol)
                case .thread: badge("text.bubble")
                case .group: badge("person.2")
                }
            }
            .padding(.bottom, 8)
            .accessibilityHidden(true)
            Text(title)
                .font(type.text(size: 24, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(type.text(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let topic = start.topic, !topic.isEmpty {
                Text(topic)
                    .font(type.text(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        // About 70 characters a line.
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, LayoutMetrics.columnInset)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 64, height: 64)
            .background(.primary.opacity(0.08), in: Circle())
    }

    private var title: String {
        switch start.kind {
        case .channel: LocalizedString.string("chat.start.title", start.name)
        case .thread, .direct, .group: start.name
        }
    }

    private var detail: String {
        switch start.kind {
        case .channel: LocalizedString.string("chat.start.channel", start.name)
        case .thread: LocalizedString.string("chat.start.thread")
        case .direct: LocalizedString.string("chat.start.direct", start.name)
        case .group: LocalizedString.string("chat.start.group", start.name)
        }
    }
}

extension AppModel {
    /// The first row of a conversation, or nil while older messages may still come.
    func channelStart(_ timeline: ChannelTimeline) -> ChannelStart? {
        guard timeline.isLoaded, !timeline.hasMoreOlder, timeline.lastError == nil else { return nil }
        let id = timeline.channelID
        if let dm = privateChannels.first(where: { $0.id == id }) {
            if !dm.isGroup, let user = dm.recipients.first {
                return ChannelStart(channel: id, kind: .direct(user), name: friendNickname(for: user.id) ?? user.displayName)
            }
            return ChannelStart(channel: id, kind: .group, name: dm.displayName)
        }
        guard let channel = selectedChannel, channel.id == id else { return nil }
        if channel.threadKind != nil { return ChannelStart(channel: id, kind: .thread, name: channel.name) }
        let isText = channel.kind == .text
        let topic = channel.topic.map {
            MessageContentRenderer.plain($0, mentions: mentionRefs(in: $0, guild: channel.guildID), separator: "\n")
        }
        return ChannelStart(channel: id, kind: .channel(symbol: isText ? "number" : channel.kind.symbol),
                            name: isText ? "#\(channel.name)" : channel.name, topic: topic)
    }
}
