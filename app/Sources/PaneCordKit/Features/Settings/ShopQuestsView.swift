import SwiftUI

/// Official profile artwork in the Shop catalog.
public enum ShopCosmetic: Hashable, Sendable {
    /// A collection's own wide artwork. The Shop sells no profile banners.
    case banner(URL)
    case decoration(AvatarDecoration)
    case nameplate(Nameplate)
    case effect(sku: Snowflake, preview: URL?)
}

public struct ShopItem: Identifiable, Equatable, Sendable {
    public let id: Snowflake
    public var name: String
    public var summary: String
    /// More than one for a bundle, none for a kind PaneCord does not draw.
    public var cosmetics: [ShopCosmetic]

    public init(id: Snowflake, name: String, summary: String, cosmetics: [ShopCosmetic] = []) {
        self.id = id; self.name = name; self.summary = summary; self.cosmetics = cosmetics
    }
}

public struct ShopCollection: Identifiable, Equatable, Sendable {
    public let id: Snowflake
    public var name: String
    public var summary: String
    public var banner: URL?
    public var items: [ShopItem]

    public init(id: Snowflake, name: String, summary: String, banner: URL? = nil, items: [ShopItem]) {
        self.id = id; self.name = name; self.summary = summary; self.banner = banner; self.items = items
    }
}

public struct ShopQuest: Identifiable, Equatable, Sendable {
    public let id: Snowflake
    public var name: String
    public var game: String
    public var reward: String?
    public var orbs: UInt64?
    public var expiresAt: Date?
    /// 0...100, `nil` until the account has accepted the quest.
    public var percent: Int?
    public var completed: Bool
    public var claimed: Bool

    public init(id: Snowflake, name: String, game: String, reward: String? = nil, orbs: UInt64? = nil,
                expiresAt: Date? = nil, percent: Int? = nil, completed: Bool = false, claimed: Bool = false) {
        self.id = id; self.name = name; self.game = game; self.reward = reward; self.orbs = orbs
        self.expiresAt = expiresAt; self.percent = percent; self.completed = completed; self.claimed = claimed
    }

    var status: String {
        if claimed { return LocalizedString.string("quests.claimed") }
        if completed { return LocalizedString.string("quests.completed") }
        guard let percent else { return LocalizedString.string("quests.notAccepted") }
        return LocalizedString.string("quests.progress", Int64(percent))
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle().parse(text))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
    }
}

/// One read-only answer from Discord. `unavailable` is a missing or changed page, `failed` is
/// worth retrying.
enum ShopSection<Value: Equatable & Sendable>: Equatable, Sendable {
    case loading
    case unavailable
    case failed
    case loaded(Value)

    /// Discord has answered, so only Retry asks again.
    var answered: Bool {
        switch self {
        case .loaded, .unavailable: true
        case .loading, .failed: false
        }
    }

    static func load(_ read: @Sendable () async throws -> Value?) async -> Self {
        do {
            return try await read().map(Self.loaded) ?? .unavailable
        } catch {
            return .failed
        }
    }
}

struct ShopQuestsState: Equatable, Sendable {
    var shop: ShopSection<[ShopCollection]> = .loading
    var quests: ShopSection<[ShopQuest]> = .loading
    var orbs: ShopSection<UInt64> = .loading
    /// Whose answers these are.
    var account: Snowflake?

    /// Drops the answers that belong to a different account.
    mutating func belong(to account: Snowflake?) {
        if self.account != account { self = ShopQuestsState(account: account) }
    }

    /// Makes the next read ask again, also for a tab that answered with an empty list.
    mutating func forget(_ tab: ShopQuestsTab) {
        switch tab {
        case .shop: shop = .loading
        case .quests: quests = .loading; orbs = .loading
        }
    }
}

enum ShopQuestsTab: CaseIterable {
    case shop, quests

    var title: String { LocalizedString.string(self == .shop ? "shop.tab.shop" : "shop.tab.quests") }
}

extension ExternalURLRouter {
    /// The button text never names the host, so the policy asks before leaving the app.
    func openShopPage(_ url: URL) {
        open(url, labels: [LocalizedString.string("shop.openOnDiscord")])
    }
}

struct ShopQuestsView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = ShopQuestsTab.shop
    @State private var state = ShopQuestsState()
    @State private var attempt = 0

    private struct Reload: Equatable { var account: Snowflake?; var tab: ShopQuestsTab; var attempt: Int }

    var body: some View {
        ShopQuestsContent(tab: $tab, state: state, retry: { state.forget(tab); attempt += 1 },
                          open: { ExternalURLRouter.shared.openShopPage($0) })
            // Only the visible tab is read, and a section Discord answered is not read again.
            .task(id: Reload(account: model.currentUser?.id, tab: tab, attempt: attempt)) { await load() }
    }

    private func load() async {
        let service = model.service
        // Here, not in `onChange`: the reset has to happen before this read decides what it has.
        state.belong(to: model.currentUser?.id)
        switch tab {
        case .shop:
            if state.shop.answered { return }
            state.shop = .loading
            let shop = await ShopSection.load { try await service.shopCollections() }
            if !Task.isCancelled { state.shop = shop }
        case .quests:
            if !state.quests.answered {
                state.quests = .loading
                let quests = await ShopSection.load { try await service.activeQuests() }
                if Task.isCancelled { return }
                state.quests = quests
            }
            if state.orbs.answered { return }
            state.orbs = .loading
            let orbs = await ShopSection.load { try await service.orbsBalance() }
            if !Task.isCancelled { state.orbs = orbs }
        }
    }
}

