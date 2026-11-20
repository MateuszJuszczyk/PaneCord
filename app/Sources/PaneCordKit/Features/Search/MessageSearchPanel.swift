import SwiftUI

/// Right-hand results panel for the toolbar message search. Shares the inspector column with
/// the member list (same width, one veil), so swapping the two never resizes the chat column.
struct MessageSearchPanel: View {
    @Environment(AppModel.self) private var model
    @Namespace private var chips

    var body: some View {
        let search = model.search
        VStack(alignment: .leading, spacing: 0) {
            header(search)
            FilterControls(query: SearchQuery.parse(search.text)) { filter, slot in
                apply(filter, replacing: slot, to: search)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            if !search.query.filters.isEmpty {
                FilterChips(filters: search.query.filters, namespace: chips) { filter in
                    withAnimation(.smooth(duration: 0.25)) { _ = search.remove(filter) }
                    Task { await search.load() }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            content(search)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand { withAnimation(.smooth(duration: 0.3)) { search.close() } }
    }

    /// Rewrites the field with `filter` in `slot` (or without it when `filter` is nil) and re-runs
    /// the search. Reads the field text, so a control applies to what is typed, not only to the
    /// last submitted query.
    private func apply(_ filter: SearchFilter?, replacing slot: String, to search: MessageSearchModel) {
        var query = SearchQuery.parse(search.text)
        query.filters.removeAll { $0.slot == slot }
        if let filter { query.filters.append(filter) }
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
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
            if search.phase == .loading && !search.results.isEmpty {
                ProgressView().controlSize(.mini).transition(.opacity)
            }
            Spacer(minLength: 4)
            CloseButton { withAnimation(.smooth(duration: 0.3)) { search.close() } }
        }
        .animation(.smooth(duration: 0.2), value: search.totalResults)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 40)
    }

    private func title(_ search: MessageSearchModel) -> String {
        switch search.phase {
        case .loading where search.results.isEmpty: "Searching…"
        case .failed: "Search"
        default: search.totalResults == 1 ? "1 Result" : "\(search.totalResults.formatted()) Results"
        }
    }

    @ViewBuilder private func content(_ search: MessageSearchModel) -> some View {
        ZStack {
            switch search.phase {
            case .failed(let message, let unavailable):
                ContentUnavailableView {
                    Label(unavailable ? "Search not available yet" : "Search failed", systemImage: unavailable ? "magnifyingglass" : "exclamationmark.triangle")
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
            case .loaded where search.results.isEmpty:
                ContentUnavailableView.search(text: search.query.rawValue).transition(.opacity)
            default:
                ResultList(search: search).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: phaseKey(search))
    }

    private func phaseKey(_ search: MessageSearchModel) -> Int {
        switch search.phase {
        case .failed: 0
        case .loading where search.results.isEmpty: 1
        case .loaded where search.results.isEmpty: 2
        default: 3
        }
    }
}

private struct ResultList: View {
    @Environment(AppModel.self) private var model
    var search: MessageSearchModel

    var body: some View {
        let showsChannels: Bool = if case .guild = search.scope { true } else { false }
        let terms = search.query.terms
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(search.results.enumerated()), id: \.element.id) { index, message in
                    if showsChannels, index == 0 || search.results[index - 1].channelID != message.channelID {
                        Label(model.channelName(message.channelID) ?? "unknown", systemImage: "number")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .labelStyle(ChannelLabelStyle())
                            .padding(.leading, 6)
                            .padding(.top, index == 0 ? 0 : 8)
                    }
                    ResultRow(message: message, terms: terms, selected: search.selectedResultID == message.id) {
                        Task { await model.openSearchResult(message) }
                    }
                }
                if search.hasMore || search.isLoadingMore {
                    Button {
                        Task { await search.loadMore() }
                    } label: {
                        ZStack {
                            Text(LocalizedString.string("common.loadMore")).opacity(search.isLoadingMore ? 0 : 1)
                            if search.isLoadingMore { ProgressView().controlSize(.small) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .disabled(search.isLoadingMore)
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .opacity(search.phase == .loading ? 0.55 : 1)
        .animation(.easeOut(duration: 0.15), value: search.phase == .loading)
    }
}

private struct ChannelLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

private struct ResultRow: View {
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
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(message.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !message.content.isEmpty {
                        Text(Self.snippet(message, terms: terms, highlight: model.appearance.accent.color))
                            .font(.system(size: 13))
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !message.attachments.isEmpty {
                        Label(SpoilerPresentation.attachmentSummary(message.attachments), systemImage: message.attachments.contains { $0.isImage } ? "photo" : "doc")
                            .font(.system(size: 11.5))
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
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(LocalizedString.string("chat.pins.jump"))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the conversation")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Plain-text excerpt with `<@id>` mentions resolved and every search term highlighted.
    static func snippet(_ message: Message, terms: [String], highlight: Color) -> AttributedString {
        var plain = SpoilerParser.preview(message.content)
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
            match.font = .system(size: 13, weight: .semibold)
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

    var body: some View {
        HStack(spacing: 6) {
            sortMenu
            toggle("Pinned", symbol: "pin", active: query.pinned == true,
                   help: query.pinned == true ? "Show any message" : "Show only pinned messages") {
                apply(query.pinned == true ? nil : .pinned(true), "pinned")
            }
            toggle("NSFW", symbol: "eye", active: query.includeNSFW == true,
                   help: query.includeNSFW == true ? "Hide NSFW results" : "Include NSFW results") {
                apply(query.includeNSFW == true ? nil : .nsfw(true), "nsfw")
            }
            Spacer(minLength: 0)
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: field) {
                Text(LocalizedString.string("search.sort.default")).tag(SearchSortField?.none)
                ForEach(SearchSortField.allCases, id: \.self) { Text($0.title).tag(SearchSortField?.some($0)) }
            }
            Picker("Order", selection: direction) {
                Text(LocalizedString.string("search.sort.default")).tag(SearchSortDirection?.none)
                ForEach(SearchSortDirection.allCases, id: \.self) { Text($0.title).tag(SearchSortDirection?.some($0)) }
            }
        } label: {
            pill(query.sortBy?.title ?? "Sort", symbol: sortSymbol, active: query.sortBy != nil || query.sortOrder != nil)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(LocalizedString.string("search.sort"))
        .accessibilityLabel(LocalizedString.string("search.sort"))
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
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func pill(_ title: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
            Text(title).font(.system(size: 11.5, weight: active ? .semibold : .regular)).lineLimit(1)
        }
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(.primary.opacity(active ? 0.14 : 0.06)))
        .contentShape(Capsule())
    }
}

private extension SearchSortField {
    var title: String {
        switch self {
        case .relevance: "Relevance"
        case .timestamp: "Timestamp"
        }
    }
}

private extension SearchSortDirection {
    var title: String {
        switch self {
        case .descending: "Newest first"
        case .ascending: "Oldest first"
        }
    }
}

/// Parsed filters as removable glass chips. Removing one morphs its neighbours into place.
private struct FilterChips: View {
    var filters: [SearchFilter]
    var namespace: Namespace.ID
    var remove: (SearchFilter) -> Void

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            ChipFlowLayout(spacing: 6) {
                ForEach(filters, id: \.self) { filter in
                    HStack(spacing: 4) {
                        Text(filter.key + ":").foregroundStyle(.secondary)
                        Text(filter.value).fontWeight(.medium).lineLimit(1)
                        Button {
                            remove(filter)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(LocalizedString.string("search.removeFilter", filter.token))
                    }
                    .font(.system(size: 11.5))
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .frame(height: 24)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID(filter, in: namespace)
                }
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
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
