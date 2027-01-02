import SwiftUI

/// Pure filtering for the picker. Unavailable emoji stay visible so the reason is obvious;
/// the view disables them instead of hiding them.
enum EmojiPickerFilter {
    static func emojis(_ emojis: [CustomEmoji], query: String) -> [CustomEmoji] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return emojis }
        return emojis.filter { $0.name.localizedCaseInsensitiveContains(value) }
    }

    static func stickers(_ stickers: [Sticker], query: String) -> [Sticker] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return stickers }
        return stickers.filter { $0.name.localizedCaseInsensitiveContains(value) }
    }

    /// A pack survives a search when its own name matches or any sticker inside it does, so
    /// typing a sticker name still finds the pack that holds it.
    static func packs(_ packs: [StickerPack], query: String) -> [StickerPack] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return packs }
        return packs.compactMap { pack in
            if pack.name.localizedCaseInsensitiveContains(value) { return pack }
            let matches = stickers(pack.stickers, query: value)
            guard !matches.isEmpty else { return nil }
            var pack = pack
            pack.stickers = matches
            return pack
        }
    }
}

/// What a picker load depends on: the guild, and the revision of its emoji list. A gateway
/// change bumps the revision, which restarts the load even though the guild is unchanged.
struct EmojiPickerKey: Equatable, Hashable {
    var guild: Snowflake?
    var revision: Int
}

/// One guild's picker contents.
struct EmojiPickerContents: Equatable, Sendable {
    var emojis: [CustomEmoji] = []
    var stickers: [Sticker] = []
    var isEmpty: Bool { emojis.isEmpty && stickers.isEmpty }
}

/// Loads one guild's emoji and stickers on demand. Switching guilds cancels the previous
/// load, and a late result for another guild is dropped instead of overwriting the list.
@MainActor @Observable
final class EmojiPickerModel {
    private(set) var contents = EmojiPickerContents()
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var guild: Snowflake?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cache: [Snowflake: Cached] = [:]
    @ObservationIgnored private var order: [Snowflake] = []
    @ObservationIgnored private var revision = 0

    /// One guild's list, and the revision it was loaded at. A gateway change bumps the
    /// revision, so a cached list from an older one is not served.
    private struct Cached {
        var contents: EmojiPickerContents
        var revision: Int
    }
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private let fetch: (Snowflake, any DiscordClientService) async throws -> EmojiPickerContents

    var emojis: [CustomEmoji] { contents.emojis }
    var stickers: [Sticker] { contents.stickers }
    var isEmpty: Bool { contents.isEmpty }

    init(limit: Int = 8,
         fetch: @escaping (Snowflake, any DiscordClientService) async throws -> EmojiPickerContents = EmojiPickerModel.remote) {
        self.limit = max(1, limit)
        self.fetch = fetch
    }

    nonisolated static func remote(guild: Snowflake, service: any DiscordClientService) async throws -> EmojiPickerContents {
        async let emojis = service.guildEmojis(guild: guild)
        async let stickers = service.guildStickers(guild: guild)
        let (emojiList, stickerList) = try await (emojis, stickers)
        return EmojiPickerContents(emojis: emojiList, stickers: stickerList)
    }

