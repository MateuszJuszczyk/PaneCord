import CoreGraphics
import Testing
@testable import PaneCordKit

@Suite("Server rail drag")
struct RailDragTests {
    /// Two servers, an open folder holding 3 and 4, then a server.
    private let layout = GuildFolderLayout(folders: [
        GuildFolderEntry(guildIDs: [1]),
        GuildFolderEntry(guildIDs: [2]),
        GuildFolderEntry(id: 9, guildIDs: [3, 4]),
        GuildFolderEntry(guildIDs: [5]),
    ])

    private let rows: [RailRow] = [
        RailRow(item: .guild(1), frame: CGRect(x: 0, y: 0, width: 44, height: 44)),
        RailRow(item: .guild(2), frame: CGRect(x: 0, y: 52, width: 44, height: 44)),
        RailRow(item: .folder(9), frame: CGRect(x: 0, y: 104, width: 44, height: 44), isOpenFolder: true),
        RailRow(item: .guild(3), folder: 9, frame: CGRect(x: 0, y: 156, width: 44, height: 44)),
        RailRow(item: .guild(4), folder: 9, frame: CGRect(x: 0, y: 208, width: 44, height: 44)),
        RailRow(item: .guild(5), frame: CGRect(x: 0, y: 268, width: 44, height: 44)),
    ]

    private func dropped(_ item: RailDragItem, at y: CGFloat) -> [[Snowflake]]? {
        var copy = layout
        guard let target = RailDrag.target(at: y, dragging: item, rows: rows), copy.drop(item, on: target) else { return nil }
        return copy.folders.map(\.guildIDs)
    }

    @Test func theMiddleOfARowGroupsAndItsEdgesReorder() {
        #expect(RailDrag.target(at: 74, dragging: .guild(1), rows: rows) == .onto(.guild(2)))
        #expect(RailDrag.target(at: 54, dragging: .guild(5), rows: rows) == .before(.guild(2)))
        #expect(RailDrag.target(at: 94, dragging: .guild(5), rows: rows) == .after(.guild(2)))
        #expect(RailDrag.target(at: 22, dragging: .guild(1), rows: rows) == nil)
    }

    @Test func aServerReordersAndGroups() {
        #expect(dropped(.guild(5), at: 2) == [[5], [1], [2], [3, 4]])
        #expect(dropped(.guild(1), at: 74) == [[2, 1], [3, 4], [5]])
        #expect(dropped(.guild(1), at: 126) == [[2], [3, 4, 1], [5]])
        #expect(dropped(.guild(1), at: 1_000) == [[2], [3, 4], [5], [1]])
    }

    @Test func aServerMovesIntoAroundAndOutOfAFolder() {
        // Under the open folder's tile is the top of the folder.
        #expect(dropped(.guild(1), at: 146) == [[2], [1, 3, 4], [5]])
        // Between the two inner servers.
        #expect(dropped(.guild(5), at: 210) == [[1], [2], [3, 5, 4]])
        // Out of the folder to the top of the rail.
        #expect(dropped(.guild(4), at: 2) == [[4], [1], [2], [3], [5]])
    }

    @Test func aFolderMovesWholeAndNeverNests() {
        #expect(dropped(.folder(9), at: 2) == [[3, 4], [1], [2], [5]])
        #expect(dropped(.folder(9), at: 310) == [[1], [2], [5], [3, 4]])
        #expect(RailDrag.target(at: 74, dragging: .folder(9), rows: rows) != .onto(.guild(2)))
        #expect(RailDrag.target(at: 180, dragging: .folder(9), rows: rows) == nil)
    }

    @Test func emptyingAFolderRemovesIt() {
        var copy = GuildFolderLayout(folders: [
            GuildFolderEntry(id: 9, guildIDs: [3]), GuildFolderEntry(guildIDs: [1]),
        ])
        let moved = copy.drop(.guild(3), on: .after(.guild(1)))
        #expect(moved)
        #expect(copy.folders == [GuildFolderEntry(guildIDs: [1]), GuildFolderEntry(guildIDs: [3])])
    }

    @Test func anUnnamedFolderIsCalledByItsServers() {
        let names: [Snowflake: String] = [1: "Swift", 2: "Rust"]
        #expect(GuildFolderEntry(guildIDs: [1, 2]).title(naming: names) == "Swift, Rust")
        var named = GuildFolderEntry(guildIDs: [1, 2])
        named.name = "Work"
        #expect(named.title(naming: names) == "Work")
        let long = GuildFolderEntry(guildIDs: [3]).title(naming: [3: String(repeating: "a", count: 60)])
        #expect(long.count == 40 && long.hasSuffix("…"))
    }
}
