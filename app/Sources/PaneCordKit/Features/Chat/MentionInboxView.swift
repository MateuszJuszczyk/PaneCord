import SwiftUI

/// Toolbar inbox: the newest mentions across every channel, newest first.
struct MentionInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var openError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(LocalizedString.string("chat.inbox.title")).font(.headline)
                Spacer()
                if model.unreadMentions > 0 {
                    Button(LocalizedString.string("chat.inbox.markAllRead")) { model.inbox.markAllRead() }
                        .buttonStyle(.plainHand)
                        .font(.caption)
                        .foregroundStyle(model.appearance.accent.color)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if model.inboxEntries.isEmpty {
                Text(LocalizedString.string("chat.inbox.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.inboxEntries) { entry in
                            row(entry)
                        }
                    }
                    .padding(6)
                }
                .frame(height: 320)
            }
            if let openError {
                Text(openError).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            Divider()
            HStack {
                Text("\(model.inboxEntries.count) of \(MentionInboxStore.limit)")
                Spacer()
                Button(LocalizedString.string("common.clear")) { model.inbox.clear() }
                    .buttonStyle(.plainHand)
                    .disabled(model.inboxEntries.isEmpty)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 340)
    }

    private func row(_ entry: MentionInboxEntry) -> some View {
        Button { open(entry) } label: {
            HStack(alignment: .top, spacing: 8) {
                AvatarView(user: user(for: entry), size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.authorName)
                            .font(.callout.weight(entry.isUnread ? .semibold : .regular))
                            .lineLimit(1)
                        Text(channelName(entry))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(entry.timestamp.localizedRelative())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if model.canPreviewMention(entry) {
                        Text(entry.preview.isEmpty ? LocalizedString.string("notification.attachmentSent") : model.namingMentions(in: entry.preview, guild: entry.guild))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if entry.isUnread {
                    Circle()
                        .fill(model.appearance.accent.color)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)
                        .accessibilityLabel(LocalizedString.string("chat.inbox.unread"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoverHighlight(cornerRadius: LayoutMetrics.rowRadius)
        }
        .buttonStyle(.plainHand)
        .contextMenu {
            Button(LocalizedString.string("common.open")) { open(entry) }
            Button(LocalizedString.string("common.dismiss"), role: .destructive) { model.inbox.dismiss(entry.message) }
        }
        .accessibilityElement(children: .combine)
    }

    private func open(_ entry: MentionInboxEntry) {
        openError = nil
        Task { @MainActor in
            await model.open(channel: entry.channel)
            guard model.selectedChannelID == entry.channel else {
                openError = LocalizedString.string("chat.inbox.channelGone")
                return
            }
            await model.timeline(for: entry.channel).jump(to: entry.message)
            dismiss()
        }
    }

    private func channelName(_ entry: MentionInboxEntry) -> String {
        if let guild = entry.guild,
           let channel = model.channelsByGuild[guild]?.first(where: { $0.id == entry.channel }) {
            return "#\(channel.name)"
        }
        if let dm = model.privateChannels.first(where: { $0.id == entry.channel }) {
            return dm.displayName
        }
        return LocalizedString.string("members.settings.unknownChannel")
    }

    /// The author may sit outside the current scope, so fall back to a placeholder
    /// that still renders initials and a stable hue.
    private func user(for entry: MentionInboxEntry) -> User {
        model.knownUser(entry.authorID) ?? User(
            id: entry.authorID,
            username: entry.authorName,
            displayName: entry.authorName,
            avatarHue: Double(entry.authorID % 360) / 360
        )
    }
}

extension AppModel {
    /// The text with names in place of the ids in its mentions, for a one-line preview.
    func namingMentions(in text: String, guild: Snowflake?) -> String {
        guard text.contains("<") else { return text }
        return text.replacing(/<(@!?|@&|#|a?:[A-Za-z0-9_]+:)(\d+)>/) { match -> String in
            guard let id = Snowflake(match.output.2) else { return String(match.output.0) }
            switch match.output.1 {
            case "@", "@!": return "@" + (mentionedName(.user, id, guild: guild) ?? "unknown-user")
            case "@&": return "@" + (mentionedName(.role, id, guild: guild) ?? "unknown-role")
            case "#": return "#" + (mentionedName(.channel, id, guild: guild) ?? "unknown")
            default:
                return String(match.output.1.drop { $0 == "a" })
            }
        }
    }

    private func mentionedName(_ kind: MentionRef.Kind, _ id: Snowflake, guild: Snowflake?) -> String? {
        switch kind {
        case .user: guild.flatMap { shownNickname(id, guild: $0) } ?? knownUser(id)?.displayName
        case .role: guild.flatMap { cachedRoles(guild: $0)?.first { $0.id == id } }?.name
        case .channel: (channelsByGuild.values.lazy.compactMap { $0.first { $0.id == id } }.first ?? threads[id])?.name
        }
    }

    /// The names for the mentions of a text, for one that came without them.
    func mentionRefs(in text: String, guild: Snowflake?, known: [MentionRef] = []) -> [MentionRef] {
        guard text.contains("<") else { return known }
        var refs = known
        for match in text.matches(of: /<(@!?|@&|#)(\d+)>/) {
            guard let id = Snowflake(match.output.2) else { continue }
            let kind: MentionRef.Kind = switch match.output.1 {
            case "@&": .role
            case "#": .channel
            default: .user
            }
            guard !refs.contains(where: { $0.kind == kind && $0.id == id }),
                  let name = mentionedName(kind, id, guild: guild) else { continue }
            refs.append(MentionRef(kind: kind, id: id, name: name))
        }
        return refs
    }
}
