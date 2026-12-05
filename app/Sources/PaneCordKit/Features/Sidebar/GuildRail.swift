import AppKit
import SwiftUI

/// Vertical server list. Lives inside the most translucent part of the window (system sidebar
/// glass over the behind-window material), so its items are plain neutral fills, not glass.
struct GuildRail: View {
    @Environment(AppModel.self) private var model
    private static let directMessagesIcon = Bundle.module
        .url(forResource: "DirectMessagesIcon", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    /// The layout key of the row being dragged, so a drop can name its source.
    @State private var dragging: String?

    var body: some View {
        @Bindable var model = model
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                RailItem(isSelected: model.scope == .home, hasUnread: model.privateChannels.contains { $0.hasUnread },
                         mentions: model.privateChannels.reduce(0) { $0 + $1.mentionCount }, id: "home",
                         help: LocalizedString.string("sidebar.title.directMessages")) {
                    Task { await model.select(scope: .home) }
                } icon: { _ in
                    if let image = Self.directMessagesIcon {
                        Image(nsImage: image)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 17, weight: .semibold))
                    }
                }

                Capsule().fill(.primary.opacity(0.12)).frame(width: 28, height: 2).padding(.vertical, 2)

                ForEach(model.guildNodes) { node in
                    Group {
                        switch node {
                        case .guild(let guild): GuildButton(guild: guild)
                        case .folder(let folder): FolderView(folder: folder)
                        }
                    }
                    .onDrag {
                        dragging = node.folderKey
                        return NSItemProvider(object: node.folderKey as NSString)
                    }
                    .onDrop(of: [.text], delegate: GuildNodeDrop(
                        target: node.folderKey,
                        dragging: $dragging,
                        isEnabled: !model.isSavingFolders
                    ) { key, target in
                        guard let index = model.guildNodes.firstIndex(where: { $0.folderKey == target }) else { return }
                        Task { await model.moveGuildEntry(key: key, to: index) }
                    })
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
        .sheet(isPresented: $model.isCreateServerPresented) {
            CreateServerView()
        }
        .sheet(item: $model.folderEditor) { request in
            GuildFolderEditorSheet(request: request)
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
        .contextMenu { GuildFolderMenu(guild: guild) }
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
        .contextMenu {
            Button(LocalizedString.string("rail.folder.rename")) {
                model.presentFolderEditor(GuildFolderEditorRequest(
                    mode: .edit(folder: folder.id), name: folder.name, color: folder.color))
            }
            Menu(LocalizedString.string("rail.folder.color")) {
                ForEach(GuildFolderEditorRequest.palette, id: \.self) { rgb in
                    Button {
                        Task { await model.recolorGuildFolder(folder.id, color: rgb) }
                    } label: {
                        Label { Text(LocalizedString.string(GuildFolderEditorRequest.colorKey(rgb))) } icon: { Circle().fill(Color(rgb: rgb)) }
                    }
                }
                Divider()
                Button(LocalizedString.string("rail.folder.noColor")) {
                    Task { await model.recolorGuildFolder(folder.id, color: nil) }
                }
            }
            Divider()
            Button(LocalizedString.string("rail.folder.dissolve"), role: .destructive) {
                Task { await model.dissolveGuildFolder(folder.id) }
            }
        }
    }
}

/// The rail's server menu: start a folder with this server, move it into an existing one,
/// or take it back out.
private struct GuildFolderMenu: View {
    @Environment(AppModel.self) private var model
    var guild: Guild

    var body: some View {
        let folders = (model.folderLayout?.folders ?? []).filter(\.isFolder)
        let current = model.folderLayout?.folder(holding: guild.id)
        Button(LocalizedString.string("rail.folder.new")) {
            model.presentFolderEditor(GuildFolderEditorRequest(
                mode: .create(guilds: [guild.id]), name: guild.name))
        }
        if !folders.isEmpty {
            Divider()
            ForEach(folders, id: \.key) { folder in
                Button(LocalizedString.string("rail.folder.move", folder.name ?? "")) {
                    Task { await model.moveGuild(guild.id, intoFolder: folder.id) }
                }
                .disabled(folder.id == current?.id)
            }
        }
        if current?.isFolder == true {
            Divider()
            Button(LocalizedString.string("rail.folder.remove")) {
                Task { await model.removeGuildFromFolder(guild.id) }
            }
        }
    }
}

/// Name and colour for a new or existing folder.
private struct GuildFolderEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var request: GuildFolderEditorRequest

    init(request: GuildFolderEditorRequest) {
        _request = State(initialValue: request)
    }

    private var isCreate: Bool {
        if case .create = request.mode { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string(isCreate ? "rail.folder.editor.create" : "rail.folder.editor.edit"))
                .font(.headline)
            TextField(LocalizedString.string("rail.folder.editor.name"), text: $request.name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commit() }
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedString.string("rail.folder.color")).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(GuildFolderEditorRequest.palette, id: \.self) { rgb in
                        Button {
                            request.color = rgb
                        } label: {
                            Circle()
                                .fill(Color(rgb: rgb))
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if request.color == rgb {
                                        Circle().strokeBorder(.primary, lineWidth: 2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(LocalizedString.string(GuildFolderEditorRequest.colorKey(rgb)))
                        .accessibilityLabel(LocalizedString.string(GuildFolderEditorRequest.colorKey(rgb)))
                    }
                    Button(LocalizedString.string("rail.folder.noColor")) { request.color = nil }
                        .buttonStyle(.plain)
                        .font(.caption)
                }
            }
            if let error = model.folderError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("rail.folder.editor.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("rail.folder.editor.save")) { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commit() {
        let trimmed = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var committed = request
        committed.name = trimmed
        dismiss()
        Task { await model.commitFolderEditor(committed) }
    }
}

/// Reorders the rail by drag. The row being dragged carries its layout key, so the drop
/// names both ends without a second lookup.
private struct GuildNodeDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let isEnabled: Bool
    let move: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard isEnabled, let dragging else { return false }
        return dragging != target
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard isEnabled, let dragging, dragging != target else { return false }
        move(dragging, target)
        return true
    }

    func dropExited(info: DropInfo) {}
}
