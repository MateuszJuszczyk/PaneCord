import Foundation
import Testing
@testable import PaneCordKit

private func mention(
    channel: Snowflake = 10,
    message: Snowflake,
    guild: Snowflake? = 1,
    author: Snowflake = 99,
    name: String = "Ada",
    content: String = "hey @you",
    mentionsMe: Bool = true,
    isDM: Bool = false
) -> IncomingNotification {
    IncomingNotification(channel: channel, message: message, guild: guild, authorID: author,
                         authorName: name, content: content, mentionsMe: mentionsMe, isDM: isDM)
}

private func suiteDefaults() -> UserDefaults {
    let name = "panecord-inbox-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor
@Suite("Mention inbox")
struct MentionInboxTests {
    @Test func recordsOnlyMentionsAndSkipsDMs() {
        let inbox = MentionInboxStore()
        inbox.record(mention(message: 5))
        inbox.record(mention(message: 6, mentionsMe: false))
        inbox.record(mention(message: 7, isDM: true))
        inbox.record(mention(message: 0))
        #expect(inbox.entries.map(\.message) == [5])
        #expect(inbox.unreadCount == 1)
    }

    @Test func duplicateMessageIsIgnored() {
        let inbox = MentionInboxStore()
        inbox.record(mention(message: 5))
        inbox.record(mention(message: 5, content: "different"))
        #expect(inbox.entries.count == 1)
        #expect(inbox.entries[0].preview == "hey @you")
    }

    @Test func newestFirstRegardlessOfArrivalOrder() {
        let inbox = MentionInboxStore()
        inbox.record(mention(message: 20))
        inbox.record(mention(message: 30))
        inbox.record(mention(message: 10))
        #expect(inbox.entries.map(\.message) == [30, 20, 10])
    }

    @Test func listIsBoundedAndDropsOldest() {
        let inbox = MentionInboxStore()
        for id in 1...(MentionInboxStore.limit + 5) {
            inbox.record(mention(message: Snowflake(id)))
        }
        #expect(inbox.entries.count == MentionInboxStore.limit)
        #expect(inbox.entries.first?.message == Snowflake(MentionInboxStore.limit + 5))
        #expect(inbox.entries.last?.message == 6)
    }

    @Test func markReadOnlyClearsOneChannel() {
        let inbox = MentionInboxStore()
        inbox.record(mention(channel: 10, message: 5))
        inbox.record(mention(channel: 11, message: 6))
        #expect(inbox.markRead(channel: 10))
        #expect(inbox.entries.first { $0.message == 5 }?.isUnread == false)
        #expect(inbox.entries.first { $0.message == 6 }?.isUnread == true)
        #expect(inbox.unreadCount == 1)
        #expect(!inbox.markRead(channel: 10))
    }

    @Test func markAllReadClearsEverything() {
        let inbox = MentionInboxStore()
        inbox.record(mention(channel: 10, message: 5))
        inbox.record(mention(channel: 11, message: 6))
        #expect(inbox.markAllRead())
        #expect(inbox.unreadCount == 0)
        #expect(!inbox.markAllRead())
    }

    @Test func dismissRemovesOneRowAndClearEmptiesTheList() {
        let inbox = MentionInboxStore()
        inbox.record(mention(message: 5))
        inbox.record(mention(message: 6))
        inbox.dismiss(5)
        #expect(inbox.entries.map(\.message) == [6])
        inbox.dismiss(404)
        #expect(inbox.entries.count == 1)
        inbox.clear()
        #expect(inbox.entries.isEmpty)
    }

    @Test func previewCollapsesWhitespaceAndTruncates() {
        #expect(MentionInboxStore.preview("a\n\n b\tc ") == "a b c")
        let long = String(repeating: "x", count: MentionInboxStore.previewLimit + 40)
        #expect(MentionInboxStore.preview(long).count == MentionInboxStore.previewLimit)
    }

    @Test func timestampComesFromTheSnowflake() {
        // 2024-01-01T00:00:00Z in Discord's epoch encoding.
        let millis: UInt64 = 1_704_067_200_000 - 1_420_070_400_000
        let entry = MentionInboxEntry(channel: 1, message: millis << 22, guild: nil, authorID: 2,
                                      authorName: "Ada", preview: "", isUnread: true)
        #expect(abs(entry.timestamp.timeIntervalSince1970 - 1_704_067_200) < 1)
    }

    @Test func backfillAddsHistoryAsReadAndSkipsDuplicates() {
        let inbox = MentionInboxStore()
        inbox.record(mention(channel: 10, message: 30))
        let author = User(id: 99, username: "ada", displayName: "Ada", avatarHue: 0)
        func message(_ id: Snowflake, mentionsMe: Bool) -> Message {
            Message(id: id, channelID: 10, author: author, content: "hi", timestamp: Date(), mentionsMe: mentionsMe)
        }
        inbox.backfill([message(10, mentionsMe: true), message(20, mentionsMe: false), message(30, mentionsMe: true)],
                       channel: 10, guild: 1)
        #expect(inbox.entries.map(\.message) == [30, 10])
        #expect(inbox.entries.first { $0.message == 30 }?.isUnread == true)
        #expect(inbox.entries.first { $0.message == 10 }?.isUnread == false)
        #expect(inbox.unreadCount == 1)
    }
}

@MainActor
@Suite("Mention inbox persistence")
struct MentionInboxPersistenceTests {
    @Test func entriesSurviveAReload() {
        let defaults = suiteDefaults()
        let first = MentionInboxStore(defaults: defaults)
        first.activate(account: 1)
        first.record(mention(channel: 10, message: 5, name: "Ada"))
        first.record(mention(channel: 11, message: 6, name: "Grace"))
        first.markRead(channel: 10)

        let second = MentionInboxStore(defaults: defaults)
        second.activate(account: 1)
        #expect(second.entries.map(\.message) == [6, 5])
        #expect(second.entries.map(\.authorName) == ["Grace", "Ada"])
        #expect(second.unreadCount == 1)
    }

    @Test func clearingRemovesTheStoredValue() {
        let defaults = suiteDefaults()
        let first = MentionInboxStore(defaults: defaults)
        first.activate(account: 1)
        first.record(mention(message: 5))
        first.clear()
        #expect(defaults.data(forKey: MentionInboxStore.storageKey(1)) == nil)
        let second = MentionInboxStore(defaults: defaults)
        second.activate(account: 1)
        #expect(second.entries.isEmpty)
    }

    @Test func corruptPayloadIsIgnored() {
        let defaults = suiteDefaults()
        defaults.set(Data("not json".utf8), forKey: MentionInboxStore.key)
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 1)
        #expect(inbox.entries.isEmpty)
    }

    @Test func withoutDefaultsNothingIsStored() {
        let inbox = MentionInboxStore()
        inbox.activate(account: 1)
        inbox.record(mention(message: 5))
        #expect(inbox.entries.count == 1)
        #expect(UserDefaults.standard.data(forKey: MentionInboxStore.key) == nil)
    }

    @Test func inboxIsKeptPerAccount() {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 1)
        inbox.record(mention(channel: 10, message: 5, name: "Ada"))
        inbox.activate(account: 2)
        #expect(inbox.entries.isEmpty)
        #expect(inbox.unreadCount == 0)
        inbox.activate(account: 1)
        #expect(inbox.entries.map(\.message) == [5])
        #expect(inbox.unreadCount == 1)
    }

    @Test func legacyGlobalBlobMigratesToTheFirstAccountOnly() throws {
        let defaults = suiteDefaults()
        let entry = MentionInboxEntry(channel: 10, message: 5, guild: 1, authorID: 99,
                                      authorName: "Ada", preview: "hey @you", isUnread: true)
        defaults.set(try JSONEncoder().encode([entry]), forKey: MentionInboxStore.key)

        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 1)
        #expect(inbox.entries.map(\.message) == [5])
        #expect(defaults.data(forKey: MentionInboxStore.key) == nil, "the global blob is deleted after migration")
        #expect(defaults.data(forKey: MentionInboxStore.storageKey(1)) != nil)
        inbox.activate(account: 2)
        #expect(inbox.entries.isEmpty, "the migrated entries belong to the first account only")
        inbox.activate(account: 1)
        #expect(inbox.entries.map(\.message) == [5])
    }
}

