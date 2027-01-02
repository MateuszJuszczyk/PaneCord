import SwiftUI

extension ShopCosmetic {
    var slot: LocalCosmeticsStore.Slot {
        switch self {
        case .banner: .banner
        case .decoration: .avatarDecoration
        case .nameplate: .nameplate
        case .effect: .profileEffect
        }
    }

    /// The still picture for a grid of many. A decoration comes scaled down, without its animation.
    var thumbnail: URL? {
        switch self {
        case .banner(let url): url
        case .decoration(let item):
            item.url.host == "cdn.discordapp.com"
                ? item.url.appending(queryItems: [URLQueryItem(name: "size", value: "160"), URLQueryItem(name: "passthrough", value: "false")])
                : item.url
        case .nameplate(let item): item.url
        case .effect(_, let preview): preview
        }
    }
}

/// The official cosmetics one collection offers for a slot.
struct CatalogSection: Identifiable, Equatable {
    struct Choice: Identifiable, Equatable {
        var name: String
        var cosmetic: ShopCosmetic
        var id: ShopCosmetic { cosmetic }
    }

    let id: Snowflake
    var name: String
    var choices: [Choice]

    /// Each cosmetic once, under its own name rather than that of a bundle it is also part of.
    static func sections(for slot: LocalCosmeticsStore.Slot, in collections: [ShopCollection], matching query: String = "") -> [CatalogSection] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let single = Set(collections.flatMap(\.items).filter { $0.cosmetics.count == 1 }.flatMap(\.cosmetics))
        var seen: Set<ShopCosmetic> = []
        return collections.compactMap { collection in
            var choices = collection.banner.map { [Choice(name: collection.name, cosmetic: .banner($0))] } ?? []
            for item in collection.items {
                for cosmetic in item.cosmetics where item.cosmetics.count == 1 || !single.contains(cosmetic) {
                    choices.append(Choice(name: item.name, cosmetic: cosmetic))
                }
            }
            choices = choices.filter {
                $0.cosmetic.slot == slot && seen.insert($0.cosmetic).inserted
                    && (query.isEmpty || "\(collection.name) \($0.name)".localizedCaseInsensitiveContains(query))
            }
            return choices.isEmpty ? nil : CatalogSection(id: collection.id, name: collection.name, choices: choices)
        }
    }
}

/// Picks official artwork for one slot from the Shop catalog. It only reads the catalog.
struct LocalCosmeticsCatalog: View {
    let slot: LocalCosmeticsStore.Slot
    @Binding var shop: ShopSection<[ShopCollection]>
    let pick: (ShopCosmetic) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(slot.title).font(.headline)
                Spacer()
                TextField(LocalizedString.string("localCosmetics.search"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text(LocalizedString.string("localCosmetics.catalogNote")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 480)
        .task(id: attempt) {
            guard !shop.answered else { return }
            shop = .loading
            let service = model.service
            let loaded = await ShopSection.load { try await service.shopCollections() }
            if !Task.isCancelled { shop = loaded }
        }
    }

    @ViewBuilder private var content: some View {
        switch shop {
        case .loading: ProgressView()
        case .unavailable: message("shop.unavailable")
        case .failed: message("shop.loadFailed")
        case .loaded(let collections):
            let sections = CatalogSection.sections(for: slot, in: collections, matching: query)
            if sections.isEmpty {
                Text(LocalizedString.string("localCosmetics.catalogEmpty")).foregroundStyle(.secondary)
            } else {
                grid(sections)
            }
        }
    }

    private func message(_ key: String) -> some View {
        VStack(spacing: 10) {
            Text(LocalizedString.string(key)).foregroundStyle(.secondary)
            Button(LocalizedString.string("shop.retry")) { shop = .loading; attempt += 1 }
        }
    }

    /// The box a picture is fitted into, close to the shape of the artwork.
    private var cell: CGSize {
        switch slot {
        case .banner, .nameplate: CGSize(width: 190, height: slot == .banner ? 76 : 40)
        case .avatarDecoration: CGSize(width: 88, height: 88)
        case .profileEffect: CGSize(width: 110, height: 160)
        }
    }

    private func grid(_ sections: [CatalogSection]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell.width), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.choices) { choice in
                            Button { pick(choice.cosmetic); dismiss() } label: { label(choice) }
                                .buttonStyle(.plainHand)
                                .help(choice.name)
                        }
                    } header: {
                        Text(section.name).font(.subheadline.bold()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func label(_ choice: CatalogSection.Choice) -> some View {
        VStack(spacing: 6) {
            RemoteImage(request: choice.cosmetic.thumbnail.map {
                MediaRequest(url: $0, maxPixel: Int(max(cell.width, cell.height) * mediaScale), animated: false)
            }, fill: slot == .banner, cornerRadius: 6)
                .frame(width: cell.width, height: cell.height)
                .clipped()
            Text(choice.name).font(.caption).lineLimit(1)
        }
        .frame(width: cell.width)
        .padding(6)
        .hoverHighlight(cornerRadius: 8)
        .contentShape(.rect)
    }
}
