import SwiftUI
import UniformTypeIdentifiers

/// An override being added or edited.
struct LocalCosmeticsDraft: Identifiable {
    let id = UUID()
    /// The user whose saved override this replaces, or nil for a new one.
    var editing: Snowflake?
    var userID: Snowflake?
    var value = LocalCosmeticOverride()
    /// What the editor opened with.
    private var original = LocalCosmeticOverride()

    init() {}

    init(editing: Snowflake, value: LocalCosmeticOverride) {
        self.editing = editing
        userID = editing
        self.value = value
        original = value
    }

    /// `saved` with the cosmetics changed here. The others follow the file, which may have been
    /// edited by hand since, or already have an override when this one is new.
    func applied(to saved: LocalCosmeticOverride?) -> LocalCosmeticOverride {
        var result = saved ?? LocalCosmeticOverride()
        if value.banner != original.banner { result.banner = value.banner }
        if value.avatarDecoration != original.avatarDecoration { result.avatarDecoration = value.avatarDecoration }
        if value.nameplate != original.nameplate { result.nameplate = value.nameplate }
        if value.profileEffect != original.profileEffect { result.profileEffect = value.profileEffect }
        return result
    }

    /// Whether every link typed in can be drawn. A link behind a file is not used.
    var linksAreValid: Bool {
        LocalCosmeticsStore.Slot.allCases.allSatisfy { slot in
            guard let image = self[slot], image.file == nil, let url = image.url else { return true }
            return LocalCosmeticsStore.remoteURL(url) != nil
        }
    }

    /// An edited override may be emptied, which removes it.
    var canSave: Bool { userID != nil && userID != 0 && linksAreValid && (editing != nil || !value.isEmpty) }

    /// The picture of a slot. A profile effect shows its first layer, and a new picture replaces them
    /// all, so no layer the editor cannot show keeps painting over it.
    subscript(slot: LocalCosmeticsStore.Slot) -> LocalCosmeticImage? {
        get {
            switch slot {
            case .banner: value.banner
            case .avatarDecoration: value.avatarDecoration
            case .nameplate: value.nameplate
            case .profileEffect: value.profileEffect?.layers?.first.map { LocalCosmeticImage(file: $0.file, url: $0.url) }
            }
        }
        set {
            switch slot {
            case .banner: value.banner = newValue
            case .avatarDecoration: value.avatarDecoration = newValue
            case .nameplate: value.nameplate = newValue
            case .profileEffect:
                value.profileEffect = newValue.map { LocalCosmeticEffect(layers: [.init(file: $0.file, url: $0.url)]) }
            }
        }
    }

    /// An effect from the catalog. It replaces a picture, which would be drawn instead of it.
    var effectSKU: UInt64? {
        get { value.profileEffect?.sku }
        set {
            // A text field may write back what it shows, which must not drop hand-written layers.
            guard newValue != effectSKU else { return }
            if let newValue { value.profileEffect = LocalCosmeticEffect(sku: newValue) }
            else if value.profileEffect?.layers == nil { value.profileEffect = nil }
            else { value.profileEffect?.sku = nil }
        }
    }

    mutating func clear(_ slot: LocalCosmeticsStore.Slot) { self[slot] = nil }

    func isSet(_ slot: LocalCosmeticsStore.Slot) -> Bool {
        slot == .profileEffect ? value.profileEffect != nil : self[slot] != nil
    }

    /// Puts an official cosmetic in the slot it belongs to.
    mutating func pick(_ cosmetic: ShopCosmetic) {
        switch cosmetic {
        case .banner(let url):
            value.banner = LocalCosmeticImage(url: url.absoluteString)
        case .decoration(let item):
            value.avatarDecoration = LocalCosmeticImage(url: item.url.absoluteString, animated: item.isAnimated,
                                                        asset: item.asset, sku: item.sku)
        case .nameplate(let item):
            value.nameplate = LocalCosmeticImage(url: item.url.absoluteString, asset: item.asset, sku: item.sku,
                                                 label: item.label, palette: item.palette.rawValue,
                                                 animatedUrl: item.animatedURL?.absoluteString)
        case .effect(let sku, _):
            value.profileEffect = LocalCosmeticEffect(sku: sku)
        }
    }

    /// Puts a new picture in a slot. What described the one before it, such as its hover animation,
    /// no longer applies.
    mutating func pick(file: String, isAnimated: Bool, for slot: LocalCosmeticsStore.Slot) {
        self[slot] = LocalCosmeticImage(file: file, animated: isAnimated, palette: self[slot]?.palette)
    }

    mutating func pick(link: String, for slot: LocalCosmeticsStore.Slot) {
        guard link != self[slot]?.url ?? "" else { return }
        self[slot] = link.isEmpty ? nil : LocalCosmeticImage(url: link, palette: self[slot]?.palette)
    }
}

extension LocalCosmeticsStore.Slot: Identifiable {
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .banner: LocalizedString.string("serverProfile.banner")
        case .avatarDecoration, .nameplate, .profileEffect: LocalizedString.string("localCosmetics.slot.\(rawValue)")
        }
    }
}

struct LocalCosmeticsEditor: View {
    typealias Slot = LocalCosmeticsStore.Slot

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: LocalCosmeticsDraft
    let store: LocalCosmeticsStore
    @State private var picking = Slot.banner
    @State private var isPicking = false
    @State private var browsing: Slot?
    /// Kept here, so the catalog is read once however often it is opened.
    @State private var shop: ShopSection<[ShopCollection]> = .loading
    @State private var error: String?

