import Foundation
import Observation

/// Paged history of one channel plus optimistic sends.
@MainActor @Observable
public final class ChannelTimeline {
    public struct Focus: Equatable { public let id: Snowflake; public let token: UUID }
    public private(set) var focus: Focus?
    @ObservationIgnored private var keyboardTarget: UUID?

    private func highlight(_ message: Snowflake, focusTable: Bool) {
        let target = Focus(id: message, token: UUID())
        keyboardTarget = focusTable ? target.token : nil
        focus = target
    }

    /// Only the first live view of a user-selected result may transfer focus.
    /// Rebuilding the table (for example after a language change) must not
    /// move the cursor out of the composer again.
    func takeKeyboardTarget(_ token: UUID) -> Bool {
        guard !isRetired, focus?.token == token, keyboardTarget == token else { return false }
        keyboardTarget = nil
        return true
    }
    @ObservationIgnored private var shownFocus: UUID?

    /// A jump moves the list once. The reader who comes back to the channel, or whose
    /// table was rebuilt, must not be taken there again.
    func takeFocus(_ token: UUID) -> Bool {
        guard shownFocus != token else { return false }
        shownFocus = token
        return true
    }
    private var contextMutations: [Snowflake: Message] = [:]
    private var contextMutationsOverflowed = false
    public private(set) var contextTarget: Snowflake?
    public private(set) var isLoadingContext = false
    public let channelID: Snowflake
    public let pageSize: Int
    public let messageLimit: Int
    /// History remains available remotely, but this retained window is full.
    public var isHistoryCapped: Bool { hasMoreOlder && sentCount >= messageLimit }
    /// How many rows in `messages` are delivered, kept in step with every commit so
    /// `isHistoryCapped` is O(1).
    @ObservationIgnored public private(set) var sentCount = 0
    var preventsEviction: Bool { outstandingSnapshots > 0 || messages.contains { $0.delivery != .sent } }
    @ObservationIgnored var retentionDidChange: (() -> Void)?
    /// Parses a fetched page's Markdown off the main thread before it is committed.
    @ObservationIgnored var prewarm: (@Sendable ([Message]) async -> Void)?
    /// Called with the ranking key and `true` after a reaction this account added is
    /// accepted, so the account's reaction ranking fills from this device too.
    @ObservationIgnored var emojiUsed: ((String, Bool) -> Void)?
    @ObservationIgnored private var isRetired = false
    /// Fast-path lookup when `messages` has unique IDs in strictly ascending order.
    @ObservationIgnored private var idIndex: [Snowflake: Int]? = [:]
    /// Maps each message index in `messages` to its row index in `items`.
    @ObservationIgnored private var messageItemIndex: [Int] = []

    /// Permanently detach an evicted instance, including references held by old views.
    func retire() {
        precondition(!preventsEviction)
        isRetired = true
        generation += 1
        pendingDrafts.removeAll()
        unconfirmedCachedIDs.removeAll()
        retentionDidChange = nil
    }
    public private(set) var messages: [Message] = []
    public private(set) var items: [TimelineItem] = []
    public private(set) var hasMoreOlder = true
    public private(set) var isLoadingOlder = false
    public private(set) var isLoadingNewer = false
    public private(set) var isLoaded = false
    /// True while the first page is still on its way and nothing is on screen yet, so the
    /// view can show loading instead of a blank table (or, worse, an empty-channel intro
    /// for a channel whose messages simply have not arrived). Cached rows already shown,
    /// a failed load (the error banner speaks for it), and a context jump (its own banner
    /// and spinner) are not initial loading.
    public var showsInitialLoading: Bool {
        !isLoaded && messages.isEmpty && lastError == nil && contextTarget == nil
    }
    public private(set) var lastChange: TimelineChange = .reload
    /// Increments on every mutation, so views can cheaply detect changes.
    public private(set) var revision = 0
    @ObservationIgnored private var lastTailAppend: (previous: Int, current: Int)?
    /// The revision the newest change appended onto when it was a pure tail append (no row
    /// before it changed); nil after any other change.
    public var tailAppendBase: Int? {
        lastTailAppend.flatMap { $0.current == revision ? $0.previous : nil }
    }
    public private(set) var lastError: String?

    @ObservationIgnored private let service: any DiscordClientService
    @ObservationIgnored private let calendar: Calendar
    public private(set) var isLoadingInitial = false
    @ObservationIgnored private var generation: UInt64 = 0
    /// Cached preview row IDs not yet confirmed by a live page or live gateway mutation.
    /// Retained across `resync()` retries until `isLoaded` becomes true so rows deleted
    /// while offline never survive as ghosts.
    @ObservationIgnored private var unconfirmedCachedIDs: Set<Snowflake> = []
    @ObservationIgnored private var confirmedNonces: Set<String> = []
    @ObservationIgnored private var pendingUploads: [String: RetainedUpload] = [:]
    /// The exact draft of every unresolved send (text too), so a retry replays the original
    /// `@silent`/`/tts` flags and nonce instead of reconstructing them from the visible row.
    /// Pruned in `commit` once the row is sent or removed.
    @ObservationIgnored private var pendingDrafts: [String: MessageDraft] = [:]
    /// Process-wide nonce sequence: two timelines of one session (two windows) sharing a
    /// frozen clock must still mint different nonces for the same channel.
    @ObservationIgnored private static var nonceSequence: UInt64 = 0
    private static func nextNonce(at date: Date) -> String {
        nonceSequence &+= 1
        return String(SnowflakeCodec.make(date: date, sequence: nonceSequence))
    }
    @ObservationIgnored private let uploadBudget: UploadRetentionBudget
    @ObservationIgnored private var uploadGeneration: UInt64 = 0
    @ObservationIgnored private var sendDate: () -> Date = Date.init
    @ObservationIgnored private var localSequence: UInt64 = 0
    // Retain deletions only while older snapshots or sends can still complete.
    @ObservationIgnored private(set) var outstandingSnapshots = 0
    @ObservationIgnored private(set) var deletedDuringSnapshots: Set<Snowflake> = []
    private func beginSnapshot() { outstandingSnapshots += 1 }
    private func endSnapshot() {
        precondition(outstandingSnapshots > 0, "Unbalanced timeline snapshot")
        outstandingSnapshots -= 1
        if outstandingSnapshots == 0 { deletedDuringSnapshots.removeAll() }
        retentionDidChange?()
    }

