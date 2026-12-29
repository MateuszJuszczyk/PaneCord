import Foundation

// MARK: - Query

/// `has:` values understood by Discord's message search.
public enum SearchHas: String, CaseIterable, Hashable, Sendable {
    case link, image, file, embed
}

/// `sort:` field values understood by Discord's message search.
public enum SearchSortField: String, CaseIterable, Hashable, Sendable {
    case relevance, timestamp
}

/// `sort:` direction values. `asc`/`desc` are the canonical spellings; the parser also accepts
/// `ascending`/`descending`.
public enum SearchSortDirection: String, CaseIterable, Hashable, Sendable {
    case descending = "desc"
    case ascending = "asc"

    init?(text: String) {
        switch text.lowercased() {
        case "asc", "ascending": self = .ascending
        case "desc", "descending": self = .descending
        default: return nil
        }
    }
}

/// A calendar day typed as `yyyy-MM-dd`. Kept as components (not a `Date`) so the query
/// round-trips exactly and the time zone is applied only when the search runs.
public struct SearchDay: Hashable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init?(year: Int, month: Int, day: Int) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        guard (1...12).contains(month), (1...31).contains(day),
              let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)),
              gregorian.component(.day, from: date) == day else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    /// Midnight at the start of this day in `calendar`'s time zone.
    public func start(in calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// The day `date` falls on in `calendar`.
    public init?(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        self.init(year: year, month: month, day: day)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }
}

/// One structured filter typed into the search field (`from:`, `in:`, `has:`, `before:`, `after:`,
/// `during:`, `pinned:`, `mention:`, `link:`, `embed:`, `filename:`, `ext:`, `nsfw:`, `slop:`, `sort:`).
public enum SearchFilter: Hashable, Sendable {
    case from(String)
    case channel(String)
    case has(SearchHas)
    case before(SearchDay)
    case after(SearchDay)
    case during(SearchDay)
    case pinned(Bool)
    case mention(String)
    case link(String)
    case embed(String)
    case filename(String)
    case ext(String)
    case nsfw(Bool)
    case slop(Int)
    /// `sort:relevance` / `sort:timestamp`.
    case sort(SearchSortField)
    /// `sort:asc` / `sort:desc`.
    case sortOrder(SearchSortDirection)

    public var key: String {
        switch self {
        case .from: "from"
        case .channel: "in"
        case .has: "has"
        case .before: "before"
        case .after: "after"
        case .during: "during"
        case .pinned: "pinned"
        case .mention: "mention"
        case .link: "link"
        case .embed: "embed"
        case .filename: "filename"
        case .ext: "ext"
        case .nsfw: "nsfw"
        case .slop: "slop"
        case .sort, .sortOrder: "sort"
        }
    }

    /// Filters that replace each other when edited from the panel. Both `sort:` cases share a key
    /// but carry different fields, so they get separate slots.
    public var slot: String {
        switch self {
        case .sort: "sort.field"
        case .sortOrder: "sort.order"
        default: key
        }
    }

    public var value: String {
        switch self {
        case .from(let v), .channel(let v), .mention(let v), .link(let v), .embed(let v),
             .filename(let v), .ext(let v): v
        case .has(let v): v.rawValue
        case .before(let d), .after(let d), .during(let d): d.description
        case .pinned(let v), .nsfw(let v): v ? "true" : "false"
        case .slop(let v): String(v)
        case .sort(let v): v.rawValue
        case .sortOrder(let v): v.rawValue
        }
    }

    /// Serialized form, quoting values that contain whitespace.
    public var token: String {
        let v = value
        return v.contains(where: \.isWhitespace) ? "\(key):\"\(v)\"" : "\(key):\(v)"
    }
}

/// Parsed message-search query: free text plus structured filters.
public struct SearchQuery: Hashable, Sendable {
    /// Free text, as typed (quoted phrases keep their quotes).
    public var text: String
    public var filters: [SearchFilter]
    /// Result offset for paging (Discord's `offset`, page size 25).
    public var offset: Int

