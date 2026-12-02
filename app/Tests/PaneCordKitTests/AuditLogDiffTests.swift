import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct AuditLogDiffTests {
    private func firstGuildID(_ model: AppModel) -> Snowflake? {
        for node in model.guildNodes {
            if case .guild(let value) = node { return value.id }
        }
        return nil
    }

    @Test func mockSeedsEveryKindOfChange() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildAuditLog(guild: guild, limit: 100, filter: AuditLogFilter())
        let changes = page.entries.flatMap(\.changes)
        #expect(changes.contains { $0.key == "color" && $0.oldValue == "0" && $0.newValue == "3447003" })
        #expect(changes.contains { $0.key == "name" && $0.oldValue == "general" && $0.newValue == "welcome" })
        #expect(changes.contains { $0.key == "$add" && $0.oldValue == nil && $0.newValue == "Moderator" })
        #expect(changes.contains { $0.key == "$remove" && $0.oldValue == "Moderator" && $0.newValue == nil })
        #expect(page.entries.contains { $0.options?.contains("\"count\":\"5\"") == true })
    }

    @Test func coreProjectionMapsBothSidesAndOptions() {
        let view = AuditLogEntryView(
            id: 42, actionType: 31, userId: 7, targetId: "9", reason: "Routine cleanup",
            changes: [AuditLogChangeView(key: "color", oldValue: "0", newValue: "3447003"),
                      AuditLogChangeView(key: "$remove", oldValue: "Moderator", newValue: nil)],
            options: "{\"count\":\"5\"}")
        let entry = CoreDiscordClient.auditLogEntry(view)
        #expect(entry.id == 42)
        #expect(entry.actionType == 31)
        #expect(entry.userID == 7)
        #expect(entry.targetID == "9")
        #expect(entry.reason == "Routine cleanup")
        #expect(entry.changes.count == 2)
        #expect(entry.changes[0].key == "color")
        #expect(entry.changes[0].oldValue == "0")
        #expect(entry.changes[0].newValue == "3447003")
        #expect(entry.changes[1].oldValue == "Moderator")
        #expect(entry.changes[1].newValue == nil)
        #expect(entry.options == "{\"count\":\"5\"}")
    }

    @Test func coreProjectionKeepsAnEntryWithoutChanges() {
        let view = AuditLogEntryView(id: 1, actionType: 10, userId: nil, targetId: nil, reason: nil,
                                     changes: [], options: nil)
        let entry = CoreDiscordClient.auditLogEntry(view)
        #expect(entry.changes.isEmpty)
        #expect(entry.options == nil)
    }

    @Test func wellKnownKeysAreLabelled() {
        #expect(AuditLogView.changeLabel("name") == "Name")
        #expect(AuditLogView.changeLabel("color") == "Color")
        #expect(AuditLogView.changeLabel("permissions") == "Permissions")
        #expect(AuditLogView.changeLabel("hoist") == "Hoisted")
        #expect(AuditLogView.changeLabel("mentionable") == "Mentionable")
        #expect(AuditLogView.changeLabel("topic") == "Topic")
        #expect(AuditLogView.changeLabel("nsfw") == "NSFW")
        #expect(AuditLogView.changeLabel("bitrate") == "Bitrate")
        #expect(AuditLogView.changeLabel("user_limit") == "User Limit")
        #expect(AuditLogView.changeLabel("slowmode_seconds") == "Slowmode")
        #expect(AuditLogView.changeLabel("$add") == "Role Added")
        #expect(AuditLogView.changeLabel("$remove") == "Role Removed")
    }

    @Test func unknownKeysFallBackToTheRawKey() {
        #expect(AuditLogView.changeLabel("afk_channel_id") == "afk_channel_id")
        #expect(AuditLogView.changeLabel("$unknown") == "$unknown")
    }

    @Test func entryWithoutChangesRendersNothingExtra() {
        let entry = AuditLogEntry(id: 0, actionType: 10, userID: nil, targetID: nil, reason: nil)
        #expect(entry.changes.isEmpty)
        #expect(entry.options == nil)
    }

    @Test func mockPageCarriesAnEntryWithoutChanges() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildAuditLog(guild: guild, limit: 100, filter: AuditLogFilter())
        #expect(page.entries.contains { $0.changes.isEmpty && $0.options == nil })
    }
}
