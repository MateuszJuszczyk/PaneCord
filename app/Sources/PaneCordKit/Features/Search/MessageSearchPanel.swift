import SwiftUI

/// Right-hand results panel for the toolbar message search. Shares the inspector column with
/// the member list (same width, one veil), so swapping the two never resizes the chat column.
struct MessageSearchPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let search = model.search
        VStack(alignment: .leading, spacing: 0) {
            header(search)
            FilterControls(query: SearchQuery.parse(search.text)) { filter, slot in
                apply(filter, replacing: slot, to: search)
            } applyDate: { filter in
                rerun(SearchQuery.parse(search.text).settingDate(filter), in: search)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            if !search.query.filters.isEmpty {
                FilterChips(filters: search.query.filters) { filter in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { _ = search.remove(filter) }
                    Task { await search.load() }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .paneMotion(value: search.query.filters, duration: 0.2)
            }
            content(search)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand { search.close() }
    }

    /// Rewrites the field with `filter` in `slot` (or without it when `filter` is nil) and re-runs
    /// the search. Reads the field text, so a control applies to what is typed, not only to the
    /// last submitted query.
    private func apply(_ filter: SearchFilter?, replacing slot: String, to search: MessageSearchModel) {
        var query = SearchQuery.parse(search.text)
        query.filters.removeAll { $0.slot == slot }
        if let filter { query.filters.append(filter) }
        rerun(query, in: search)
    }

    private func rerun(_ query: SearchQuery, in search: MessageSearchModel) {
        search.text = query.rawValue
        guard let scope = search.scope else { return }
        if search.begin(scope: scope) {
            Task { await search.load() }
        } else {
            search.close()
        }
    }

    private func header(_ search: MessageSearchModel) -> some View {
        HStack(spacing: 8) {
            Text(title(search))
                .font(.headline)
                .contentTransition(.numericText())
                .lineLimit(1)
            if search.phase == .loading && !search.results.isEmpty {
                ProgressView().controlSize(.mini).transition(.opacity)
            }
            Spacer(minLength: 4)
            CloseButton { search.close() }
        }
        .animation(reduceMotion ? nil : .paneStandard, value: search.totalResults)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 40)
    }

    private func title(_ search: MessageSearchModel) -> String {
        switch search.phase {
        case .loading where search.results.isEmpty: LocalizedString.string("search.title.searching")
        case .failed: LocalizedString.string("search.title.failed")
        default: search.totalResults == 1
            ? LocalizedString.string("search.resultOne")
            : LocalizedString.string("search.resultsCount", search.totalResults)
        }
    }

    @ViewBuilder private func content(_ search: MessageSearchModel) -> some View {
        ZStack {
            switch search.phase {
            case .failed(let message, let unavailable):
                ContentUnavailableView {
                    Label(LocalizedString.string(unavailable ? "search.unavailableTitle" : "search.failedTitle"), systemImage: unavailable ? "magnifyingglass" : "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    if !unavailable, let scope = search.scope {
                        Button(LocalizedString.string("common.retry")) {
                            search.text = search.query.rawValue
                            search.begin(scope: scope)
                            Task { await search.load() }
                        }
                    }
                }
                .transition(.opacity)
            case .loading where search.results.isEmpty:
                ProgressView().controlSize(.small).transition(.opacity)
            case .loaded where search.results.isEmpty && !search.hasMore && !search.needsNarrowerQuery:
                ContentUnavailableView.search(text: search.query.rawValue).transition(.opacity)
            default:
                ResultList(search: search).transition(.opacity)
            }
        }
        .paneMotion(value: phaseKey(search), duration: 0.18)
    }

    private func phaseKey(_ search: MessageSearchModel) -> Int {
        switch search.phase {
        case .failed: 0
        case .loading where search.results.isEmpty: 1
        case .loaded where search.results.isEmpty && !search.hasMore && !search.needsNarrowerQuery: 2
        default: 3
        }
    }
}

private struct ResultList: View {
    @Environment(AppModel.self) private var model
    var search: MessageSearchModel

