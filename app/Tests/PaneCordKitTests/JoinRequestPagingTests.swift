import Foundation
import Testing
@testable import PaneCordKit

/// A service that serves join requests from a fixed list, honouring `limit` and `after` the
/// way the core does, so the model's paging can be exercised without the mock's four rows.
private actor PagingJoinRequestService: DiscordClientService {
    private let base = MockDiscordClient()
    private let requests: [GuildJoinRequest]
    private(set) var cursors: [String?] = []
    private(set) var limits: [UInt32?] = []
    /// When true the service ignores the cursor and returns the first page again, which is
    /// what a server that does not implement `after` would do.
    private let ignoresCursor: Bool

    init(count: Int, ignoresCursor: Bool = false) {
        self.ignoresCursor = ignoresCursor
        self.requests = (0..<count).map { index in
            GuildJoinRequest(id: "req-\(index)", guildID: 1, userID: Snowflake(index + 1),
                             createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                             applicationStatus: JoinRequestStatus.submitted.rawValue,
                             formResponses: [], user: nil)
        }
    }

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
        cursors.append(after)
        limits.append(limit)
        var page = requests
        if let after, !ignoresCursor, let index = page.firstIndex(where: { $0.id == after }) {
            page = Array(page[(index + 1)...])
        }
        return Array(page.prefix(Int(limit ?? 100)))
    }
}

@MainActor @Suite struct JoinRequestPagingTests {
    @Test func theFirstReadAsksForOnePageAndOffersMore() async throws {
        let service = PagingJoinRequestService(count: 60)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 1, status: .submitted)

        #expect(model.joinRequests(guild: 1, status: .submitted).count == 25)
        #expect(model.hasMoreJoinRequests(guild: 1, status: .submitted))
        #expect(await service.limits == [25])
        #expect(await service.cursors == [nil])
    }

    @Test func aShortFirstPageOffersNothingMore() async throws {
        let service = PagingJoinRequestService(count: 4)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 1, status: .submitted)

        #expect(model.joinRequests(guild: 1, status: .submitted).count == 4)
        #expect(!model.hasMoreJoinRequests(guild: 1, status: .submitted))
    }

    @Test func anUnreadStatusOffersNothingMore() async {
        let model = AppModel(service: PagingJoinRequestService(count: 60), persistsAppearance: false)
        // Nothing was read yet, so the sheet must not offer Load More.
        #expect(!model.hasMoreJoinRequests(guild: 1, status: .submitted))
    }

    @Test func loadingMoreAppendsTheNextPageAndUsesTheLastIdAsCursor() async throws {
        let service = PagingJoinRequestService(count: 60)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 1, status: .submitted)
        await model.loadMoreJoinRequests(guild: 1, status: .submitted)

        let cached = model.joinRequests(guild: 1, status: .submitted)
        #expect(cached.count == 50)
        // The pages are appended in order and never duplicated.
        #expect(cached.map(\.id) == (0..<50).map { "req-\($0)" })
        #expect(await service.cursors == [nil, "req-24"])
        #expect(model.hasMoreJoinRequests(guild: 1, status: .submitted))
    }

    @Test func theLastPageStopsTheButton() async throws {
        let service = PagingJoinRequestService(count: 30)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 1, status: .submitted)
        await model.loadMoreJoinRequests(guild: 1, status: .submitted)

        #expect(model.joinRequests(guild: 1, status: .submitted).count == 30)
        #expect(!model.hasMoreJoinRequests(guild: 1, status: .submitted))
    }

    @Test func aServerThatIgnoresTheCursorCannotLoopForever() async throws {
        let service = PagingJoinRequestService(count: 60, ignoresCursor: true)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 1, status: .submitted)
        await model.loadMoreJoinRequests(guild: 1, status: .submitted)

        // The second page repeats the first, so nothing is added and the status is exhausted.
        #expect(model.joinRequests(guild: 1, status: .submitted).count == 25)
        #expect(!model.hasMoreJoinRequests(guild: 1, status: .submitted))
    }

    @Test func loadingMoreWithoutACachedPageDoesNothing() async throws {
        let service = PagingJoinRequestService(count: 60)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadMoreJoinRequests(guild: 1, status: .submitted)
        #expect(await service.cursors.isEmpty)
        #expect(model.joinRequests(guild: 1, status: .submitted).isEmpty)
    }

    @Test func aZeroGuildIsRejectedBeforeTheTransport() async throws {
        let service = PagingJoinRequestService(count: 60)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadJoinRequests(guild: 0, status: .submitted)
        #expect(model.joinRequestError != nil)
        #expect(await service.cursors.isEmpty)
    }
}
