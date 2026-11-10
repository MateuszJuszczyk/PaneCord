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
    public private(set) var totalResults = 0
    public private(set) var phase: Phase = .idle
    public private(set) var isLoadingMore = false
    /// Result the user last opened; drawn as selected in the panel.
    public var selectedResultID: Snowflake?
    /// Incremented to ask the toolbar field to take focus (⌘F).
    public private(set) var focusRequest = 0

    @ObservationIgnored private let service: any DiscordClientService
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var nextOffset = 0
    @ObservationIgnored private var exhausted = false

    public init(service: any DiscordClientService) { self.service = service }

    public var hasMore: Bool { phase == .loaded && !exhausted && nextOffset < totalResults && nextOffset <= 9975 }

    public func requestFocus() { focusRequest += 1 }

    /// Parses `text`, shows the panel and marks it loading. Returns false for an empty query.
    @discardableResult
    public func begin(scope: SearchScope) -> Bool {
        let parsed = SearchQuery.parse(text)
        guard !parsed.isEmpty else { return false }
        generation += 1
        query = parsed
        nextOffset = 0
        exhausted = false
        if self.scope != scope || !isPanelVisible { results = []; totalResults = 0 }
        self.scope = scope
        selectedResultID = nil
        isLoadingMore = false
        phase = .loading
        isPanelVisible = true
        return true
    }

    /// Runs the query prepared by `begin`. Previous results stay visible until the new page lands.
    public func load() async {
        guard let scope, phase == .loading else { return }
        let generation = generation
        let query = query
        do {
            let page = try await service.searchMessages(query, scope: scope)
            guard generation == self.generation else { return }
            var seen: Set<Snowflake> = []
            results = page.messages.filter { seen.insert($0.id).inserted }
            nextOffset = max(0, page.consumedCount)
            exhausted = page.consumedCount <= 0
            totalResults = page.totalResults
            phase = .loaded
        } catch {
            guard generation == self.generation else { return }
            results = []
            totalResults = 0
            phase = Self.failure(error)
        }
    }

    public func submit(scope: SearchScope) async {
        guard begin(scope: scope) else { return }
        await load()
    }

    public func loadMore() async {
        guard hasMore, !isLoadingMore, let scope else { return }
        isLoadingMore = true
        let generation = generation
        var next = query
        next.offset = nextOffset
        do {
            let page = try await service.searchMessages(next, scope: scope)
            guard generation == self.generation else { return }
            var known = Set(results.map(\.id))
            results += page.messages.filter { known.insert($0.id).inserted }
            nextOffset += max(0, page.consumedCount)
            exhausted = page.consumedCount <= 0
            totalResults = page.totalResults
        } catch {
            guard generation == self.generation else { return }
        }
        isLoadingMore = false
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
        generation += 1
        isPanelVisible = false
        phase = .idle
        isLoadingMore = false
        selectedResultID = nil
    }

    static func failure(_ error: Error) -> Phase {
        if let error = error as? MessageSearchError {
            return .failed(message: error.errorDescription ?? "", unavailable: error == .notImplemented)
        }
        return .failed(message: ServiceErrorMessage.text(error), unavailable: false)
    }
}
