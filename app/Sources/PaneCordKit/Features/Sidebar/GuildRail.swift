import SwiftUI

/// Vertical server list. Lives inside the (glass) sidebar, so its items are plain fills, not glass.
struct GuildRail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                RailItem(isSelected: model.scope == .home, hasUnread: model.privateChannels.contains { $0.hasUnread },
                         mentions: model.privateChannels.reduce(0) { $0 + $1.mentionCount }, help: "Direct Messages") {
                    Task { await model.select(scope: .home) }
                } icon: { selected in
                    RoundedRectangle(cornerRadius: selected ? 14 : 22, style: .continuous)
                        .fill(selected ? AnyShapeStyle(model.appearance.accent.color.gradient) : AnyShapeStyle(.primary.opacity(0.09)))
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

                RailItem(isSelected: false, hasUnread: false, mentions: 0, help: "Add a Server") {} icon: { _ in
                    Circle().fill(.primary.opacity(0.07))
                        .overlay { Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.green) }
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
        .frame(width: 68)
    }
}

private struct GuildButton: View {
    @Environment(AppModel.self) private var model
    var guild: Guild
    var size: CGFloat = 44

    var body: some View {
        let selected = model.scope == .guild(guild.id)
        RailItem(isSelected: selected, hasUnread: guild.hasUnread, mentions: guild.mentionCount, help: guild.name) {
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
        RoundedRectangle(cornerRadius: selected ? size * 0.32 : size / 2, style: .continuous)
            .fill(LinearGradient(colors: [Color(hue: guild.iconHue), Color(hue: (guild.iconHue + 0.1).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.62)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let symbol = guild.iconSymbol {
                    Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
                } else {
                    Text(guild.initials).font(.system(size: size * 0.34, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// Shared chrome: left pill indicator, hover morph, mention badge.
private struct RailItem<Icon: View>: View {
    var isSelected: Bool
    var hasUnread: Bool
    var mentions: Int
    var help: String
    var action: () -> Void
    @ViewBuilder var icon: (Bool) -> Icon
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon(isSelected || hovering)
                .frame(width: 44, height: 44)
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
        .help(help)
        .accessibilityLabel(help + (mentions > 0 ? ", \(mentions) mentions" : hasUnread ? ", unread" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FolderView: View {
    @Environment(AppModel.self) private var model
    var folder: GuildFolder

    var body: some View {
        let expanded = model.expandedFolders.contains(folder.id)
        let tint = Color(hue: folder.hue)
        VStack(spacing: 8) {
            RailItem(isSelected: false, hasUnread: !expanded && folder.hasUnread, mentions: expanded ? 0 : folder.mentionCount, help: folder.name) {
                withAnimation(.snappy) { model.toggleFolder(folder.id) }
            } icon: { _ in
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(0.28))
                    .overlay {
                        if expanded {
                            Image(systemName: "folder.fill").font(.system(size: 18)).foregroundStyle(tint)
                        } else {
                            LazyVGrid(columns: [GridItem(.fixed(16), spacing: 3), GridItem(.fixed(16), spacing: 3)], spacing: 3) {
                                ForEach(folder.guilds.prefix(4)) { GuildIcon(guild: $0, selected: false, size: 16) }
                            }
                        }
                    }
            }
            if expanded {
                ForEach(folder.guilds) { guild in GuildButton(guild: guild) }
            }
        }
        .padding(.vertical, expanded ? 6 : 0)
        .background {
            if expanded { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.14)).frame(width: 52) }
        }
    }
}
