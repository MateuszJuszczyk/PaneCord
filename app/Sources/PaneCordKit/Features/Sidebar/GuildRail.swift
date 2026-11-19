import SwiftUI

/// Vertical server list. Lives inside the most translucent part of the window (system sidebar
/// glass over the behind-window material), so its items are plain neutral fills, not glass.
struct GuildRail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                RailItem(isSelected: model.scope == .home, hasUnread: model.privateChannels.contains { $0.hasUnread },
                         mentions: model.privateChannels.reduce(0) { $0 + $1.mentionCount }, id: "home", help: "Direct Messages") {
                    Task { await model.select(scope: .home) }
                } icon: { selected in
                    RoundedRectangle(cornerRadius: selected ? 14 : 22, style: .continuous)
                        .fill(selected ? AnyShapeStyle(model.appearance.accent.color) : AnyShapeStyle(.primary.opacity(0.09)))
                        .overlay {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.75)))
                        }
                }

                Capsule().fill(.primary.opacity(0.12)).frame(width: 28, height: 2).padding(.vertical, 2)

                ForEach(model.guildNodes) { node in
                    switch node {
                    case .guild(let guild): GuildButton(guild: guild)
                    case .folder(let folder): FolderView(folder: folder)
                    }
                }

                RailItem(isSelected: false, hasUnread: false, mentions: 0, id: "add", help: "Add a Server") {
                    model.presentJoinServer()
                } icon: { _ in
                    Circle().fill(.primary.opacity(0.07))
                        .overlay { Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary.opacity(0.75)) }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .frame(width: LayoutMetrics.railWidth)
        .sheet(isPresented: $model.isJoinServerPresented) {
            JoinServerView(initialCode: model.pendingInviteCode)
        }
    }
}

private struct GuildButton: View {
    @Environment(AppModel.self) private var model
    var guild: Guild
    var size: CGFloat = 44

    var body: some View {
        let selected = model.scope == .guild(guild.id)
        RailItem(isSelected: selected, hasUnread: guild.hasUnread, mentions: guild.mentionCount, id: "guild-\(guild.id)", help: guild.name) {
            Task { await model.select(scope: .guild(guild.id)) }
        } icon: { selected in
            GuildIcon(guild: guild, selected: selected, size: size)
        }
    }
}

struct GuildIcon: View {
    var guild: Guild
    var selected: Bool
    var size: CGFloat = 44

    var body: some View {
        MediaImage(url: guild.iconURL, size: size, initials: guild.initials)
            .clipShape(RoundedRectangle(cornerRadius: selected ? size * 0.32 : size / 2, style: .continuous))
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// Shared chrome: left pill indicator, hover morph, mention badge.
private struct RailItem<Icon: View>: View {
    var isSelected: Bool
    var hasUnread: Bool
    var mentions: Int
    var id: String
    /// Accessibility label and the text of the shared glass hover label.
    var help: String
    var action: () -> Void
    @ViewBuilder var icon: (Bool) -> Icon
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon(isSelected || hovering)
                .frame(width: LayoutMetrics.railIcon, height: LayoutMetrics.railIcon)
                .railTooltip(id: id, help)
                .overlay(alignment: .bottomTrailing) {
                    if mentions > 0 { MentionBadge(count: mentions).offset(x: 6, y: 4) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(.primary)
                .frame(width: 4, height: isSelected ? 36 : hovering ? 18 : hasUnread ? 8 : 0)
                .offset(x: -2)
                .opacity(isSelected || hovering || hasUnread ? 1 : 0)
        }
        .animation(.snappy(duration: 0.18), value: hovering)
        .animation(.snappy(duration: 0.22), value: isSelected)
        .onHover { hovering = $0 }
        .accessibilityLabel(help + (mentions > 0 ? ", \(mentions) mentions" : hasUnread ? ", unread" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FolderView: View {
    @Environment(AppModel.self) private var model
    var folder: GuildFolder

    var body: some View {
        let expanded = model.expandedFolders.contains(folder.id)
        let tint = Color.primary
        VStack(spacing: 8) {
            RailItem(isSelected: false, hasUnread: !expanded && folder.hasUnread, mentions: expanded ? 0 : folder.mentionCount,
                     id: "folder-\(folder.id)", help: folder.name.isEmpty ? folder.guilds.map(\.name).joined(separator: ", ") : folder.name) {
                withAnimation(.snappy) { model.toggleFolder(folder.id) }
            } icon: { _ in
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(0.08))
                    .overlay {
                        if expanded {
                            Image(systemName: "folder.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.fixed(16), spacing: 4), GridItem(.fixed(16), spacing: 4)], spacing: 4) {
                                ForEach(folder.guilds.prefix(4)) { GuildIcon(guild: $0, selected: false, size: 16) }
                            }
                        }
                    }
            }
            if expanded {
                ForEach(folder.guilds) { guild in GuildButton(guild: guild) }
            }
        }
        .padding(.vertical, expanded ? 8 : 0)
        .background {
            if expanded { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.04)).frame(width: 52) }
        }
    }
}
