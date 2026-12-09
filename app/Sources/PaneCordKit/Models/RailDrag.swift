import CoreGraphics

/// What the pointer is carrying on the server rail.
enum RailDragItem: Hashable {
    case guild(Snowflake)
    case folder(Snowflake)
}

/// Where a drop would land.
enum RailDropTarget: Equatable {
    case before(RailDragItem)
    case after(RailDragItem)
    /// On top of a server (makes a folder) or of a folder (joins it).
    case onto(RailDragItem)

    var item: RailDragItem {
        switch self { case .before(let item), .after(let item), .onto(let item): item }
    }
}

/// One drawn rail icon: a server, or a folder's own tile.
struct RailRow: Equatable {
    var item: RailDragItem
    /// The open folder a server is drawn inside.
    var folder: Snowflake?
    var frame: CGRect
    var isOpenFolder = false
}

enum RailDrag {
    /// The share of a row, from each edge, that means "between" rather than "on top".
    private static let edge: CGFloat = 0.28

    static func target(at y: CGFloat, dragging: RailDragItem, rows: [RailRow]) -> RailDropTarget? {
        let sorted = rows.sorted { $0.frame.minY < $1.frame.minY }
        guard let row = sorted.min(by: { distance(y, $0.frame) < distance(y, $1.frame) }) else { return nil }
        if row.item == dragging { return nil }
        let position = row.frame.height > 0 ? (y - row.frame.minY) / row.frame.height : 0.5
        switch dragging {
        case .folder(let id):
            // A folder cannot go inside another one, so an inner row stands for its folder.
            if let parent = row.folder {
                return parent == id ? nil : .after(.folder(parent))
            }
            return position < 0.5 ? .before(row.item) : .after(row.item)
        case .guild:
            if position > edge, position < 1 - edge, row.folder == nil { return .onto(row.item) }
            if position < 0.5 { return .before(row.item) }
            // Just under an open folder's tile is the top of that folder.
            if row.isOpenFolder, case .folder(let id) = row.item,
               let first = sorted.first(where: { $0.folder == id }) {
                return first.item == dragging ? nil : .before(first.item)
            }
            return .after(row.item)
        }
    }

    private static func distance(_ y: CGFloat, _ frame: CGRect) -> CGFloat {
        max(frame.minY - y, 0, y - frame.maxY)
    }
}

extension GuildFolderLayout {
    /// Applies one drag. Returns false when it names something the layout does not hold or
    /// would change nothing.
    mutating func drop(_ item: RailDragItem, on target: RailDropTarget) -> Bool {
        let before = folders
        guard item != target.item, entryIndex(of: item) != nil, entryIndex(of: target.item) != nil else { return false }
        switch item {
        case .folder:
            if case .onto = target { return false }
            guard let from = entryIndex(of: item), from != entryIndex(of: target.item) else { return false }
            let entry = folders.remove(at: from)
            guard let reference = entryIndex(of: target.item) else { folders = before; return false }
            if case .after = target { folders.insert(entry, at: reference + 1) } else { folders.insert(entry, at: reference) }
        case .guild(let guild):
            switch target {
            case .onto(.folder(let folder)):
                guard move(guild: guild, into: folder) != nil else { return false }
            case .onto(.guild(let other)):
                guard let index = entryIndex(of: target.item) else { return false }
                if let folder = folders[index].id {
                    guard move(guild: guild, into: folder) != nil else { return false }
                } else {
                    let id = nextFolderID
                    folders[index] = GuildFolderEntry(id: id, guildIDs: [other, guild])
                    remove(guild, keeping: id)
                }
            case .before(let reference), .after(let reference):
                var offset = 0
                if case .after = target { offset = 1 }
                remove(guild, keeping: nil)
                guard let index = entryIndex(of: reference) else { folders = before; return false }
                if case .guild(let other) = reference, folders[index].isFolder,
                   let position = folders[index].guildIDs.firstIndex(of: other) {
                    folders[index].guildIDs.insert(guild, at: position + offset)
                } else {
                    folders.insert(GuildFolderEntry(guildIDs: [guild]), at: index + offset)
                }
            }
        }
        return folders != before
    }

    private func entryIndex(of item: RailDragItem) -> Int? {
        switch item {
        case .folder(let id): folders.firstIndex { $0.id == id }
        case .guild(let id): folders.firstIndex { $0.guildIDs.contains(id) }
        }
    }

    /// Takes a server out of every entry but the kept folder and drops emptied entries.
    private mutating func remove(_ guild: Snowflake, keeping: Snowflake?) {
        for index in folders.indices where keeping == nil || folders[index].id != keeping {
            folders[index].guildIDs.removeAll { $0 == guild }
        }
        folders.removeAll { $0.guildIDs.isEmpty }
    }
}

extension GuildFolderEntry {
    /// Discord lets a folder go unnamed; then, as Discord does, it is called by its servers.
    func title(naming guilds: [Snowflake: String]) -> String {
        if let name, !name.isEmpty { return name }
        let names = guildIDs.compactMap { guilds[$0] }.joined(separator: ", ")
        return names.count > 40 ? names.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : names
    }
}
