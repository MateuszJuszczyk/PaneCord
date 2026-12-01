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
        let page = try await model.service.guildAuditLog(guild: guild, limit: 100, before: nil)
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
        let page = try await model.service.guildAuditLog(guild: guild, limit: 3, before: nil)
        #expect(page.entries.count == 3)
    }

    @Test func beforeCursorPagesBackwards() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let first = try await model.service.guildAuditLog(guild: guild, limit: 5, before: nil)
        let last = try #require(first.entries.last?.id)
        let second = try await model.service.guildAuditLog(guild: guild, limit: 5, before: last)
        #expect(!second.entries.isEmpty)
        #expect(second.entries.allSatisfy { $0.id < last })
        #expect(Set(first.entries.map(\.id)).isDisjoint(with: Set(second.entries.map(\.id))))
    }

    @Test func unknownGuildIsRejected() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await model.service.guildAuditLog(guild: 0, limit: 100, before: nil)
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