    public init(channelID: Snowflake, service: any DiscordClientService, pageSize: Int = 50, calendar: Calendar = .current, messageLimit: Int = 1_500) {
        precondition(messageLimit > 0 && pageSize > 0)
        self.uploadBudget = .shared
        self.messageLimit = messageLimit
        self.channelID = channelID
        self.service = service
        self.pageSize = pageSize
        self.calendar = calendar
    }

    init(channelID: Snowflake, service: any DiscordClientService, uploadBudget: UploadRetentionBudget, sendDate: @escaping () -> Date = Date.init) {
        self.sendDate = sendDate
        self.channelID = channelID; self.service = service; self.uploadBudget = uploadBudget
        self.pageSize = 50; self.messageLimit = 1_500; self.calendar = .current
    }
    public func discardUploadPayloads() {
        uploadGeneration &+= 1
        pendingUploads.removeAll()
        pendingDrafts = pendingDrafts.filter { $0.value.files.isEmpty }
        var updated = messages
        var changed = false
        for index in updated.indices where updated[index].uploadProgress != nil {
            updated[index].uploadProgress?.finish()
            updated[index].uploadProgress = nil
            updated[index].delivery = .failed
            changed = true
        }
        if changed { commit(updated, change: .update) }
    }

    /// Context is a separate bounded window. Unrelated live arrivals cannot bridge its gap.
    public func jump(to target: Snowflake, focusTable: Bool = false) async {
        guard !isRetired else { return }
        generation += 1
        let ticket = generation
        contextTarget = target
        contextMutations.removeAll()
        contextMutationsOverflowed = false
        focus = nil
        isLoadingContext = true
        isLoadingInitial = false
        isLoadingOlder = false
        isLoadingNewer = false
        lastError = nil
        beginSnapshot()
        defer { if generation == ticket { isLoadingContext = false; contextMutations.removeAll() }; endSnapshot() }
        let baseline = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        do {
            let response = try await service.messagesAround(channel: channelID, message: target, limit: min(50, messageLimit))
                .filter { $0.channelID == channelID }
            guard generation == ticket else { return }
            guard !contextMutationsOverflowed else {
                lastError = LocalizedString.string("timeline.error.tooManyUpdates")
                return
            }
            let page = response.map { contextMutations[$0.id] ?? $0 }
            let ids = Set(page.map(\.id))
            messages = messages.filter { $0.delivery != .sent || ids.contains($0.id) }
            let merged = merge(page: page, baseline: baseline)
            isLoaded = true
            unconfirmedCachedIDs.removeAll()
            hasMoreOlder = !page.isEmpty // Around-page size cannot establish the older boundary.
            commit(merged, change: .reload)
            guard messages.contains(where: { $0.id == target && $0.delivery == .sent }) else {
                lastError = LocalizedString.string("timeline.error.messageGone")
                return
            }
            highlight(target, focusTable: focusTable)
        } catch { if generation == ticket { lastError = ServiceErrorMessage.text(error) } }
    }

    /// Opens a jump target. A target already in the window keeps it and loads the side it
    /// sits on; anything else loads an around page first, so both sides arrive together.
    public func open(target: Snowflake, focusTable: Bool = false) async {
        guard !isRetired else { return }
        if !isLoadingContext, messages.contains(where: { $0.id == target && $0.delivery == .sent }) {
            highlight(target, focusTable: focusTable)
        } else {
            await jump(to: target, focusTable: focusTable)
            guard focus?.id == target else { return }
        }
        await fillWindow(around: target)
    }

    /// Loads the messages after a target that ends the window, or before one that starts it,
    /// so the user can read on from where the jump landed.
    private func fillWindow(around target: Snowflake) async {
        guard let index = messages.firstIndex(where: { $0.id == target && $0.delivery == .sent }) else { return }
        if index == messages.count - 1 { await loadNewer() }
        else if index == 0 { await loadOlder() }
    }

    /// How many messages others sent after one.
    func arrivals(after id: Snowflake?, besides account: Snowflake?) -> Int {
        guard let id else { return 0 }
        return messages.reversed().prefix { $0.id > id }.count { $0.delivery == .sent && $0.author.id != account }
    }

    public func returnToLatest() async {
        guard !isRetired else { return }
        generation += 1
        focus = nil
        isLoadingContext = false
        isLoadingInitial = false
        isLoadingOlder = false
        isLoadingNewer = false
        await refreshLatest(reconcile: false, restrictToLatest: true)
    }

    /// Seeds the newest cached page synchronously before the first frame renders, so
    /// revisiting a previously opened conversation shows its messages immediately with no
    /// loading spinner while `loadInitial()` reconciles with live history in the background.
    public func seedCachedMessages(_ cached: [Message]) {
        guard !isRetired, !isLoaded, messages.isEmpty, !cached.isEmpty else { return }
        unconfirmedCachedIDs = Set(cached.map(\.id))
        commit(cached, change: .reload)
    }

    public func loadInitial() async {
        guard !isRetired, !isLoaded, !isLoadingInitial else { return }
        lastError = nil
        isLoadingInitial = true
        let ticket = generation
        defer { if ticket == generation { isLoadingInitial = false } }
        beginSnapshot()
        defer { endSnapshot() }
        // Cache first: show the page kept in memory or on disk at once, then replace it
        // with the live one.
        if messages.isEmpty {
            let cached = await service.cachedMessages(channel: channelID, limit: min(pageSize, messageLimit))
            if ticket == generation, messages.isEmpty, !cached.isEmpty {
                unconfirmedCachedIDs.formUnion(cached.map(\.id))
                commit(cached, change: .reload)
                if let prewarm {
                    let warm = cached
                    Task.detached(priority: .utility) { await prewarm(warm) }
                }
            }
        }
        let baseline = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        do {
            let (page, nextBefore) = try await service.historyPage(channel: channelID, before: nil, limit: min(pageSize, messageLimit))
            await prewarm?(page)
            guard ticket == generation else { return }
            isLoaded = true
            hasMoreOlder = nextBefore != nil
            // Cached rows the gateway has not touched since give way to the live page, so a
            // row deleted while away does not survive and no gap is left below the page.
            let unconfirmed = unconfirmedCachedIDs
            unconfirmedCachedIDs.removeAll()
            let shown = messages
            if !unconfirmed.isEmpty {
                messages = messages.filter { !unconfirmed.contains($0.id) || baseline[$0.id] != $0 }
            }
            let merged = merge(page: page, baseline: baseline)
            // The live page matched what the cache already painted: keep the rows on screen
            // rather than reloading the table for nothing.
            if !shown.isEmpty, merged == shown { messages = shown; return }
            // Someone who already scrolled up in the cached rows keeps their place.
            commit(merged, change: shown.isEmpty ? .reload : .update)
        } catch {
            if ticket == generation { lastError = ServiceErrorMessage.text(error) }
        }
    }