    public static let pageSize = 25

    public init(text: String = "", filters: [SearchFilter] = [], offset: Int = 0) {
        self.text = text; self.filters = filters; self.offset = offset
    }

    public var from: [String] { filters.compactMap { if case .from(let v) = $0 { v } else { nil } } }
    public var channels: [String] { filters.compactMap { if case .channel(let v) = $0 { v } else { nil } } }
    public var has: [SearchHas] { filters.compactMap { if case .has(let v) = $0 { v } else { nil } } }
    /// Earliest `before:` wins (the tightest bound).
    public var before: SearchDay? { filters.compactMap { if case .before(let d) = $0 { d } else { nil } }.min { $0.description < $1.description } }
    /// Latest `after:` wins.
    public var after: SearchDay? { filters.compactMap { if case .after(let d) = $0 { d } else { nil } }.max { $0.description < $1.description } }

    /// The last `during:` wins.
    public var during: SearchDay? { last { if case .during(let d) = $0 { d } else { nil } } }

    /// The time window the date filters leave: `from` is inclusive, `until` exclusive. `after:`
    /// starts the following day, `before:` stops at midnight, `during:` spans its own day.
    public func dateBounds(in calendar: Calendar) throws -> (from: Date?, until: Date?) {
        func midnight(_ day: SearchDay, plus days: Int) throws -> Date {
            guard let start = day.start(in: calendar), let date = calendar.date(byAdding: .day, value: days, to: start) else {
                throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.date"))
            }
            return date
        }
        let lower = [try after.map { try midnight($0, plus: 1) }, try during.map { try midnight($0, plus: 0) }]
        let upper = [try before.map { try midnight($0, plus: 0) }, try during.map { try midnight($0, plus: 1) }]
        return (lower.compactMap { $0 }.max(), upper.compactMap { $0 }.min())
    }

    /// The query with `filter` as its date choice: `during:` replaces both bounds, and either
    /// bound replaces `during:`. Nil clears every date filter.
    public func settingDate(_ filter: SearchFilter?) -> SearchQuery {
        var query = self
        let replaced: Set<String> = switch filter {
        case .before: ["before", "during"]
        case .after: ["after", "during"]
        default: ["before", "after", "during"]
        }
        query.filters.removeAll { replaced.contains($0.key) }
        if let filter { query.filters.append(filter) }
        return query
    }

    /// The remaining filters take the last value typed, so a later `pinned:false` overrides an
    /// earlier `pinned:true`.
    public var pinned: Bool? { last { if case .pinned(let v) = $0 { v } else { nil } } }
    public var mention: String? { last { if case .mention(let v) = $0 { v } else { nil } } }
    public var link: String? { last { if case .link(let v) = $0 { v } else { nil } } }
    public var embedType: String? { last { if case .embed(let v) = $0 { v } else { nil } } }
    public var filename: String? { last { if case .filename(let v) = $0 { v } else { nil } } }
    public var ext: String? { last { if case .ext(let v) = $0 { v } else { nil } } }
    public var includeNSFW: Bool? { last { if case .nsfw(let v) = $0 { v } else { nil } } }
    public var slop: Int? { last { if case .slop(let v) = $0 { v } else { nil } } }
    public var sortBy: SearchSortField? { last { if case .sort(let v) = $0 { v } else { nil } } }
    public var sortOrder: SearchSortDirection? { last { if case .sortOrder(let v) = $0 { v } else { nil } } }

    private func last<T>(_ value: (SearchFilter) -> T?) -> T? {
        filters.reversed().lazy.compactMap(value).first
    }

    /// Lowercased search terms; quoted phrases stay one term.
    public var terms: [String] {
        Self.tokenize(text).map { $0.replacingOccurrences(of: "\"", with: "").lowercased() }.filter { !$0.isEmpty }
    }

    public var isEmpty: Bool { terms.isEmpty && filters.isEmpty }

    /// Canonical text form: filters first, then free text.
    public var rawValue: String {
        (filters.map(\.token) + [text].filter { !$0.isEmpty }).joined(separator: " ")
    }

