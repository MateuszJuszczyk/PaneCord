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
    @ObservationIgnored private var cache: [Snowflake: EmojiPickerContents] = [:]
    @ObservationIgnored private var order: [Snowflake] = []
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

    func load(guild: Snowflake?, service: any DiscordClientService) {
        guard let guild else {
            task?.cancel()
            task = nil
            self.guild = nil
            contents = EmojiPickerContents()
            isLoading = false
            error = nil
            return
        }
        // A failed load leaves the contents empty, so the next call retries instead of
        // treating the guild as already loaded.
        if self.guild == guild, isLoading || !isEmpty { return }
        task?.cancel()
        self.guild = guild
        error = nil
        if let hit = cache[guild] {
            contents = hit
            isLoading = false
            return
        }
        contents = EmojiPickerContents()
        isLoading = true
        task = Task { [weak self, fetch] in
            do {
                let loaded = try await fetch(guild, service)
                guard let self, !Task.isCancelled, self.guild == guild else { return }
                self.contents = loaded
                self.isLoading = false
                self.store(guild: guild, contents: loaded)
            } catch {
                guard let self, !Task.isCancelled, self.guild == guild else { return }
                self.isLoading = false
                self.error = "Couldn't load this server's emoji."
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func store(guild: Snowflake, contents: EmojiPickerContents) {
        cache[guild] = contents
        order.removeAll { $0 == guild }
        order.append(guild)
        while order.count > limit {
            cache[order.removeFirst()] = nil
        }
    }
}

/// Emoji and sticker picker for the composer. Emoji insert their `<:name:id>` token at the
/// caret; stickers send immediately, matching Discord.
struct EmojiPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake?
    var onEmoji: (CustomEmoji) -> Void
    var onSticker: (Sticker) -> Void
    /// Keeps the existing draft-only emoji-link conversion reachable from the same button.
    var onConvertLinks: (() -> Void)? = nil
    var canConvertLinks = true
    @State private var picker = EmojiPickerModel()
    @State private var query = ""
    @State private var tab = Tab.emoji
    @State private var sending: Snowflake?

    enum Tab: Hashable { case emoji, stickers }

    private var emojis: [CustomEmoji] { EmojiPickerFilter.emojis(picker.emojis, query: query) }
    private var stickers: [Sticker] { EmojiPickerFilter.stickers(picker.stickers, query: query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Kind", selection: $tab) {
                Text("Emoji").tag(Tab.emoji)
                Text("Stickers").tag(Tab.stickers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
            content
            if let error = picker.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if let onConvertLinks {
                Divider()
                Button("Convert typed custom emoji to image links", action: onConvertLinks)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .disabled(!canConvertLinks)
                    .help("Unavailable with code, spoilers or Markdown links.")
            }
        }
        .padding(12)
        .frame(width: 320, height: 360)
        .task(id: guild) { picker.load(guild: guild, service: model.service) }
        .onDisappear { picker.cancel() }
    }

    @ViewBuilder private var content: some View {
        if guild == nil {
            placeholder("No custom emoji here", "Server emoji and stickers are available in servers.")
        } else if picker.isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading…").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if tab == .emoji {
            if emojis.isEmpty {
                placeholder(query.isEmpty ? "No emoji" : "No matches", query.isEmpty ? "This server has no custom emoji." : "Try another name.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: 4)], spacing: 4) {
                        ForEach(emojis, id: \.id) { emoji in
                            Button { onEmoji(emoji) } label: { EmojiCell(emoji: emoji) }
                                .buttonStyle(.plain)
                                .disabled(!emoji.available)
                                .help(emoji.available ? ":\(emoji.name):" : ":\(emoji.name): is unavailable")
                                .accessibilityLabel(emoji.available ? "Emoji \(emoji.name)" : "Emoji \(emoji.name), unavailable")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } else if stickers.isEmpty {
            placeholder(query.isEmpty ? "No stickers" : "No matches", query.isEmpty ? "This server has no stickers." : "Try another name.")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                    ForEach(stickers) { sticker in
                        Button { send(sticker) } label: { StickerCell(sticker: sticker, sending: sending == sticker.id) }
                            .buttonStyle(.plain)
                            .disabled(sending != nil)
                            .help(sticker.name)
                            .accessibilityLabel("Sticker \(sticker.name)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func placeholder(_ title: String, _ description: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.callout.weight(.semibold))
            Text(description).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func send(_ sticker: Sticker) {
        guard sending == nil else { return }
        sending = sticker.id
        onSticker(sticker)
        sending = nil
        dismiss()
    }
}

private struct EmojiCell: View {
    var emoji: CustomEmoji
    var body: some View {
        let store = EmojiStore.shared
        _ = store.revision
        return Group {
            if emoji.url != nil {
                Image(nsImage: store.image(emoji, points: 22))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
            } else {
                Text(String(emoji.name.prefix(2)))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .opacity(emoji.available ? 1 : 0.35)
        .contentShape(Rectangle())
    }
}

private struct StickerCell: View {
    var sticker: Sticker
    var sending: Bool
    var body: some View {
        Group {
            if let url = sticker.url {
                RemoteImage(request: MediaRequest(url: url, maxPixel: 144, animated: sticker.format != .png),
                            fill: false, placeholder: .clear)
            } else {
                Image(systemName: "seal").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, height: 72)
        .overlay {
            if sending { ProgressView().controlSize(.small) }
        }
        .contentShape(Rectangle())
    }
}
