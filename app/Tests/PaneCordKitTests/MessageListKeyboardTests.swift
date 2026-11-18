import Testing
@testable import PaneCordKit

struct MessageListKeyboardTests {
    private func move(_ key: MessageListKeyboard.Key, _ selection: Int?, rows: Int, page: Int = 5) -> MessageListKeyboard.Move {
        MessageListKeyboard.move(key, selection: selection, rowCount: rows, pageSize: page)
    }

    @Test func arrowsMoveOneRow() {
        #expect(move(.down, 3, rows: 10) == .init(selection: 4, scroll: .row(4)))
        #expect(move(.up, 3, rows: 10) == .init(selection: 2, scroll: .row(2)))
    }

    @Test func pageMovesByOneViewport() {
        #expect(move(.pageDown, 2, rows: 20, page: 5) == .init(selection: 7, scroll: .row(7)))
        #expect(move(.pageUp, 12, rows: 20, page: 5) == .init(selection: 7, scroll: .row(7)))
    }

    @Test func clampsAtBothEnds() {
        #expect(move(.up, 0, rows: 10) == .init(selection: 0, scroll: .none))
        #expect(move(.down, 9, rows: 10) == .init(selection: 9, scroll: .none))
        #expect(move(.pageUp, 1, rows: 10, page: 5) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.pageDown, 8, rows: 10, page: 5) == .init(selection: 9, scroll: .row(9)))
    }

    @Test func emptyListHasNoSelection() {
        for key in MessageListKeyboard.Key.allCases {
            #expect(move(key, nil, rows: 0) == .init(selection: nil, scroll: .none))
            #expect(move(key, 0, rows: 0) == .init(selection: nil, scroll: .none))
        }
    }

    @Test func pageLargerThanListReachesTheEnd() {
        #expect(move(.pageDown, 1, rows: 4, page: 50) == .init(selection: 3, scroll: .row(3)))
        #expect(move(.pageUp, 2, rows: 4, page: 50) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.pageDown, 0, rows: 1, page: 50) == .init(selection: 0, scroll: .none))
    }

    @Test func homeAndEndJumpToTheBounds() {
        #expect(move(.home, 7, rows: 10) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.end, 2, rows: 10) == .init(selection: 9, scroll: .row(9)))
        #expect(move(.home, 0, rows: 10) == .init(selection: 0, scroll: .none))
        #expect(move(.end, 9, rows: 10) == .init(selection: 9, scroll: .none))
    }

    @Test func firstKeyWithoutSelectionPicksAnEnd() {
        #expect(move(.down, nil, rows: 10) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.up, nil, rows: 10) == .init(selection: 9, scroll: .row(9)))
        #expect(move(.pageDown, nil, rows: 10) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.pageUp, nil, rows: 10) == .init(selection: 9, scroll: .row(9)))
        #expect(move(.home, nil, rows: 10) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.end, nil, rows: 10) == .init(selection: 9, scroll: .row(9)))
    }

    @Test func staleSelectionIsClamped() {
        #expect(move(.down, 40, rows: 10) == .init(selection: 9, scroll: .row(9)))
        #expect(move(.up, -3, rows: 10) == .init(selection: 0, scroll: .row(0)))
        #expect(move(.end, 40, rows: 10) == .init(selection: 9, scroll: .row(9)))
    }

    @Test func zeroPageSizeStillMovesOneRow() {
        #expect(move(.pageDown, 2, rows: 10, page: 0) == .init(selection: 3, scroll: .row(3)))
        #expect(move(.pageUp, 2, rows: 10, page: 0) == .init(selection: 1, scroll: .row(1)))
    }
}