    public func removing(_ filter: SearchFilter) -> SearchQuery {
        SearchQuery(text: text, filters: filters.filter { $0 != filter })
    }

    /// Parses `hello from:alice in:#general has:image before:2026-11-01 "exact phrase"`.
    /// Unknown keys, empty values and invalid values (`has:`, dates, booleans, `slop:`, `sort:`)
    /// stay in the free text.
    public static func parse(_ raw: String) -> SearchQuery {
        var filters: [SearchFilter] = []
        var words: [String] = []
        for token in tokenize(raw) {
            if let filter = filter(from: token) {
                if !filters.contains(filter) { filters.append(filter) }
            } else {
                words.append(token)
            }
        }
        return SearchQuery(text: words.joined(separator: " "), filters: filters)
    }

    static func filter(from token: String) -> SearchFilter? {
        guard let colon = token.firstIndex(of: ":") else { return nil }
        let key = token[..<colon].lowercased()
        var value = String(token[token.index(after: colon)...])
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        switch key {
        case "from":
            let name = value.hasPrefix("@") ? String(value.dropFirst()) : value
            return name.isEmpty ? nil : .from(name)
        case "in":
            let name = value.hasPrefix("#") ? String(value.dropFirst()) : value
            return name.isEmpty ? nil : .channel(name)
        case "has": return SearchHas(rawValue: value.lowercased()).map(SearchFilter.has)
        case "before": return SearchDay(value).map(SearchFilter.before)
        case "after": return SearchDay(value).map(SearchFilter.after)
        case "during": return SearchDay(value).map(SearchFilter.during)
        case "pinned": return boolean(value).map(SearchFilter.pinned)
        case "mention", "mentions":
            let name = value.hasPrefix("@") ? String(value.dropFirst()) : value
            return name.isEmpty ? nil : .mention(name)
        case "link": return .link(value)
        case "embed": return .embed(value)
        case "filename": return .filename(value)
        case "ext": return .ext(value)
        case "nsfw": return boolean(value).map(SearchFilter.nsfw)
        case "slop": return Int(value).flatMap { (0...100).contains($0) ? SearchFilter.slop($0) : nil }
        case "sort": return sortFilter(value)
        default: return nil
        }
    }

