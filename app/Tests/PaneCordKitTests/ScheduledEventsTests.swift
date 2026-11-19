import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose scheduled-event calls fail on demand, so the error path is reachable.
private actor ScheduledEventFailingService: DiscordClientService {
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
    func scheduledEvents(guild: Snowflake) async throws -> [ScheduledEvent] {
        if failing { throw DiscordServiceError.sendFailed("events unavailable") }
        return try await base.scheduledEvents(guild: guild)
    }
    func createScheduledEvent(guild: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        if failing { throw DiscordServiceError.sendFailed("events unavailable") }
        return try await base.createScheduledEvent(guild: guild, draft: draft)
    }
    func modifyScheduledEvent(guild: Snowflake, event: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        if failing { throw DiscordServiceError.sendFailed("events unavailable") }
        return try await base.modifyScheduledEvent(guild: guild, event: event, draft: draft)
    }
    func deleteScheduledEvent(guild: Snowflake, event: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("events unavailable") }
        try await base.deleteScheduledEvent(guild: guild, event: event)
    }
}

/// Implements only the required surface, so the scheduled-event methods fall back to the
/// protocol defaults.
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

@MainActor @Suite struct ScheduledEventsTests {
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func mockSeedsAnUpcomingAnActiveAndACompletedEvent() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let events = try await mock.scheduledEvents(guild: guild)

        #expect(events.count == 3)
        let upcoming = try #require(events.first { $0.status == .scheduled })
        #expect(upcoming.entityType == .voice)
        #expect(upcoming.channelID != nil)
        #expect(upcoming.start != nil)
        #expect(upcoming.end != nil)
        #expect(upcoming.interestedCount == 12)

        let active = try #require(events.first { $0.status == .active })
        #expect(active.entityType == .external)
        #expect(active.location == "The Old Library")
        #expect(active.channelID == nil)

        let completed = try #require(events.first { $0.status == .completed })
        #expect(completed.entityType == .stage)