struct ShopQuestsContent: View {
    @Binding var tab: ShopQuestsTab
    var state: ShopQuestsState
    var retry: () -> Void
    var open: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker(LocalizedString.string("settings.tab.shop"), selection: $tab) {
                ForEach(ShopQuestsTab.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)
            Text(LocalizedString.string("shop.readOnly"))
                .font(.caption).foregroundStyle(.secondary)
                .padding(.vertical, 6)
            switch tab {
            case .shop:
                section(state.shop, empty: "shop.empty", isEmpty: \.isEmpty, page: ExternalHandoff.shopURL) { shop($0) }
            case .quests:
                orbs
                section(state.quests, empty: "quests.empty", isEmpty: \.isEmpty, page: ExternalHandoff.questsURL) { quests($0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func section<Value: Equatable & Sendable>(
        _ section: ShopSection<Value>, empty: String, isEmpty: (Value) -> Bool, page: URL,
        @ViewBuilder content: (Value) -> some View
    ) -> some View {
        switch section {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            message("shop.unavailable", page: page)
        case .failed:
            message("shop.loadFailed", page: page)
        case .loaded(let value):
            if isEmpty(value) {
                message(empty, page: page)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) { content(value) }.padding(16)
                }
            }
        }
    }

    private func message(_ key: String, page: URL) -> some View {
        VStack(spacing: 10) {
            Text(LocalizedString.string(key)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(LocalizedString.string("shop.retry"), action: retry)
            openButton(page)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openButton(_ url: URL) -> some View {
        Button(LocalizedString.string("shop.openOnDiscord")) { open(url) }
    }

    @ViewBuilder
    private var orbs: some View {
        switch state.orbs {
        case .loading:
            EmptyView()
        case .loaded(let balance):
            Text(LocalizedString.string("orbs.balance", Int64(clamping: balance))).font(.headline)
        case .unavailable, .failed:
            HStack {
                Text(LocalizedString.string("orbs.unavailable")).foregroundStyle(.secondary)
                Button(LocalizedString.string("shop.retry"), action: retry)
            }
        }
    }

    @ViewBuilder
    private func shop(_ collections: [ShopCollection]) -> some View {
        openButton(ExternalHandoff.shopURL)
        ForEach(collections) { collection in
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.name).font(.title3.bold())
                if !collection.summary.isEmpty { Text(collection.summary).foregroundStyle(.secondary) }
            }
            .padding(.top, 8)
            ForEach(collection.items) { item in
                HStack(spacing: 12) {
                    ShopArtwork(cosmetics: item.cosmetics)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.headline)
                        if !item.summary.isEmpty { Text(item.summary).font(.callout).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modifier(ShopCard())
            }
        }
    }

    @ViewBuilder
    private func quests(_ quests: [ShopQuest]) -> some View {
        ForEach(quests) { quest in
            card(title: quest.name, lines: [
                quest.game,
                quest.reward.map { LocalizedString.string("quests.reward", $0) },
                quest.orbs.map { LocalizedString.string("quests.orbs", Int64(clamping: $0)) },
                quest.status,
                quest.expiresAt.map {
                    LocalizedString.string("quests.ends", $0.localized(date: .abbreviated, time: .shortened))
                },
            ].compactMap { $0 }.filter { !$0.isEmpty },
                 progress: quest.completed ? nil : quest.percent,
                 page: ExternalHandoff.questURL(id: quest.id))
        }
    }

    private func card(title: String, lines: [String], progress: Int? = nil, page: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            ForEach(lines, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
            if let progress { ProgressView(value: Double(progress), total: 100).accessibilityHidden(true) }
            openButton(page)
        }
        .modifier(ShopCard())
    }
}

private struct ShopCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
    }
}

/// What an item looks like: its picture, or the first few of a bundle's.
private struct ShopArtwork: View {
    var cosmetics: [ShopCosmetic]
    private static let size: CGFloat = 64

    var body: some View {
        let pictures = cosmetics.compactMap(\.thumbnail)
        // Two to a row, so a bundle takes the room of a single item.
        let side = pictures.count > 1 ? (Self.size - 4) / 2 : Self.size
        let grid = [GridItem(.fixed(side), spacing: 4), GridItem(.fixed(side), spacing: 4)]
        Group {
            if pictures.isEmpty {
                Image(systemName: "bag").font(.title2).foregroundStyle(.tertiary)
            } else if pictures.count == 1 {
                picture(pictures[0], side: side)
            } else {
                LazyVGrid(columns: grid, spacing: 4) {
                    ForEach(Array(pictures.prefix(4).enumerated()), id: \.offset) { picture($1, side: side) }
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private func picture(_ url: URL, side: CGFloat) -> some View {
        RemoteImage(request: MediaRequest(url: url, maxPixel: Int(Self.size * mediaScale), animated: false), fill: false, cornerRadius: 6)
            .frame(width: side, height: side)
    }
}