    /// Reconcile the newest page whenever a cached live channel becomes active again.
    /// Invalidate outstanding pagination synchronously before starting reconciliation.
    @discardableResult public func resync() -> Task<Void, Never> {
        guard !isRetired else { return Task {} }
        generation += 1
        focus = nil
        isLoadingContext = false
        isLoadingInitial = false
        isLoadingOlder = false
        isLoadingNewer = false
        let ticket = generation
        return Task { guard ticket == generation else { return }; await refreshLatest(reconcile: true, restrictToLatest: contextTarget != nil) }
    }

    /// `keepingPosition` leaves a reader who has scrolled up where they are; otherwise the
    /// list returns to the newest message. Leaving a jump context always returns to it.
    public func refreshLatest(keepingPosition: Bool = false) async {
        let leavingContext = contextTarget != nil
        if leavingContext {
            generation += 1
            focus = nil
            isLoadingContext = false
            isLoadingOlder = false
            isLoadingNewer = false
            isLoadingInitial = false
        }
        await refreshLatest(reconcile: false, restrictToLatest: leavingContext, keepingPosition: keepingPosition && !leavingContext)
    }
    private func refreshLatest(reconcile: Bool, restrictToLatest: Bool = false, keepingPosition: Bool = false) async {
        guard !isRetired else { return }
        guard isLoaded || restrictToLatest else { await loadInitial(); return }
        lastError = nil
        beginSnapshot()
        defer { endSnapshot() }
        let ticket = generation
        // Keep the historical window isolated until the latest page succeeds.
        if restrictToLatest {
            isLoadingContext = true
            contextMutations.removeAll()
            contextMutationsOverflowed = false
        }
        defer {
            if restrictToLatest, generation == ticket {
                isLoadingContext = false
                contextMutations.removeAll()
            }
        }
        let baseline = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        do {
            let (page, nextBefore) = try await service.historyPage(channel: channelID, before: nil, limit: min(pageSize, messageLimit))
            await prewarm?(page)
            guard ticket == generation else { return }
            if restrictToLatest, contextMutationsOverflowed {
                lastError = LocalizedString.string("timeline.error.tooManyUpdates")
                return
            }
            let newestKnown = baseline.values.filter { $0.delivery == .sent }.map(\.id).max()
            let lower = nextBefore ?? page.map(\.id).min()
            let gap = page.isEmpty || lower.map { oldest in newestKnown.map { oldest > $0 } ?? true } ?? false
            // Start a contiguous newest window so absence never leaves an unpageable gap.
            let changed = messages.filter { message in
                guard message.delivery != .sent || baseline[message.id] != message else { return false }
                return !restrictToLatest || message.delivery != .sent || (lower.map { message.id >= $0 } ?? false)
            }
            let shown = messages
            let fullPage = nextBefore != nil
            if reconcile, !gap, !restrictToLatest, fullPage, let lower {
                // In the covered range, absence confirms a deletion. Keep older
                // pages and live changes made while this snapshot was in flight.
                messages.removeAll { $0.delivery == .sent && $0.id >= lower && baseline[$0.id] == $0 }
            } else {
                messages = changed
            }
            hasMoreOlder = fullPage
            // Replay live rows first so the older snapshot cannot overwrite edits.
            let live = restrictToLatest ? contextMutations.values.filter { message in
                lower.map { message.id >= $0 } ?? true
            } : []
            let merged = merge(page: live + page, baseline: baseline)
            if merged == shown, isLoaded {
                messages = shown
            } else {
                commit(merged, change: reconcile || keepingPosition ? .update : .reload)
            }
            isLoaded = true
            unconfirmedCachedIDs.removeAll()
            if restrictToLatest { contextTarget = nil }
        } catch { if ticket == generation { lastError = ServiceErrorMessage.text(error) } }
    }
    /// Two clients can choose the same nonce. Only the same author's message
    /// in this channel can acknowledge a pending local send.
    private struct SendKey: Hashable {
        let channel: Snowflake
        let author: Snowflake
        let nonce: String

        init?(_ message: Message) {
            guard let nonce = message.nonce else { return nil }
            channel = message.channelID
            author = message.author.id
            self.nonce = nonce
        }
    }

    private func merge(page: [Message], baseline: [Snowflake: Message]) -> [Message] {
        // Newer gateway data wins over an overlapping REST snapshot.
        var result = messages
        result.reserveCapacity(result.count + page.count)
        var idToIndex = Dictionary<Snowflake, Int>(minimumCapacity: result.count + page.count)
        var nonceToIndex: [SendKey: Int] = [:]
        for (idx, existing) in result.enumerated() {
            if idToIndex[existing.id] == nil { idToIndex[existing.id] = idx }
            if let nonce = SendKey(existing), nonceToIndex[nonce] == nil { nonceToIndex[nonce] = idx }
        }
        var superseded: Set<Int> = []
        var needsSort = false
        var lastID = result.last?.id
        for message in page {
            guard !deletedDuringSnapshots.contains(message.id) else { continue }
            let idHit = idToIndex[message.id]
            let key = SendKey(message)
            let nonceHit = key.flatMap { nonceToIndex[$0] }
            let matchIndex: Int?
            switch (idHit, nonceHit) {
            case (let a?, let b?) where a != b && result[a].delivery == .sent && result[b].delivery != .sent && message.delivery == .sent:
                // A gateway edit without a nonce arrived during the fetch. Merge by server ID
                // and retire the optimistic row after the loop so the indexes stay valid.
                if let nonce = message.nonce, result[b].delivery == .sending {
                    confirmedNonces.insert(nonce)
                }
                superseded.insert(b)
                matchIndex = a
            case (let a?, let b?): matchIndex = min(a, b)
            case (let a?, nil): matchIndex = a
            case (nil, let b?): matchIndex = b
            case (nil, nil): matchIndex = nil
            }
            if let index = matchIndex {
                let current = result[index]
                // A server history snapshot can confirm an in-flight send just like a gateway echo.
                if current.delivery == .sending, message.delivery == .sent,
                   let nonce = message.nonce, SendKey(current) == key {
                    confirmedNonces.insert(nonce)
                }
                if current.delivery != .sent || baseline[current.id] == current {
                    result[index] = message
                    if current.id != message.id {
                        if idToIndex[current.id] == index {
                            idToIndex[current.id] = result.firstIndex { $0.id == current.id }
                        }
                        if let prev = idToIndex[message.id] {
                            idToIndex[message.id] = min(prev, index)
                        } else {
                            idToIndex[message.id] = index
                        }
                        needsSort = true
                    }
                    if SendKey(current) != key {
                        if let oldNonce = SendKey(current), nonceToIndex[oldNonce] == index {
                            nonceToIndex[oldNonce] = result.firstIndex { SendKey($0) == oldNonce }
                        }
                        if let newNonce = key {
                            if let prev = nonceToIndex[newNonce] {
                                nonceToIndex[newNonce] = min(prev, index)
                            } else {
                                nonceToIndex[newNonce] = index
                            }
                        }
                    }
                }
            } else {
                let newIndex = result.count
                if let prev = lastID, message.id < prev { needsSort = true }
                lastID = message.id
                result.append(message)
                if idToIndex[message.id] == nil { idToIndex[message.id] = newIndex }
                if let nonce = key, nonceToIndex[nonce] == nil { nonceToIndex[nonce] = newIndex }
            }
        }
        for index in superseded.sorted(by: >) { result.remove(at: index) }
        if !needsSort && result.count > 1 {
            for i in 1..<result.count where result[i].id < result[i - 1].id {
                needsSort = true
                break
            }
        }
        if needsSort { result.sort { $0.id < $1.id } }
        return result
    }