@MainActor
@Suite("Account-scoped drafts and inbox")
struct AccountLocalStateTests {
    @Test func draftsAndInboxDoNotLeakAcrossAccounts() async throws {
        let defaults = suiteDefaults()
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        let first = try #require(model.currentUser).id
        model.setDraft("draft for the first account", for: 10)
        model.inbox.record(mention(channel: 10, message: 5))

        // The switch `currentUser`'s didSet performs for the next account.
        model.activateAccountLocalState(first + 1000)
        #expect(model.draft(for: 10).isEmpty)
        #expect(model.inbox.entries.isEmpty)
        model.setDraft("draft for the second account", for: 11)
        model.inbox.record(mention(channel: 11, message: 6))

        model.activateAccountLocalState(first)
        #expect(model.draft(for: 10) == "draft for the first account")
        #expect(model.draft(for: 11).isEmpty)
        // Bootstrap backfills the mock account's own mentions too; ours is among them and
        // the second account's entry is not.
        #expect(model.inbox.entries.contains { $0.message == 5 })
        #expect(!model.inbox.entries.contains { $0.message == 6 })
    }

    @Test func legacyDraftsAndInboxMigrateToTheFirstAccountOnly() async throws {
        let defaults = suiteDefaults()
        defaults.set(try JSONEncoder().encode(["10": "legacy draft"]), forKey: "PaneCordDraftsV1")
        let entry = MentionInboxEntry(channel: 10, message: 5, guild: 1, authorID: 99,
                                      authorName: "Ada", preview: "hey @you", isUnread: true)
        defaults.set(try JSONEncoder().encode([entry]), forKey: MentionInboxStore.key)

        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        #expect(model.draft(for: 10) == "legacy draft")
        #expect(model.inbox.entries.contains { $0.message == 5 })
        #expect(defaults.data(forKey: "PaneCordDraftsV1") == nil)
        #expect(defaults.data(forKey: MentionInboxStore.key) == nil)

        let first = try #require(model.currentUser).id
        model.activateAccountLocalState(first + 1000)
        #expect(model.draft(for: 10).isEmpty)
        #expect(model.inbox.entries.isEmpty)
    }
}

@MainActor
@Suite("Mention inbox wiring")
struct MentionInboxWiringTests {
    @Test func notificationFunnelFeedsTheInbox() {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        model.handleNotification(mention(message: 5))
        model.handleNotification(mention(message: 6, mentionsMe: false))
        #expect(model.inbox.entries.map(\.message) == [5])
    }

    @Test func openingAChannelMarksItsMentionsRead() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let channel = model.privateChannels.first?.id ?? model.channelsByGuild.values.first?.first?.id else {
            Issue.record("mock account has no channel")
            return
        }
        model.handleNotification(mention(channel: channel, message: 5))
        #expect(model.inbox.unreadCount == 1)
        await model.open(channel: channel)
        #expect(model.inbox.unreadCount == 0)
    }

    @Test func knownUserFallsBackToNilForUnknownAuthors() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.knownUser(0) == nil)
        if let own = model.currentUser { #expect(model.knownUser(own.id) == own) }
    }
}