    var body: some View {
        let showsChannels: Bool = if case .guild = search.scope { true } else { false }
        // Highlight with the terms of the query that produced these rows, not a newer
        // query still loading above them.
        let terms = (search.resultsQuery ?? search.query).terms
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(search.results.enumerated()), id: \.element.id) { index, message in
                    if showsChannels, index == 0 || search.results[index - 1].channelID != message.channelID {
                        Label(model.channelName(message.channelID) ?? LocalizedString.string("search.unknownChannel"), systemImage: "number")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .labelStyle(ChannelLabelStyle())
                            .padding(.leading, 6)
                            .padding(.top, index == 0 ? 0 : 8)
                    }
                    ResultRow(message: message, terms: terms, selected: search.selectedResultID == message.id) {
                        Task { await model.openSearchResult(message) }
                    }
                }
                if let loadMoreError = search.loadMoreError {
                    VStack(spacing: 6) {
                        Text(loadMoreError).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(LocalizedString.string("common.retry")) {
                            Task { await search.loadMore() }
                        }
                        .buttonStyle(.link)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                } else if search.needsNarrowerQuery {
                    Label(LocalizedString.string("search.historyLimit"),
                          systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption).foregroundStyle(.secondary)
                } else if search.hasMore || search.isLoadingMore {
                    Button {
                        Task { await search.loadMore() }
                    } label: {
                        ZStack {
                            Text(LocalizedString.string("common.loadMore")).opacity(search.isLoadingMore ? 0 : 1)
                            if search.isLoadingMore { ProgressView().controlSize(.small) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).handPointer()
                    .disabled(search.isLoadingMore)
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .disabled(search.phase == .loading)
        .accessibilityHidden(search.phase == .loading)
        .opacity(search.phase == .loading ? 0.55 : 1)
        .paneMotion(value: search.phase == .loading, duration: 0.15)
    }
}

private struct ChannelLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

struct ResultRow: View {
    @Environment(AppModel.self) private var model
    var message: Message
    var terms: [String]
    var selected: Bool
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                AvatarView(user: message.author, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(model.member(message.author.id)?.displayName ?? message.author.displayName)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(message.timestamp.localized(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !message.content.isEmpty {
                        Text(Self.snippet(message, terms: terms, highlight: model.appearance.accent.color))
                            .font(.body)
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !message.attachments.isEmpty {
                        Label(SpoilerPresentation.attachmentSummary(message.attachments), systemImage: message.attachments.contains { $0.isImage } ? "photo" : "doc")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(hovering ? 0.08 : 0.045))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(model.appearance.accent.color.opacity(selected ? 0.8 : 0), lineWidth: 1.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plainHand)
        .onHover { hovering = $0 }
        .paneMotion(value: hovering, duration: 0.12)
        .help(LocalizedString.string("chat.pins.jump"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(LocalizedString.string("search.result.openHint"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Plain-text excerpt with `<@id>` mentions resolved and every search term highlighted.
    /// The content may be a server-side excerpt cut mid-spoiler, so it is previewed as
    /// possibly truncated: hidden text must not leak into the snippet or VoiceOver.
    static func snippet(_ message: Message, terms: [String], highlight: Color) -> AttributedString {
        var plain = SpoilerParser.preview(message.content, mayBeTruncated: true)
        for user in message.mentions { plain = plain.replacingOccurrences(of: "<@\(user.id)>", with: "@\(user.displayName)") }
        // Drop code-fence lines; the excerpt is plain text.
        plain = plain.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
        if plain.count > 400 { plain = String(plain.prefix(400)) + "…" }
        return highlighted(plain, terms: terms, color: highlight)
    }

    static func highlighted(_ text: String, terms: [String], color: Color) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(text)
        let terms = terms.filter { !$0.isEmpty }
        while !rest.isEmpty {
            let next = terms.compactMap { rest.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
                .min { $0.lowerBound < $1.lowerBound }
            guard let range = next else { result += AttributedString(String(rest)); break }
            result += AttributedString(String(rest[..<range.lowerBound]))
            var match = AttributedString(String(rest[range]))
            match.backgroundColor = color.opacity(0.28)
            match.font = .body.weight(.semibold)
            result += match
            rest = rest[range.upperBound...]
        }
        return result
    }
}

/// Sort, pinned and NSFW controls. These three do not read well as typed text, so they are
/// toggles; every other filter stays a chip.
private struct FilterControls: View {
    var query: SearchQuery
    var apply: (SearchFilter?, String) -> Void
    var applyDate: (SearchFilter?) -> Void
    @State private var picking: DateBound?
    @State private var date = Date.now

    var body: some View {
        HStack(spacing: 6) {
            sortMenu
            dateMenu
            toggle(LocalizedString.string("search.filter.pinned"), symbol: "pin", active: query.pinned == true,
                   help: LocalizedString.string(query.pinned == true ? "search.filter.pinnedHelpShowAll" : "search.filter.pinnedHelpOnly")) {
                apply(query.pinned == true ? nil : .pinned(true), "pinned")
            }
            toggle("NSFW", symbol: "eye", active: query.includeNSFW == true,
                   help: LocalizedString.string(query.includeNSFW == true ? "search.filter.nsfwHelpHide" : "search.filter.nsfwHelpInclude")) {
                apply(query.includeNSFW == true ? nil : .nsfw(true), "nsfw")
            }
            Spacer(minLength: 0)
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker(LocalizedString.string("search.sortBy"), selection: field) {
                Text(LocalizedString.string("search.sort.default")).tag(SearchSortField?.none)
                ForEach(SearchSortField.allCases, id: \.self) { Text($0.title).tag(SearchSortField?.some($0)) }
            }
            Picker(LocalizedString.string("search.sortOrder"), selection: direction) {
                Text(LocalizedString.string("search.sort.default")).tag(SearchSortDirection?.none)
                ForEach(SearchSortDirection.allCases, id: \.self) { Text($0.title).tag(SearchSortDirection?.some($0)) }
            }
        } label: {
            pill(query.sortBy?.title ?? LocalizedString.string("search.sortPill"), symbol: sortSymbol, active: query.sortBy != nil || query.sortOrder != nil)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plainHand)
        .fixedSize()
        .help(LocalizedString.string("search.sort"))
        .accessibilityLabel(LocalizedString.string("search.sort"))
    }

    private var dateMenu: some View {
        let active = query.before != nil || query.after != nil || query.during != nil
        return Menu {
            ForEach(DateBound.allCases, id: \.self) { bound in
                Button(LocalizedString.string(bound.menuKey)) {
                    // Opens on the day already chosen, so adjusting it does not start from today.
                    date = bound.day(in: query)?.start(in: Calendar(identifier: .gregorian)) ?? .now
                    picking = bound
                }
            }
            if active {
                Divider()
                Button(LocalizedString.string("search.date.clear")) { applyDate(nil) }
            }
        } label: {
            pill(LocalizedString.string("search.date"), symbol: "calendar", active: active)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plainHand)
        .fixedSize()
        .help(LocalizedString.string("search.date"))
        .accessibilityLabel(LocalizedString.string("search.date"))
        .popover(item: $picking, arrowEdge: .bottom) { bound in
            VStack(alignment: .leading, spacing: 10) {
                Text(LocalizedString.string(bound.menuKey)).font(.headline)
                DatePicker(LocalizedString.string("search.date"), selection: $date, in: ...Date.now, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                HStack {
                    Spacer()
                    Button(LocalizedString.string("search.date.apply")) {
                        picking = nil
                        if let day = SearchDay(date, calendar: Calendar(identifier: .gregorian)) { applyDate(bound.filter(day)) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
    }

    private var field: Binding<SearchSortField?> {
        Binding(get: { query.sortBy }, set: { apply($0.map(SearchFilter.sort), "sort.field") })
    }

    private var direction: Binding<SearchSortDirection?> {
        Binding(get: { query.sortOrder }, set: { apply($0.map(SearchFilter.sortOrder), "sort.order") })
    }

    private var sortSymbol: String {
        switch query.sortOrder {
        case .ascending: "arrow.up"
        case .descending: "arrow.down"
        case nil: "arrow.up.arrow.down"
        }
    }

    private func toggle(_ title: String, symbol: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            pill(title, symbol: symbol, active: active)
        }
        .buttonStyle(.plainHand)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func pill(_ title: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2.weight(.semibold))
            Text(title).font(.subheadline.weight(active ? .semibold : .regular)).lineLimit(1)
        }
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(.primary.opacity(active ? 0.14 : 0.06)))
        .contentShape(Capsule())
    }
}

private enum DateBound: String, CaseIterable, Identifiable {
    case before, during, after
    var id: String { rawValue }
    var menuKey: String { "search.date.\(rawValue)" }
    func filter(_ day: SearchDay) -> SearchFilter {
        switch self {
        case .before: .before(day)
        case .during: .during(day)
        case .after: .after(day)
        }
    }
    func day(in query: SearchQuery) -> SearchDay? {
        switch self {
        case .before: query.before
        case .during: query.during
        case .after: query.after
        }
    }
}

private extension SearchSortField {
    var title: String {
        switch self {
        case .relevance: LocalizedString.string("search.sortField.relevance")
        case .timestamp: LocalizedString.string("search.sortField.timestamp")
        }
    }
}

private extension SearchSortDirection {
    var title: String {
        switch self {
        case .descending: LocalizedString.string("search.sortDirection.newest")
        case .ascending: LocalizedString.string("search.sortDirection.oldest")
        }
    }
}

/// Parsed filters as removable inline chips.
private struct FilterChips: View {
    var filters: [SearchFilter]
    var remove: (SearchFilter) -> Void

    var body: some View {
        ChipFlowLayout(spacing: 6) {
            ForEach(filters, id: \.self) { filter in
                HStack(spacing: 4) {
                    Text(filter.key + ":").foregroundStyle(.secondary)
                    Text(filter.value).fontWeight(.medium).lineLimit(1)
                    Button {
                        remove(filter)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plainHand)
                    .accessibilityLabel(LocalizedString.string("search.removeFilter", filter.token))
                }
                .font(.subheadline)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 24)
                .background(Capsule().fill(.quaternary))
            }
        }
    }
}

private struct CloseButton: View {
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plainHand)
        .onHover { hovering = $0 }
        .help(LocalizedString.string("search.close"))
        .accessibilityLabel(LocalizedString.string("search.closeLabel"))
    }
}

/// Minimal wrapping row layout for chips.
private struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            let gap = rows[rows.count - 1].indices.isEmpty ? 0 : spacing
            rows[rows.count - 1].indices.append(index)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
