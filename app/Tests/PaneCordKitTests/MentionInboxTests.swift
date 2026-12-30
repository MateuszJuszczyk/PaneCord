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
    /// A ping for everyone in a muted channel is what muting is for. One that names the account stays.
    @Test func aMutedChannelKeepsQuietAboutEveryone() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first?.id), me = try #require(model.currentUser?.id)
        let news = Channel(id: 10, guildID: guild, name: "news", kind: .text, parentID: 9, position: 0)
        model.channelsByGuild[guild] = [Channel(id: 9, guildID: guild, name: "Info", kind: .category, position: 0), news]
        model.unfilteredChannelsByGuild[guild] = nil
        model.inbox.clear()
        // Clearing also shuts out everything older than what was there.
        let base: Snowflake = 1 << 62
        // Recorded before the channel was muted: one with what is known now, one from an older version.
        model.inbox.record(mention(message: base + 1, guild: guild, content: "@everyone live"))
        var named = mention(message: base + 2, guild: guild, content: "@everyone and you")
        named.mentionsDirectly = true
        model.inbox.record(named)
        #expect(model.inboxEntries.count == 2 && model.unreadMentions == 2)
        for muted in [Snowflake(10), 9] {
            await model.setMuted(channel: muted, guild: guild, for: .untilTurnedBackOn)
            #expect(model.inboxEntries.map(\.message) == [base + 2])
            #expect(model.unreadMentions == 1)
            // History of the muted channel adds only what names the account.
            let author = User(id: 99, username: "ada", displayName: "Ada", avatarHue: 0)
            let history = [Message(id: base + 3, channelID: 10, author: author, content: "@everyone", timestamp: .now, mentionsMe: true),
                           Message(id: base + 20 + muted, channelID: 10, author: author, content: "@you", timestamp: .now, mentionsMe: true,
                                   mentionRefs: [MentionRef(kind: .user, id: me, name: "you")])]
            model.inbox.backfill(history, channel: 10, guild: guild, isQuiet: true)
            #expect(model.inboxEntries.map(\.message) == [base + 20 + muted, base + 2])
            model.inbox.dismiss(base + 20 + muted)
            await model.setMuted(channel: muted, guild: guild, for: nil)
            #expect(model.inboxEntries.count == 2)
        }
        // The core says so for a new message.
        var quiet = mention(message: base + 5, guild: guild, content: "@everyone again")
        quiet.isQuiet = true
        model.inbox.record(quiet)
        #expect(!model.inbox.entries.contains { $0.message == base + 5 })
    }

    @Test func rowsOfOlderVersionsAreJudgedByTheirText() throws {
        let old = Data(#"[{"channel":10,"message":20,"guild":1,"authorID":2,"authorName":"Ada","preview":"@here now","isUnread":true}]"#.utf8)
        #expect(try JSONDecoder().decode([MentionInboxEntry].self, from: old).first?.isForMany == true)
        let named = Data(#"[{"channel":10,"message":20,"guild":1,"authorID":2,"authorName":"Ada","preview":"@you","isUnread":true}]"#.utf8)
        #expect(try JSONDecoder().decode([MentionInboxEntry].self, from: named).first?.isForMany == false)
    }

    @Test func previewRequiresCurrentAccessAndAgeConfirmation() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first?.id)
        model.channelsByGuild[guild] = [Channel(id: 10, guildID: guild, name: "restricted", kind: .text, position: 0, isNSFW: true)]
        model.inbox.record(mention(message: 20, guild: guild))
        let entry = try #require(model.inbox.entries.first { $0.message == 20 })
        #expect(!model.canPreviewMention(entry))
        model.acknowledgeAgeRestriction(10)
        #expect(model.canPreviewMention(entry))
        model.channelsByGuild[guild] = []
        #expect(!model.canPreviewMention(entry))
    }

    @Test func legacyDismissalsSurviveCompaction() throws {
        let defaults = suiteDefaults()
        let key = MentionInboxStore.storageKey(7) + ".excluded"
        let data = try JSONSerialization.data(withJSONObject: ["through": 0, "dismissed": Array(1...200)] as [String: Any])
        defaults.set(data, forKey: key)
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 7)
        inbox.record(mention(message: 201))
        inbox.dismiss(201)
        inbox.activate(account: nil)
        inbox.activate(account: 7)
        for id: Snowflake in 1...201 { inbox.record(mention(message: id)) }
        #expect(inbox.entries.isEmpty)
    }

    @Test func editsDeletesAndBoundedReadsSurviveReload() throws {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 7)
        for id: Snowflake in 1...3 { inbox.record(mention(message: id)) }
        inbox.markRead(channel: 10, through: 2)
        let author = User(id: 99, username: "ada", displayName: "Ada", avatarHue: 0)
        let edited = Message(id: 2, channelID: 10, author: author, content: "updated ||secret||", timestamp: .now, mentionsMe: true)
        inbox.apply([.remove(1), .upsert(edited)], channel: 10)
        inbox.activate(account: nil)
        inbox.activate(account: 7)
        #expect(inbox.entries.map(\.message) == [3, 2])
        #expect(inbox.entries.map(\.isUnread) == [true, false])
        #expect(inbox.entries.last?.preview == "updated [Spoiler]")
    }

    @Test func compactingDismissalsDoesNotHideAnotherChannel() {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 7)
        for id in UInt64(10)...210 {
            inbox.record(mention(message: id))
            inbox.dismiss(id)
        }
        let restored = MentionInboxStore(defaults: defaults)
        restored.activate(account: 7)
        restored.record(mention(message: 10))
        restored.record(mention(channel: 20, message: 9))
        #expect(restored.entries.map(\.message) == [9])
    }

    @Test func spoilersStayHiddenAcrossTruncationAndMigration() throws {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 7)
        inbox.record(mention(message: 5, content: "ok ||secret" + String(repeating: "x", count: 160) + "||"))
        var row = try #require(inbox.entries.first)
        #expect(!row.preview.contains("secret"))
        row.preview = "ok ||secret"
        let key = MentionInboxStore.storageKey(7)
        defaults.set(try JSONEncoder().encode([row]), forKey: key)
        let restored = MentionInboxStore(defaults: defaults)
        restored.activate(account: 7)
        #expect(try #require(restored.entries.first).preview.contains("secret") == false)
        #expect(!String(decoding: try #require(defaults.data(forKey: key)), as: UTF8.self).contains("secret"))
    }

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
    @Test func removedMentionsStayHiddenAcrossHistoryLoadsAndAccountSwitches() {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        let author = User(id: 99, username: "ada", displayName: "Ada", avatarHue: 0)
        let history = [10, 20, 30].map {
            Message(id: Snowflake($0), channelID: 10, author: author, content: "hi", timestamp: Date(), mentionsMe: true)
        }
        inbox.activate(account: 1)
        inbox.backfill(history, channel: 10, guild: 1)
        inbox.dismiss(20)
        inbox.activate(account: 2)
        inbox.record(mention(message: 20))
        #expect(inbox.unreadCount == 1)
        inbox.activate(account: 1)
        inbox.backfill(history, channel: 10, guild: 1)
        inbox.record(mention(message: 20))
        #expect(inbox.entries.map(\.message) == [30, 10])
        inbox.clear()
        let restored = MentionInboxStore(defaults: defaults)
        restored.activate(account: 1)
        restored.backfill(history, channel: 10, guild: 1)
        restored.record(mention(message: 40))
        #expect(restored.entries.map(\.message) == [40])
        #expect(restored.unreadCount == 1)
        restored.resetForSignOut()
        restored.activate(account: nil)
        restored.activate(account: 1)
        restored.backfill(history, channel: 10, guild: 1)
        #expect(restored.entries.count == 3)
    }

    @Test func repeatedDismissalsStayBoundedWithoutRevivingOldMentions() throws {
        let defaults = suiteDefaults()
        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 1)
        inbox.record(mention(message: 1))
        for id: Snowflake in 2...502 {
            inbox.record(mention(message: id))
            inbox.dismiss(id)
        }
        let data = try #require(defaults.data(forKey: MentionInboxStore.storageKey(1) + ".excluded"))
        struct Saved: Decodable { let dismissed: [Snowflake] }
        let saved = try JSONDecoder().decode(Saved.self, from: data)
        #expect(saved.dismissed.count <= 2 * MentionInboxStore.limit)
        inbox.activate(account: nil)
        inbox.activate(account: 1)
        for id: Snowflake in 2...503 { inbox.record(mention(message: id)) }
        #expect(inbox.entries.map(\.message) == [503, 1])
    }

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

    @Test func legacyGlobalBlobStaysUnassigned() throws {
        let defaults = suiteDefaults()
        let entry = MentionInboxEntry(channel: 10, message: 5, guild: 1, authorID: 99,
                                      authorName: "Ada", preview: "hey @you", isUnread: true)
        defaults.set(try JSONEncoder().encode([entry]), forKey: MentionInboxStore.key)

        let inbox = MentionInboxStore(defaults: defaults)
        inbox.activate(account: 1)
        #expect(inbox.entries.isEmpty)
        #expect(defaults.data(forKey: MentionInboxStore.key) != nil)
        #expect(defaults.data(forKey: MentionInboxStore.storageKey(1)) == nil)
        inbox.activate(account: 2)
        #expect(inbox.entries.isEmpty)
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

    @Test func legacyDraftsAndInboxWithoutAnOwnerStayPrivate() async throws {
        let defaults = suiteDefaults()
        defaults.set(try JSONEncoder().encode(["10": "legacy draft"]), forKey: "PaneCordDraftsV1")
        let entry = MentionInboxEntry(channel: 10, message: 5, guild: 1, authorID: 99,
                                      authorName: "Ada", preview: "hey @you", isUnread: true)
        defaults.set(try JSONEncoder().encode([entry]), forKey: MentionInboxStore.key)

        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        #expect(model.draft(for: 10).isEmpty)
        #expect(!model.inbox.entries.contains { $0.message == entry.message })
        #expect(defaults.data(forKey: "PaneCordDraftsV1") != nil)
        let legacy = try #require(defaults.data(forKey: MentionInboxStore.key))
        #expect(try JSONDecoder().decode([MentionInboxEntry].self, from: legacy) == [entry])

        let first = try #require(model.currentUser).id
        model.activateAccountLocalState(first + 1000)
        #expect(model.draft(for: 10).isEmpty)
        #expect(model.inbox.entries.isEmpty)
    }

    @Test func twoWindowsShareDraftsWithoutClobberingEachOther() async throws {
        let defaults = suiteDefaults()
        let make = {
            AppModel(service: MockDiscordClient(), persistsAppearance: false,
                     persistsDrafts: true, localStateDefaults: defaults)
        }
        let first = make()
        let second = make()
        await first.bootstrap()
        await second.bootstrap()
        let account = try #require(first.currentUser).id

        first.setDraft("from first window", for: 10)
        second.setDraft("from second window", for: 11)
        // Flush in the opposite order to editing: neither flush may erase the other's channel.
        second.flushDrafts()
        first.flushDrafts()
        #expect(first.draft(for: 10) == "from first window")
        #expect(first.draft(for: 11) == "from second window")
        #expect(second.draft(for: 10) == "from first window")

        // Same channel: the last edit wins, not the last flush.
        first.setDraft("edited first", for: 10)
        second.setDraft("edited second", for: 10)
        first.flushDrafts()
        second.flushDrafts()
        first.clearDraft(ifMatching: "from first window", for: 10)
        #expect(first.draft(for: 10) == "edited second")

        let stored = try #require(defaults.data(forKey: AppModel.draftsStorageKey(account)))
        let decoded = try JSONDecoder().decode([String: String].self, from: stored)
        #expect(decoded == ["10": "edited second", "11": "from second window"])
    }

    @Test func aPendingSaveFromTheOtherWindowCannotResurrectClearedDrafts() async throws {
        let defaults = suiteDefaults()
        let make = {
            AppModel(service: MockDiscordClient(), persistsAppearance: false,
                     persistsDrafts: true, localStateDefaults: defaults)
        }
        let first = make()
        let second = make()
        await first.bootstrap()
        await second.bootstrap()
        let account = try #require(first.currentUser).id

        second.setDraft("stale", for: 10)
        first.setDraft("to clear", for: 11)
        first.flushDrafts()
        first.clearLocalDrafts()
        // The second window's debounced save (300 ms) fires after the clear, during
        // the sign-out itself; let the real timer run instead of flushing by hand.
        try await Task.sleep(for: .milliseconds(450))
        #expect(defaults.data(forKey: AppModel.draftsStorageKey(account)) == nil)

        // Signing back in to the same account shows no resurrected drafts anywhere.
        second.activateAccountLocalState(account)
        #expect(second.draft(for: 10).isEmpty)
        #expect(second.draft(for: 11).isEmpty)
        first.setDraft("new session", for: 12)
        second.setDraft("late edit", for: 12)
        second.clearLocalDrafts()
        second.flushDrafts()
        #expect(first.draft(for: 12) == "new session")
        first.activateAccountLocalState(account)
        #expect(first.draft(for: 10).isEmpty)
        #expect(account != 0)
    }

    @Test func aNumericAliasKeyDoesNotDestroyValidDrafts() async throws {
        let defaults = suiteDefaults()
        let account = try await MockDiscordClient().currentUser().id
        let payload = #"{"10":"valid","010":"alias","abc":"junk","0":"zero","11":"also valid"}"#
        defaults.set(Data(payload.utf8), forKey: AppModel.draftsStorageKey(account))
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        #expect(model.draft(for: 10) == "valid")
        #expect(model.draft(for: 11) == "also valid")
    }

    @Test func damagedLegacyDraftsAreNotDeletedUnread() async throws {
        let defaults = suiteDefaults()
        defaults.set(Data("not json".utf8), forKey: "PaneCordDraftsV1")
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false,
                             persistsDrafts: true, localStateDefaults: defaults)
        await model.bootstrap()
        #expect(model.currentUser != nil)
        #expect(defaults.data(forKey: "PaneCordDraftsV1") != nil, "undecodable legacy data stays for inspection")
        #expect(model.draft(for: 10).isEmpty)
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