    func load(guild: Snowflake?, service: any DiscordClientService, revision: Int = 0) {
        guard let guild else {
            task?.cancel()
            task = nil
            self.guild = nil
            contents = EmojiPickerContents()
            isLoading = false
            error = nil
            return
        }
        // A gateway change bumps the revision, so the list already shown is stale even
        // though the guild did not change.
        let stale = self.revision != revision
        // A failed load leaves the contents empty, so the next call retries instead of
        // treating the guild as already loaded.
        if self.guild == guild, !stale, isLoading || !isEmpty { return }
        task?.cancel()
        self.guild = guild
        self.revision = revision
        error = nil
        if let hit = cache[guild], hit.revision == revision {
            Self.recordOrigins(guild: guild, hit.contents)
            contents = hit.contents
            isLoading = false
            return
        }
        contents = EmojiPickerContents()
        isLoading = true
        task = Task { [weak self, fetch] in
            do {
                let loaded = try await fetch(guild, service)
                guard let self, !Task.isCancelled, self.guild == guild else { return }
                Self.recordOrigins(guild: guild, loaded)
                self.contents = loaded
                self.isLoading = false
                self.store(guild: guild, contents: loaded, revision: revision)
            } catch {
                guard let self, !Task.isCancelled, self.guild == guild else { return }
                self.isLoading = false
                self.error = LocalizedString.string("chat.emoji.loadFailed")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Plugin hooks tell a server's own emoji from borrowed ones by where they were loaded.
    private static func recordOrigins(guild: Snowflake, _ contents: EmojiPickerContents) {
        // Only hooks read the index; with no plugin enabled nothing would ever use it.
        if PluginHost.shared.hasActivePlugins {
            PluginHost.shared.media.record(guild: guild, emojis: contents.emojis)
            PluginHost.shared.media.record(guild: guild, stickers: contents.stickers)
        }
    }

    private func store(guild: Snowflake, contents: EmojiPickerContents, revision: Int) {
        cache[guild] = Cached(contents: contents, revision: revision)
        order.removeAll { $0 == guild }
        order.append(guild)
        while order.count > limit {
            cache[order.removeFirst()] = nil
        }
    }
}

/// Loads the global sticker packs once. They are not tied to a guild, so a direct message
/// gets the same list a server does. A failed load leaves the list empty, so the next open
/// retries instead of treating the packs as already loaded.
@MainActor @Observable
final class StickerPackModel {
    private(set) var packs: [StickerPack] = []
    private(set) var isLoading = false
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func load(service: any DiscordClientService) {
        if isLoading || !packs.isEmpty { return }
        isLoading = true
        error = nil
        task = Task { [weak self] in
            do {
                let loaded = try await service.stickerPacks()
                guard let self, !Task.isCancelled else { return }
                if PluginHost.shared.hasActivePlugins { PluginHost.shared.media.record(guild: nil, stickers: loaded.flatMap(\.stickers)) }
                self.packs = loaded
                self.isLoading = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoading = false
                self.error = LocalizedString.string("chat.emoji.packsFailed")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// Emoji and sticker picker for the composer. Emoji insert their `<:name>:` token at the
/// caret; stickers send immediately, matching Discord.
struct EmojiPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake?
    var onEmoji: (CustomEmoji) -> Void
    var onSticker: ((Sticker) -> Void)?
    /// Unicode emoji insert their character at the caret, the way a custom emoji inserts its token.
    var onUnicodeEmoji: (String) -> Void
    /// Keeps the existing draft-only emoji-link conversion reachable from the same button.
    var onConvertLinks: (() -> Void)? = nil
    var canConvertLinks = true
    @State private var picker: EmojiPickerModel
    @State private var packModel = StickerPackModel()
    @State private var query = ""
    @State private var tab = Tab.emoji
    @State private var scope = Scope.server
    @State private var sending: Snowflake?
    @State private var hovered: FrequentEmoji?
    /// The server whose emoji and stickers are listed. Only a plugin that unlocks other
    /// servers' emoji lets it differ from `guild`.
    @State private var sourceGuild: Snowflake?

    init(guild: Snowflake?, onEmoji: @escaping (CustomEmoji) -> Void,
         onSticker: ((Sticker) -> Void)? = nil, onUnicodeEmoji: @escaping (String) -> Void,
         onConvertLinks: (() -> Void)? = nil, canConvertLinks: Bool = true,
         initialQuery: String = "", startsOnStickers: Bool = false) {
        self.guild = guild
        _query = State(initialValue: initialQuery)
        if startsOnStickers && onSticker != nil { _tab = State(initialValue: .stickers) }
        self.onEmoji = onEmoji
        self.onSticker = onSticker
        self.onUnicodeEmoji = onUnicodeEmoji
        self.onConvertLinks = onConvertLinks
        self.canConvertLinks = canConvertLinks
        if onSticker == nil {
            _picker = State(initialValue: EmojiPickerModel(fetch: { guild, service in
                EmojiPickerContents(emojis: try await service.guildEmojis(guild: guild))
            }))
        } else {
            _picker = State(initialValue: EmojiPickerModel())
        }
        _scope = State(initialValue: guild == nil ? .unicode(.smileysAndPeople) : .server)
        _sourceGuild = State(initialValue: guild)
    }

    /// Plugin hook: the composer picker may browse every server when a plugin unlocks it.
    private var browsesOtherServers: Bool { onSticker != nil && PluginHost.shared.unlocks(.pickAnyEmoji) }
    private var shownGuild: Snowflake? { browsesOtherServers ? sourceGuild : guild }

    /// Plugin hook: a plugin may let the composer pick an emoji the account cannot send.
    private func isPickable(_ emoji: CustomEmoji) -> Bool {
        emoji.available || (onSticker != nil && PluginHost.shared.allowsPicking(emoji))
    }

    @ViewBuilder private var serverMenu: some View {
        if browsesOtherServers {
            Picker(LocalizedString.string("plugins.picker.server"), selection: $sourceGuild) {
                if guild == nil { Text(LocalizedString.string("plugins.picker.chooseServer")).tag(Snowflake?.none) }
                ForEach(model.allGuilds) { item in Text(item.name).tag(Optional(item.id)) }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
        }
    }

    enum Tab: Hashable { case emoji, stickers }

    /// What the Emoji tab lists: the guild's custom emoji, the account's frequently used
    /// emoji, or one unicode category.
    enum Scope: Hashable {
        case server
        case frequent
        case unicode(UnicodeEmoji.Category)

        var category: UnicodeEmoji.Category? {
            if case let .unicode(category) = self { return category }
            return nil
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !trimmedQuery.isEmpty }
    private var serverEmojis: [CustomEmoji] { EmojiPickerFilter.emojis(picker.emojis, query: query) }
    private var stickers: [Sticker] { EmojiPickerFilter.stickers(picker.stickers, query: query) }
    /// The account's ranking resolved to cells. A key is a custom emoji id or a unicode
    /// shortcode, and a key this build cannot draw is skipped rather than shown blank.
    private var frequentEmojis: [FrequentEmoji] {
        guard let ranking = model.emojiFrecency else { return [] }
        let keys = onSticker == nil ? Array(ranking.reactions.prefix(EmojiFrecency.displayLimit)) : ranking.displayKeys
        return keys.compactMap { key in
            if let id = Snowflake(key), let emoji = picker.emojis.first(where: { $0.id == id }) {
                return .custom(emoji)
            }
            guard let entry = UnicodeEmoji.entry(named: key) else { return nil }
            return .unicode(entry)
        }
    }

    /// One cell in the frequently-used category.
    enum FrequentEmoji: Identifiable {
        case custom(CustomEmoji)
        case unicode(UnicodeEmoji.Entry)

        var id: String {
            switch self {
            case .custom(let emoji): "custom-\(emoji.id)"
            case .unicode(let entry): "unicode-\(entry.name)"
            }
        }
    }

    /// A search spans every category; otherwise the strip's selection decides.
    private var unicodeEmojis: [UnicodeEmoji.Entry] {
        if isSearching { return UnicodeEmoji.search(trimmedQuery) }
        guard let category = scope.category else { return [] }
        return UnicodeEmoji.entries(in: category)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if onSticker != nil {
                Picker(LocalizedString.string("sidebar.channel.type"), selection: $tab) {
                    Text(LocalizedString.string("chat.emoji.tabEmoji")).tag(Tab.emoji)
                    Text(LocalizedString.string("chat.emoji.tabStickers")).tag(Tab.stickers)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            TextField(LocalizedString.string("common.search"), text: $query)
                .textFieldStyle(.roundedBorder)
            if tab == .stickers || scope == .server { serverMenu }
            content
            if let error = picker.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if let onConvertLinks {
                Divider()
                Button(LocalizedString.string("chat.emoji.convertLinks"), action: onConvertLinks)
                    .buttonStyle(.plainHand)
                    .font(.caption)
                    .disabled(!canConvertLinks)
                    .help(LocalizedString.string("chat.emoji.convertLinksHint"))
            }
        }
        .padding(12)
        .frame(width: 440, height: 500)
        .task(id: EmojiPickerKey(guild: shownGuild, revision: shownGuild.map { model.emojiRevisions[$0] ?? 0 } ?? 0)) {
            picker.load(guild: shownGuild,
                        service: model.service,
                        revision: shownGuild.map { model.emojiRevisions[$0] ?? 0 } ?? 0)
        }
        .task { if onSticker != nil { packModel.load(service: model.service) } }
        .task { await model.loadEmojiFrecency() }
        .onDisappear {
            picker.cancel()
            packModel.cancel()
        }
    }

    @ViewBuilder private var content: some View {
        if tab == .emoji {
            emojiContent
        } else {
            stickerContent
        }
    }

    /// The Emoji tab: a category strip over the grid. The guild's custom emoji are the leading
    /// category, and a search covers both them and the unicode catalogue.
    @ViewBuilder private var emojiContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            categoryStrip
            emojiGrid
            Divider()
            preview
        }
    }

    /// The emoji under the pointer, larger and with its name.
    private var preview: some View {
        HStack(spacing: 10) {
            switch hovered {
            case .custom(let emoji):
                EmojiArtwork(emoji: emoji, size: 40)
                Text(verbatim: ":\(emoji.name):").font(.headline).lineLimit(1).truncationMode(.middle)
            case .unicode(let entry):
                Text(entry.character).font(.system(size: 34)).frame(width: 40, height: 40)
                Text(verbatim: ":\(entry.name):").font(.headline).lineLimit(1).truncationMode(.middle)
            case nil:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        // The pointer is over the emoji itself, which already says its name.
        .accessibilityHidden(true)
        .frame(height: 40)
    }

    private func hover(_ item: FrequentEmoji, _ inside: Bool) {
        if inside { hovered = item } else if hovered?.id == item.id { hovered = nil }
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                if guild != nil || browsesOtherServers { categoryButton(.server, title: LocalizedString.string("chat.emoji.server"), systemImage: "person.2") }
                if !frequentEmojis.isEmpty {
                    categoryButton(.frequent,
                                   title: LocalizedString.string("chat.emoji.frequent"),
                                   systemImage: "clock")
                }
                ForEach(UnicodeEmoji.Category.allCases) { category in
                    categoryButton(.unicode(category), title: category.title, systemImage: category.systemImage)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func categoryButton(_ value: Scope, title: String, systemImage: String) -> some View {
        let selected = scope == value && !isSearching
        return Button {
            scope = value
            query = ""
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 16))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(width: 36, height: 30)
                .hoverHighlight(cornerRadius: 5, isSelected: selected, selectedFill: Color.secondary.opacity(0.18))
        }
        .buttonStyle(.plainHand)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var emojiGrid: some View {
        if isSearching {
            if picker.isLoading && serverEmojis.isEmpty && unicodeEmojis.isEmpty {
                // Still loading the server list: "No matches" would be a false empty state.
                loading
            } else if serverEmojis.isEmpty && unicodeEmojis.isEmpty {
                placeholder(LocalizedString.string("chat.emoji.noMatches"), LocalizedString.string("chat.emoji.noMatchesHint"))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: EmojiCellMetrics.cell), spacing: 2)], spacing: 2) {
                        ForEach(serverEmojis, id: \.id) { emoji in customEmojiButton(emoji) }
                        ForEach(unicodeEmojis) { entry in unicodeEmojiButton(entry) }
                    }
                    .padding(.vertical, 2)
                }
            }
        } else if scope == .frequent {
            if frequentEmojis.isEmpty {
                placeholder(LocalizedString.string("chat.emoji.frequentEmpty"),
                            LocalizedString.string("chat.emoji.frequentEmptyHint"))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: EmojiCellMetrics.cell), spacing: 2)], spacing: 2) {
                        ForEach(frequentEmojis) { item in
                            switch item {
                            case .custom(let emoji): customEmojiButton(emoji)
                            case .unicode(let entry): unicodeEmojiButton(entry)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } else if let category = scope.category {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: EmojiCellMetrics.cell), spacing: 2)], spacing: 2) {
                    ForEach(UnicodeEmoji.entries(in: category)) { entry in unicodeEmojiButton(entry) }
                }
                .padding(.vertical, 2)
            }
        } else if shownGuild == nil {
            placeholder(LocalizedString.string("chat.emoji.noneHere"),
                        LocalizedString.string("chat.emoji.noneHereHint"))
        } else if picker.isLoading {
            loading
        } else if serverEmojis.isEmpty {
            placeholder(LocalizedString.string("chat.emoji.none"), LocalizedString.string("chat.emoji.noneHint"))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: EmojiCellMetrics.cell), spacing: 2)], spacing: 2) {
                    ForEach(serverEmojis, id: \.id) { emoji in customEmojiButton(emoji) }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var packs: [StickerPack] { EmojiPickerFilter.packs(packModel.packs, query: query) }
    /// Guild stickers first, then the global packs, which are the only ones a direct message
    /// can send.
    private var hasStickers: Bool { !stickers.isEmpty || !packs.isEmpty }

    @ViewBuilder private var stickerContent: some View {
        if picker.isLoading || packModel.isLoading {
            loading
        } else if !hasStickers {
            if isSearching {
                placeholder(LocalizedString.string("chat.emoji.noMatches"), LocalizedString.string("chat.emoji.noStickerMatchesHint"))
            } else if guild == nil {
                placeholder(LocalizedString.string("chat.emoji.noStickers"), LocalizedString.string("chat.emoji.noPacksHint"))
            } else {
                placeholder(LocalizedString.string("chat.emoji.noStickers"), LocalizedString.string("chat.emoji.noServerStickersHint"))
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !stickers.isEmpty {
                        stickerGrid(stickers)
                    }
                    ForEach(packs) { pack in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pack.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .help(pack.description.isEmpty ? pack.name : pack.description)
                            stickerGrid(pack.stickers)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func stickerGrid(_ list: [Sticker]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
            ForEach(list) { sticker in
                Button { send(sticker) } label: { StickerCell(sticker: sticker, sending: sending == sticker.id) }
                    .buttonStyle(.plainHand)
                    .disabled(sending != nil)
                    .help(sticker.name)
                    .accessibilityLabel(LocalizedString.string("chat.emoji.stickerLabel", sticker.name))
            }
        }
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(LocalizedString.string("chat.emoji.loading")).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func customEmojiButton(_ emoji: CustomEmoji) -> some View {
        Button {
            onEmoji(emoji)
            if onSticker != nil { Task { await model.recordEmojiUse(emoji.id.description, reaction: false) } }
        } label: { EmojiCell(emoji: emoji, enabled: isPickable(emoji)) }
            .buttonStyle(.plainHand)
            .disabled(!isPickable(emoji))
            .onHover { hover(.custom(emoji), $0) }
            .help(isPickable(emoji) ? ":\(emoji.name):" : LocalizedString.string("common.unavailableNamed", ":\(emoji.name):"))
            .accessibilityLabel(isPickable(emoji) ? LocalizedString.string("chat.emoji.emojiLabel", emoji.name)
                                : LocalizedString.string("chat.emoji.emojiLabelUnavailable", emoji.name))
    }

    private func unicodeEmojiButton(_ entry: UnicodeEmoji.Entry) -> some View {
        Button {
            onUnicodeEmoji(entry.character)
            if onSticker != nil { Task { await model.recordEmojiUse(entry.name, reaction: false) } }
        } label: { UnicodeEmojiCell(character: entry.character) }
            .buttonStyle(.plainHand)
            .onHover { hover(.unicode(entry), $0) }
            .help(":\(entry.name):")
            .accessibilityLabel(LocalizedString.string("chat.emoji.emojiLabel", entry.name))
    }

    private func placeholder(_ title: String, _ description: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.callout.weight(.semibold))
            Text(description).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func send(_ sticker: Sticker) {
        guard sending == nil, let onSticker else { return }
        sending = sticker.id
        onSticker(sticker)
        sending = nil
        dismiss()
    }
}

enum EmojiCellMetrics {
    static let cell: CGFloat = 46
    static let emoji: CGFloat = 34
}

/// A custom emoji at a size, moving when it is animated and the account lets emoji move.
private struct EmojiArtwork: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var emoji: CustomEmoji
    var size: CGFloat

    var body: some View {
        if let url = emoji.url {
            let moves = emoji.animated && !reduceMotion && model.userSettings?.animateEmoji != false
            RemoteImage(request: MediaRequest(url: url, maxPixel: 96, animated: moves), fill: false, placeholder: .clear)
                .frame(width: size, height: size)
        } else {
            Text(String(emoji.name.prefix(2)))
                .font(.system(size: size / 2, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct EmojiCell: View {
    var emoji: CustomEmoji
    var enabled: Bool
    var body: some View {
        EmojiArtwork(emoji: emoji, size: EmojiCellMetrics.emoji)
            .frame(width: EmojiCellMetrics.cell, height: EmojiCellMetrics.cell)
            .opacity(enabled ? 1 : 0.35)
            .hoverHighlight(cornerRadius: 8)
    }
}

private struct UnicodeEmojiCell: View {
    var character: String
    var body: some View {
        Text(character)
            .font(.system(size: 32))
            .frame(width: EmojiCellMetrics.cell, height: EmojiCellMetrics.cell)
            .hoverHighlight(cornerRadius: 8)
    }
}

private struct StickerCell: View {
    var sticker: Sticker
    var sending: Bool
    var body: some View {
        Group {
            if let url = sticker.url {
                RemoteImage(request: MediaRequest(url: url, maxPixel: 184, animated: sticker.format != .png),
                            fill: false, placeholder: .clear, playsOnce: true)
            } else {
                Image(systemName: "seal").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 92, height: 92)
        .overlay {
            if sending { ProgressView().controlSize(.small) }
        }
        .hoverHighlight(cornerRadius: LayoutMetrics.rowRadius)
    }
}