    /// Merges a page that may extend the window in either direction. Rows older than the
    /// window prepend, newer rows append, and a row already present keeps its place.
    public func mergeWindow(_ page: [Message]) {
        guard !isRetired, !page.isEmpty else { return }
        let baseline = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let merged = merge(page: page, baseline: baseline)
        guard merged != messages else { return }
        let added = max(0, merged.count - messages.count)
        let prepends = messages.first.map { oldest in page.contains { $0.id < oldest.id } } ?? true
        commit(merged, change: prepends ? .prepend(count: added) : .append(fromMe: false))
    }

    /// Fetches the page before the oldest loaded message. Concurrent calls are coalesced.
    public func loadOlder() async {
        guard !isLoadingContext, !isRetired, isLoaded, !isHistoryCapped, hasMoreOlder, !isLoadingOlder, let oldest = messages.first(where: { $0.delivery == .sent }) else { return }
        let ticket = generation
        let requestLimit = min(pageSize, messageLimit - sentCount)
        isLoadingOlder = true
        beginSnapshot()
        defer { if ticket == generation { isLoadingOlder = false }; endSnapshot() }
        do {
            let (page, nextBefore) = try await service.historyPage(channel: channelID, before: oldest.id, limit: requestLimit)
            await prewarm?(page)
            guard ticket == generation else { return }
            hasMoreOlder = nextBefore != nil
            let known = Set(messages.map(\.id))
            let fresh = page.filter { !known.contains($0.id) && !deletedDuringSnapshots.contains($0.id) }
            guard !fresh.isEmpty else { return }
            commit(fresh + messages, change: .prepend(count: fresh.count))
        } catch {
            if ticket == generation { lastError = ServiceErrorMessage.text(error) }
        }
    }

    /// Fetches the page after the newest loaded message. Concurrent calls are coalesced.
    public func loadNewer() async {
        guard !isRetired, isLoaded, !isLoadingNewer, let newest = messages.last(where: { $0.delivery == .sent }) else { return }
        let ticket = generation
        let requestLimit = min(pageSize, messageLimit - sentCount)
        guard requestLimit > 0 else { return }
        isLoadingNewer = true
        beginSnapshot()
        defer { if ticket == generation { isLoadingNewer = false }; endSnapshot() }
        do {
            let page = try await service.messages(channel: channelID, after: newest.id, limit: requestLimit)
            await prewarm?(page)
            guard ticket == generation else { return }
            mergeWindow(page.filter { $0.channelID == channelID })
        } catch {
            if ticket == generation { lastError = ServiceErrorMessage.text(error) }
        }
    }

    /// Optimistic send: the message appears immediately as `.sending`, then is replaced by
    /// the server copy (matched by nonce) or marked `.failed`.
    @discardableResult
    public func send(_ text: String, author: User, replyTo: Snowflake? = nil, files: [MessageUpload] = [], ttsAllowed: Bool = true, onEnqueued: (() -> Void)? = nil) async -> Bool {
        let (content, silent) = MessageDraft.splitSilentPrefix(text.trimmingCharacters(in: .whitespacesAndNewlines))
        // The account can switch the command off, in which case `/tts` stays literal text.
        let (spoken, tts) = ttsAllowed ? MessageDraft.splitTTSPrefix(content) : (content, false)
        guard !isRetired, contextTarget == nil, !spoken.isEmpty || !files.isEmpty else { return false }
        var lease: UploadByteLease?
        if !files.isEmpty {
            // A file over the one-shot multipart ceiling still goes through the staged upload,
            // so the only local ceiling here is what the shared budget could ever hold.
            guard files.count <= 10,
                  files.allSatisfy({ $0.data.count <= MessageDraft.stagedFileLimit }) else {
                lastError = LocalizedString.string("timeline.error.attachmentsTooLarge"); return false
            }
            lease = uploadBudget.reserve(files.reduce(0) { $0 + $1.data.count })
            guard lease != nil else { lastError = LocalizedString.string("timeline.error.uploadBudget"); return false }
        }
        lastError = nil
        localSequence += 1
        let now = sendDate()
        let nonce = Self.nextNonce(at: now)
        let localID = SnowflakeCodec.make(date: max(now, (messages.last?.timestamp ?? now).addingTimeInterval(0.001)), sequence: 0x3F_0000 + localSequence)
        let reply = replyTo.map { id in
            messages.first(where: { $0.id == id }).map { ReplyPreview(messageID: id, author: $0.author, excerpt: $0.content, hasMedia: !$0.attachments.isEmpty) }
                ?? ReplyPreview(messageID: id, author: author, excerpt: "", state: .unknown)
        }
        var pending = Message(id: localID, channelID: channelID, author: author, content: spoken, timestamp: now, reply: reply, nonce: nonce, delivery: .sending)
        pending.pendingUploadNames = files.map(\.filename)
        if files.contains(where: \.isVoiceMessage) {
            pending.flags |= MessageFlags.voiceMessage
        }
        let draft = MessageDraft(content: spoken, nonce: nonce, replyTo: replyTo, files: files, silent: silent, tts: tts)
        pendingDrafts[nonce] = draft
        if let lease {
            pendingUploads[nonce] = RetainedUpload(draft: draft, lease: lease)
            pending.uploadProgress = PendingUploadProgress(draft: draft)
        }
        commit(messages + [pending], change: .append(fromMe: true))
        onEnqueued?()
        return await deliver(draft, upload: pendingUploads[nonce], progress: pending.uploadProgress)
    }

