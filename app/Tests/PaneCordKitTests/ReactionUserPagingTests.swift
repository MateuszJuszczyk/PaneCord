import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct ReactionUserPagingTests {
    private func user(_ id: Snowflake) -> User {
        User(id: id, username: "u\(id)", displayName: "User \(id)", avatarHue: 0)
    }

    private func users(_ ids: [Snowflake]) -> [User] { ids.map(user) }

    @Test func aFullPageOffersAnother() {
        let ids = (1...ReactionUserPage.pageSize).map { Snowflake($0) }
        let page = ReactionUserPage.page(users(ids))
        #expect(page.hasMore)
        #expect(page.nextAfter == Snowflake(ReactionUserPage.pageSize))
        #expect(page.users.count == ReactionUserPage.pageSize)
    }

    @Test func aShortPageIsTheLastOne() {
        let page = ReactionUserPage.page(users([1, 2, 3]))
        #expect(!page.hasMore)
        #expect(page.nextAfter == 3)
    }

    @Test func anEmptyPageIsTheLastOneAndHasNoCursor() {
        let page = ReactionUserPage.page([])
        #expect(!page.hasMore)
        #expect(page.nextAfter == nil)
        #expect(page.users.isEmpty)
    }

    @Test func theCursorIsTheLastUserOfThePage() {
        let page = ReactionUserPage.page(users([7, 9, 4]))
        #expect(page.nextAfter == 4, "the cursor is the last row, not the largest id")
    }

    @Test func aCustomLimitDecidesWhatCountsAsFull() {
        #expect(ReactionUserPage.page(users([1, 2]), limit: 2).hasMore)
        #expect(!ReactionUserPage.page(users([1, 2]), limit: 3).hasMore)
    }

    @Test func appendingKeepsTheEarlierRowsInOrder() {
        let first = ReactionUserPage.page(users([1, 2]))
        let second = ReactionUserPage.page(users([3, 4]))
        #expect(ReactionUserPage.append(second, to: first.users).map(\.id) == [1, 2, 3, 4])
    }

    @Test func appendingDropsAUserAlreadyShown() {
        let first = ReactionUserPage.page(users([1, 2]))
        let second = ReactionUserPage.page(users([2, 3]))
        #expect(ReactionUserPage.append(second, to: first.users).map(\.id) == [1, 2, 3])
    }

    @Test func appendingToNothingIsJustThePage() {
        let page = ReactionUserPage.page(users([5, 6]))
        #expect(ReactionUserPage.append(page, to: []).map(\.id) == [5, 6])
    }

    @Test func appendingAnEmptyPageChangesNothing() {
        let existing = users([1, 2])
        #expect(ReactionUserPage.append(ReactionUserPage.page([]), to: existing).map(\.id) == [1, 2])
    }

    @Test func aRepeatedIdInsideOnePageIsKeptOnce() {
        let page = ReactionUserPage.page(users([1, 1, 2]))
        #expect(ReactionUserPage.append(page, to: []).map(\.id) == [1, 2])
    }
}