        #expect(Set(events.map(\.id)).count == events.count, "every event has its own id")
    }

    @Test func mockCreateModifyDeleteRoundTrip() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        let created = try await mock.createScheduledEvent(
            guild: guild,
            draft: ScheduledEventDraft(name: "Launch party", description: "Ship it",
                                       start: start, entityType: .external, location: "The Roof"))
        #expect(created.name == "Launch party")
        #expect(created.status == .scheduled)
        #expect(created.entityType == .external)
        #expect(created.location == "The Roof")
        #expect(created.start == start)
        #expect(try await mock.scheduledEvents(guild: guild).count == 4)

        let modified = try await mock.modifyScheduledEvent(
            guild: guild, event: created.id,
            draft: ScheduledEventDraft(name: "Launch party (moved)", status: .cancelled))
        #expect(modified.name == "Launch party (moved)")
        #expect(modified.status == .cancelled)
        #expect(modified.location == "The Roof", "an omitted field keeps its value")
        let afterModify = try await mock.scheduledEvents(guild: guild)
        #expect(afterModify.first { $0.id == created.id }?.name == "Launch party (moved)")

        try await mock.deleteScheduledEvent(guild: guild, event: created.id)
        let afterDelete = try await mock.scheduledEvents(guild: guild)
        #expect(afterDelete.contains { $0.id == created.id } == false)
        #expect(afterDelete.count == 3)
    }

    @Test func mockRejectsAnUnknownEvent() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyScheduledEvent(guild: guild, event: 42, draft: ScheduledEventDraft(name: "Nope"))
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteScheduledEvent(guild: guild, event: 42)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.scheduledEventInterested(guild: guild, event: 42)
        }
        #expect(try await mock.scheduledEvents(guild: guild).count == 3, "a rejected call changes nothing")
    }

    @Test func mockRejectsZeroIDsAndAnEmptyDraft() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let event = try #require(try await mock.scheduledEvents(guild: guild).first)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.scheduledEvents(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createScheduledEvent(guild: 0, draft: ScheduledEventDraft(name: "Nope", start: Date(), entityType: .voice))
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createScheduledEvent(guild: guild, draft: ScheduledEventDraft(name: "Nope", start: Date()))
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyScheduledEvent(guild: 0, event: event.id, draft: ScheduledEventDraft(name: "Nope"))
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyScheduledEvent(guild: guild, event: 0, draft: ScheduledEventDraft(name: "Nope"))
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyScheduledEvent(guild: guild, event: event.id, draft: ScheduledEventDraft())
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteScheduledEvent(guild: guild, event: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.scheduledEventInterested(guild: guild, event: 0)
        }
    }

    @Test func mockInterestedUsersAreDeterministic() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let event = try #require(try await mock.scheduledEvents(guild: guild).first)

        let users = try await mock.scheduledEventInterested(guild: guild, event: event.id)
        #expect(users.count == 3)
        #expect(users == (try await mock.scheduledEventInterested(guild: guild, event: event.id)))
    }

    @Test func timestampsParseWithAndWithoutAFractionalPartAndWithAnOffset() throws {
        let plain = try #require(ScheduledEvent.parseTimestamp("2026-05-01T18:00:00Z"))
        #expect(plain.timeIntervalSince1970 == 1_777_658_400)

        let fractional = try #require(ScheduledEvent.parseTimestamp("2026-05-01T18:00:00.250Z"))
        #expect(fractional.timeIntervalSince1970 == 1_777_658_400.25)

        let offset = try #require(ScheduledEvent.parseTimestamp("2026-05-01T20:00:00+02:00"))
        #expect(offset == plain, "an offset is applied, not ignored")

        let bare = try #require(ScheduledEvent.parseTimestamp("2026-05-01T18:00:00"))
        #expect(bare == plain, "a timestamp with no offset is read as UTC")
    }

    @Test func anUnparseableTimestampFallsBackToNil() throws {
        #expect(ScheduledEvent.parseTimestamp("not a date") == nil)
        #expect(ScheduledEvent.parseTimestamp("") == nil)
        #expect(ScheduledEvent.parseTimestamp(nil) == nil)

        let event = ScheduledEvent(id: 1, name: "Broken", start: ScheduledEvent.parseTimestamp("soon"),
                                   status: .scheduled, entityType: .voice, rawStart: "soon")
        #expect(event.start == nil)
        #expect(event.rawStart == "soon", "the row shows the raw string instead")
    }

    @Test func modelCacheFollowsEveryMutation() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadScheduledEvents(guild: guild)
        #expect(model.scheduledEventError == nil)
        let seeded = try #require(model.scheduledEventsByGuild[guild])
        #expect(seeded.count == 3)
        let event = try #require(seeded.first { $0.status == .scheduled })

        await model.createScheduledEvent(guild, draft: ScheduledEventDraft(
            name: "Launch party", start: Date(timeIntervalSince1970: 1_800_000_000), entityType: .external,
            location: "The Roof"))
        #expect(model.scheduledEventError == nil)
        #expect(model.scheduledEventsByGuild[guild]?.count == 4)
        let created = try #require(model.scheduledEventsByGuild[guild]?.first { $0.name == "Launch party" })

        await model.modifyScheduledEvent(created.id, draft: ScheduledEventDraft(name: "Launch party (moved)"))
        #expect(model.scheduledEventError == nil)
        #expect(model.scheduledEventsByGuild[guild]?.first { $0.id == created.id }?.name == "Launch party (moved)")

        await model.deleteScheduledEvent(event.id)
        #expect(model.scheduledEventError == nil)
        #expect(model.scheduledEventsByGuild[guild]?.contains { $0.id == event.id } == false)
        #expect(model.scheduledEventsByGuild[guild]?.count == 3)
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = ScheduledEventFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadScheduledEvents(guild: guild)
        #expect(model.scheduledEventError != nil)
        #expect(model.scheduledEventsByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadScheduledEvents(guild: guild)
        #expect(model.scheduledEventError == nil)
        let event = try #require(model.scheduledEventsByGuild[guild]?.first)

        await service.setFailing(true)
        await model.modifyScheduledEvent(event.id, draft: ScheduledEventDraft(name: "Renamed"))
        #expect(model.scheduledEventError != nil)
        #expect(model.scheduledEventsByGuild[guild]?.first { $0.id == event.id }?.name == event.name,
                "a failed call changes nothing")

        await service.setFailing(false)
        await model.modifyScheduledEvent(event.id, draft: ScheduledEventDraft(name: "Renamed"))
        #expect(model.scheduledEventError == nil)
        #expect(model.scheduledEventsByGuild[guild]?.first { $0.id == event.id }?.name == "Renamed")
    }

    @Test func modelRejectsAnEventItNeverLoaded() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.modifyScheduledEvent(42, draft: ScheduledEventDraft(name: "Nope"))
        #expect(model.scheduledEventError != nil)
        await model.deleteScheduledEvent(42)
        #expect(model.scheduledEventError != nil)
    }

    // MARK: - Cover image

    private let cover = "data:image/png;base64,AAAA"

    @Test func aCoverMustBeABase64Image() {
        #expect(ScheduledEventDraft.isImageDataURI("data:image/png;base64,AAAA"))
        #expect(ScheduledEventDraft.isImageDataURI("data:image/jpeg;base64,AAAA"))
        #expect(!ScheduledEventDraft.isImageDataURI("https://example.com/a.png"))
        #expect(!ScheduledEventDraft.isImageDataURI("data:image/png,AAAA"))
        #expect(!ScheduledEventDraft.isImageDataURI(""))
    }

    @Test func aDraftRejectsBothCoverFormsAtOnce() {
        #expect(ScheduledEventDraft(image: cover, clearImage: true).validationFailure == .bothImageForms)
        #expect(ScheduledEventDraft(image: "nope").validationFailure == .imageNotADataURI)
        #expect(ScheduledEventDraft(image: cover).validationFailure == nil)
        #expect(ScheduledEventDraft(clearImage: true).validationFailure == nil)
        #expect(ScheduledEventDraft().validationFailure == nil)
    }

    @Test func aCoverAloneIsNotAnEmptyDraft() {
        #expect(ScheduledEventDraft().isEmpty)
        #expect(!ScheduledEventDraft(image: cover).isEmpty)
        #expect(!ScheduledEventDraft(clearImage: true).isEmpty)
    }

    @Test func aCoverURLNeedsTheGuildAndTheHash() {
        let event = ScheduledEvent(id: 7, name: "Launch", start: nil, status: .scheduled,
                                   entityType: .voice, imageHash: "abc", guildID: 5)
        #expect(event.imageURL?.absoluteString
                == "https://cdn.discordapp.com/guild-events/7/abc.png?size=1024")
        #expect(ScheduledEvent(id: 7, name: "Launch", start: nil, status: .scheduled,
                               entityType: .voice, imageHash: "abc").imageURL == nil)
        #expect(ScheduledEvent(id: 7, name: "Launch", start: nil, status: .scheduled,
                               entityType: .voice, guildID: 5).imageURL == nil)
        #expect(ScheduledEvent(id: 7, name: "Launch", start: nil, status: .scheduled,
                               entityType: .voice, imageHash: "", guildID: 5).imageURL == nil)
    }

    @Test func theMockKeepsACoverAndClearsIt() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await mock.channels(guild: guild).first { $0.kind == .voice })
        let created = try await mock.createScheduledEvent(
            guild: guild,
            draft: ScheduledEventDraft(name: "Launch", start: Date(), entityType: .voice,
                                       channelID: channel.id, image: cover))
        #expect(created.imageHash != nil)
        #expect(created.imageURL != nil)

        let cleared = try await mock.modifyScheduledEvent(
            guild: guild, event: created.id, draft: ScheduledEventDraft(clearImage: true))
        #expect(cleared.imageHash == nil)
        #expect(cleared.imageURL == nil)
    }

    @Test func theMockRefusesBothCoverForms() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await mock.channels(guild: guild).first { $0.kind == .voice })
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.createScheduledEvent(
                guild: guild,
                draft: ScheduledEventDraft(name: "Launch", start: Date(), entityType: .voice,
                                           channelID: channel.id, image: cover, clearImage: true))
        }
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.scheduledEvents(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createScheduledEvent(guild: 1, draft: ScheduledEventDraft(name: "Nope"))
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyScheduledEvent(guild: 1, event: 2, draft: ScheduledEventDraft(name: "Nope"))
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteScheduledEvent(guild: 1, event: 2)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.scheduledEventInterested(guild: 1, event: 2)
        }
    }
}
