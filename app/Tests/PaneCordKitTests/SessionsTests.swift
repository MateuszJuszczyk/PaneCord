import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose session calls fail on demand, so the error path is reachable.
private actor SessionsFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true

    func setFailing(_ value: Bool) { failing = value }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func activeSessions() async throws -> [ActiveSession] {
        if failing { throw DiscordServiceError.sendFailed("sessions unavailable") }
        return try await base.activeSessions()
    }
    func revokeSession(_ session: String) async throws {
        if failing { throw DiscordServiceError.sendFailed("sessions unavailable") }
        try await base.revokeSession(session)
    }
    func authorizedApplications() async throws -> [AuthorizedApplication] {
        if failing { throw DiscordServiceError.sendFailed("sessions unavailable") }
        return try await base.authorizedApplications()
    }
    func revokeAuthorizedApplication(_ application: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("sessions unavailable") }
        try await base.revokeAuthorizedApplication(application)
    }
}

/// Implements only the required surface, so the session methods fall back to the protocol defaults.
private struct BareService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@MainActor @Suite struct SessionsTests {
    @Test func mockSeedsThreeSessionsWithOneCurrent() async throws {
        let mock = MockDiscordClient()
        let sessions = try await mock.activeSessions()

        #expect(sessions.count == 3)
        #expect(sessions.filter(\.isCurrent).count == 1)
        let current = try #require(sessions.first { $0.isCurrent })
        #expect(current.client == "PaneCord")
        #expect(current.detail.contains("macOS"))
        #expect(Set(sessions.map(\.id)).count == sessions.count, "every session has its own id")
        #expect(sessions.allSatisfy { !$0.id.isEmpty })
    }

    @Test func mockSeedsTwoAuthorizedApplications() async throws {
        let mock = MockDiscordClient()
        let applications = try await mock.authorizedApplications()

        #expect(applications.count == 2)
        #expect(applications.contains { $0.isBot })
        #expect(applications.contains { !$0.isBot })
        #expect(applications.allSatisfy { !$0.scopes.isEmpty })
        #expect(applications.allSatisfy { $0.scopeSummary != nil })
        #expect(Set(applications.map(\.id)).count == applications.count)
    }

    @Test func mockRevokeRemovesExactlyOneSession() async throws {
        let mock = MockDiscordClient()
        let before = try await mock.activeSessions()
        let target = try #require(before.first { !$0.isCurrent })

        try await mock.revokeSession(target.id)
        let after = try await mock.activeSessions()
        #expect(after.count == before.count - 1)
        #expect(after.contains { $0.id == target.id } == false)
        #expect(after.contains { $0.isCurrent }, "the current session survives")
    }

    @Test func mockRevokeRemovesExactlyOneApplication() async throws {
        let mock = MockDiscordClient()
        let before = try await mock.authorizedApplications()
        let target = try #require(before.first)

        try await mock.revokeAuthorizedApplication(target.id)
        let after = try await mock.authorizedApplications()
        #expect(after.count == before.count - 1)
        #expect(after.contains { $0.id == target.id } == false)
    }

    @Test func mockRefusesToRevokeTheCurrentSession() async throws {
        let mock = MockDiscordClient()
        let current = try #require(try await mock.activeSessions().first { $0.isCurrent })

        await #expect(throws: DiscordServiceError.sendFailed("current session")) {
            try await mock.revokeSession(current.id)
        }
        #expect(try await mock.activeSessions().count == 3, "a rejected call changes nothing")
    }

    @Test func mockRejectsUnknownAndEmptyIDs() async throws {
        let mock = MockDiscordClient()

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.revokeSession("")
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.revokeSession("no-such-session")
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.revokeAuthorizedApplication(0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.revokeAuthorizedApplication(42)
        }
        #expect(try await mock.activeSessions().count == 3)
        #expect(try await mock.authorizedApplications().count == 2)
    }

    @Test func modelLoadsBothLists() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadSessions()
        #expect(model.sessionsError == nil)
        #expect(model.activeSessions.count == 3)
        #expect(model.authorizedApplications.count == 2)
        #expect(model.isLoadingSessions == false)
    }

    @Test func modelRevokeRemovesExactlyOneRow() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadSessions()
        let target = try #require(model.activeSessions.first { !$0.isCurrent })
        let application = try #require(model.authorizedApplications.first)

        await model.revokeSession(target.id)
        #expect(model.sessionsError == nil)
        #expect(model.activeSessions.count == 2)
        #expect(model.activeSessions.contains { $0.id == target.id } == false)
        #expect(model.authorizedApplications.count == 2, "a session revoke leaves the apps alone")

        await model.revokeAuthorizedApplication(application.id)
        #expect(model.sessionsError == nil)
        #expect(model.authorizedApplications.count == 1)
        #expect(model.authorizedApplications.contains { $0.id == application.id } == false)
        #expect(model.activeSessions.count == 2, "an app revoke leaves the sessions alone")
    }

    @Test func modelNeverRevokesTheCurrentSession() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadSessions()
        let current = try #require(model.activeSessions.first { $0.isCurrent })

        await model.revokeSession(current.id)
        #expect(model.sessionsError != nil)
        #expect(model.activeSessions.count == 3, "the current session is never revoked")
        #expect(model.activeSessions.contains { $0.id == current.id })
    }

    @Test func modelRejectsARowItNeverLoaded() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.revokeSession("no-such-session")
        #expect(model.sessionsError != nil)
        await model.revokeAuthorizedApplication(42)
        #expect(model.sessionsError != nil)
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = SessionsFailingService()
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadSessions()
        #expect(model.sessionsError != nil)
        #expect(model.activeSessions.isEmpty, "a failed load caches nothing")
        #expect(model.authorizedApplications.isEmpty, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadSessions()
        #expect(model.sessionsError == nil)
        let target = try #require(model.activeSessions.first { !$0.isCurrent })
        let application = try #require(model.authorizedApplications.first)

        await service.setFailing(true)
        await model.revokeSession(target.id)
        #expect(model.sessionsError != nil)
        #expect(model.activeSessions.count == 3, "a failed revoke changes nothing")

        await service.setFailing(true)
        await model.revokeAuthorizedApplication(application.id)
        #expect(model.sessionsError != nil)
        #expect(model.authorizedApplications.count == 2, "a failed revoke changes nothing")

        await service.setFailing(false)
        await model.revokeSession(target.id)
        #expect(model.sessionsError == nil)
        #expect(model.activeSessions.count == 2)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async throws {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.activeSessions()
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.revokeSession("abc")
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.authorizedApplications()
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.revokeAuthorizedApplication(1)
        }
    }
}
