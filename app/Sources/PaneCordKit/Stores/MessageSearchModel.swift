import Foundation
import Observation

/// State behind the toolbar message search and its results panel.
///
/// Views call `begin(scope:)` inside `withAnimation` (so the panel/inspector transition is
/// animated) and then `await load()`. Tests can use `submit(scope:)`.
@MainActor @Observable
public final class MessageSearchModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case loaded
        /// `unavailable` means the client cannot search at all (not a transient failure).
        case failed(message: String, unavailable: Bool)
    }

    /// Text in the toolbar search field.
    public var text = ""
    public private(set) var isPanelVisible = false
    /// The query that produced `results` (or is loading).
    public private(set) var query = SearchQuery()
    public private(set) var scope: SearchScope?
    public private(set) var results: [Message] = []
    /// The query that produced the visible `results`. While a newer query is loading the
    /// previous page stays on screen, so highlights keep using this query's terms.
    public private(set) var resultsQuery: SearchQuery?
    public private(set) var totalResults = 0
    public private(set) var phase: Phase = .idle
    public private(set) var isLoadingMore = false
    /// Failure of the latest "load more" page. The loaded results stay put and the same
    /// offset is retried; nil after any successful page.
    public private(set) var loadMoreError: String?
    /// Result the user last opened; drawn as selected in the panel.
    public var selectedResultID: Snowflake?
    /// Incremented to ask the toolbar field to take focus (⌘F).
    public private(set) var focusRequest = 0

    @ObservationIgnored private let service: any DiscordClientService
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var nextOffset = 0
    @ObservationIgnored private var exhausted = false
    /// One in-flight first-page load per generation, shared by every caller that asks
    /// for the same generation (panel and root view both trigger `load()`).
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadTaskGeneration: UInt64 = 0

    public init(service: any DiscordClientService) { self.service = service }

    public var needsNarrowerQuery: Bool {
        phase == .loaded && nextOffset < totalResults && (exhausted || nextOffset > 9975)
    }

    public var hasMore: Bool { phase == .loaded && !exhausted && nextOffset < totalResults && nextOffset <= 9975 }

    public func requestFocus() { focusRequest += 1 }

    /// Parses `text`, shows the panel and marks it loading. Returns false for an empty query.
    @discardableResult
    public func begin(scope: SearchScope) -> Bool {
        let parsed = SearchQuery.parse(text)
        guard !parsed.isEmpty else { return false }
        loadTask?.cancel()
        loadTask = nil
        generation &+= 1
        query = parsed
        nextOffset = 0
        exhausted = false
        loadMoreError = nil
        if self.scope != scope || !isPanelVisible { results = []; totalResults = 0; resultsQuery = nil }
        self.scope = scope
        selectedResultID = nil
        isLoadingMore = false
        phase = .loading
        isPanelVisible = true
        return true
    }

    /// Runs the query prepared by `begin`. Previous results stay visible until the new page lands.
    /// Concurrent callers for the same generation share one in-flight request.
    public func load() async {
        guard let scope, phase == .loading else { return }
        if loadTaskGeneration == generation, let loadTask {
            await loadTask.value
            return
        }
        let generation = generation
        let query = query
        let task = Task { [weak self, service] in
            guard !Task.isCancelled else { return }
            do {
                let page = try await service.searchMessages(query, scope: scope)
                guard let self, generation == self.generation else { return }
                var seen: Set<Snowflake> = []
                self.results = page.messages.filter { seen.insert($0.id).inserted }
                self.resultsQuery = query
                self.nextOffset = max(0, page.consumedCount)
                self.exhausted = page.consumedCount <= 0
                self.totalResults = page.totalResults
                self.loadMoreError = nil
                self.phase = .loaded
            } catch {
                guard let self, generation == self.generation else { return }
                self.results = []
                self.resultsQuery = nil
                self.totalResults = 0
                self.phase = Self.failure(error)
            }
        }
        loadTask = task
        loadTaskGeneration = generation
        await task.value
        if loadTaskGeneration == generation { loadTask = nil }
    }

    public func submit(scope: SearchScope) async {
        guard begin(scope: scope) else { return }
        await load()
    }

    public func loadMore() async {
        guard hasMore, !isLoadingMore, let scope else { return }
        isLoadingMore = true
        loadMoreError = nil
        let generation = generation
        var next = query
        next.offset = nextOffset
        do {
            let page = try await service.searchMessages(next, scope: scope)
            guard generation == self.generation else { return }
            var known = Set(results.map(\.id))
            results += page.messages.filter { known.insert($0.id).inserted }
            nextOffset += min(9976, max(0, page.consumedCount))
            exhausted = page.consumedCount <= 0
            totalResults = page.totalResults
        } catch {
            // Keep the loaded page and the offset: the retry asks for the same page again.
            guard generation == self.generation else { return }
            loadMoreError = ServiceErrorMessage.text(error)
        }
        if generation == self.generation { isLoadingMore = false }
    }

    /// Removes one filter chip: rewrites the field and prepares a new search.
    @discardableResult
    public func remove(_ filter: SearchFilter) -> Bool {
        text = query.removing(filter).rawValue
        guard let scope else { return false }
        if begin(scope: scope) { return true }
        close()
        return false
    }

    public func close() {
        loadTask?.cancel()
        loadTask = nil
        generation &+= 1
        isPanelVisible = false
        phase = .idle
        isLoadingMore = false
        loadMoreError = nil
        selectedResultID = nil
    }

    /// Turns the name typed after `from:` or `mention:` into a user ID. A username match wins
    /// over display names and server nicknames; several people under one name is an error
    /// that lists them.
    nonisolated static func resolveUser(_ name: String, users: [User], members: [Member]) throws -> Snowflake {
        if let id = Snowflake(name) { return id }
        let wanted = name.lowercased()
        var usernames: [Snowflake: String] = [:]
        var byName: Set<Snowflake> = []
        var byUsername: Set<Snowflake> = []
        for (user, nickname) in users.map({ ($0, String?.none) }) + members.map({ ($0.user, $0.nickname) }) {
            usernames[user.id] = user.username
            if user.username.lowercased() == wanted { byUsername.insert(user.id) }
            if user.displayName.lowercased() == wanted || nickname?.lowercased() == wanted { byName.insert(user.id) }
        }
        let matches = byUsername.isEmpty ? byName : byUsername
        if matches.count == 1, let id = matches.first { return id }
        guard !matches.isEmpty else {
            throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.unknownUser", name))
        }
        let listed = matches.compactMap { usernames[$0] }.sorted().prefix(5).joined(separator: ", ")
        throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.ambiguousUser", name, listed))
    }

    static func failure(_ error: Error) -> Phase {
        if let error = error as? MessageSearchError {
            return .failed(message: error.errorDescription ?? "", unavailable: error == .notImplemented)
        }
        return .failed(message: ServiceErrorMessage.text(error), unavailable: false)
    }
}
