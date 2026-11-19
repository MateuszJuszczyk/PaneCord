import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct MemberSearchTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    private func guild(_ model: AppModel) -> Snowflake {
        model.guildNodes.first?.id ?? 0
    }

    @Test func aNameQueryMatchesDisplayNameAndUsername() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let all = try await model.service.searchMembers(guild: guild, filter: MemberSearchFilter())
        #expect(!all.members.isEmpty)
        let target = try #require(all.members.first)
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(query: target.user.username))
        #expect(page.members.contains { $0.id == target.id })
        #expect(page.total >= 1)
    }

    @Test func anEmptyFilterListsTheWholeGuild() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let page = try await model.service.searchMembers(guild: guild, filter: MemberSearchFilter())
        #expect(page.total == page.members.count)
        #expect(page.next == nil, "a guild that fits one page has no cursor")
    }

    @Test func aRoleFilterNarrowsToHolders() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let roles = try await model.service.guildRoles(guild: guild)
        let role = try #require(roles.first { $0.id != guild })
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter.holding(role.id))
        #expect(page.members.allSatisfy { $0.roles.contains { $0.id == role.id } })
    }

    @Test func aRoleNobodyHoldsReturnsAnEmptyPage() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter.holding(999_999))
        #expect(page.members.isEmpty)
        #expect(page.total == 0)
        #expect(page.next == nil)
    }

    @Test func aJoinDateFilterExcludesOlderMembers() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let all = try await model.service.searchMembers(guild: guild, filter: MemberSearchFilter())
        let dates = all.members.compactMap { MockDiscordClient.mockJoinedAt($0) }
        let median = try #require(dates.sorted().dropFirst(dates.count / 2).first)
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(joinedAfter: median))
        #expect(page.members.count < all.members.count)
        #expect(page.members.allSatisfy { member in
            MockDiscordClient.mockJoinedAt(member).map { $0 >= median } ?? false
        })
    }

    @Test func sortingByUsernameIsAlphabetical() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(sort: .username))
        let names = page.members.map { $0.user.username.lowercased() }
        #expect(names == names.sorted())
    }

    @Test func sortingByJoinDateOrdersBothDirections() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let oldest = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(sort: .joinedAt))
        let newest = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(sort: .joinedAtDescending))
        let oldestDates = oldest.members.compactMap { MockDiscordClient.mockJoinedAt($0) }
        let newestDates = newest.members.compactMap { MockDiscordClient.mockJoinedAt($0) }
        #expect(oldestDates == oldestDates.sorted())
        #expect(newestDates == newestDates.sorted(by: >))
    }

    @Test func aCursorSkipsTheMembersAlreadySeen() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let all = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(sort: .username))
        let first = try #require(all.members.first)
        let cursor = MemberSearchCursor(
            userID: first.id, joinedAt: try #require(MockDiscordClient.mockJoinedAt(first)))
        let rest = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter(sort: .username, after: cursor))
        #expect(!rest.members.contains { $0.id == first.id })
        #expect(rest.members.count == all.members.count - 1)
        #expect(rest.total == all.total, "the total counts every match, not the page")
    }

    @Test func guildZeroIsRejected() async throws {
        let model = await self.model()
        await #expect(throws: (any Error).self) {
            _ = try await model.service.searchMembers(guild: 0, filter: MemberSearchFilter())
        }
        #expect(await model.searchMembers(guild: 0, filter: MemberSearchFilter()).members.isEmpty)
    }

    @Test func anEmptyPageReportsNoMore() {
        #expect(MemberSearchPage.empty.members.isEmpty)
        #expect(MemberSearchPage.empty.total == 0)
        #expect(!MemberSearchPage.empty.hasMore)
        let cursor = MemberSearchCursor(userID: 1, joinedAt: Date(timeIntervalSince1970: 0))
        #expect(MemberSearchPage(members: [], total: 3, next: cursor).hasMore)
    }

    @Test func membersHoldingWalksEveryPage() async throws {
        let model = await self.model()
        let guild = self.guild(model)
        let roles = try await model.service.guildRoles(guild: guild)
        let role = try #require(roles.first { $0.id != guild })
        let holders = await model.membersHolding(role: role.id, guild: guild)
        let page = try await model.service.searchMembers(
            guild: guild, filter: MemberSearchFilter.holding(role.id))
        #expect(holders.count == page.total)
        #expect(Set(holders.map(\.id)).count == holders.count, "no member is listed twice")
    }

    @Test func aFilterKnowsWhenItIsEmpty() {
        #expect(MemberSearchFilter().isEmpty)
        #expect(MemberSearchFilter(query: "   ").isEmpty)
        #expect(!MemberSearchFilter(query: "maya").isEmpty)
        #expect(!MemberSearchFilter.holding(5).isEmpty)
        #expect(!MemberSearchFilter(joinedAfter: Date()).isEmpty)
    }

    @Test func sortCasesCarryDiscordsWireValues() {
        #expect(MemberSearchSort.relevance.rawValue == 1)
        #expect(MemberSearchSort.joinedAt.rawValue == 2)
        #expect(MemberSearchSort.joinedAtDescending.rawValue == 3)
        #expect(MemberSearchSort.username.rawValue == 4)
        #expect(MemberSearchSort.allCases.count == 4)
    }
}
