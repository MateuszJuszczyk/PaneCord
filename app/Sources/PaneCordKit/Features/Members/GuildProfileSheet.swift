import SwiftUI

/// The public card of a guild: its description, brand colour, badges and counts. This is a
/// different resource from the guild settings sheet, which edits the guild rather than
/// describing it.
struct GuildProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var profile: GuildProfile?
    @State private var loading = true
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(LocalizedString.string("guildProfile.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("guildProfile.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("guildProfile.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let profile {
                content(profile)
            } else {
                Text(model.guildProfileError ?? LocalizedString.string("guildProfile.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LocalizedString.string("guildProfile.tryAgain")) { retry += 1 }
                    .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 420)
        .task(id: retry) { await load() }
    }

    @ViewBuilder private func content(_ profile: GuildProfile) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(profile.brandColor.map { Color(rgb: $0) } ?? Color.secondary.opacity(0.3))
                .frame(width: 44, height: 44)
                .overlay {
                    Text(profile.name.prefix(2).uppercased())
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let counts = counts(profile) {
                    Text(counts).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        if !profile.traits.isEmpty {
            HStack(spacing: 6) {
                ForEach(profile.traits) { trait in
                    HStack(spacing: 3) {
                        if let emoji = trait.emojiName { Text(emoji).font(.system(size: 10)) }
                        Text(trait.label).font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.quaternary))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(LocalizedString.string(
                "guildProfile.traitsLabel",
                profile.traits.map(\.label).joined(separator: ", ")))
        }
        if let description = profile.description, !description.isEmpty {
            Text(description)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else {
            Text(LocalizedString.string("guildProfile.noDescription"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        if let brand = profile.brandColor {
            HStack(spacing: 6) {
                Circle().fill(Color(rgb: brand)).frame(width: 10, height: 10)
                Text(LocalizedString.string("guildProfile.brandColor", String(format: "#%06X", brand)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Online and total counts, each shown only when Discord reported it.
    private func counts(_ profile: GuildProfile) -> String? {
        switch (profile.onlineCount, profile.memberCount) {
        case let (online?, total?):
            LocalizedString.string("guildProfile.counts", online, total)
        case let (nil, total?):
            LocalizedString.string("guildProfile.memberCount", total)
        case let (online?, nil):
            LocalizedString.string("guildProfile.onlineCount", online)
        case (nil, nil):
            nil
        }
    }

    private func load() async {
        loading = true
        let loaded = await model.loadGuildProfile(guild)
        if Task.isCancelled { return }
        profile = loaded
        loading = false
    }
}