    /// Sends one sticker. Stickers carry no content, so they bypass the draft and upload path.
    @discardableResult
    public func sendSticker(_ sticker: Sticker, author: User) async -> Bool {
        guard !isRetired, contextTarget == nil else { return false }
        lastError = nil
        localSequence += 1
        let now = sendDate()
        let nonce = Self.nextNonce(at: now)
        let localID = SnowflakeCodec.make(date: max(now, (messages.last?.timestamp ?? now).addingTimeInterval(0.001)), sequence: 0x3F_0000 + localSequence)
        let pending = Message(id: localID, channelID: channelID, author: author, content: "", timestamp: now, nonce: nonce, delivery: .sending, stickers: [sticker])
        commit(messages + [pending], change: .append(fromMe: true))
        return await deliverSticker(sticker, nonce: nonce)
    }

    /// Re-sends a failed optimistic message.
    @discardableResult
    public func retry(nonce: String) async -> Bool {
        guard !isRetired, let index = messages.firstIndex(where: { $0.nonce == nonce && $0.delivery == .failed }) else { return false }
        // A sticker-only message has no draft to resend; replay the sticker instead.
        if messages[index].content.isEmpty, let sticker = messages[index].stickers.first {
            lastError = nil
            var updated = messages
            updated[index].delivery = .sending
            commit(updated, change: .update)
            return await deliverSticker(sticker, nonce: nonce)
        }
        let upload = pendingUploads[nonce]
        guard updatedDraftAvailable(message: messages[index], upload: upload) else { return false }
        lastError = nil
        var updated = messages
        updated[index].delivery = .sending
        updated[index].uploadProgress = upload.map { PendingUploadProgress(draft: $0.draft) }
        commit(updated, change: .update)
        // Replay the retained original draft (flags and all); the reconstruction is only a
        // fallback for rows that somehow have no retained draft.
        let original = pendingDrafts[nonce] ?? upload?.draft
            ?? MessageDraft(content: updated[index].content, nonce: nonce, replyTo: updated[index].reply?.messageID)
        return await deliver(original, upload: upload, progress: updated[index].uploadProgress)
    }

    @discardableResult
    public func edit(id: Snowflake, content: String, authorID: Snowflake) async -> Bool {
        guard !isRetired, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let original = messages.first(where: { $0.id == id && $0.author.id == authorID && $0.delivery == .sent }) else { return false }
        lastError = nil
        beginSnapshot()
        defer { endSnapshot() }
        do {
            let result = try await service.editMessage(channel: channelID, message: id, content: content)
            // Apply only to the same unchanged message; gateway updates or deletion win.
            if let index = messages.firstIndex(where: { $0.id == id && $0.delivery == .sent && $0.content == original.content && $0.editedAt == original.editedAt }) {
                var updated = messages
                // The response may omit cached media or nonce. Only the edited fields change.
                updated[index].content = result.content
                updated[index].editedAt = result.editedAt
                unconfirmedCachedIDs.remove(id)
                commit(updated, change: .update)
            }
            return true
        } catch { lastError = ServiceErrorMessage.text(error); return false }
    }

    @discardableResult
    public func delete(id: Snowflake, authorID: Snowflake) async -> Bool {
        guard !isRetired, let message = messages.first(where: { $0.id == id && $0.author.id == authorID }) else { return false }
        if message.delivery == .failed { remove(id: id); return true }
        guard message.delivery == .sent else { return false }
        lastError = nil
        beginSnapshot()
        defer { endSnapshot() }
        do { try await service.deleteMessage(channel: channelID, message: id); remove(id: id); return true }
        catch { lastError = ServiceErrorMessage.text(error); return false }
    }

    /// Delete a message the current user moderates. The author check is skipped because
    /// the server decides whether MANAGE_MESSAGES applies; local failed sends are not
    /// reachable here since they always belong to the current user.
    public func moderateDelete(id: Snowflake) async -> Bool {
        guard !isRetired, let message = messages.first(where: { $0.id == id }), message.delivery == .sent else { return false }
        lastError = nil
        beginSnapshot()
        defer { endSnapshot() }
        do { try await service.deleteMessage(channel: channelID, message: id); remove(id: id); return true }
        catch { lastError = ServiceErrorMessage.text(error); return false }
    }

    /// Delete several messages at once. A single sent message falls back to the
    /// per-message route, because Discord's bulk route needs at least two ids. A local
    /// failed send is dropped without a request, since the server never saw it.
    @discardableResult
    public func bulkDelete(ids: [Snowflake]) async -> Int {
        guard !isRetired, !ids.isEmpty else { return 0 }
        let wanted = Set(ids)
        let failed = messages.filter { wanted.contains($0.id) && $0.delivery == .failed }
        let sent = messages.filter { wanted.contains($0.id) && $0.delivery == .sent }
        lastError = nil
        beginSnapshot()
        defer { endSnapshot() }
        if !failed.isEmpty { apply(failed.map { .remove($0.id) }) }
        guard !sent.isEmpty else { return failed.count }
        guard sent.count <= 100 else {
            lastError = LocalizedString.string("chat.bulkDelete.tooMany", 100)
            return failed.count
        }
        do {
            if sent.count == 1 {
                try await service.deleteMessage(channel: channelID, message: sent[0].id)
            } else {
                _ = try await service.bulkDeleteMessages(channel: channelID, ids: sent.map(\.id))
            }
            apply(sent.map { .remove($0.id) })
            return failed.count + sent.count
        } catch {
            lastError = ServiceErrorMessage.text(error)
            return failed.count
        }
    }

