import Observation
import SwiftUI

struct MessagePresentationIdentity: Hashable {
    var channelID: Snowflake
    var messageID: Snowflake
}

/// Everything a row needs besides the item itself. Passed by value into NSHostingView rows.
struct RowContext: Equatable {
    var density: Density
    var accent: AccentChoice
    var meID: Snowflake?
    var roleColors: [Snowflake: UInt32]
    var displayNames: [Snowflake: String]

    /// Only these fields change row height.
    var layoutKey: Density { density }
}

@MainActor @Observable
final class RowActions {
    let spoilers = SpoilerRevealState()
    var react: ((Message, Reaction) -> Void)?
    var reactionPending: (Message, Reaction) -> Bool = { _, _ in false }
    var retry: (String) -> Void = { _ in }
    var reply: (Message) -> Void = { _ in }
    var edit: (Message) -> Void = { _ in }
    var delete: (Message) -> Void = { _ in }
    var pollVote: (@MainActor (Message, [UInt64]) async throws -> Void)?
    var pollEnd: (@MainActor (Message) async throws -> Void)?
    var createThread: ((Message) -> Void)?
    var canCreateThread: (Message) -> Bool = { _ in false }
    var pin: ((Message, Bool) -> Void)?
    /// Whether the current user may pin or unpin messages in this channel.
    var canPin: (Message) -> Bool = { _ in false }
    var forward: ((Message) -> Void)?
    var canForward: (Message) -> Bool = { _ in true }
    var publish: ((Message) -> Void)?
    /// Whether the current user may publish messages in this announcement channel.
    var canPublish: (Message) -> Bool = { _ in false }
    /// Whether the current user may delete another member's message here.
    var canModerate: (Message) -> Bool = { _ in false }
    var loadProfile: ((Snowflake) async -> UserProfile?)?
}

struct MessageRowView: View {
    var item: TimelineItem
    var context: RowContext
    var actions: RowActions?
    @State private var localSpoilers = SpoilerRevealState()

    var body: some View {
        Group {
            switch item {
            case .day(let date): DaySeparator(date: date)
            case .message(let message, let groupStart):
                if let text = message.systemText {
                    SystemMessageRow(message: message, text: text, context: context)
                } else {
                    MessageRow(message: message, groupStart: groupStart, context: context, actions: actions)
                        .id(MessagePresentationIdentity(channelID: message.channelID, messageID: message.id))
                        .environment(\.spoilerContext, SpoilerContext(state: actions?.spoilers ?? localSpoilers,
                            message: .init(channelID: message.channelID, messageID: message.id)))
                }
            }
        }
        .environment(\.openURL, ExternalURLRouter.shared.action())
    }
}

private struct DaySeparator: View {
    var date: Date
    var body: some View {
        HStack(spacing: 10) {
            line
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.horizontal, LayoutMetrics.columnInset)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }
    private var line: some View { Rectangle().fill(.primary.opacity(0.1)).frame(height: 1) }
    private var label: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }
}

private struct MessageRow: View {
    var message: Message
    var groupStart: Bool
    var context: RowContext
    var actions: RowActions?
    @State private var hovering = false

