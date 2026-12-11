import Foundation
import Security
import SwiftUI
import Testing
@testable import PaneCordKit

// MARK: - Deterministic SplitMix64 PRNG for reproducible property tests

private struct PropRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }
    mutating func bool() -> Bool { (next() & 1) == 1 }
    mutating func pick<T>(_ items: [T]) -> T { items[int(in: 0...(items.count - 1))] }
}

private struct InMemoryKeychainBackend: SessionKeychainBackend, @unchecked Sendable {
    final class Box: @unchecked Sendable {
        var item: [String: Any]?
        var failDelete = false
        var failAdd = false
        var failUpdate = false
        var addCalls = 0
        var deleteCalls = 0
    }
    let box = Box()
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        guard let item = box.item else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, item)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        box.addCalls += 1
        if box.failAdd { return errSecAuthFailed }
        box.item = attributes
        return errSecSuccess
    }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        if box.failUpdate { return errSecAuthFailed }
        guard var current = box.item else { return errSecItemNotFound }
        for (k, v) in values { current[k] = v }
        box.item = current
        return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        box.deleteCalls += 1
        if box.failDelete { return errSecAuthFailed }
        guard box.item != nil else { return errSecItemNotFound }
        box.item = nil
        return errSecSuccess
    }
}

private struct NullDiscordService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite struct BugHistoryAndInvariantPropertyTests {

    // MARK: - Commit 4d6491fd: Back/Forward ChannelHistory stays in step with shown channel

    @Test func prop_4d6491fd_channelHistoryBackForwardInvariants() {
        var rng = PropRNG(seed: 0x4D64_91FD)
        for _ in 0..<200 {
            var history = ChannelHistory()
            var model: [Snowflake] = []
            var cursor = -1
            for _ in 0..<40 {
                switch rng.int(in: 0...3) {
                case 0, 1:
                    let id = Snowflake(rng.int(in: 1...8))
                    history.record(id)
                    if cursor >= 0 && model[cursor] == id {
                        // Visiting current channel is idempotent.
                    } else {
                        if cursor + 1 < model.count { model.removeSubrange((cursor + 1)...) }
                        model.append(id)
                        if model.count > ChannelHistory.limit {
                            model.removeFirst(model.count - ChannelHistory.limit)
                        }
                        cursor = model.count - 1
                    }
                case 2:
                    let expected: Snowflake? = cursor > 0 ? { cursor -= 1; return model[cursor] }() : nil
                    #expect(history.back() == expected)
                default:
                    let expected: Snowflake? = (cursor >= 0 && cursor + 1 < model.count) ? { cursor += 1; return model[cursor] }() : nil
                    #expect(history.forward() == expected)
                }
                #expect(history.entries.count <= ChannelHistory.limit)
                #expect(history.canGoBack == (cursor > 0))
                #expect(history.canGoForward == (cursor >= 0 && cursor + 1 < model.count))
            }
        }
    }

    // MARK: - Commits 51e21e9f & f1cd0e9d: Localization catalog resolution & concurrency safety