    private var pendingReactions: Set<String> = []
    public var hasPendingReactions: Bool { !pendingReactions.isEmpty }
    public func isReactionPending(message: Snowflake, reaction: Reaction) -> Bool {
        pendingReactions.contains("\(message):\(reaction.key)") || pendingReactions.contains("\(message):\(reaction.key):burst")
    }
    /// Toggles the account's reaction, then waits for the gateway or refreshed history to
    /// supply authoritative counts. With `burst` it toggles the super reaction instead, which
    /// Discord tracks separately from the normal one with the same emoji.
    @discardableResult
    public func toggleReaction(message id: Snowflake, reaction: Reaction, burst: Bool = false) async -> Bool {
        let key = "\(id):\(reaction.key)" + (burst ? ":burst" : "")
        let mine: (Reaction?) -> Bool = { burst ? ($0?.meBurst ?? false) : ($0?.me ?? false) }
        guard !isRetired, pendingReactions.count < 100, !pendingReactions.contains(key),
              let message = messages.first(where: { $0.id == id && $0.delivery == .sent }) else { return false }
        let add = !mine(message.reactions.first(where: { $0.key == reaction.key }))
        pendingReactions.insert(key)
        let ticket = generation
        let startingRevision = revision
        beginSnapshot()
        defer { pendingReactions.remove(key); endSnapshot() }
        lastError = nil
        do {
            if burst {
                try await service.setBurstReaction(channel: channelID, message: id, reaction: reaction, add: add)
            } else {
                try await service.setReaction(channel: channelID, message: id, reaction: reaction, add: add)
            }
            // Only adding is a use; removing a reaction says nothing about preference.
            if add, let key = reaction.frecencyKey { emojiUsed?(key, true) }
            guard generation == ticket, !Task.isCancelled, !isRetired else { return true }
            // Use history only if nothing has changed since the request began.
            if let refreshed = try? await service.messagesAround(channel: channelID, message: id, limit: 1).first(where: { $0.id == id }),
               generation == ticket, revision == startingRevision, !isRetired, !deletedDuringSnapshots.contains(id),
               let index = messages.firstIndex(where: { $0.id == id }) {
                var updated = messages
                updated[index].reactions = refreshed.reactions
                unconfirmedCachedIDs.remove(id)
                commit(updated, change: .update)
            }
            return true
        } catch {
            if revision != startingRevision, let current = messages.first(where: { $0.id == id }),
               mine(current.reactions.first(where: { $0.key == reaction.key })) == add { return true }
            if generation == ticket && !isRetired && !Task.isCancelled { lastError = ServiceErrorMessage.text(error) }
            return false
        }
    }

    /// The users behind one reaction, newest first. A failure surfaces through `lastError`
    /// and returns an empty list, so the sheet can show the message instead of a spinner.
    public func reactionUsers(message id: Snowflake, reaction: Reaction,
                              after: Snowflake? = nil, limit: Int = 100) async -> [User] {
        guard !isRetired, id != 0 else { return [] }
        let ticket = generation
        lastError = nil
        do {
            let users = try await service.reactionUsers(channel: channelID, message: id,
                                                        reaction: reaction, after: after,
                                                        limit: limit)
            guard generation == ticket, !Task.isCancelled, !isRetired else { return [] }
            return users
        } catch {
            if generation == ticket && !isRetired && !Task.isCancelled {
                lastError = ServiceErrorMessage.text(error)
            }
            return []
        }
    }

