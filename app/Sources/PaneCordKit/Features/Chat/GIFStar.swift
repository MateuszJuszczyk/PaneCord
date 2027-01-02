import SwiftUI

/// What the star on a GIF does at the moment.
struct GIFStar {
    let saved: Bool
    let label: String
    var isDisabled = false
    /// Names what it does in a menu first, as it is not the place the star usually saves to.
    var asks = false
    let action: () -> Void
}

extension GIFStar {
    /// Where it saves. A GIF the Discord account cannot take is saved on this Mac.
    enum Place { case discord, thisMac, discordOrThisMac }

    @MainActor init(_ favorite: FavoriteGIF, place: Place, account: Snowflake, store: AccountGIFFavoriteStore,
                    library: Binding<FavoriteGIFLibrary>, onError: @escaping (String?) -> Void = { _ in }) {
        // Discord may know the GIF by another link to the same file, and removes it only by that one.
        let onDiscord = store.saved(favorite)
        let fallsBack = place == .discordOrThisMac && favorite.fitsThisMac && (store.status == .failed || (favorite.source == nil && onDiscord == nil))
        if place == .thisMac || fallsBack {
            let saved = library.wrappedValue.favorites.contains { $0.id == favorite.id }
            self.init(saved: saved, label: LocalizedString.string(saved ? "chat.favoriteGIF.localRemove" : "chat.favoriteGIF.localStar", favorite.name),
                      asks: fallsBack) {
                guard store.account == account else { return }
                onError(nil)
                if saved { library.wrappedValue.remove(favorite) }
                else if !library.wrappedValue.save(favorite) { onError(LocalizedString.string("chat.favoriteGIF.full")) }
            }
        } else {
            let generation = store.generation, saved = onDiscord != nil
            self.init(saved: saved, label: LocalizedString.string(saved ? "chat.favoriteGIF.discordRemove" : "chat.favoriteGIF.discordStar", favorite.name),
                      isDisabled: store.busy || store.status == .failed) {
                guard store.account == account, store.generation == generation else { return }
                onError(nil)
                Task { await store.set(onDiscord ?? favorite, saved: onDiscord == nil, account: account, generation: generation) }
            }
        }
    }
}

/// The star in the corner of a GIF.
struct GIFStarButton: View {
    let star: GIFStar

    var body: some View {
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
        .buttonStyle(.plainHand)
        .disabled(star.isDisabled)
        .help(star.label)
        .accessibilityLabel(star.label)
    }
}

/// The favorites of the account whose messages are shown.
struct GIFFavorites {
    let account: Snowflake
    let store: AccountGIFFavoriteStore
}

private struct GIFFavoritesKey: EnvironmentKey {
    static var defaultValue: GIFFavorites? { nil }
}

extension EnvironmentValues {
    /// Nil where GIFs cannot be saved.
    var gifFavorites: GIFFavorites? {
        get { self[GIFFavoritesKey.self] }
        set { self[GIFFavoritesKey.self] = newValue }
    }
}

extension View {
    /// Puts a star on a GIF of a message while the pointer is over it. Nothing for other pictures.
    func gifStar(_ favorite: FavoriteGIF?) -> some View { modifier(MessageGIFStar(favorite: favorite)) }
}

private struct MessageGIFStar: ViewModifier {
    let favorite: FavoriteGIF?
    @Environment(\.gifFavorites) private var favorites
    @State private var isHovered = false

    func body(content: Content) -> some View {
        if let favorite, let favorites {
            content
                .overlay(alignment: .topTrailing) {
                    if isHovered { Corner(favorite: favorite, favorites: favorites).padding(6) }
                }
                .onHover { isHovered = $0 }
                .accessibilityActions { MessageGIFFavoriteButton(favorite, account: favorites.account, store: favorites.store) }
        } else {
            content
        }
    }

    private struct Corner: View {
        let favorite: FavoriteGIF
        let favorites: GIFFavorites
        @AppStorage private var library: FavoriteGIFLibrary

        init(favorite: FavoriteGIF, favorites: GIFFavorites) {
            self.favorite = favorite
            self.favorites = favorites
            _library = AppStorage(wrappedValue: FavoriteGIFLibrary(), FavoriteGIFLibrary.storageKey(for: favorites.account))
        }

        var body: some View {
            GIFStarButton(star: GIFStar(favorite, place: .discordOrThisMac, account: favorites.account, store: favorites.store,
                                        library: $library, onError: { if $0 != nil { NSSound.beep() } }))
                // Whether it is saved is not known before the list was read once.
                .task { if favorites.store.status == .idle { await favorites.store.open(account: favorites.account) } }
        }
    }
}