    /// `true`/`false`, also `yes`/`no` and `1`/`0`.
    static func boolean(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "yes", "1": true
        case "false", "no", "0": false
        default: nil
        }
    }

    /// `sort:` carries either the field (`relevance`, `timestamp`) or the direction (`asc`, `desc`).
    static func sortFilter(_ value: String) -> SearchFilter? {
        let lowered = value.lowercased()
        if let field = SearchSortField(rawValue: lowered) { return .sort(field) }
        return SearchSortDirection(text: lowered).map(SearchFilter.sortOrder)
    }

    /// Splits on whitespace, keeping `"quoted runs"` (also `key:"quoted value"`) together.
    static func tokenize(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for char in raw {
            if char == "\"" { quoted.toggle(); current.append(char) }
            else if char.isWhitespace && !quoted {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else { current.append(char) }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

// MARK: - Scope & results

/// Where a search runs: a whole guild (Discord: `GET /guilds/{id}/messages/search`) or one
/// channel, used for DMs and group DMs (`GET /channels/{id}/messages/search`).
public enum SearchScope: Hashable, Sendable {
    case guild(Snowflake)
    case channel(Snowflake)
}

/// One page of results, newest first.
public struct SearchResultsPage: Hashable, Sendable {
    /// Total matches across all pages (Discord's `total_results`).
    public var totalResults: Int
    public var messages: [Message]
    /// Number of server result groups consumed, before deduplication.
    public var consumedCount: Int
    public init(totalResults: Int, messages: [Message], consumedCount: Int? = nil) {
        self.totalResults = totalResults; self.messages = messages; self.consumedCount = consumedCount ?? messages.count
    }
}

public enum MessageSearchError: Error, Equatable, Sendable, LocalizedError {
    /// The backing client cannot search yet (the real core endpoint is not wired).
    case notImplemented
    case invalidFilter(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFilter(let message):
            message
        case .notImplemented:
            LocalizedString.string("search.error.notImplemented")
        }
    }
}

// MARK: - Suggestions

/// Completion offered under the toolbar search field while typing a filter.
public struct SearchSuggestion: Hashable, Identifiable, Sendable {
    public var id: String { completion }
    public var title: String
    public var detail: String
    public var symbol: String
    /// Full replacement text for the field.
    public var completion: String
}

public extension SearchQuery {
    /// Suggestions for the last word of `raw`: filter keys while typing a key, then values
    /// (`from:` people, `in:` channels, `has:` kinds).
    static func suggestions(for raw: String, users: [User], channels: [String]) -> [SearchSuggestion] {
        let endsWithSpace = raw.last?.isWhitespace ?? true
        let last = endsWithSpace ? "" : (tokenize(raw).last ?? "")
        let head = String(raw.dropLast(last.count))
        if let colon = last.firstIndex(of: ":") {
            let key = last[..<colon].lowercased()
            let partial = last[last.index(after: colon)...].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@#\""))
            switch key {
            case "from":
                return users.filter { partial.isEmpty || $0.username.lowercased().hasPrefix(partial) || $0.displayName.lowercased().hasPrefix(partial) }
                    .prefix(6)
                    .map { SearchSuggestion(title: $0.displayName, detail: $0.username, symbol: "person", completion: head + "from:\($0.username) ") }
            case "in":
                return channels.filter { partial.isEmpty || $0.lowercased().hasPrefix(partial) }
                    .prefix(6)
                    .map { SearchSuggestion(title: "#" + $0, detail: "", symbol: "number", completion: head + SearchFilter.channel($0).token + " ") }
            case "has":
                return SearchHas.allCases.filter { partial.isEmpty || $0.rawValue.hasPrefix(partial) }
                    .map { SearchSuggestion(title: $0.rawValue, detail: "", symbol: Self.symbol(for: $0), completion: head + "has:\($0.rawValue) ") }
            default: return []
            }
        }
        let keys: [(String, String, String)] = [
            ("from", LocalizedString.string("search.suggestion.from"), "person"),
            ("in", LocalizedString.string("search.suggestion.in"), "number"),
            ("mention", LocalizedString.string("search.suggestion.mention"), "at"),
            ("has", LocalizedString.string("search.suggestion.has"), "paperclip"),
            ("link", LocalizedString.string("search.suggestion.link"), "link"),
            ("embed", LocalizedString.string("search.suggestion.embed"), "rectangle.on.rectangle"),
            ("filename", LocalizedString.string("search.suggestion.filename"), "doc"),
            ("ext", LocalizedString.string("search.suggestion.ext"), "doc.badge.ellipsis"),
            ("pinned", LocalizedString.string("search.suggestion.pinned"), "pin"),
            ("nsfw", LocalizedString.string("search.suggestion.nsfw"), "exclamationmark.triangle"),
            ("slop", LocalizedString.string("search.suggestion.slop"), "sparkles"),
            ("before", LocalizedString.string("search.suggestion.date"), "calendar"),
            ("after", LocalizedString.string("search.suggestion.date"), "calendar"),
            ("during", LocalizedString.string("search.suggestion.date"), "calendar"),
            ("sort", LocalizedString.string("search.suggestion.sort"), "arrow.up.arrow.down"),
        ]
        let lowered = last.lowercased()
        return keys.filter { (channels.isEmpty ? $0.0 != "in" : true) && $0.0.hasPrefix(lowered) && $0.0 != lowered }
            .map { SearchSuggestion(title: "\($0.0):", detail: $0.1, symbol: $0.2, completion: head + "\($0.0):") }
    }

    static func symbol(for has: SearchHas) -> String {
        switch has {
        case .link: "link"
        case .image: "photo"
        case .file: "doc"
        case .embed: "rectangle.on.rectangle"
        }
    }
}