    public enum Mutation {
        case upsert(Message)
        case remove(Snowflake)
    }
    /// Applies ordered gateway operations, publishing only the final sorted/grouped state.
    /// Indices are batch-local: removals leave holes so later operations need no reindexing.
    public func apply(_ operations: [Mutation]) {
        guard !operations.isEmpty else { return }
        if !unconfirmedCachedIDs.isEmpty {
            for operation in operations {
                switch operation {
                case .upsert(let message): unconfirmedCachedIDs.remove(message.id)
                case .remove(let id): unconfirmedCachedIDs.remove(id)
                }
            }
        }
        // Fast path: pure in-place updates on existing unique sent messages without nonces,
        // context windows, or active snapshot tombstones. Runs in O(|operations|) instead of O(N log N).
        if let indexMap = idIndex, !isLoadingContext, contextTarget == nil, deletedDuringSnapshots.isEmpty {
            var allInPlace = true
            var groupingChanged = false
            for operation in operations {
                guard case .upsert(let message) = operation,
                      message.nonce == nil, message.delivery == .sent,
                      let idx = indexMap[message.id],
                      messages[idx].delivery == .sent, messages[idx].nonce == nil else {
                    allInPlace = false
                    break
                }
                let old = messages[idx]
                if old.author.id != message.author.id || old.timestamp != message.timestamp || (old.reply == nil) != (message.reply == nil) {
                    groupingChanged = true
                }
            }
            if allInPlace {
                let trace = PerformanceTrace.begin(.timelineCommit)
                defer { PerformanceTrace.end(.timelineCommit, trace) }
                if !groupingChanged, messageItemIndex.count == messages.count {
                    var nextMessages = messages
                    var nextItems = items
                    for operation in operations {
                        if case .upsert(let message) = operation, let idx = indexMap[message.id] {
                            nextMessages[idx] = message
                            let itemIdx = messageItemIndex[idx]
                            if case .message(_, let groupStart) = nextItems[itemIdx] {
                                nextItems[itemIdx] = .message(message, groupStart: groupStart)
                            }
                        }
                    }
                    messages = nextMessages
                    items = nextItems
                    lastChange = .update
                    revision += 1
                    retentionDidChange?()
                    return
                }
                var nextMessages = messages
                for operation in operations {
                    if case .upsert(let message) = operation, let idx = indexMap[message.id] {
                        nextMessages[idx] = message
                    }
                }
                messages = nextMessages
                items = Timeline.build(messages, calendar: calendar)
                rebuildMessageItemIndex()
                lastChange = .update
                revision += 1
                retentionDidChange?()
                return
            }
        }
        if appendLiveTail(operations) { return }
        var slots: [Message?] = messages.map { $0 }
        var ranks = Array(messages.indices)
        var ids = Dictionary<Snowflake, [Int]>(minimumCapacity: messages.count)
        var nonces: [SendKey: [Int]] = [:]
        for (index, message) in messages.enumerated() {
            ids[message.id, default: []].append(index)
            if let nonce = SendKey(message) { nonces[nonce, default: []].append(index) }
        }
        func erase(_ index: Int) {
            guard let old = slots[index] else { return }
            if var list = ids[old.id] {
                list.removeAll { $0 == index }
                ids[old.id] = list.isEmpty ? nil : list
            }
            if let nonce = SendKey(old), var list = nonces[nonce] {
                list.removeAll { $0 == index }
                nonces[nonce] = list.isEmpty ? nil : list
            }
            slots[index] = nil
        }
        var change: TimelineChange?
        var sorted = false
        for operation in operations {
            switch operation {
            case .remove(let id):
                contextMutations.removeValue(forKey: id)
                if id == contextTarget {
                    focus = nil
                    lastError = LocalizedString.string("timeline.error.messageGone")
                }
                if outstandingSnapshots > 0 { deletedDuringSnapshots.insert(id) }
                if let matches = ids[id], !matches.isEmpty {
                    for index in matches { erase(index) }
                    change = .update
                }
            case .upsert(let message):
                guard !deletedDuringSnapshots.contains(message.id) else { continue }
                if isLoadingContext {
                    if contextMutations[message.id] != nil || contextMutations.count < messageLimit {
                        contextMutations[message.id] = message
                    } else { contextMutationsOverflowed = true }
                }
                let key = SendKey(message)
                if contextTarget != nil, message.id != contextTarget, ids[message.id]?.isEmpty != false,
                   key.flatMap({ nonces[$0] })?.isEmpty != false { continue }
                let matches = key.flatMap { nonces[$0] } ?? []
                if let nonce = message.nonce, matches.contains(where: { slots[$0]?.delivery == .sending }) {
                    confirmedNonces.insert(nonce)
                }
                for index in matches {
                    if let old = slots[index], old.id != message.id && old.delivery != .sent { erase(index) }
                }
                var candidates = key.flatMap { nonces[$0] } ?? []
                if let idMatches = ids[message.id] {
                    for idx in idMatches where !candidates.contains(idx) { candidates.append(idx) }
                }
                // Sequential receive sorts after each upsert. Before the first one,
                // retain the current array's first-match behavior (including pending sends).
                let existing = candidates.min { lhs, rhs in
                    if sorted, slots[lhs]!.id != slots[rhs]!.id {
                        return slots[lhs]!.id < slots[rhs]!.id
                    }
                    return sorted ? ranks[lhs] < ranks[rhs] : lhs < rhs
                }
                change = existing == nil ? .append(fromMe: false) : .update
                let index: Int
                var rank = existing.map { ranks[$0] } ?? slots.count
                if sorted {
                    let peers = (ids[message.id] ?? []).filter { $0 != existing }
                    if let old = existing.flatMap({ slots[$0] }), old.id == message.id {
                        // Same ID retains its stable position among duplicate IDs.
                    } else if let old = existing.flatMap({ slots[$0] }), old.id < message.id {
                        rank = (peers.map { ranks[$0] }.min() ?? 0) - 1
                    } else {
                        rank = (peers.map { ranks[$0] }.max() ?? 0) + 1
                    }
                }
                if let existing { erase(existing); index = existing }
                else { index = slots.count; slots.append(nil); ranks.append(rank) }
                ranks[index] = rank
                slots[index] = message
                ids[message.id, default: []].append(index)
                if let nonce = SendKey(message) { nonces[nonce, default: []].append(index) }
                sorted = true
            }
        }
        guard let change else { return }
        var indices = slots.indices.filter { slots[$0] != nil }
        if sorted {
            indices.sort { lhs, rhs in
                if slots[lhs]!.id != slots[rhs]!.id { return slots[lhs]!.id < slots[rhs]!.id }
                return ranks[lhs] < ranks[rhs]
            }
        }
        commit(indices.map { slots[$0]! }, change: change)
    }

    /// Live tail append: brand-new delivered messages, strictly newer than everything held,
    /// that fit under the cap. Appends rows in O(|operations|) and produces exactly what the
    /// general reducer followed by a full rebuild would. Returns false when it does not apply.
    private func appendLiveTail(_ operations: [Mutation]) -> Bool {
        guard idIndex != nil, !isLoadingContext, contextTarget == nil,
              deletedDuringSnapshots.isEmpty, messageItemIndex.count == messages.count,
              messages.count + operations.count <= messageLimit else { return false }
        var lastID = messages.last?.id
        for operation in operations {
            guard case .upsert(let message) = operation, message.nonce == nil,
                  message.delivery == .sent, idIndex?[message.id] == nil else { return false }
            if let lastID, message.id <= lastID { return false }
            lastID = message.id
        }
        let trace = PerformanceTrace.begin(.timelineCommit)
        defer { PerformanceTrace.end(.timelineCommit, trace) }
        // Mutate in place: a second reference to any of these buffers would turn each
        // append into a full copy (copy-on-write). No reserveCapacity either: an exact
        // reservation per append defeats the array's geometric growth.
        for operation in operations {
            guard case .upsert(let message) = operation else { continue }
            Timeline.append(message, after: messages.last, to: &items, calendar: calendar)
            idIndex?[message.id] = messages.count
            messageItemIndex.append(items.count - 1)
            messages.append(message)
        }
        sentCount += operations.count
        lastChange = .append(fromMe: false)
        let previous = revision
        revision += 1
        lastTailAppend = (previous, revision)
        retentionDidChange?()
        return true
    }

    /// Single-message entry points share the ordered batch reducer.
    public func receive(_ message: Message) { apply([.upsert(message)]) }
    public func remove(id: Snowflake) { apply([.remove(id)]) }

    /// Refreshes presence and profile data. The per-message name and avatar (guild nick,
    /// guild avatar) from the payload are kept.
    public func updateUsers(_ users: [Snowflake: User]) {
        var updated = messages
        var changed = false
        for index in updated.indices {
            guard var user = users[updated[index].author.id] else { continue }
            let current = updated[index].author
            if !current.displayName.isEmpty { user.displayName = current.displayName }
            if let avatar = current.avatarURL { user.avatarURL = avatar }
            // Rows do not draw presence. A status or activity change alone would reload and
            // re-measure every row by this author, so it leaves the row as drawn; the profile
            // card reads live presence through `RowActions.liveAuthor`.
            user.status = current.status
            user.activities = current.activities
            user.richActivities = current.richActivities
            if user != current { updated[index].author = user; changed = true }
        }
        if changed { commit(updated, change: .update) }
    }

