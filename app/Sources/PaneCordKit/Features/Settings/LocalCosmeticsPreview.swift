import SwiftUI

/// The edited cosmetics on a small profile card and a member row, before they are saved.
struct LocalCosmeticsPreview: View {
    /// Whose name and picture to show; a stand-in while the ID is unknown.
    var user: User?
    var look: LocalCosmeticsStore.Look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?
    @State private var effect: ProfileEffect?
    @State private var profile: UserProfile?

    static let width: CGFloat = 260

    /// No real account has this ID, so a saved override is not drawn over the edited one.
    private var person: User {
        User(id: .max, username: user?.username ?? "panecord", displayName: user?.displayName ?? "PaneCord",
             avatarHue: user?.avatarHue ?? 0.6, avatarURL: user?.avatarURL)
    }

    // A slot left empty keeps what the account has equipped, unless Settings hides that.
    private func shows(_ kind: CosmeticPreferences.Kind) -> Bool { user.map { CosmeticPreferences.shared.allows(kind, for: $0.id) } ?? false }
    private var nameplate: Nameplate? {
        look.nameplate ?? (shows(.nameplates) ? user?.nameplate : nil).flatMap { $0.isActive() ? $0 : nil }
    }
    private var decoration: AvatarDecoration? {
        look.decoration ?? (shows(.decorations) ? user?.avatarDecoration : nil).flatMap { $0.isActive() ? $0 : nil }
    }
    private var effectSource: LocalCosmeticsStore.Effect? {
        look.effect ?? (shows(.effects) ? profile?.profileEffectSKU.map(LocalCosmeticsStore.Effect.catalog) : nil)
    }
    private var banner: MediaRequest? {
        guard let local = look.banner else { return profile?.bannerURL.map { MediaRequest(url: $0, maxPixel: 600, animated: false) } }
        return MediaRequest(url: local.url, maxPixel: 600, animated: local.isAnimated && !reduceMotion
            && model?.userSettings?.gifAutoPlay != false)
    }

    var body: some View {
        VStack(spacing: 12) {
            card
            HStack(spacing: 10) {
                avatar(LayoutMetrics.sidebarAvatar)
                Text(person.displayName).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: Self.width, height: LayoutMetrics.sidebarRow)
            .background {
                if let nameplate {
                    // Hovered, because that is when a member row plays its animation.
                    NameplateBackdrop(nameplate: nameplate, cornerRadius: LayoutMetrics.rowRadius, isHovered: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LocalizedString.string("localCosmetics.preview"))
        // The banner and effect the account has equipped are only in its profile.
        .task(id: user?.id) {
            profile = nil
            guard let id = user?.id else { return }
            let loaded = await model?.loadProfile(user: id)
            if !Task.isCancelled { profile = loaded }
        }
        .task(id: effectSource) {
            // A SKU typed by hand changes with every digit; wait until it settles.
            if case .catalog = effectSource { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let loaded = await effectSource?.load { await model?.loadProfileEffect($0) }
            if !Task.isCancelled { effect = loaded }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 4) {
            RemoteImage(request: banner, placeholder: profile?.accentColor.map { Color(rgb: $0) } ?? .secondary.opacity(0.15))
                .frame(width: Self.width, height: 84)
                .clipped()
            avatar(64)
                .padding(4)
                .background(Circle().fill(.background))
                .padding(.top, -40)
                .padding(.leading, 12)
            Text(person.displayName).font(.title3.bold()).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { if let nameplate { NameplateBackdrop(nameplate: nameplate) } }
                .padding(.horizontal, 8)
            Text(person.username).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .frame(width: Self.width, height: 290)
        .background { if let effect { ProfileEffectBackdrop(effect: effect) } }
        .background(.background)
        .clipShape(.rect(cornerRadius: 12))
        .hairline(cornerRadius: 12)
    }

    private func avatar(_ size: CGFloat) -> some View {
        AvatarView(user: person, size: size)
            .overlay {
                if let decoration {
                    AvatarDecorationArtwork(decoration: decoration, size: size * AvatarView.decorationScale, animates: true)
                }
            }
    }
}