    private var metrics: DensityMetrics { DensityMetrics(context.density) }
    private var nameColor: Color {
        context.roleColors[message.author.id].map { Color(rgb: $0) } ?? .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if groupStart, let reply = message.reply { ReplyLine(reply: reply, context: context, avatar: metrics.avatar) }
            HStack(alignment: .top, spacing: 12) {
                gutter
                VStack(alignment: .leading, spacing: 4) {
                    if groupStart { header }
                    MessageBody(message: message, context: context, actions: actions)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, LayoutMetrics.columnInset)
        .padding(.trailing, 24)
        .padding(.top, groupStart ? metrics.groupSpacing / 2 : metrics.rowVertical)
        .padding(.bottom, metrics.rowVertical)
        .background {
            if message.mentionsMe {
                Rectangle().fill(Color.yellow.opacity(0.1))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 2) }
            } else if hovering {
                Rectangle().fill(.primary.opacity(0.035))
            }
        }
        .padding(.top, groupStart ? metrics.groupSpacing / 2 : 0)
        .onHover { hovering = $0 }
        .contextMenu {
            if message.delivery == .sent {
                Menu("React") {
                    ForEach(["👍", "❤️", "😂", "🎉", "😮"], id: \.self) { emoji in
                        Button(emoji) { actions?.react?(message, Reaction(emoji: emoji, count: 0, me: false)) }
                    }
                }.disabled(actions?.react == nil)
                Button("Create thread…", systemImage: "number.square") { actions?.createThread?(message) }
                    .disabled(actions?.canCreateThread(message) != true)
                Button("Reply", systemImage: "arrowshape.turn.up.left") { actions?.reply(message) }
                    .disabled(actions == nil)
                    .help(actions == nil ? "Not available in this view" : "")
                Button(message.pinned ? "Unpin Message" : "Pin Message", systemImage: message.pinned ? "pin.slash" : "pin") {
                    actions?.pin?(message, !message.pinned)
                }
                .disabled(actions?.pin == nil || actions?.canPin(message) != true)
                .help(actions?.pin == nil || actions?.canPin(message) != true ? "Not available in this view" : "")
                Button("Forward", systemImage: "arrowshape.turn.up.right") { actions?.forward?(message) }
                    .disabled(actions == nil || actions?.canForward(message) != true)
                    .help(actions == nil ? "Not available in this view" : "")
                if actions?.canPublish(message) == true {
                    Button("Publish", systemImage: "megaphone") { actions?.publish?(message) }
                        .disabled(message.isCrossposted || actions?.publish == nil)
                        .help(message.isCrossposted ? "Already published" : "Publish to every channel that follows this one")
                }
            }
            if message.author.id == context.meID {
                if message.delivery == .sent && !message.content.isEmpty {
                    Button("Edit Message", systemImage: "pencil") { actions?.edit(message) }
                    .disabled(actions == nil)
                    .help(actions == nil ? "Not available in this view" : "")
                }
                if message.delivery == .sent || message.delivery == .failed {
                    Button("Delete Message", systemImage: "trash", role: .destructive) { actions?.delete(message) }
                    .disabled(actions == nil)
                    .help(actions == nil ? "Not available in this view" : "")
                }
            } else if message.delivery == .sent && actions?.canModerate(message) == true {
                Button("Delete Message", systemImage: "trash", role: .destructive) { actions?.delete(message) }
                    .help("Delete another member's message")
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var gutter: some View {
        if groupStart {
            UserProfileButton(user: message.author, size: metrics.avatar,
                              loadProfile: actions?.loadProfile.map { load in { await load(message.author.id) } })
        } else {
            Text(message.timestamp.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: metrics.avatar, alignment: .trailing)
                .padding(.top, 3)
                .opacity(hovering ? 1 : 0)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(context.displayNames[message.author.id] ?? message.author.displayName)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(nameColor)
            if message.author.isBot {
                Text("APP").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(context.accent.color))
            }
            Text(timestampLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var timestampLabel: String {
        let calendar = Calendar.current
        let time = message.timestamp.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(message.timestamp) { return "Today at \(time)" }
        if calendar.isDateInYesterday(message.timestamp) { return "Yesterday at \(time)" }
        return message.timestamp.formatted(date: .numeric, time: .shortened)
    }
}

private struct ReplyLine: View {
    var reply: ReplyPreview
    var context: RowContext
    var avatar: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            // Curved connector from the avatar column to the replied message.
            ReplySpine()
                .stroke(.primary.opacity(0.25), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: avatar / 2 + 4, height: 12)
                .padding(.leading, avatar / 2)
                .offset(y: 4)
            switch reply.state {
            case .present:
                AvatarView(user: reply.author, size: 16)
                Text("@" + (context.displayNames[reply.author.id] ?? reply.author.displayName))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(context.roleColors[reply.author.id].map { Color(rgb: $0) } ?? .primary)
                    .lineLimit(1)
                    .fixedSize()
                if reply.excerpt.isEmpty && reply.hasMedia {
                    Text("Click to see attachment").font(.system(size: 12.5).italic()).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Text(SpoilerParser.preview(reply.excerpt, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .deleted, .unknown:
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10)).foregroundStyle(.tertiary)
                    .frame(width: 16, height: 16)
                Text(reply.state == .deleted ? "Original message was deleted" : "Original message could not be loaded")
                    .font(.system(size: 12.5).italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(height: 18)
        .padding(.top, 2)
    }
}

private struct ReplySpine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 6, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

private struct MessageBody: View {
    var message: Message
    var context: RowContext
    var actions: RowActions?

    var body: some View {
        let mentions = MessageContentRenderer.mentionTable(message)
        let accent = context.accent
        VStack(alignment: .leading, spacing: 6) {
            if message.usesComponentsV2 {
                ComponentsView(message: message, accent: accent)
            } else {
                if !message.hideContent && !message.content.isEmpty {
                    if let jumbo = MessageContentRenderer.jumbo(message.content, emoji: message.customEmoji) {
                        JumboEmoji(items: jumbo)
                    } else {
                        MarkdownBlocks(blocks: MessageContentRenderer.blocks(message.content, mentions: mentions, emoji: message.customEmoji, accent: accent),
                                       lineSpacing: DensityMetrics(context.density).lineSpacing, suffix: editedSuffix, dimmed: message.delivery == .sending)
                            .tint(accent.color)
                    }
                }
                if !message.pendingUploadNames.isEmpty {
                    if message.delivery == .sending { ProgressView("Uploading attachments…").controlSize(.small) }
                    ForEach(Array(message.pendingUploadNames.enumerated()), id: \.offset) { _, name in
                        Label(name, systemImage: "doc").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if !message.attachments.isEmpty { AttachmentsView(attachments: message.attachments) }
                if !message.stickers.isEmpty { StickersView(stickers: message.stickers) }
                if !message.embeds.isEmpty { EmbedsView(embeds: message.embeds, sourceContent: message.content, mentions: mentions, emoji: message.customEmoji, accent: accent) }
            }
            if let poll = message.poll { PollMessageView(poll: poll, message: message, meID: context.meID, actions: actions) }
            if let forward = message.forward { ForwardedView(forward: forward, mentions: mentions, emoji: message.customEmoji, accent: accent) }
            if !message.reactions.isEmpty { ReactionsRow(reactions: message.reactions, accent: accent.color, onToggle: actions?.react == nil ? nil : { actions?.react?(message, $0) }, isPending: { actions?.reactionPending(message, $0) == true }) }
            if message.delivery == .failed, let nonce = message.nonce {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text("Message failed to send.")
                    Button("Retry") { actions?.retry(nonce) }.buttonStyle(.link)
                        .disabled(actions == nil)
                        .help(actions == nil ? "Not available in this view" : "")
                }
                .font(.system(size: 12))
                .foregroundStyle(.red)
            }
        }
    }

    private var editedSuffix: Text? {
        message.editedAt == nil ? nil : Text(" (edited)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
    }
}

/// Emoji-only message: 48 pt custom emoji (animated ones play) and large Unicode emoji.
private struct JumboEmoji: View {
    var items: [MessageContentRenderer.JumboItem]
    var body: some View {
        WrapLayout(spacing: 4, lineSpacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .custom(let emoji):
                    RemoteImage(request: emoji.url.map { MediaRequest(url: $0, maxPixel: 96, animated: emoji.animated) }, fill: false, placeholder: .clear)
                        .frame(width: 48, height: 48)
                        .help(":\(emoji.name):")
                        .accessibilityLabel(emoji.name)
                case .unicode(let text):
                    Text(text).font(.system(size: 40)).frame(height: 48)
                }
            }
        }
    }
}

/// Join, pin, boost and similar system messages: icon, templated text and time.
private struct SystemMessageRow: View {
    var message: Message
    var text: String
    var context: RowContext
    private var metrics: DensityMetrics { DensityMetrics(context.density) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: metrics.avatar)
            Text(text).font(.system(size: 14)).foregroundStyle(.secondary)
                + Text("  " + message.timestamp.formatted(date: .omitted, time: .shortened)).font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, LayoutMetrics.columnInset)
        .padding(.trailing, 24)
        .padding(.vertical, metrics.rowVertical + 4)
        .accessibilityElement(children: .combine)
    }
    private var symbol: String {
        switch message.kind {
        case 7: "arrow.right"
        case 6: "pin.fill"
        case 8, 9, 10, 11: "sparkles"
        case 1: "person.badge.plus"
        case 2: "person.badge.minus"
        case 3: "phone.fill"
        case 18: "number"
        default: "info.circle"
        }
    }
    private var tint: Color {
        switch message.kind {
        case 7, 1: .green
        case 2: .red
        case 8, 9, 10, 11: .pink
        default: .secondary
        }
    }
}

private struct PollMessageView: View {
    let poll: Poll
    let message: Message
    let meID: Snowflake?
    let actions: RowActions?
    private var vote: (@MainActor ([UInt64]) async throws -> Void)? {
        guard let action = actions?.pollVote else { return nil }
        return { ids in try await action(message, ids) }
    }
    private var end: (@MainActor () async throws -> Void)? {
        guard let action = actions?.pollEnd else { return nil }
        return { try await action(message) }
    }
    var body: some View {
        PollView(poll: poll, canEnd: message.author.id == meID, vote: vote, end: end)
    }
}