    /// Applies the server's pin set to already loaded rows. Missing rows are not invented.
    public func applyPinState(_ pinned: Set<Snowflake>) {
        var updated = messages
        var changed = false
        for index in updated.indices {
            let value = pinned.contains(updated[index].id)
            if updated[index].pinned != value { updated[index].pinned = value; changed = true }
        }
        if changed { commit(updated, change: .update) }
    }

    /// Updates one row after a confirmed pin mutation, before the list is re-read.
    public func setPinned(id: Snowflake, pinned: Bool) {
        var updated = messages
        guard let index = updated.firstIndex(where: { $0.id == id }),
              updated[index].pinned != pinned else { return }
        updated[index].pinned = pinned
        unconfirmedCachedIDs.remove(id)
        commit(updated, change: .update)
    }

    private func updatedDraftAvailable(message: Message, upload: RetainedUpload?) -> Bool {
        guard message.pendingUploadNames.isEmpty || upload != nil else {
            lastError = LocalizedString.string("timeline.error.uploadExpired"); return false
        }
        return true
    }
    private func deliver(_ draft: MessageDraft, upload: RetainedUpload?, progress: PendingUploadProgress?) async -> Bool {
        let uploadTicket = uploadGeneration
        defer { progress?.finish(); withExtendedLifetime(upload) {} }
        beginSnapshot()
        defer { endSnapshot(); confirmedNonces.remove(draft.nonce) }
        do {
            let sent: Message
            if let progress {
                let nonce = draft.nonce
                sent = try await service.sendMessage(channel: channelID, draft: draft, progress: { [weak self, weak progress] part, attempt, sent, total in
                    guard self?.pendingUploads[nonce] != nil else { return }
                    progress?.update(part: part, attempt: attempt, sent: sent, total: total)
                })
            } else {
                sent = try await service.sendMessage(channel: channelID, draft: draft)
            }
            guard upload == nil || uploadTicket == uploadGeneration else { return false }
            if confirmedNonces.contains(draft.nonce) { return true }
            var updated = messages
            if deletedDuringSnapshots.contains(sent.id) {
                updated.removeAll { $0.nonce == draft.nonce && $0.delivery != .sent }
                commit(updated, change: .update)
                return true
            }
            if let index = updated.firstIndex(where: { $0.nonce == draft.nonce && $0.delivery != .sent }) {
                updated.remove(at: index)
            }
            // Keep ordering by id; the server copy belongs at the end in practice.
            let insertAt = updated.lastIndex(where: { $0.id <= sent.id && $0.delivery == .sent }).map { $0 + 1 } ?? 0
            if !updated.contains(where: { $0.id == sent.id }) {
                updated.insert(sent, at: min(insertAt, updated.count))
            }
            commit(updated, change: .update)
            return true
        } catch {
            guard upload == nil || uploadTicket == uploadGeneration else { return false }
            if confirmedNonces.contains(draft.nonce) { return true }
            var updated = messages
            if let index = updated.firstIndex(where: { $0.nonce == draft.nonce && $0.delivery == .sending }) {
                updated[index].delivery = .failed
                updated[index].uploadProgress = nil
            }
            commit(updated, change: .update)
            lastError = ServiceErrorMessage.text(error)
            return false
        }
    }

    private func deliverSticker(_ sticker: Sticker, nonce: String) async -> Bool {
        beginSnapshot()
        defer { endSnapshot(); confirmedNonces.remove(nonce) }
        do {
            let sent = try await service.sendSticker(channel: channelID, sticker: sticker.id, nonce: nonce)
            if confirmedNonces.contains(nonce) { return true }
            var updated = messages
            if deletedDuringSnapshots.contains(sent.id) {
                updated.removeAll { $0.nonce == nonce && $0.delivery != .sent }
                commit(updated, change: .update)
                return true
            }
            updated.removeAll { $0.nonce == nonce && $0.delivery != .sent }
            let insertAt = updated.lastIndex(where: { $0.id <= sent.id && $0.delivery == .sent }).map { $0 + 1 } ?? 0
            if !updated.contains(where: { $0.id == sent.id }) {
                updated.insert(sent, at: min(insertAt, updated.count))
            }
            commit(updated, change: .update)
            return true
        } catch {
            if confirmedNonces.contains(nonce) { return true }
            var updated = messages
            if let index = updated.firstIndex(where: { $0.nonce == nonce && $0.delivery == .sending }) { updated[index].delivery = .failed }
            commit(updated, change: .update)
            lastError = ServiceErrorMessage.text(error)
            return false
        }
    }

    private func rebuildFastIndexes() {
        var map = Dictionary<Snowflake, Int>(minimumCapacity: messages.count)
        var previousID: Snowflake?
        var strictlyAscending = true
        for (idx, msg) in messages.enumerated() {
            if let prev = previousID, msg.id <= prev {
                strictlyAscending = false
                break
            }
            previousID = msg.id
            map[msg.id] = idx
        }
        idIndex = strictlyAscending ? map : nil
        rebuildMessageItemIndex()
    }

    private func rebuildMessageItemIndex() {
        var map: [Int] = []
        map.reserveCapacity(messages.count)
        for (itemIdx, item) in items.enumerated() {
            if case .message = item { map.append(itemIdx) }
        }
        messageItemIndex = map
    }

    private func commit(_ newMessages: [Message], change: TimelineChange) {
        let trace = PerformanceTrace.begin(.timelineCommit)
        defer { PerformanceTrace.end(.timelineCommit, trace) }
        if newMessages.count <= messageLimit {
            messages = newMessages
        } else {
            var remaining = messageLimit
            let retained = newMessages.reversed().filter { message in
                if message.delivery != .sent { return true }
                guard remaining > 0 else { return false }
                remaining -= 1
                return true
            }.reversed()
            messages = Array(retained)
        }
        if !pendingUploads.isEmpty || !pendingDrafts.isEmpty {
            let retainedNonces = Set(messages.filter { $0.delivery != .sent }.compactMap(\.nonce))
            pendingUploads = pendingUploads.filter { retainedNonces.contains($0.key) }
            pendingDrafts = pendingDrafts.filter { retainedNonces.contains($0.key) }
        }
        // Pruned sent rows are now older remote history, even if a prior page exhausted it.
        if messages.count < newMessages.count { hasMoreOlder = true }
        items = Timeline.build(messages, calendar: calendar)
        rebuildFastIndexes()
        sentCount = messages.reduce(0) { $0 + ($1.delivery == .sent ? 1 : 0) }
        lastChange = messages.count == newMessages.count ? change : .reload
        revision += 1
        retentionDidChange?()
    }
}
