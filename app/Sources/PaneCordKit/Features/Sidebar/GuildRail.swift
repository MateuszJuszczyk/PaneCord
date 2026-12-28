import AppKit
import SwiftUI

/// Vertical server list. Lives inside the most translucent part of the window (system sidebar
/// glass over the behind-window material), so its items are plain neutral fills, not glass.
struct GuildRail: View {
    @Environment(AppModel.self) private var model
    @State private var drag = RailDragModel()
    @State private var scroll = ScrollPosition()

    var body: some View {
        @Bindable var model = model
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                RailItem(isSelected: model.scope == .home, hasUnread: model.privateChannels.contains { $0.hasUnread },
                         mentions: model.privateChannels.reduce(0) { $0 + $1.mentionCount }, id: "home",
                         help: LocalizedString.string("sidebar.title.directMessages")) {
                    Task { await model.select(scope: .home) }
                } icon: { selected in
                    // One glass slab with a filled mark. A second colorless glass glyph made
                    // the Direct Messages button almost invisible in light appearance.
                    Color.clear
                        .glassEffect(.regular.tint(selected ? model.appearance.accent.color.opacity(0.35) : nil).interactive(),
                                     in: .rect(cornerRadius: LayoutMetrics.railIcon * 0.32, style: .continuous))
                        .overlay {
                            PaneCordGlyph()
                                .fill(.primary.opacity(0.88))
                                .padding(11)
                        }
                        .accessibilityHidden(true)
                }

                Capsule().fill(.primary.opacity(0.12)).frame(width: 28, height: 2).padding(.vertical, 2)

                ForEach(model.guildNodes, id: \.folderKey) { node in
                    switch node {
                    case .guild(let guild):
                        GuildButton(guild: guild, isSelected: model.scope == .guild(guild.id))
                            .modifier(RailDraggable(item: .guild(guild.id)))
                    case .folder(let folder): FolderView(folder: folder)
                    }
                }

                RailItem(isSelected: false, hasUnread: false, mentions: 0, id: "add", help: LocalizedString.string("a11y.rail.addServer")) {
                    model.presentJoinServer()
                } icon: { _ in
                    Circle().fill(.primary.opacity(0.07))
                        .overlay { Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary.opacity(0.75)) }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .coordinateSpace(.named(RailDragModel.space))
            .overlay(alignment: .topLeading) { RailDragOverlay() }
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: RailViewport.self) {
            RailViewport(offset: $0.contentOffset.y, height: $0.containerSize.height, content: $0.contentSize.height)
        } action: { _, viewport in drag.viewport = viewport }
        // Scroll along while a drag is held near the top or bottom of the rail.
        .task(id: drag.autoScroll) {
            guard drag.autoScroll != 0 else { return }
            while !Task.isCancelled {
                let limit = max(drag.viewport.content - drag.viewport.height, 0)
                let next = min(max(drag.viewport.offset + drag.autoScroll * 7, 0), limit)
                if next != drag.viewport.offset {
                    drag.scrolled(by: next - drag.viewport.offset)
                    drag.viewport.offset = next
                    scroll.scrollTo(y: next)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .environment(drag)
        .frame(width: LayoutMetrics.railWidth)
        .sheet(isPresented: $model.isJoinServerPresented) {
            JoinServerView(initialCode: model.pendingInviteCode)
                .captchaSheet()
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
    /// Passed in so switching guilds redraws only the two affected buttons.
    var isSelected: Bool
    var size: CGFloat = 44

    var body: some View {
        let selected = isSelected
        RailItem(isSelected: selected, hasUnread: guild.hasUnread, mentions: guild.mentionCount, id: "guild-\(guild.id)", help: guild.name) {
            Task { await model.select(scope: .guild(guild.id)) }
        } icon: { selected in
            GuildIcon(guild: guild, selected: selected, size: size)
        }
        .contextMenu {
            GuildMenuItems(model: model, guild: guild)
            Divider()
            GuildFolderMenu(guild: guild)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon(isSelected || hovering)
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovering)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
                .frame(width: LayoutMetrics.railIcon, height: LayoutMetrics.railIcon)
                .railTooltip(id: id, help)
                .overlay(alignment: .bottomTrailing) {
                    if mentions > 0 { MentionBadge(count: mentions).offset(x: 6, y: 4).transition(.paneBadge) }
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
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovering)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
                .paneMotion(value: hasUnread, duration: 0.18)
        }
        .onHover { hovering = $0 }
        .paneMotion(value: mentions, duration: 0.15)
        .accessibilityLabel(help)
        .accessibilityValue(mentions > 0 ? LocalizedString.string("a11y.rail.mentions", mentions)
                            : hasUnread ? LocalizedString.string("sidebar.channel.unread") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FolderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var folder: GuildFolder

    var body: some View {
        let expanded = model.expandedFolders.contains(folder.id)
        let tint = Color.primary
        VStack(spacing: 8) {
            RailItem(isSelected: false, hasUnread: !expanded && folder.hasUnread, mentions: expanded ? 0 : folder.mentionCount,
                     id: "folder-\(folder.id)", help: folder.name.isEmpty ? folder.guilds.map(\.name).joined(separator: ", ") : folder.name) {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { model.toggleFolder(folder.id) }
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
            .accessibilityHint(LocalizedString.string(expanded ? "a11y.rail.folderExpanded" : "a11y.rail.folderCollapsed"))
            .modifier(RailDraggable(item: .folder(folder.id), isOpenFolder: expanded))
            .contextMenu { folderMenu }
            if expanded {
                ForEach(folder.guilds) { guild in
                    GuildButton(guild: guild, isSelected: model.scope == .guild(guild.id))
                        .modifier(RailDraggable(item: .guild(guild.id), folder: folder.id))
                }
            }
        }
        .padding(.vertical, expanded ? 8 : 0)
        .background {
            if expanded { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.04)).frame(width: 52) }
        }
    }

    @ViewBuilder private var folderMenu: some View {
            Button(LocalizedString.string("menu.markRead"), systemImage: "envelope.open") {
                Task { for guild in folder.guilds { await model.markGuildRead(guild.id) } }
            }
            .disabled(!folder.hasUnread && folder.mentionCount == 0)
            Divider()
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
            let names = Dictionary(model.guildNodes.flatMap(\.allGuilds).map { ($0.id, $0.name) },
                                   uniquingKeysWith: { first, _ in first })
            Menu(LocalizedString.string("rail.folder.move")) {
                ForEach(folders, id: \.key) { folder in
                    Button(folder.title(naming: names)) {
                        Task { await model.moveGuild(guild.id, intoFolder: folder.id) }
                    }
                    .disabled(folder.id == current?.id)
                }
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

private struct RailViewport: Equatable {
    var offset: CGFloat = 0
    var height: CGFloat = 0
    var content: CGFloat = 0
}

/// The drag in progress. Row frames and the pointer are in the rail's content coordinates.
@MainActor @Observable
private final class RailDragModel {
    nonisolated static let space = "PaneCord.rail"

    private(set) var item: RailDragItem?
    private(set) var location: CGPoint = .zero
    private(set) var target: RailDropTarget?
    /// -1 scrolls up, 1 scrolls down.
    private(set) var autoScroll: CGFloat = 0
    @ObservationIgnored var rows: [RailDragItem: RailRow] = [:]
    @ObservationIgnored var viewport = RailViewport()

    func move(_ dragged: RailDragItem, to point: CGPoint) {
        item = dragged
        location = point
        target = RailDrag.target(at: point.y, dragging: dragged, rows: Array(rows.values))
        let visible = point.y - viewport.offset
        autoScroll = visible < 36 ? -1 : visible > viewport.height - 36 ? 1 : 0
    }

    /// The content moved under a pointer that did not.
    func scrolled(by delta: CGFloat) {
        guard let item else { return }
        location.y += delta
        target = RailDrag.target(at: location.y, dragging: item, rows: Array(rows.values))
    }

    func end() -> (RailDragItem, RailDropTarget)? {
        defer { item = nil; target = nil; autoScroll = 0 }
        guard let item, let target else { return nil }
        return (item, target)
    }
}

/// Makes one rail icon draggable and reports where it is drawn. A gesture rather than
/// `onDrag`, which never starts over the icon's button.
private struct RailDraggable: ViewModifier {
    var item: RailDragItem
    var folder: Snowflake? = nil
    var isOpenFolder = false
    @Environment(AppModel.self) private var model
    @Environment(RailDragModel.self) private var drag

    func body(content: Content) -> some View {
        content
            .opacity(drag.item == item ? 0.35 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailDragModel.space)) } action: { frame in
                drag.rows[item] = RailRow(item: item, folder: folder, frame: frame, isOpenFolder: isOpenFolder)
            }
            .onChange(of: isOpenFolder) { drag.rows[item]?.isOpenFolder = isOpenFolder }
            .onDisappear { drag.rows[item] = nil }
            .highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(RailDragModel.space))
                    .onChanged { drag.move(item, to: $0.location) }
                    .onEnded { _ in
                        guard let (item, target) = drag.end() else { return }
                        Task { await model.dropOnRail(item, on: target) }
                    },
                isEnabled: !model.isSavingFolders)
    }
}

/// The insertion line or folder ring, and the icon travelling with the pointer.
private struct RailDragOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(RailDragModel.self) private var drag

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let target = drag.target, let frame = drag.rows[target.item]?.frame {
                if case .onto = target {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(model.appearance.accent.color, lineWidth: 2)
                        .frame(width: LayoutMetrics.railIcon + 8, height: LayoutMetrics.railIcon + 8)
                        .position(x: frame.midX, y: frame.midY)
                } else {
                    let after = if case .after = target { true } else { false }
                    Capsule()
                        .fill(model.appearance.accent.color)
                        .frame(width: LayoutMetrics.railIcon, height: 3)
                        .position(x: frame.midX, y: after ? frame.maxY + 4 : frame.minY - 4)
                }
            }
            if let item = drag.item {
                preview(item)
                    .frame(width: LayoutMetrics.railIcon, height: LayoutMetrics.railIcon)
                    .opacity(0.85)
                    .position(x: drag.location.x, y: drag.location.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func preview(_ item: RailDragItem) -> some View {
        switch item {
        case .guild(let id):
            if let guild = model.guild(id) { GuildIcon(guild: guild, selected: false) }
        case .folder:
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
                .overlay { Image(systemName: "folder.fill").font(.system(size: 18)) }
        }
    }
}
