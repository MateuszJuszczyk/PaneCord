import SwiftUI

struct MessageGIFFavoriteButton: View {
    let favorite: FavoriteGIF
    let account: Snowflake
    let store: AccountGIFFavoriteStore?
    @AppStorage private var library: FavoriteGIFLibrary

    init(_ favorite: FavoriteGIF, account: Snowflake, store: AccountGIFFavoriteStore?) {
        self.favorite = favorite
        self.account = account
        self.store = store
        _library = AppStorage(wrappedValue: FavoriteGIFLibrary(), FavoriteGIFLibrary.storageKey(for: account))
    }

    var body: some View {
        if let store, store.account == account {
            let saved = store.collection?.favorites.contains { $0.id == favorite.id } == true
            let generation = store.generation
            if favorite.source != nil || saved {
                Button(LocalizedString.string(saved ? "chat.favoriteGIF.discordRemove" : "chat.favoriteGIF.discordStar", favorite.name),
                       systemImage: saved ? "star.slash" : "star") {
                    Task { await store.set(favorite, saved: !saved, account: account, generation: generation) }
                }
                .disabled(store.busy || store.status == .failed)
            }
        }
        let local = library.favorites.contains { $0.id == favorite.id }
        let localGeneration = store?.generation
        Button(LocalizedString.string(local ? "chat.favoriteGIF.localRemove" : "chat.favoriteGIF.localStar", favorite.name),
               systemImage: "internaldrive") {
            if let store, store.account != account || store.generation != localGeneration { return }
            if local { library.remove(favorite) } else { _ = library.save(favorite) }
        }
        .disabled(!local && library.favorites.count >= FavoriteGIFLibrary.limit)
    }
}

struct FavoriteGIFPicker: View {
    enum Tab: Hashable { case search, favorites, local }
    private struct SearchRequest: Hashable {
        let id = UUID()
        let query: String
    }
    private struct Item: Identifiable {
        let favorite: FavoriteGIF
        let previewURL: URL?
        var id: String { favorite.id }
    }
    private enum SearchState {
        case idle, loading, results([Item]), failed
    }

    let account: Snowflake
    let store: AccountGIFFavoriteStore
    @AppStorage private var library: FavoriteGIFLibrary
    @State private var tab: Tab
    @State private var favoriteQuery = ""
    @State private var searchQuery = ""
    @State private var searchRequest: SearchRequest? = SearchRequest(query: "")
    @State private var searchState = SearchState.loading
    @State private var isAdding = false
    @State private var link = ""
    @State private var name = ""
    @State private var error: String?
    @State private var turns = GIFTurns()
    @FocusState private var searchFocused: Bool
    @FocusState private var linkFocused: Bool

    var canSend: Bool
    var playsGIFs: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var search: (String?) async throws -> [GIFSearchResult]
    var onSend: (FavoriteGIF) -> Void

