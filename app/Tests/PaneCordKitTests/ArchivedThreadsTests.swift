import Foundation
import Testing
@testable import PaneCordKit

private actor ArchiveFixture: DiscordClientService {
    var pages: [ArchivedThreadPage] = []
    var calls: [(ThreadListKind, String?)] = []
    var hold = false
    var held: CheckedContinuation<Void, Never>?
    var entered: CheckedContinuation<Void, Never>?
    var fail = false
    func setup(_ pages: [ArchivedThreadPage], hold: Bool = false) { self.pages = pages; self.hold = hold }
    func failNext() { fail = true }
    func wait() async { if held != nil { return }; await withCheckedContinuation { entered = $0 } }
    func release() { held?.resume(); held = nil }
    func requests() -> [(ThreadListKind, String?)] { calls }
    func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage {
        calls.append((kind, before))
        if fail { fail = false; throw DiscordServiceError.unknownChannel }
        let page = pages.removeFirst()
        if hold { hold = false; await withCheckedContinuation { held = $0; entered?.resume(); entered = nil } }
        return page
    }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}
private func archiveEntry(_ id: Snowflake, _ stamp: String? = nil, parent: Snowflake = 3) -> ArchivedThreadEntry {
    ArchivedThreadEntry(channel: Channel(id: id, guildID: 2, name: "thread", kind: .text, parentID: parent, position: 0), archiveTimestamp: stamp)
}
@Suite @MainActor struct ArchivedThreadsTests {
    @Test func paginationUsesServerCursorAndDeduplicatesWithoutReordering() async {
        let service = ArchiveFixture()
        await service.setup([
            ArchivedThreadPage(threads: [archiveEntry(9,"new"), archiveEntry(8,"old")], hasMore: true),
            ArchivedThreadPage(threads: [archiveEntry(8,"old"), archiveEntry(7,"older"), archiveEntry(6,"oldest",parent:4)], hasMore: false)
        ])
        let model = ThreadListModel(service: service, guild: 2, parent: 3)
        await model.reload(.publicArchive); await model.load()
        #expect(model.threads.map(\.id) == [9,8,7])
        let requests = await service.requests()
        #expect(requests.count == 2); #expect(requests[1].1 == "old")
        #expect(!model.canLoadMore)
    }
    @Test func privateCursorUsesIDAndFailedPageCanRetry() async {
        let service = ArchiveFixture()
        await service.setup([ArchivedThreadPage(threads:[archiveEntry(9)],hasMore:true), ArchivedThreadPage(threads:[archiveEntry(8)],hasMore:false)])
        let model = ThreadListModel(service:service,guild:2,parent:3)
        await model.reload(.joinedPrivateArchive)
        await service.failNext(); await model.load()
        #expect(model.error != nil); #expect(model.threads.map(\.id) == [9])
        await model.load()
        let calls = await service.requests()
        #expect(calls[1].1 == "9"); #expect(calls[2].1 == "9")
        #expect(model.error == nil); #expect(model.threads.map(\.id) == [9,8])
    }
    @Test func missingOrRepeatedCursorStopsPagination() async {
        for stamp: String? in [nil, "same"] {
            let service = ArchiveFixture()
            await service.setup([ArchivedThreadPage(threads:[archiveEntry(9,stamp)],hasMore:true),ArchivedThreadPage(threads:[archiveEntry(8,stamp)],hasMore:true)])
            let model = ThreadListModel(service:service,guild:2,parent:3)
            await model.reload(.publicArchive)
            if stamp != nil { await model.load() }
            #expect(!model.canLoadMore); #expect(model.paginationNotice != nil)
        }
    }
    @Test func oldArchiveCannotOverwriteNewTabOrDismissedList() async {
        for dismiss in [false,true] {
            let service = ArchiveFixture()
            await service.setup([ArchivedThreadPage(threads:[archiveEntry(9,"old")],hasMore:true)],hold:true)
            let model = ThreadListModel(service:service,guild:2,parent:3)
            let old = Task { await model.reload(.publicArchive) }
            await service.wait()
            if dismiss { model.cancel() } else { await model.reload(.active) }
            await service.release(); await old.value
            #expect(model.threads.isEmpty); #expect(!model.loading)
        }
    }
    @Test func listRetentionStopsAtFiveHundred() async {
        let service = ArchiveFixture()
        let entries = (1...501).map { archiveEntry(UInt64($0), String($0)) }
        await service.setup([ArchivedThreadPage(threads:entries,hasMore:true)])
        let model = ThreadListModel(service:service,guild:2,parent:3)
        await model.reload(.publicArchive)
        #expect(model.threads.count == 500); #expect(!model.canLoadMore)
        #expect(model.paginationNotice != nil)
    }
}
