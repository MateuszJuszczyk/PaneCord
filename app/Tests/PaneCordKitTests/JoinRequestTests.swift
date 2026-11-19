import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose join-request calls fail on demand, so the model's error path is
/// reachable without a second service implementation.
private actor RequestsFailingService: DiscordClientService {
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
    func guildJoinRequests(guild: Snowflake, status: JoinRequestStatus, limit: UInt32?,
                           after: String?) async throws -> [GuildJoinRequest] {
        if failing { throw DiscordServiceError.sendFailed("join requests unavailable") }
        return try await base.guildJoinRequests(guild: guild, status: status, limit: limit, after: after)
    }
    func guildJoinRequest(guild: Snowflake, request: String) async throws -> GuildJoinRequest {
        if failing { throw DiscordServiceError.sendFailed("join requests unavailable") }
        return try await base.guildJoinRequest(guild: guild, request: request)
    }
    func actionGuildJoinRequest(guild: Snowflake, request: String,
                                action: JoinRequestAction) async throws -> GuildJoinRequest {
        if failing { throw DiscordServiceError.sendFailed("join requests unavailable") }
        return try await base.actionGuildJoinRequest(guild: guild, request: request, action: action)
    }
    func deleteGuildJoinRequest(guild: Snowflake, request: String) async throws {
        if failing { throw DiscordServiceError.sendFailed("join requests unavailable") }
        try await base.deleteGuildJoinRequest(guild: guild, request: request)
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

@MainActor @Suite struct JoinRequestTests {
    @Test func theMockSeedsThreeWaitingAndOneApproved() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        let waiting = try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                       limit: nil, after: nil)
        #expect(waiting.count == 3)
        #expect(waiting.allSatisfy { $0.isPending })
        #expect(waiting.map(\.id) == ["req-1", "req-2", "req-3"])
        #expect(waiting[0].formResponses.count == 2)
        #expect(waiting[0].formResponses[0].fieldType == "TERMS")
        #expect(waiting[0].formResponses[0].answer == "I agree")
        #expect(waiting[1].formResponses[0].answer == "Design, Swift",
                "a multiple choice joins its values")
        #expect(waiting[2].formResponses.isEmpty)
        #expect(waiting[0].user != nil)

        let approved = try await mock.guildJoinRequests(guild: guild, status: .approved,
                                                        limit: nil, after: nil)
        #expect(approved.count == 1)
        #expect(approved[0].id == "req-4")
        #expect(approved[0].actionedAt != nil)
        #expect(approved[0].actionedByUserID != nil)
        #expect(try await mock.guildJoinRequests(guild: guild, status: .rejected,
                                                 limit: nil, after: nil).isEmpty)
    }

    @Test func theMockServesNoRequestsForAnotherGuild() async throws {
        let mock = MockDiscordClient()
        let guilds = try await mock.guilds().flatMap(\.allGuilds)
        let other = try #require(guilds.dropFirst().first?.id)
        #expect(try await mock.guildJoinRequests(guild: other, status: .submitted,
                                                 limit: nil, after: nil).isEmpty)
    }

    @Test func theMockPagesForwardByRequestID() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        let first = try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                     limit: 2, after: nil)
        #expect(first.map(\.id) == ["req-1", "req-2"])
        let second = try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                      limit: 2, after: "req-2")
        #expect(second.map(\.id) == ["req-3"])
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                 limit: 2, after: "missing")
        }
    }

    @Test func theMockApprovesAndRejectsOnlyAPendingRequest() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let waiting = try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                       limit: nil, after: nil)
        let target = try #require(waiting.first)

        let approved = try await mock.actionGuildJoinRequest(guild: guild, request: target.id,
                                                             action: .approve)
        #expect(approved.applicationStatus == "APPROVED")
        #expect(approved.status == .approved)
        #expect(approved.actionedAt != nil)
        #expect(try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                 limit: nil, after: nil).count == 2,
                "a decided request leaves the waiting list")
        #expect(try await mock.guildJoinRequests(guild: guild, status: .approved,
                                                 limit: nil, after: nil).count == 2)

        // A request that is no longer waiting cannot be decided again.
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.actionGuildJoinRequest(guild: guild, request: target.id, action: .reject)
        }

        let rejected = try await mock.actionGuildJoinRequest(guild: guild, request: "req-2",
                                                             action: .reject)
        #expect(rejected.status == .rejected)
    }

    @Test func theMockWithdrawsARequest() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        try await mock.deleteGuildJoinRequest(guild: guild, request: "req-1")
        #expect(try await mock.guildJoinRequests(guild: guild, status: .submitted,
                                                 limit: nil, after: nil).map(\.id) == ["req-2", "req-3"])
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequest(guild: guild, request: "req-1")
        }
        await #expect(throws: DiscordServiceError.self) {
            try await mock.deleteGuildJoinRequest(guild: guild, request: "req-1")
        }
    }

    @Test func theMockRejectsAnUnknownGuildAndAnOutOfRangeLimit() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequests(guild: 0, status: .submitted, limit: nil, after: nil)
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequests(guild: guild, status: .submitted, limit: 0, after: nil)
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequests(guild: guild, status: .submitted, limit: 101, after: nil)
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.guildJoinRequest(guild: guild, request: "")
        }
    }

    @Test func theStatusRoundTripsThroughItsWireWord() {
        for status in JoinRequestStatus.allCases {
            #expect(JoinRequestStatus(rawValue: status.rawValue) == status)
            #expect(!status.title.isEmpty)
        }
        #expect(JoinRequestStatus(rawValue: "PENDING") == nil)
        #expect(JoinRequestStatus.submitted.rawValue == "SUBMITTED")
        #expect(JoinRequestStatus.approved.rawValue == "APPROVED")
        #expect(JoinRequestStatus.rejected.rawValue == "REJECTED")
    }

    @Test func theApplicantNameFallsBackThroughTheUserThenTheID() {
        let user = User(id: 9, username: "applicant", displayName: "Applicant Name", avatarHue: 0.5)
        #expect(GuildJoinRequest(id: "a", user: user).applicantName == "Applicant Name")

        var nameless = user
        nameless.displayName = ""
        #expect(GuildJoinRequest(id: "a", user: nameless).applicantName == "applicant")

        #expect(GuildJoinRequest(id: "a", userID: 9).applicantName == "#9")
        #expect(GuildJoinRequest(id: "a").applicantName
                == LocalizedString.string("members.requests.unknownApplicant"))
    }

    @Test func onlyASubmittedRequestIsPending() {
        #expect(GuildJoinRequest(id: "a", applicationStatus: "SUBMITTED").isPending)
        #expect(!GuildJoinRequest(id: "a", applicationStatus: "APPROVED").isPending)
        #expect(!GuildJoinRequest(id: "a", applicationStatus: "REJECTED").isPending)
        #expect(!GuildJoinRequest(id: "a", applicationStatus: "OTHER").isPending)
        #expect(GuildJoinRequest(id: "a", applicationStatus: "OTHER").status == nil)
    }

    @Test func theModelCachesAPagePerStatus() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        #expect(model.joinRequests(guild: guild, status: .submitted).isEmpty)
        await model.loadJoinRequests(guild: guild, status: .submitted)
        #expect(model.joinRequestError == nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).count == 3)
        #expect(model.joinRequests(guild: guild, status: .approved).isEmpty,
                "another status is not filled by this read")

        await model.loadJoinRequests(guild: guild, status: .approved)
        #expect(model.joinRequests(guild: guild, status: .approved).count == 1)
        #expect(model.isLoadingJoinRequests == false)
    }

    @Test func theModelMovesADecidedRequestBetweenPages() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadJoinRequests(guild: guild, status: .submitted)
        await model.loadJoinRequests(guild: guild, status: .approved)
        let target = try #require(model.joinRequests(guild: guild, status: .submitted).first)

        let decided = await model.decideJoinRequest(target, guild: guild, action: .approve)
        #expect(decided)
        #expect(model.joinRequestError == nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).count == 2)
        #expect(model.joinRequests(guild: guild, status: .approved).count == 2)
        #expect(model.joinRequests(guild: guild, status: .approved).first?.id == target.id,
                "the decided request lands at the top of its new page")
    }

    @Test func theModelDropsAWithdrawnRequestFromEveryPage() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadJoinRequests(guild: guild, status: .submitted)
        let target = try #require(model.joinRequests(guild: guild, status: .submitted).first)

        let withdrawn = await model.deleteJoinRequest(target, guild: guild)
        #expect(withdrawn)
        #expect(model.joinRequestError == nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).contains { $0.id == target.id } == false)
    }

    @Test func theModelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = RequestsFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadJoinRequests(guild: guild, status: .submitted)
        #expect(model.joinRequestError != nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).isEmpty)

        await service.setFailing(false)
        await model.loadJoinRequests(guild: guild, status: .submitted)
        #expect(model.joinRequestError == nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).count == 3)

        await service.setFailing(true)
        let target = try #require(model.joinRequests(guild: guild, status: .submitted).first)
        #expect(await model.decideJoinRequest(target, guild: guild, action: .approve) == false)
        #expect(model.joinRequestError != nil)
        #expect(model.joinRequests(guild: guild, status: .submitted).count == 3,
                "a failed decision leaves the page alone")
    }

    @Test func theModelRejectsAZeroGuildWithoutCallingTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadJoinRequests(guild: 0, status: .submitted)
        #expect(model.joinRequestError != nil)
        #expect(await model.decideJoinRequest(GuildJoinRequest(id: "a"), guild: 0, action: .approve) == false)
        #expect(await model.deleteJoinRequest(GuildJoinRequest(id: "a"), guild: 0) == false)
    }

    @Test func theProjectionMapsEveryField() throws {
        let request = CoreDiscordClient.joinRequest(GuildJoinRequestView(
            id: "req_abc-1", guildId: 5, userId: 9,
            createdAt: "2026-05-01T18:00:00Z", actionedAt: "2026-05-02T09:00:00Z",
            actionedByUserId: 1, interviewChannelId: 7, applicationStatus: "APPROVED",
            formResponses: [JoinRequestFormResponseView(fieldType: "TERMS", label: "Rules",
                                                        values: ["I agree"])],
            user: AccountUser(id: 9, username: "applicant", displayName: "Applicant",
                              bot: false, avatarUrl: nil, status: nil, activities: [],
                              activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil)))

        #expect(request.id == "req_abc-1")
        #expect(request.guildID == 5)
        #expect(request.userID == 9)
        #expect(request.createdAt != nil)
        #expect(request.actionedAt != nil)
        #expect(request.actionedByUserID == 1)
        #expect(request.interviewChannelID == 7)
        #expect(request.applicationStatus == "APPROVED")
        #expect(request.status == .approved)
        #expect(request.formResponses == [JoinRequestFormResponse(fieldType: "TERMS", label: "Rules",
                                                                  values: ["I agree"])])
        #expect(request.user?.id == 9)
        #expect(request.user?.username == "applicant")
    }

    @Test func theProjectionToleratesAnEmptyView() throws {
        let request = CoreDiscordClient.joinRequest(GuildJoinRequestView(
            id: "req_2", guildId: nil, userId: nil, createdAt: nil, actionedAt: nil,
            actionedByUserId: nil, interviewChannelId: nil, applicationStatus: "SUBMITTED",
            formResponses: [], user: nil))

        #expect(request.guildID == nil)
        #expect(request.userID == nil)
        #expect(request.createdAt == nil)
        #expect(request.actionedAt == nil)
        #expect(request.formResponses.isEmpty)
        #expect(request.user == nil)
        #expect(request.isPending)
    }

    @Test func theStatusAndActionMapToTheirFFIValues() {
        #expect(CoreDiscordClient.joinRequestStatus(.submitted) == .submitted)
        #expect(CoreDiscordClient.joinRequestStatus(.approved) == .approved)
        #expect(CoreDiscordClient.joinRequestStatus(.rejected) == .rejected)
        #expect(CoreDiscordClient.joinRequestAction(.approve) == .approve)
        #expect(CoreDiscordClient.joinRequestAction(.reject) == .reject)
    }
}
