import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct AuditLogTests {
    private func firstGuildID(_ model: AppModel) -> Snowflake? {
        for node in model.guildNodes {
            if case .guild(let value) = node { return value.id }
        }
        return nil
    }

    @Test func mockPageIsBoundedAndProjectsActors() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildAuditLog(guild: guild, limit: 100, filter: AuditLogFilter())
        #expect(!page.entries.isEmpty)
        #expect(page.entries.count <= 100)
        #expect(!page.users.isEmpty)
        let actors = Set(page.users.map(\.id))
        #expect(page.entries.allSatisfy { entry in entry.userID.map(actors.contains) ?? false })
        #expect(page.entries.contains { $0.reason != nil })
    }

    @Test func limitIsHonoured() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildAuditLog(guild: guild, limit: 3, filter: AuditLogFilter())
        #expect(page.entries.count == 3)
    }

    @Test func beforeCursorPagesBackwards() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let first = try await model.service.guildAuditLog(guild: guild, limit: 5, filter: AuditLogFilter())
        let last = try #require(first.entries.last?.id)
        let second = try await model.service.guildAuditLog(guild: guild, limit: 5, filter: AuditLogFilter(before: last))
        #expect(!second.entries.isEmpty)
        #expect(second.entries.allSatisfy { $0.id < last })
        #expect(Set(first.entries.map(\.id)).isDisjoint(with: Set(second.entries.map(\.id))))
    }

    @Test func theActorFilterNarrowsThePage() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let all = try await model.service.guildAuditLog(guild: guild, limit: 24, filter: AuditLogFilter())
        let actor = try #require(all.entries.first?.userID)
        let filtered = try await model.service.guildAuditLog(
            guild: guild, limit: 24, filter: AuditLogFilter(userID: actor))
        #expect(!filtered.entries.isEmpty)
        #expect(filtered.entries.allSatisfy { $0.userID == actor })
        #expect(filtered.entries.count <= all.entries.count)
    }

    @Test func theActionFilterNarrowsThePage() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let filtered = try await model.service.guildAuditLog(
            guild: guild, limit: 24, filter: AuditLogFilter(actionType: 25))
        #expect(!filtered.entries.isEmpty)
        #expect(filtered.entries.allSatisfy { $0.actionType == 25 })
    }

    @Test func theAfterCursorKeepsOnlyNewerEntries() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let all = try await model.service.guildAuditLog(guild: guild, limit: 10, filter: AuditLogFilter())
        let cursor = try #require(all.entries.dropFirst(3).first?.id)
        let newer = try await model.service.guildAuditLog(
            guild: guild, limit: 10, filter: AuditLogFilter(after: cursor))
        #expect(!newer.entries.isEmpty)
        #expect(newer.entries.allSatisfy { $0.id > cursor })
        #expect(newer.entries.count < all.entries.count)
    }

    @Test func anImpossibleFilterIsRejected() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        for filter in [AuditLogFilter(userID: 0), AuditLogFilter(actionType: 0),
                       AuditLogFilter(actionType: 1001), AuditLogFilter(before: 0),
                       AuditLogFilter(after: 0)] {
            await #expect(throws: DiscordServiceError.self) {
                _ = try await model.service.guildAuditLog(guild: 1, limit: 10, filter: filter)
            }
        }
    }

    @Test func theFilterKnowsWhenItIsEmptyAndKeepsItsCursor() {
        #expect(AuditLogFilter().isEmpty)
        #expect(!AuditLogFilter(userID: 2).isEmpty)
        #expect(!AuditLogFilter(actionType: 25).isEmpty)
        #expect(!AuditLogFilter(before: 9).isEmpty)
        #expect(!AuditLogFilter(after: 9).isEmpty)
        let paged = AuditLogFilter(userID: 2, actionType: 25, after: 7).paging(before: 900)
        #expect(paged.userID == 2)
        #expect(paged.actionType == 25)
        #expect(paged.after == 7)
        #expect(paged.before == 900)
    }

    @Test func unknownGuildIsRejected() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await model.service.guildAuditLog(guild: 0, limit: 100, filter: AuditLogFilter())
        }
    }

    @Test func timestampComesFromTheSnowflake() {
        // 1_420_070_400_000 ms is the Discord epoch, so a zero timestamp part is 2015-01-01.
        let entry = AuditLogEntry(id: 0, actionType: 10, userID: nil, targetID: nil, reason: nil)
        #expect(entry.timestamp == Date(timeIntervalSince1970: 1_420_070_400))
    }

    @Test func knownActionsAreNamedAndUnknownOnesFallBack() {
        #expect(AuditLogView.actionName(10) == "Channel Created")
        #expect(AuditLogView.actionName(22) == "Member Banned")
        #expect(AuditLogView.actionName(80) == "Member Timed Out")
        #expect(AuditLogView.actionName(9_999) == "Action 9999")
    }
}