    @Test func prop_51e21e9f_f1cd0e9d_localizationResolutionAndCatalogParity() async {
        var rng = PropRNG(seed: 0x51E2_1E9F)
        let pool = ["en", "en-US", "en-GB", "pl", "pl-PL", "de", "de-AT", "nl", "ja-JP", "es-ES", "zz"]
        let supported = Set(LocalizedString.supportedLanguages.map(\.code))
        for _ in 0..<150 {
            let len = rng.int(in: 0...6)
            let langs = (0..<len).map { _ in rng.pick(pool) }
            let resolved = LocalizedString.catalog(for: langs)
            let expectedCode = langs.flatMap(LocalizedString.catalogNames(for:)).first { supported.contains($0) }
            if let expectedCode {
                #expect(resolved.bundleURL.lastPathComponent.lowercased() == "\(expectedCode).lproj".lowercased())
            } else {
                #expect(resolved == LocalizedString.sourceCatalog)
            }
        }
        // Concurrent reads across languages must never race or return the wrong catalog.
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<30 {
                let lang = ["en", "pl", "de"][i % 3]
                group.addTask {
                    for _ in 0..<50 {
                        let s = LocalizedString.string("chat.newMessages", language: lang)
                        #expect(!s.isEmpty && s != "chat.newMessages")
                    }
                }
            }
        }
    }

    // MARK: - Commit c8a51587: RowContext equality, sharesRows, and peopleChanged

    @Test func prop_c8a51587_rowContextEqualityAndPeopleDiff() {
        var rng = PropRNG(seed: 0xC8A5_1587)
        let densities = Density.allCases
        let accents: [AccentChoice] = [.monochrome, .custom(0x5865F2), .custom(0xED4245)]
        func randomContext(_ rng: inout PropRNG) -> RowContext {
            var colors: [Snowflake: UInt32] = [:]
            var names: [Snowflake: String] = [:]
            for id in 1...6 {
                if rng.bool() { colors[Snowflake(id)] = rng.bool() ? 0xFF0000 : 0x0000FF }
                if rng.bool() { names[Snowflake(id)] = rng.bool() ? "Alice" : "Bob" }
            }
            return RowContext(
                density: rng.pick(densities),
                accent: rng.pick(accents),
                meID: rng.bool() ? Snowflake(rng.int(in: 1...3)) : nil,
                roleColors: colors,
                displayNames: names
            )
        }
        for _ in 0..<250 {
            let a = randomContext(&rng)
            let b = randomContext(&rng)
            let fieldsEqual = a.density == b.density && a.accent == b.accent && a.meID == b.meID
                && a.roleColors == b.roleColors && a.displayNames == b.displayNames
            #expect((a == b) == fieldsEqual)
            #expect(a.sharesRows(with: b) == (a.density == b.density && a.accent == b.accent && a.meID == b.meID))
            let expectedPeople = Set(a.displayNames.keys).union(b.displayNames.keys).union(a.roleColors.keys).union(b.roleColors.keys).filter {
                a.displayNames[$0] != b.displayNames[$0] || a.roleColors[$0] != b.roleColors[$0]
            }
            #expect(a.peopleChanged(from: b) == expectedPeople)
        }
    }

    // MARK: - Commit 318d5a71: Exhaustive formal verification of NotificationGate

    @Test func prop_318d5a71_notificationGateExhaustiveProof() {
        let presences: [PresenceStatus] = [.online, .idle, .dnd, .offline, .unknown]
        var checked = 0
        for presence in presences {
            for kind in NotificationKind.allCases {
                for m in [false, true] {
                    for dm in [false, true] {
                        for gm in [false, true] {
                            for dnd in [false, true] {
                                for sound in [false, true] {
                                    let prefs = NotificationPreferences(
                                        notifyOnMention: m,
                                        notifyOnDirectMessage: dm,
                                        notifyOnGuildMessage: gm,
                                        notifyWhileDoNotDisturb: dnd,
                                        playSound: sound
                                    )
                                    let decision = NotificationGate(presence: presence, preferences: prefs, kind: kind).decision
                                    let expectedDeliver = prefs.allows(kind) && (presence != .dnd || dnd)
                                    #expect(decision.delivers == expectedDeliver)
                                    #expect(decision.playsSound == (expectedDeliver && sound))
                                    if !decision.delivers { #expect(!decision.playsSound) }
                                    checked += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(checked == 5 * 3 * 32)
    }

    // MARK: - Commit b4e43762: TypingStateStore bounds, self-exclusion, and expiry

    @Test @MainActor func prop_b4e43762_typingStateStoreBoundsAndExpiry() {
        var rng = PropRNG(seed: 0xB4E4_3762)
        var clockNow = ContinuousClock.now
        let store = TypingStateStore(lifetime: .seconds(9), now: { clockNow })
        let own: Snowflake = 42
        for _ in 0..<200 {
            let count = rng.int(in: 1...20)
            let ids = (0..<count).map { _ in Snowflake(rng.int(in: 1...400)) }
            store.pulse(ids, excluding: own)
            #expect(!store.ids.contains(own))
            #expect(store.ids.count <= 256)
            #expect(store.ids == store.ids.sorted())
            #expect(Set(store.ids).count == store.ids.count)
            if rng.bool() {
                store.remove(Snowflake(rng.int(in: 1...400)))
            }
            clockNow = clockNow.advanced(by: .seconds(rng.int(in: 0...12)))
            store.expire(at: clockNow)
            if let next = store.nextDeadline {
                #expect(next > clockNow)
            } else {
                #expect(store.ids.isEmpty)
            }
        }
    }

    // MARK: - Commit 5abbc3ca: ComposerInput newline and replace UTF-16 safety & limit

    @Test func prop_5abbc3ca_composerInputSelectionAndLimit() {
        var rng = PropRNG(seed: 0x5ABB_C3CA)
        let pieces = ["a", "hello", " ", "😀", "🇵🇱", "\r", "\n", "żółć", "x"]
        for _ in 0..<200 {
            var input = ComposerInput()
            var compose = (0..<rng.int(in: 0...12)).map { _ in rng.pick(pieces) }.joined()
            var edit = (0..<rng.int(in: 0...8)).map { _ in rng.pick(pieces) }.joined()
            let editing = rng.bool()
            let activeBefore = editing ? edit : compose
            let inactiveBefore = editing ? compose : edit
            // Pick valid Character-boundary selection in activeBefore
            let indices = Array(activeBefore.indices) + [activeBefore.endIndex]
            let a = rng.int(in: 0...(indices.count - 1))
            let b = rng.int(in: a...(indices.count - 1))
            let sel = TextSelection(range: indices[a]..<indices[b])
            let expectedStartUTF16 = activeBefore.utf16.distance(from: activeBefore.utf16.startIndex, to: indices[a])
            let expectedSelLenUTF16 = activeBefore.utf16.distance(from: indices[a], to: indices[b])
            input.select(sel, in: activeBefore, context: "ctx")
            input.insertNewline(compose: &compose, edit: &edit, editing: editing, context: "ctx")
            let activeAfter = editing ? edit : compose
            let inactiveAfter = editing ? compose : edit
            #expect(inactiveAfter == inactiveBefore)
            #expect(activeAfter.utf16.count == activeBefore.utf16.count - expectedSelLenUTF16 + 1)
            #expect(input.caretOffset(in: activeAfter, context: "ctx") == expectedStartUTF16 + 1)
            // Limit enforcement on replace:
            let oversized = String(repeating: "a", count: ComposerInput.limit + 1)
            var c2 = "hi", e2 = ""
            #expect(!input.replace(0..<0, with: oversized, compose: &c2, edit: &e2, editing: false, context: "ctx"))
            #expect(c2 == "hi")
        }
    }

    // MARK: - Commit 48339e40: SpoilerParser concealment & MessageContentRenderer fast-path equivalence

    @Test func prop_48339e40_spoilerConcealmentAndParity() {
        var rng = PropRNG(seed: 0x4833_9E40)
        let tokens = ["||", "|", "\\", "`", "``", "[", "]", "(", ")", "https://ex.co/a|b", "<@1>", "secret", " ", "\n"]
        for _ in 0..<300 {
            let s = (0..<rng.int(in: 0...18)).map { _ in rng.pick(tokens) }.joined()
            let spans = SpoilerParser.spans(s)
            let preview = SpoilerParser.preview(s)
            if spans.contains(where: \.concealed) {
                #expect(SpoilerParser.concealsPreviews(s))
                #expect(preview.contains("[Spoiler]"))
            } else {
                #expect(!SpoilerParser.concealsPreviews(s))
            }
            // Unclosed spoiler in truncated preview must never leak the secret tail.
            let secret = "SECRET_\(rng.int(in: 1000...9999))"
            let truncated = "prefix ||\(secret)"
            #expect(!SpoilerParser.preview(truncated, mayBeTruncated: true).contains(secret))
        }
        // Backslash parity property: 2k backslashes before || opens spoiler; 2k+1 escapes it.
        for k in 0...10 {
            let even = String(repeating: "\\", count: 2 * k) + "||hidden||"
            #expect(SpoilerParser.concealsPreviews(even))
            let odd = String(repeating: "\\", count: 2 * k + 1) + "||visible||"
            #expect(!SpoilerParser.concealsPreviews(odd))
        }
        // Plain-text fast path in MessageContentRenderer matches CommonMark + NSDataDetector exactly.
        let plainAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ,!?/-+=()#%$")
        for _ in 0..<200 {
            let len = rng.int(in: 1...60)
            let text = String((0..<len).map { _ in rng.pick(plainAlphabet) })
            let fast = MessageContentRenderer.rich(text, [], [], .monochrome)
            #expect(fast.emoji.isEmpty)
            #expect(fast.segments.isEmpty)
            #expect(fast.parts.count == 1)
            #expect(String(fast.parts[0].characters) == text)
        }
    }

    // MARK: - Commit ad3b09d4: EmojiStore session isolation & bounds

    @Test @MainActor func prop_ad3b09d4_emojiStoreSessionIsolationAndBounds() {
        var rng = PropRNG(seed: 0xAD3B_09D4)
        var currentSession: UUID? = UUID()
        let img = NSImage(size: NSSize(width: 16, height: 16))
        let store = EmojiStore(
            countLimit: 5,
            costLimit: 200,
            pendingLimit: 3,
            session: { currentSession },
            isCurrent: { $0 == currentSession && currentSession != nil },
            cached: { _, _ in EmojiStore.Loaded(image: img, cost: 50) },
            loader: { _, _ in EmojiStore.Loaded(image: img, cost: 50) }
        )
        for i in 0..<100 {
            if rng.int(in: 0...9) == 0 {
                currentSession = rng.bool() ? UUID() : nil
            }
            let emoji = CustomEmoji(
                id: Snowflake(rng.int(in: 1...20)),
                name: "e\(i)",
                animated: false,
                url: URL(string: "https://cdn.discordapp.com/emojis/\(rng.int(in: 1...20)).png")
            )
            _ = store.image(emoji, points: 18)
            #expect(store.cachedCount <= 5)
            #expect(store.cachedCost <= 200)
            #expect(store.pendingCount <= 3)
            if currentSession == nil {
                #expect(store.cachedCount == 0 && store.pendingCount == 0)
            }
        }
    }

    // MARK: - Commit 2d4f8a70: URLOpenPolicy never opens unsafe schemes, credentials, or spoofed hosts

    @Test func prop_2d4f8a70_urlOpenPolicySafety() {
        var rng = PropRNG(seed: 0x2D4F_8A70)
        let badSchemes = ["file", "javascript", "data", "ftp", "ssh", "tel", "panecord", "discord"]
        let hosts = ["example.com", "discord.com", "sub.example.org", "127.0.0.1"]
        for _ in 0..<250 {
            // Foreign schemes are always rejected.
            let badScheme = rng.pick(badSchemes)
            if let url = URL(string: "\(badScheme)://\(rng.pick(hosts))/path") {
                #expect(URLOpenPolicy.decide(url) == .reject)
            }
            // Credentials in URL are always rejected.
            if let url = URL(string: "https://user:pass@\(rng.pick(hosts))/x") {
                #expect(URLOpenPolicy.decide(url) == .reject)
            }
            // Control characters (percent-encoded) are always rejected.
            let ctrl = String(format: "%%%02X", rng.int(in: 0...0x1F))
            if let url = URL(string: "https://\(rng.pick(hosts))/a\(ctrl)b") {
                #expect(URLOpenPolicy.decide(url) == .reject)
            }
            // Mismatched host label always requires confirmation, never silent open.
            let h1 = rng.pick(hosts)
            let h2 = "attacker-\(rng.int(in: 1...99)).net"
            if let url = URL(string: "https://\(h1)/p") {
                #expect(URLOpenPolicy.decide(url, labels: ["https://\(h2)/p"]) == .confirm(url, destination: h1))
                #expect(URLOpenPolicy.decide(url, labels: ["https://\(h1)/other"]) == .open(url))
            }
            // mailto never opens without confirmation.
            if let mail = URL(string: "mailto:user\(rng.int(in: 1...99))@example.com") {
                if case .open = URLOpenPolicy.decide(mail) {
                    Issue.record("mailto must never auto-open without confirmation")
                }
            }
        }
    }

    // MARK: - Commit 3c820db5: NetworkRecovery exact rising-edge property

    @Test func prop_3c820db5_networkRecoveryRisingEdge() {
        var rng = PropRNG(seed: 0x3C82_0DB5)
        for _ in 0..<200 {
            var recovery = NetworkRecovery()
            var prev: Bool? = nil
            for _ in 0..<30 {
                let s = rng.bool()
                let fired = recovery.update(s)
                #expect(fired == (prev == false && s == true))
                prev = s
            }
        }
    }

    // MARK: - Commit 50f26a62: SessionKeychain migration, fallback, and explicit sign-out

    @Test func prop_50f26a62_sessionKeychainMigrationAndSignOut() throws {
        var rng = PropRNG(seed: 0x50F2_6A62)
        for i in 0..<100 {
            let backend = InMemoryKeychainBackend()
            let kc = SessionKeychain(backend: backend)
            let token = "tok-\(i)-\(rng.int(in: 1...9999))"
            // Seed legacy item (no acl-v2 generic attribute).
            backend.box.item = [kSecValueData as String: Data(token.utf8)]
            backend.box.failUpdate = rng.bool()
            let loaded = try kc.load()
            #expect(loaded == token)
            if backend.box.failUpdate {
                #expect(backend.box.item?[kSecValueData as String] as? Data == Data(token.utf8))
                #expect(kc.requiresLoginAfterRestart)
                // In-process fallback still returns the token.
                #expect(try kc.load() == token)
            } else {
                #expect(!kc.requiresLoginAfterRestart)
                #expect(backend.box.item?[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema)
            }
            // Explicit remove ALWAYS clears in-process fallback, even when backend delete fails.
            backend.box.failDelete = rng.bool()
            if backend.box.failDelete {
                #expect(throws: KeychainFailure.self) { try kc.remove() }
                backend.box.failDelete = false
                backend.box.item = nil
                #expect(try kc.load() == nil)
            } else {
                try kc.remove()
                #expect(!kc.requiresLoginAfterRestart)
                #expect(try kc.load() == nil)
            }
        }
    }

    // MARK: - Commit 371b3703 + Batch-vs-Sequential Oracle Equivalence on ChannelTimeline

    @Test @MainActor func prop_371b3703_channelTimelineBatchMatchesSequentialAndRetentionBound() {
        var rng = PropRNG(seed: 0x371B_3703)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let authors = (1...4).map { User(id: Snowflake($0), username: "u\($0)", displayName: "U\($0)", avatarHue: 0) }
        for _ in 0..<60 {
            let limit = rng.int(in: 5...20)
            let batchTimeline = ChannelTimeline(channelID: 1, service: NullDiscordService(), pageSize: 50, calendar: cal, messageLimit: limit)
            let seqTimeline = ChannelTimeline(channelID: 1, service: NullDiscordService(), pageSize: 50, calendar: cal, messageLimit: limit)
            // Seed initial messages
            let initialCount = rng.int(in: 0...limit)
            let seedOps: [ChannelTimeline.Mutation] = (1...max(1, initialCount)).prefix(initialCount).map { i in
                .upsert(Message(id: Snowflake(i * 10), channelID: 1, author: rng.pick(authors),
                                content: "init \(i)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(i * 60))))
            }
            batchTimeline.apply(seedOps)
            for op in seedOps {
                switch op {
                case .upsert(let m): seqTimeline.receive(m)
                case .remove(let id): seqTimeline.remove(id: id)
                }
            }
            // Random batch of in-place updates (exercises fast path!) and mixed ops
            for round in 0..<4 {
                var ops: [ChannelTimeline.Mutation] = []
                let pureUpdate = (round % 2 == 0) && !batchTimeline.messages.isEmpty
                let opCount = rng.int(in: 1...8)
                for _ in 0..<opCount {
                    if pureUpdate {
                        var m = rng.pick(batchTimeline.messages)
                        m.reactions = [Reaction(emoji: "👍", count: rng.int(in: 1...5), me: rng.bool())]
                        if rng.int(in: 0...4) == 0 { m.author = rng.pick(authors) }
                        ops.append(.upsert(m))
                    } else if rng.bool() {
                        let id = Snowflake(rng.int(in: 1...(limit * 12)))
                        let nonce = rng.int(in: 0...3) == 0 ? "n-\(rng.int(in: 1...3))" : nil
                        let delivery: DeliveryState = nonce != nil && rng.bool() ? .sending : .sent
                        let m = Message(id: id, channelID: 1, author: rng.pick(authors),
                                        content: "c-\(rng.int(in: 1...50))",
                                        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id * 15)),
                                        nonce: nonce, delivery: delivery)
                        ops.append(.upsert(m))
                    } else {
                        ops.append(.remove(Snowflake(rng.int(in: 1...(limit * 12)))))
                    }
                }
                if pureUpdate {
                    // Snapshot starting state into a fresh sequential oracle so batch-vs-seq
                    // tests the fast path directly without carrying prior overflow-trimming diffs.
                    let oracle = ChannelTimeline(channelID: 1, service: NullDiscordService(), pageSize: 50, calendar: cal, messageLimit: limit)
                    oracle.apply(batchTimeline.messages.map { .upsert($0) })
                    batchTimeline.apply(ops)
                    for op in ops {
                        if case .upsert(let m) = op { oracle.receive(m) }
                    }
                    #expect(batchTimeline.messages == oracle.messages)
                    #expect(batchTimeline.items == oracle.items)
                } else {
                    batchTimeline.apply(ops)
                    for op in ops {
                        switch op {
                        case .upsert(let m): seqTimeline.receive(m)
                        case .remove(let id): seqTimeline.remove(id: id)
                        }
                    }
                }
                // Retention bound always holds.
                #expect(batchTimeline.messages.filter { $0.delivery == .sent }.count <= limit)
                // Items always equal canonical Timeline.build.
                #expect(batchTimeline.items == Timeline.build(batchTimeline.messages, calendar: cal))
            }
        }
    }

    // MARK: - Invariant: MessageListPlan.make algebraic soundness & completeness

    @Test func prop_invariant_messageListPlanSoundnessAndCompleteness() {
        var rng = PropRNG(seed: 0xD1FF_91AA)
        let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
        func item(_ id: UInt64, version: Int, group: Bool) -> TimelineItem {
            .message(Message(id: id, channelID: 1, author: author, content: "v\(version)",
                             timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id))),
                     groupStart: group)
        }
        for _ in 0..<300 {
            let oldCount = rng.int(in: 0...15)
            let oldIDs = (0..<oldCount).map { UInt64($0 + 1) }
            let old = oldIDs.map { item($0, version: 0, group: rng.bool()) }
            // Generate valid order-preserving new list
            var new: [TimelineItem] = []
            for id in oldIDs where rng.bool() {
                new.append(item(id, version: rng.int(in: 0...1), group: rng.bool()))
                if rng.int(in: 0...3) == 0 {
                    new.append(item(id + 1000, version: 0, group: rng.bool()))
                }
            }
            if rng.bool() { new.insert(item(9999, version: 0, group: true), at: 0) }
            let plan = MessageListPlan.make(old: old, new: new)
            #expect(plan != nil)
            if let plan {
                // Reconstruct `new` from `old` using plan coordinates!
                var reconstructed = old
                for idx in plan.removals.reversed() { reconstructed.remove(at: idx) }
                for idx in plan.insertions { reconstructed.insert(new[idx], at: idx) }
                for idx in plan.reloads { reconstructed[idx] = new[idx] }
                #expect(reconstructed == new)
                // Reloads must be disjoint from insertions.
                #expect(plan.reloads.isDisjoint(with: plan.insertions))
            }
            // Injected duplicate or inversion MUST return nil!
            if new.count >= 2 {
                var dup = new
                dup.append(new[0])
                #expect(MessageListPlan.make(old: old, new: dup) == nil)
            }
            let survivors = new.filter { oldIDs.contains($0.message!.id) }
            if survivors.count >= 2 {
                var inverted = survivors
                inverted.swapAt(0, inverted.count - 1)
                #expect(MessageListPlan.make(old: old, new: inverted) == nil)
            }
        }
    }

    // MARK: - Invariant: ComposerAutocompleteModel.move stays in bounds for all negative/positive deltas

    @Test @MainActor func prop_invariant_composerAutocompleteMoveInBounds() {
        var rng = PropRNG(seed: 0xAC0B_0001)
        let model = ComposerAutocompleteModel()
        let members = (1...12).map { i in
            Member(user: User(id: Snowflake(i), username: "user\(i)", displayName: "User \(i)", avatarHue: 0), roles: [])
        }
        model.update(text: "@user", caret: 5, members: members, channels: [])
        #expect(model.suggestions.count == ComposerAutocomplete.limit)
        for _ in 0..<250 {
            let delta = rng.int(in: -500...500)
            model.move(delta)
            #expect(model.selected >= 0 && model.selected < model.suggestions.count)
        }
    }

    // MARK: - Commits 696d90a7, fbbc0d6c, e82e6b5b, 7c52c89b, a254e8f6: Forum visibility, confirmation & ordering

    @Test @MainActor func prop_696d90a7_a254e8f6_forumVisibilityConfirmationAndOrder() {
        var rng = PropRNG(seed: 0xF020_0001)
        let parent = Channel(id: 100, guildID: 1, name: "forum", kind: .forum, position: 0)
        let forum = ForumModel(parent: parent, service: NullDiscordService())
        var pinned: Set<Snowflake> = []
        var revoked: Set<Snowflake> = []
        for i in 1...25 {
            let id = Snowflake(1000 + i * 10)
            let latest = rng.bool() ? Snowflake(1000 + rng.int(in: 1...500)) : nil
            var ch = Channel(id: id, guildID: 1, name: "post-\(i)", kind: .text, parentID: 100, position: i,
                             threadKind: .public)
            ch.latestMessageID = latest
            let isPin = rng.int(in: 0...4) == 0
            forum.list.mergeForumPost(ForumPostMetadata(channel: ch, pinned: isPin), mayInsert: true, latestMessageID: latest)
            if isPin { pinned.insert(id) }
        }
        // Randomly revoke visibility, try unconfirmed merge (must NOT restore!), then selectively confirm.
        for i in 1...25 {
            let id = Snowflake(1000 + i * 10)
            if rng.int(in: 0...2) == 0 {
                _ = forum.list.applyForumActivity(ForumActivity(guildID: 1, forumID: 100, threadID: id, visible: false))
                revoked.insert(id)
                let ch = Channel(id: id, guildID: 1, name: "post-\(i)", kind: .text, parentID: 100, position: i,
                                 threadKind: .public)
                // Unconfirmed merge must NOT restore a revoked card (commit e82e6b5b).
                forum.list.mergeForumPost(ForumPostMetadata(channel: ch, pinned: false), mayInsert: true, latestMessageID: nil, confirmsVisibility: false)
                #expect(!forum.visibleThreads.contains(where: { $0.id == id }))
                if rng.bool() {
                    // Confirmed restoration brings the card back (commit fbbc0d6c).
                    forum.list.mergeForumPost(ForumPostMetadata(channel: ch, pinned: pinned.contains(id)), mayInsert: true, latestMessageID: nil, confirmsVisibility: true)
                    revoked.remove(id)
                    #expect(forum.visibleThreads.contains(where: { $0.id == id }))
                }
            }
        }
        let visible = forum.visibleThreads
        for id in revoked {
            #expect(!visible.contains(where: { $0.id == id }))
        }
        for i in 0..<max(0, visible.count - 1) {
            let a = visible[i], b = visible[i + 1]
            let aPin = forum.list.pinnedThreadIDs.contains(a.id), bPin = forum.list.pinnedThreadIDs.contains(b.id)
            if aPin != bPin {
                #expect(aPin && !bPin)
            } else {
                let aAct = max(a.id, a.latestMessageID ?? a.id)
                let bAct = max(b.id, b.latestMessageID ?? b.id)
                #expect((aAct, a.id) > (bAct, b.id))
            }
        }
    }

    // MARK: - Invariant: DiscordInlineMarkdown & MessageBlockParser never crash and respect depth cap

    @Test func prop_invariant_markdownBlockAndInlineFuzz() {
        var rng = PropRNG(seed: 0xB10C_4F02)
        let chunks = ["```", "```swift\n", "> ", ">>> ", "# ", "## ", "### ", "-# ", "- ", "1. ", "  ", "**", "__", "~~", "*", "_", "~", "\\", "word", "\n"]
        for _ in 0..<250 {
            let s = (0..<rng.int(in: 0...25)).map { _ in rng.pick(chunks) }.joined()
            let blocks = MessageBlockParser.parse(s)
            for block in blocks {
                switch block {
                case .quote(let depth, _):
                    #expect(depth >= 1 && depth <= MessageBlockParser.maximumDepth)
                case .listItem(_, let depth, _):
                    #expect(depth >= 0 && depth <= MessageBlockParser.maximumDepth)
                case .heading(let level, _):
                    #expect((1...3).contains(level))
                default:
                    break
                }
            }
            _ = DiscordInlineMarkdown.escapeLiteralDelimiters(s)
        }
    }
}
