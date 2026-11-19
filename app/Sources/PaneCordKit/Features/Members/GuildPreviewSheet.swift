import SwiftUI

/// A guild's public preview: what a server looks like before joining it. The sheet reads the
/// preview on every open, so a change made elsewhere shows up instead of a stale copy.
struct GuildPreviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.preview.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.preview.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if let preview = model.guildPreviews[guild] {
                content(preview)
            } else if model.guildPreviewLoading == guild {
                ProgressView(LocalizedString.string("members.preview.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if model.guildPreviewUnavailable.contains(guild) {
                Text(LocalizedString.string("members.preview.unavailable"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.discoveryError ?? LocalizedString.string("members.preview.unavailable"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LocalizedString.string("members.preview.tryAgain")) { retry += 1 }
                    .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await model.guildPreview(for: guild) }
    }

    private func content(_ preview: GuildPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(preview)
            if let description = preview.description, !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !preview.notableFeatures.isEmpty {
                featureChips(preview.notableFeatures)
            }
            if !preview.emojis.isEmpty {
                section(LocalizedString.string("members.preview.emojis")) {
                    Text(preview.emojis.map(\.display).joined(separator: "  "))
                        .font(.callout)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !preview.stickers.isEmpty {
                section(LocalizedString.string("members.preview.stickers")) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(preview.stickers, id: \.id) { sticker in
                            stickerRow(sticker)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ preview: GuildPreview) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(preview.initials)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
            VStack(alignment: .leading, spacing: 2) {
                Text(preview.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if !preview.counts.isEmpty {
                    Text(preview.counts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func featureChips(_ features: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(features, id: \.self) { feature in
                Text(feature)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func stickerRow(_ sticker: GuildPreviewSticker) -> some View {
        HStack(spacing: 6) {
            Text(sticker.name)
                .font(.callout)
                .lineLimit(1)
            if let format = sticker.formatName {
                Text(format)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
            }
            if let description = sticker.description, !description.isEmpty {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
