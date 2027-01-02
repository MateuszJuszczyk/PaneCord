import AppKit
import SwiftUI

extension CustomEmoji: Identifiable {}

/// Details of one custom emoji: a large preview, its name, kind and ID, and copy actions.
struct EmojiDetailsCard: View {
    var emoji: CustomEmoji
    var animates = true

    var body: some View {
        VStack(spacing: 10) {
            RemoteImage(request: emoji.url.map { MediaRequest(url: $0, maxPixel: 256, animated: emoji.animated && animates) },
                        fill: false, placeholder: .clear)
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(spacing: 2) {
                Text(":\(emoji.name):").font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(LocalizedString.string(emoji.animated ? "emoji.details.animated" : "emoji.details.static"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if !emoji.available {
                    Text(LocalizedString.string("emoji.details.unavailable"))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if let note = emoji.pluginNote {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            DetailsCopyRows(rows: [
                (LocalizedString.string("emoji.details.copyMarkup"), "chevron.left.forwardslash.chevron.right", emoji.token),
                (LocalizedString.string("emoji.details.copyID"), "number", String(emoji.id)),
            ] + (emoji.url.map { [(LocalizedString.string("emoji.details.copyLink"), "link", $0.absoluteString)] } ?? []))
        }
        .padding(14)
        .frame(width: 230)
    }
}

/// Details of one sticker: a large preview, its name, description, tags and format.
struct StickerDetailsCard: View {
    var sticker: Sticker
    var animates = true

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let url = sticker.url {
                    RemoteImage(request: MediaRequest(url: url, maxPixel: 512, animated: sticker.format != .png && animates),
                                fill: false, placeholder: .clear)
                } else {
                    Image(systemName: "seal").font(.system(size: 48, weight: .light)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 144, height: 144)
            .accessibilityHidden(true)
            VStack(spacing: 2) {
                Text(sticker.name).font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                if !sticker.description.isEmpty {
                    Text(sticker.description).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(3).multilineTextAlignment(.center)
                }
                if !sticker.tags.isEmpty {
                    Text(sticker.tags.replacingOccurrences(of: ",", with: ", "))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                }
                Text(Self.formatName(sticker.format)).font(.system(size: 11)).foregroundStyle(.secondary)
                if let note = sticker.pluginNote {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            DetailsCopyRows(rows: [(LocalizedString.string("emoji.details.copyID"), "number", String(sticker.id))]
                + (sticker.format == .lottie ? [] : sticker.url.map { [(LocalizedString.string("emoji.details.copyLink"), "link", $0.absoluteString)] } ?? []))
        }
        .padding(14)
        .frame(width: 240)
    }

    static func formatName(_ format: Sticker.Format) -> String {
        switch format {
        case .png: LocalizedString.string("sticker.details.format.png")
        case .apng: LocalizedString.string("sticker.details.format.apng")
        case .lottie: LocalizedString.string("sticker.details.format.lottie")
        case .gif: LocalizedString.string("sticker.details.format.gif")
        case .unknown: LocalizedString.string("sticker.details.format.unknown")
        }
    }
}

private struct DetailsCopyRows: View {
    var rows: [(title: String, symbol: String, value: String)]
    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.value, forType: .string)
                } label: {
                    Label(row.title, systemImage: row.symbol)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plainHand)
                .padding(.vertical, 3).padding(.horizontal, 6)
            }
        }
    }
}

/// The unique custom emoji a message uses, in order, capped so the menu stays short.
enum MessageEmojiList {
    static let limit = 12
    static func emoji(in message: Message) -> [CustomEmoji] {
        var seen = Set<Snowflake>()
        return Array(message.customEmoji.filter { seen.insert($0.id).inserted }.prefix(limit))
    }
}