    private static let imageTypes = LocalCosmeticsStore.fileTypes.compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LocalizedString.string(draft.editing == nil ? "localCosmetics.addTitle" : "localCosmetics.editTitle"))
                .font(.headline)
                .padding([.horizontal, .top], 20)
            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section { user }
                    ForEach(Slot.allCases) { slot in
                        Section(slot.title) {
                            picture(slot)
                            options(slot)
                        }
                    }
                }
                .formStyle(.grouped)
                .sheet(item: $browsing) { slot in
                    LocalCosmeticsCatalog(slot: slot, shop: $shop) { draft.pick($0) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedString.string("localCosmetics.preview")).font(.headline)
                    LocalCosmeticsPreview(user: draft.userID.flatMap(model.knownUser), look: store.look(draft.applied(to: draft.userID.flatMap { store.overrides[$0] })))
                }
                .padding([.trailing, .vertical], 20)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("settings.common.save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
            .padding(20)
        }
        .frame(width: 760, height: 520)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: Self.imageTypes) { result in
            guard case .success(let url) = result else { return }
            do {
                let picked = try store.importImage(from: url, slot: picking)
                draft.pick(file: picked.file, isAnimated: picked.isAnimated, for: picking)
                error = nil
            } catch {
                self.error = (error as? LocalCosmeticsStore.Failure ?? .unreadable).message
            }
        }
        // Covers Cancel, Escape and a closed window; saved images are in use and stay.
        .onDisappear { store.discardUnsavedImports() }
    }

    @ViewBuilder private var user: some View {
        if let id = draft.editing {
            LabeledContent(LocalizedString.string("localCosmetics.userID")) {
                Text(model.knownUser(id).map { "\($0.displayName) (\(id))" } ?? String(id)).textSelection(.enabled)
            }
        } else {
            LabeledContent(LocalizedString.string("localCosmetics.userID")) {
                HStack(spacing: 8) {
                    TextField(LocalizedString.string("localCosmetics.userID"), text: number($draft.userID))
                        .labelsHidden()
                    Button(LocalizedString.string("localCosmetics.useMine")) { draft.userID = model.currentUser?.id }
                        .disabled(model.currentUser == nil)
                }
            }
        }
    }

    @ViewBuilder private func picture(_ slot: Slot) -> some View {
        let image = draft[slot]
        if image?.file != nil {
            let found = store.source(file: image?.file, url: image?.url) != nil
            Text(LocalizedString.string(found ? "localCosmetics.localFile" : "localCosmetics.missing"))
                .foregroundStyle(.secondary)
        } else {
            TextField(LocalizedString.string("localCosmetics.url"), text: link(slot), prompt: Text(verbatim: "https://cdn.discordapp.com/…"))
            if let url = image?.url, LocalCosmeticsStore.remoteURL(url) == nil {
                Text(LocalizedString.string("localCosmetics.error.url")).font(.caption).foregroundStyle(.red)
            }
        }
        HStack(spacing: 8) {
            button("catalog", slot) { browsing = slot }
            button("choose", slot) { picking = slot; isPicking = true }
            if draft.isSet(slot) { button("clear", slot) { draft.clear(slot) } }
        }
    }

    /// Every slot has the same buttons, so VoiceOver also reads the slot's name.
    private func button(_ key: String, _ slot: Slot, action: @escaping () -> Void) -> some View {
        let title = LocalizedString.string("localCosmetics.\(key)")
        return Button(title, action: action).accessibilityLabel("\(title) \(slot.title)")
    }

    @ViewBuilder private func options(_ slot: Slot) -> some View {
        if slot == .profileEffect {
            TextField(LocalizedString.string("localCosmetics.effectSKU"), text: number($draft.effectSKU))
        } else if let image = draft[slot] {
            // A nameplate with a hover picture of its own always plays that one.
            if image.animatedUrl == nil, image.animatedFile == nil {
                Toggle(LocalizedString.string("localCosmetics.animated"), isOn: Binding(
                    get: {
                        image.animated ?? store.source(file: image.file, url: image.url).map(LocalCosmeticsStore.looksAnimated) ?? false
                    },
                    set: { draft[slot]?.animated = $0 }))
            }
            if slot == .nameplate {
                Picker(LocalizedString.string("localCosmetics.palette"), selection: Binding(
                    get: { image.palette.flatMap(NameplatePalette.init(rawValue:)) ?? NameplatePalette.none },
                    set: { draft[slot]?.palette = $0 == NameplatePalette.none ? nil : $0.rawValue })) {
                    ForEach(NameplatePalette.allCases, id: \.self) { palette in
                        // Discord's own names, which are also what the JSON file uses.
                        Text(palette == .none ? LocalizedString.string("localCosmetics.palette.none")
                                              : palette.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                            .tag(palette)
                    }
                }
            }
        }
    }

    private func link(_ slot: Slot) -> Binding<String> {
        Binding(get: { draft[slot]?.url ?? "" },
                set: { draft.pick(link: $0.trimmingCharacters(in: .whitespacesAndNewlines), for: slot) })
    }

    /// A field that takes digits only, and no more of them than an ID can have.
    private func number(_ value: Binding<UInt64?>) -> Binding<String> {
        Binding(get: { value.wrappedValue.map(String.init) ?? "" }, set: { text in
            let digits = text.filter { $0.isASCII && $0.isNumber }
            if digits.isEmpty { value.wrappedValue = nil } else if let number = UInt64(digits) { value.wrappedValue = number }
        })
    }

    private func save() {
        guard let id = draft.userID else { return }
        if store.reload(), store.set(draft.applied(to: store.overrides[id]), for: id) { dismiss() } else { error = store.lastError }
    }
}
