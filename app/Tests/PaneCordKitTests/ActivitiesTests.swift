import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose activity calls fail on demand, so the error path is reachable.
private actor ActivityFailingService: DiscordClientService {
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
    func embeddedApplications(guild: Snowflake?) async throws -> [EmbeddedApplication] {
        if failing { throw DiscordServiceError.sendFailed("activities unavailable") }
        return try await base.embeddedApplications(guild: guild)
    }
    func createActivityInvite(channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int) async throws -> ActivityInvite {
        if failing { throw DiscordServiceError.sendFailed("activities unavailable") }
        return try await base.createActivityInvite(channel: channel, application: application,
                                                   maxAge: maxAge, maxUses: maxUses)
    }
}

/// Implements only the required surface, so the activity methods fall back to the protocol
/// defaults.
private struct BareActivityService: DiscordClientService {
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

@MainActor @Suite struct ActivitiesTests {
    private func firstChannel(_ service: any DiscordClientService) async throws -> Snowflake {
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first)
        return try #require(try await service.channels(guild: guild.id).first).id
    }

    @Test func mockSeedsADeterministicApplicationList() async throws {
        let mock = MockDiscordClient()
        let applications = try await mock.embeddedApplications(guild: nil)

        #expect(applications.count == 3)
        #expect(Set(applications.map(\.id)).count == 3, "every application has its own id")
        #expect(applications == (try await mock.embeddedApplications(guild: nil)), "the list is deterministic")
        #expect(applications.contains { $0.icon == nil }, "the icon fallback is reachable")
        #expect(applications.contains { $0.icon != nil })
    }

