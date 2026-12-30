import SwiftUI

/// The server tag drawn after a name: badge and up to four characters. Selecting it opens a
/// popout describing the server that issued it.
struct GuildTagChip: View {
    var tag: GuildTag
    /// False where the chip sits inside another control's label and must not take the click.
    var interactive = true
    /// For hosts without the model in their environment, such as hosted message rows.
    var source: AppModel? = nil
    @Environment(AppModel.self) private var environmentModel: AppModel?
    private var model: AppModel? { source ?? environmentModel }
    @State private var isPresented = false

    var body: some View {
        let chip = HStack(spacing: 2) {
            if let badge = tag.badgeURL { MediaImage(url: badge, size: 12, initials: "") }
            Text(tag.tag).font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 4)
        .frame(height: 14)
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 4))
        .fixedSize()
        if interactive, model != nil {
            chip
                .contentShape(.rect)
                .onTapGesture { isPresented = true }
                .handPointer()
                .help(LocalizedString.string("profile.tag.help"))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LocalizedString.string("profile.tag.accessibility", tag.tag))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { isPresented = true }
                .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                    if let model { GuildTagPopout(tag: tag).environment(model) }
                }
        } else {
            chip
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LocalizedString.string("profile.tag.accessibility", tag.tag))
        }
    }
}

/// Server details for a tag, read on demand. The height is reserved so the popover does not
/// grow after the request finishes.
struct GuildTagPopout: View {
    var tag: GuildTag
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var profile: GuildProfile?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile?.name ?? LocalizedString.string("profile.tag.server"))
                        .font(.headline).lineLimit(1)
                        .redacted(reason: loading && profile == nil ? .placeholder : [])
                    GuildTagChip(tag: tag, interactive: false)
                }
                Spacer(minLength: 0)
            }
            Group {
                if let profile {
                    details(profile)
                } else if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    Text(model.guildProfileError ?? LocalizedString.string("guildProfile.empty"))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .transition(.opacity)
        }
        .padding(14)
        .frame(width: 280)
        .task(id: tag.guildID) {
            profile = model.guildProfile(tag.guildID)
            let loaded = await model.loadGuildProfile(tag.guildID)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .paneStandard) {
                profile = loaded
                loading = false
            }
        }
    }

    private var icon: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(profile?.brandColor.map { Color(rgb: $0) } ?? Color.secondary.opacity(0.25))
            .frame(width: 44, height: 44)
            .overlay {
                if let url = profile.flatMap({ profile in
                    profile.iconHash.flatMap { URL(string: "https://cdn.discordapp.com/icons/\(profile.id)/\($0).webp?size=128") }
                }) {
                    MediaImage(url: url, size: 44, initials: "")
                        .clipShape(.rect(cornerRadius: 10))
                } else if let name = profile?.name {
                    Text(name.prefix(2).uppercased()).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder private func details(_ profile: GuildProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch (profile.onlineCount, profile.memberCount) {
            case let (online?, total?):
                Text(LocalizedString.string("guildProfile.counts", online, total)).font(.caption).foregroundStyle(.secondary)
            case let (nil, total?):
                Text(LocalizedString.string("guildProfile.memberCount", total)).font(.caption).foregroundStyle(.secondary)
            case let (online?, nil):
                Text(LocalizedString.string("guildProfile.onlineCount", online)).font(.caption).foregroundStyle(.secondary)
            case (nil, nil):
                EmptyView()
            }
            if let description = profile.description, !description.isEmpty {
                Text(description).font(.callout).textSelection(.enabled).lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !profile.traits.isEmpty {
                WrapLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(profile.traits.prefix(5)) { trait in
                        HStack(spacing: 3) {
                            if let emoji = trait.emojiName { Text(emoji).font(.system(size: 10)) }
                            Text(trait.label).font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(.quaternary))
                    }
                }
            }
        }
    }
}
