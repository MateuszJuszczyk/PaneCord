import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Validates a picked image and turns it into the base64 data URI the core expects.
/// A rejected file never reaches the service.
enum EmojiUpload {
    /// Discord's cap for one guild emoji image.
    static let maxBytes = 256 * 1024

    enum Failure: Error, Equatable {
        case unsupportedType
        case tooLarge
        case unreadable

        var message: String {
            switch self {
            case .unsupportedType: "Pick a PNG, JPEG or GIF image."
            case .tooLarge: "That image is larger than 256 KB."
            case .unreadable: "Couldn't read that file."
            }
        }
    }

    /// The MIME type for a supported file extension, or nil.
    static func mimeType(_ pathExtension: String) -> String? {
        switch pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        default: nil
        }
    }

    static func dataURI(bytes: Data, pathExtension: String) throws -> String {
        guard let mime = mimeType(pathExtension) else { throw Failure.unsupportedType }
        guard bytes.count <= maxBytes else { throw Failure.tooLarge }
        return "data:\(mime);base64,\(bytes.base64EncodedString())"
    }

    /// Checks the type and size before reading, so an oversized file is never loaded.
    static func dataURI(for url: URL) throws -> String {
        guard mimeType(url.pathExtension) != nil else { throw Failure.unsupportedType }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.unreadable }
        guard size <= maxBytes else { throw Failure.tooLarge }
        guard let bytes = try? Data(contentsOf: url) else { throw Failure.unreadable }
        return try dataURI(bytes: bytes, pathExtension: url.pathExtension)
    }

    /// Validates the picked file, then uploads it.
    static func upload(_ url: URL, guild: Snowflake, name: String,
                       service: any DiscordClientService) async throws -> CustomEmoji {
        let image = try dataURI(for: url)
        return try await service.createGuildEmoji(guild: guild, name: name, image: image, roles: nil)
    }
}

/// Guild emoji management: upload, rename and delete the server's custom emoji.
/// The list is the one the picker shows, so an unavailable emoji stays visible and is
/// marked instead of hidden.
struct EmojiManagementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var emojis: [CustomEmoji] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var uploading = false
    @State private var renaming: Snowflake?
    @State private var renameText = ""
    @State private var confirming: CustomEmoji?
    @State private var picker: NSOpenPanel?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Emoji").font(.headline)
                Spacer()
                Button(uploading ? "Uploading…" : "Upload Emoji", systemImage: "plus") { chooseFile() }
                    .controlSize(.small)
                    .disabled(loading || uploading || busy != nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading emoji…").frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(error ?? "This server has no custom emoji yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(emojis, id: \.id) { emoji in
                            row(emoji)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { "Delete :\($0.name):?" } ?? "Delete emoji?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let emoji = confirming {
                Button("Delete", role: .destructive) { delete(emoji) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text("Messages that already use it keep the image. This cannot be undone.")
        }
    }

    private var showsList: Bool { !emojis.isEmpty }

    private func row(_ emoji: CustomEmoji) -> some View {
        HStack(spacing: 8) {
            thumbnail(emoji)
            if renaming == emoji.id {
                TextField("Emoji name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { commitRename(emoji) }
                Button("Save") { commitRename(emoji) }.controlSize(.small)
                Button("Cancel") { renaming = nil }.controlSize(.small)
            } else {
                Text(":\(emoji.name):")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if emoji.animated { badge("Animated") }
                if !emoji.available { badge("Unavailable") }
                Text(String(emoji.id))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if renaming != emoji.id {
                Menu {
                    Button("Rename…", systemImage: "pencil") { beginRename(emoji) }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirming = emoji }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(busy != nil || uploading)
                .help("Emoji actions")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func thumbnail(_ emoji: CustomEmoji) -> some View {
        let store = EmojiStore.shared
        _ = store.revision
        return Image(nsImage: store.image(emoji, points: 18))
            .resizable()
            .interpolation(.high)
            .frame(width: 18, height: 18)
            .opacity(emoji.available ? 1 : 0.35)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    private func load() async {
        loading = true
        error = nil
        do {
            emojis = try await model.service.guildEmojis(guild: guild)
        } catch {
            if Task.isCancelled { return }
            emojis = []
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }

    private func chooseFile() {
        guard !uploading else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.prompt = "Upload"
        picker = panel
        panel.begin { response in
            Task { @MainActor in
                picker = nil
                guard response == .OK, let url = panel.url else { return }
                upload(url)
            }
        }
    }

    private func upload(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        uploading = true
        error = nil
        Task {
            do {
                let emoji = try await EmojiUpload.upload(url, guild: guild, name: name, service: model.service)
                emojis.append(emoji)
            } catch let failure as EmojiUpload.Failure {
                if !Task.isCancelled { self.error = failure.message }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            uploading = false
        }
    }

    private func beginRename(_ emoji: CustomEmoji) {
        renaming = emoji.id
        renameText = emoji.name
        error = nil
    }

    private func commitRename(_ emoji: CustomEmoji) {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != emoji.name else { return }
        busy = emoji.id
        error = nil
        Task {
            do {
                let updated = try await model.service.modifyGuildEmoji(guild: guild, emoji: emoji.id, name: name, roles: nil)
                replace(updated)
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func delete(_ emoji: CustomEmoji) {
        confirming = nil
        busy = emoji.id
        error = nil
        Task {
            do {
                try await model.service.deleteGuildEmoji(guild: guild, emoji: emoji.id)
                emojis.removeAll { $0.id == emoji.id }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func replace(_ emoji: CustomEmoji) {
        if let index = emojis.firstIndex(where: { $0.id == emoji.id }) {
            emojis[index] = emoji
        } else {
            emojis.append(emoji)
        }
    }
}