    init(account: Snowflake, store: AccountGIFFavoriteStore, canSend: Bool, playsGIFs: Bool = true, tab: Tab = .search, initialQuery: String = "",
         search: @escaping (String?) async throws -> [GIFSearchResult], onSend: @escaping (FavoriteGIF) -> Void) {
        let initial = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        _searchQuery = State(initialValue: initial)
        _searchRequest = State(initialValue: SearchRequest(query: initial))
        _library = AppStorage(wrappedValue: FavoriteGIFLibrary(), FavoriteGIFLibrary.storageKey(for: account))
        _tab = State(initialValue: tab)
        self.account = account
        self.store = store
        self.canSend = canSend
        self.playsGIFs = playsGIFs
        self.search = search
        self.onSend = onSend
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isAdding {
                Text(LocalizedString.string("chat.favoriteGIF.add")).font(.headline)
                addForm
            } else {
                HStack(spacing: 8) {
                    Picker(LocalizedString.string("chat.favoriteGIF.pickerTitle"), selection: $tab) {
                        Text(LocalizedString.string("common.search")).tag(Tab.search)
                        Text(LocalizedString.string("chat.favoriteGIF.discord")).tag(Tab.favorites)
                        Text(LocalizedString.string("chat.favoriteGIF.local")).tag(Tab.local)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Spacer(minLength: 0)
                    if tab == .favorites {
                        Button(LocalizedString.string("chat.favoriteGIF.refresh"), systemImage: "arrow.clockwise") {
                            Task { await store.refresh(account: account) }
                        }
                        .labelStyle(.iconOnly).disabled(store.busy).help(LocalizedString.string("chat.favoriteGIF.refresh"))
                    } else if tab == .local {
                        Button(LocalizedString.string("chat.favoriteGIF.add"), systemImage: "plus") { isAdding = true }
                            .labelStyle(.iconOnly).help(LocalizedString.string("chat.favoriteGIF.add"))
                    }
                }
                if tab == .search { searchField } else {
                    TextField(LocalizedString.string("chat.favoriteGIF.filter"), text: $favoriteQuery)
                        .textFieldStyle(.roundedBorder)
                }
                if store.status == .failed && tab != .local {
                    Text(LocalizedString.string("chat.favoriteGIF.unavailable")).font(.caption).foregroundStyle(.secondary)
                }
                // The GIFs take all the room that is left, in every state, so the picker never resizes.
                Group { if tab == .search { searchResults } else { favorites } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .padding([.top, .horizontal], 12)
        // The GIFs scroll out at the edge of the picker, and end above it.
        .padding(.bottom, isAdding || error != nil ? 12 : 0)
        .frame(width: 440, height: isAdding ? nil : 500)
        .task(id: account) { await store.open(account: account) }
        .task(id: searchRequest) {
            guard let request = searchRequest, !Task.isCancelled else { return }
            await loadSearch(request)
        }
        .onChange(of: searchQuery) {
            if searchRequest?.query != trimmedSearchQuery {
                searchRequest = trimmedSearchQuery.isEmpty ? SearchRequest(query: "") : nil
                searchState = searchRequest == nil ? .idle : .loading
            }
        }
        .onChange(of: tab) { error = nil }
    }

    private var trimmedSearchQuery: String { searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchField: some View {
        HStack {
            TextField(LocalizedString.string("chat.favoriteGIF.searchPlaceholder"), text: $searchQuery)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .defaultFocus($searchFocused, true)
                .onSubmit(submitSearch)
            Button(LocalizedString.string(trimmedSearchQuery.isEmpty ? "chat.favoriteGIF.trending" : "common.search"), action: submitSearch)
        }
    }

    @ViewBuilder private var searchResults: some View {
        switch searchState {
        case .idle: Color.clear
        case .loading: ProgressView(LocalizedString.string("chat.favoriteGIF.searching")).controlSize(.small)
        case .failed: note("chat.favoriteGIF.searchFailed")
        case .results(let results) where results.isEmpty: note("chat.favoriteGIF.searchEmpty")
        case .results(let results): grid(results)
        }
    }

    @ViewBuilder private var favorites: some View {
        let favorites = tab == .local ? library.favorites : (store.collection?.favorites ?? [])
        let query = favoriteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = favorites.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.link.localizedCaseInsensitiveContains(query) }
        if tab == .favorites && store.collection == nil {
            if store.busy { ProgressView().controlSize(.small) } else { Color.clear }
        } else if favorites.isEmpty {
            note(tab == .local ? "chat.favoriteGIF.empty" : "chat.favoriteGIF.discordEmpty")
        } else if matches.isEmpty {
            note("chat.favoriteGIF.noMatches")
        } else {
            grid(matches.map { Item(favorite: $0, previewURL: $0.source) })
        }
    }

    private func note(_ key: String) -> some View {
        Text(LocalizedString.string(key)).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func grid(_ items: [Item]) -> some View {
        GIFGrid(items: items) { item in
            item.previewURL.map { _ in CGSize(width: CGFloat(item.favorite.width), height: CGFloat(item.favorite.height)) }
        } cell: { item, size in
            GIFCell(favorite: item.favorite, previewURL: item.previewURL, size: size, plays: playsGIFs && !reduceMotion, turns: turns,
                    star: star(item.favorite), canSend: canSend, send: { onSend(item.favorite) })
        }
        // Each tab starts at its top.
        .id(tab)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(LocalizedString.string("chat.favoriteGIF.link"), text: $link)
                .textFieldStyle(.roundedBorder)
                .focused($linkFocused)
                .defaultFocus($linkFocused, true)
            TextField(LocalizedString.string("chat.favoriteGIF.name"), text: $name)
                .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("chat.common.cancel"), action: closeForm)
                Button(LocalizedString.string("chat.favoriteGIF.save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    /// Saves to the Discord account, or on this Mac when the account cannot take the GIF.
    private func star(_ favorite: FavoriteGIF) -> GIFStar {
        let onDiscord = store.collection?.favorites.contains { $0.id == favorite.id } == true
        let fallsBack = tab == .search && (store.status == .failed || (favorite.source == nil && !onDiscord))
        if tab == .local || fallsBack {
            let saved = library.favorites.contains { $0.id == favorite.id }
            return GIFStar(saved: saved, label: LocalizedString.string(saved ? "chat.favoriteGIF.localRemove" : "chat.favoriteGIF.localStar", favorite.name),
                           asks: fallsBack) {
                guard store.account == account else { return }
                error = nil
                if saved { library.remove(favorite) }
                else if !library.save(favorite) { error = LocalizedString.string("chat.favoriteGIF.full") }
            }
        }
        let generation = store.generation
        return GIFStar(saved: onDiscord, label: LocalizedString.string(onDiscord ? "chat.favoriteGIF.discordRemove" : "chat.favoriteGIF.discordStar", favorite.name),
                       isDisabled: store.busy || store.status == .failed) {
            guard store.account == account, store.generation == generation else { return }
            error = nil
            Task { await store.set(favorite, saved: !onDiscord, account: account, generation: generation) }
        }
    }

    private func submitSearch() {
        let query = trimmedSearchQuery
        if case .loading = searchState, searchRequest?.query == query { return }
        error = nil
        searchState = .loading
        searchRequest = SearchRequest(query: query)
    }

    private func loadSearch(_ request: SearchRequest) async {
        do {
            let results = try await search(request.query.isEmpty ? nil : request.query)
            guard !Task.isCancelled, searchRequest == request, trimmedSearchQuery == request.query else { return }
            var seen = Set<String>()
            searchState = .results(results.compactMap { result in
                guard var favorite = FavoriteGIF(link: result.url.absoluteString, name: result.title),
                      seen.insert(favorite.id).inserted else { return nil }
                favorite.source = result.source ?? favorite.source
                favorite.width = result.width
                favorite.height = result.height
                return Item(favorite: favorite, previewURL: result.previewURL)
            })
        } catch {
            guard !Task.isCancelled, searchRequest == request, trimmedSearchQuery == request.query else { return }
            searchState = .failed
        }
    }

    private func save() {
        guard store.account == account else { return }
        guard let favorite = FavoriteGIF(link: link, name: name) else {
            error = LocalizedString.string("chat.favoriteGIF.invalidLink")
            return
        }
        guard library.save(favorite) else {
            error = LocalizedString.string("chat.favoriteGIF.full")
            return
        }
        favoriteQuery = ""
        closeForm()
    }

    private func closeForm() {
        isAdding = false
        link = ""
        name = ""
        error = nil
    }
}

struct GIFStar {
    let saved: Bool
    let label: String
    var isDisabled = false
    /// Names what it does in a menu first, as it is not the place the star usually saves to.
    var asks = false
    let action: () -> Void
}

struct GIFCell: View {
    let favorite: FavoriteGIF
    let previewURL: URL?
    let size: CGSize
    let plays: Bool
    let turns: GIFTurns
    let star: GIFStar
    let canSend: Bool
    let send: () -> Void
    @State var isHovered = false

    var body: some View {
        let label = LocalizedString.string("chat.favoriteGIF.send", favorite.name)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: send) {
            GIFPreview(favorite: favorite, url: previewURL, size: size, plays: plays, isHovered: isHovered, turns: turns)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.tint, lineWidth: 2).opacity(isHovered && canSend ? 1 : 0) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .help(label)
        .accessibilityLabel(label)
        // The star waits for the pointer, so it does not cover the picture.
        .overlay(alignment: .topTrailing) { starButton.padding(6).opacity(isHovered ? 1 : 0) }
        .onHover { isHovered = $0 }
        .contextMenu { Button(star.label, systemImage: star.saved ? "star.slash" : "star", action: star.action).disabled(star.isDisabled) }
    }

    @ViewBuilder private var starButton: some View {
        let icon = Image(systemName: star.saved ? "star.fill" : "star")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(star.saved ? .yellow : .white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(.black.opacity(0.55)))
            .contentShape(Circle())
        Group {
            if star.asks {
                Menu { Button(star.label, action: star.action) } label: { icon }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            } else {
                Button(action: star.action) { icon }
            }
        }
        .buttonStyle(.plain)
        .disabled(star.isDisabled)
        .help(star.label)
        .accessibilityLabel(star.label)
    }
}