    @Test func iconURLIsBuiltFromTheHashAndAbsentWithoutOne() {
        let withIcon = EmbeddedApplication(id: 42, name: "A", icon: "abc")
        #expect(withIcon.iconURL?.absoluteString == "https://cdn.discordapp.com/app-icons/42/abc.png?size=128")

        #expect(EmbeddedApplication(id: 42, name: "A").iconURL == nil)
        #expect(EmbeddedApplication(id: 42, name: "A", icon: "").iconURL == nil,
                "an empty hash is not a URL")
    }

    @Test func subtitlePrefersTheSummaryAndFallsBackToTheDescription() {
        #expect(EmbeddedApplication(id: 1, name: "A", description: "long", summary: "short").subtitle == "short")
        #expect(EmbeddedApplication(id: 1, name: "A", description: "long").subtitle == "long")
        #expect(EmbeddedApplication(id: 1, name: "A").subtitle.isEmpty)
    }

    @Test func inviteLimitsAcceptTheDefaultsAndRejectOutOfRange() {
        #expect(ActivityInviteLimits.rejection(maxAge: ActivityInviteLimits.defaultAge,
                                               maxUses: ActivityInviteLimits.defaultUses) == nil)
        #expect(ActivityInviteLimits.rejection(maxAge: 0, maxUses: 0) == nil)
        #expect(ActivityInviteLimits.rejection(maxAge: ActivityInviteLimits.maximumAge,
                                               maxUses: ActivityInviteLimits.maximumUses) == nil)

        #expect(ActivityInviteLimits.rejection(maxAge: -1, maxUses: 0) != nil)
        #expect(ActivityInviteLimits.rejection(maxAge: ActivityInviteLimits.maximumAge + 1, maxUses: 0) != nil)
        #expect(ActivityInviteLimits.rejection(maxAge: 0, maxUses: -1) != nil)
        #expect(ActivityInviteLimits.rejection(maxAge: 0, maxUses: ActivityInviteLimits.maximumUses + 1) != nil)
    }

    @Test func mockCreateReturnsAnInviteAndRecordsTheCall() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstChannel(mock)
        let application = try #require(try await mock.embeddedApplications(guild: nil).first)

        let invite = try await mock.createActivityInvite(channel: channel, application: application.id,
                                                         maxAge: 600, maxUses: 5)
        #expect(invite.applicationID == application.id)
        #expect(invite.code.isEmpty == false)
        #expect(invite.url?.absoluteString == "https://discord.gg/\(invite.code)")

        let recorded = try #require(await mock.lastActivityInvite)
        #expect(recorded.channel == channel)
        #expect(recorded.application == application.id)
        #expect(recorded.maxAge == 600)
        #expect(recorded.maxUses == 5)
    }

    @Test func mockRejectsAnUnknownApplicationAndAZeroChannel() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstChannel(mock)

        await #expect(throws: DiscordServiceError.self) {
            try await mock.createActivityInvite(channel: channel, application: 999, maxAge: 0, maxUses: 0)
        }
        await #expect(throws: DiscordServiceError.self) {
            try await mock.createActivityInvite(channel: 0, application: 1, maxAge: 0, maxUses: 0)
        }
        #expect(await mock.lastActivityInvite == nil, "a rejected call records nothing")
    }

    @Test func modelLoadsTheApplicationListOnceAndClearsTheError() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadEmbeddedApplications()
        #expect(model.embeddedApplications.count == 3)
        #expect(model.activityError == nil)
        #expect(model.isLoadingActivities == false)

        await mock.setFailEmbeddedApplications(true)
        await model.loadEmbeddedApplications()
        #expect(model.embeddedApplications.count == 3, "a cached list survives a failed reload")

        await model.loadEmbeddedApplications(force: true)
        #expect(model.activityError != nil)
        #expect(model.embeddedApplications.count == 3, "a failed reload keeps the previous list")
    }

    @Test func aFailedGuildLookupNeverShowsAnotherGuildsActivities() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadEmbeddedApplications(guild: 11)
        #expect(!model.embeddedApplications.isEmpty)
        await mock.setFailEmbeddedApplications(true)
        await model.loadEmbeddedApplications(guild: 12)
        #expect(model.embeddedApplications.isEmpty)
        #expect(model.activityError != nil)
        model.handleSessionReset()
        #expect(model.activityError == nil)
    }

    @Test func modelLaunchReturnsTheInviteAndClearsTheError() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let channel = try await firstChannel(mock)
        let application = try #require(try await mock.embeddedApplications(guild: nil).first)

        let invite = await model.launchActivity(application.id, channel: channel, maxAge: 600, maxUses: 5)
        #expect(invite?.applicationID == application.id)
        #expect(model.activityError == nil)
        #expect(await mock.lastActivityInvite?.maxAge == 600)
    }

    @Test func modelRejectsBadLimitsBeforeCallingTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let channel = try await firstChannel(mock)
        let application = try #require(try await mock.embeddedApplications(guild: nil).first)

        let invite = await model.launchActivity(application.id, channel: channel,
                                                maxAge: ActivityInviteLimits.maximumAge + 1)
        #expect(invite == nil)
        #expect(model.activityError != nil)
        #expect(await mock.lastActivityInvite == nil, "the service was never called")
    }

    @Test func modelRejectsAZeroChannel() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        let invite = await model.launchActivity(1, channel: 0)
        #expect(invite == nil)
        #expect(model.activityError != nil)
        #expect(await mock.lastActivityInvite == nil)
    }

    @Test func modelSurfacesAServiceFailure() async throws {
        let service = ActivityFailingService()
        let model = AppModel(service: service)
        let channel = try await firstChannel(service)

        await model.loadEmbeddedApplications()
        #expect(model.embeddedApplications.isEmpty)
        #expect(model.activityError != nil)

        let invite = await model.launchActivity(1, channel: channel)
        #expect(invite == nil)
        #expect(model.activityError != nil)
    }

    @Test func unimplementedDefaultsThrow() async throws {
        let bare = BareActivityService()
        await #expect(throws: MessageSearchError.self) { try await bare.embeddedApplications(guild: nil) }
        await #expect(throws: MessageSearchError.self) {
            try await bare.createActivityInvite(channel: 1, application: 1, maxAge: 0, maxUses: 0)
        }
    }

    @Test func coreMapperCarriesEveryField() {
        let view = EmbeddedApplicationView(id: 7, name: "Watch Together", icon: "hash",
                                             description: "long", summary: "short", botPublic: true)
        let mapped = CoreDiscordClient.embeddedApplication(view)

        #expect(mapped.id == 7)
        #expect(mapped.name == "Watch Together")
        #expect(mapped.icon == "hash")
        #expect(mapped.description == "long")
        #expect(mapped.summary == "short")
        #expect(mapped.isBotPublic)
    }
}
