import Foundation
import Testing
@testable import PaneCordKit

/// The thread roster arrives only through the gateway's roster event, so the model is
/// checked against the mock's seeded roster rather than against a live account.
@MainActor
@Suite("Thread roster")
struct ThreadRosterTests {
    @Test func theDisplayCountPrefersDiscordsOwnTotal() {
        let listed = ThreadRoster(threadID: 1, memberCount: nil,
                                  members: [ThreadMember(userID: 2), ThreadMember(userID: 3)])
        #expect(listed.displayCount == 2)
        // Discord can name a total larger than the rows it listed.
        let truncated = ThreadRoster(threadID: 1, memberCount: 40,
                                     members: [ThreadMember(userID: 2)])
        #expect(truncated.displayCount == 40)
        #expect(truncated.isEmpty == false)
        #expect(ThreadRoster(threadID: 1).isEmpty)
    }

    @Test func theMockServesTheSeededRosterAndNothingElse() async throws {
        let mock = MockDiscordClient()
        #expect(await mock.threadRoster(thread: 7) == nil)
        let roster = ThreadRoster(threadID: 7, memberCount: 2,
                                  members: [ThreadMember(userID: 1, flags: 1),
                                            ThreadMember(userID: 2)])
        await mock.mockSetThreadRoster(roster)
        #expect(await mock.threadRoster(thread: 7) == roster)
        #expect(await mock.threadRoster(thread: 8) == nil)
    }

    @Test func theModelForwardsTheRosterAndRefusesZero() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        let roster = ThreadRoster(threadID: 7, memberCount: 1, members: [ThreadMember(userID: 1)])
        await mock.mockSetThreadRoster(roster)
        #expect(await model.threadRoster(thread: 7) == roster)
        #expect(await model.threadRoster(thread: 0) == nil)
    }

    @Test func aServiceWithoutRostersReportsNone() async {
        let model = AppModel(service: BareRosterService(), persistsAppearance: false)
        #expect(await model.threadRoster(thread: 7) == nil)
    }
}

/// Implements only the required surface, so the roster method falls back to the protocol
/// default and the absent path is reachable.
private struct BareRosterService: DiscordClientService {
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
