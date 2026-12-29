import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The field rules Discord enforces on a guild sticker, checked before any call.
enum StickerDraft {
    static let nameLength = 2...30
    static let maxTagsLength = 200

    enum Failure: Error, Equatable {
        case nameTooShort
        case nameTooLong
        case tagsEmpty
        case tagsTooLong

        var message: String {
            switch self {
            case .nameTooShort: LocalizedString.string("members.stickers.nameTooShort")
            case .nameTooLong: LocalizedString.string("members.stickers.nameTooLong")
            case .tagsEmpty: LocalizedString.string("members.stickers.tagsEmpty")
            case .tagsTooLong: LocalizedString.string("members.stickers.tagsTooLong")
            }
        }
    }

    static func validate(name: String, tags: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = tags.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= nameLength.lowerBound else { throw Failure.nameTooShort }
        guard name.count <= nameLength.upperBound else { throw Failure.nameTooLong }
        guard !tags.isEmpty else { throw Failure.tagsEmpty }
        guard tags.count <= maxTagsLength else { throw Failure.tagsTooLong }
    }
}

/// Validates a picked sticker image and turns it into the base64 data URI the core expects.
/// A rejected file never reaches the service.
enum StickerUpload {
    /// Discord's cap for one guild sticker image.
    static let maxBytes = 512 * 1024

    enum Failure: Error, Equatable {
        case unsupportedType
        case tooLarge
        case unreadable

        var message: String {
            switch self {
            case .unsupportedType: LocalizedString.string("members.stickers.unsupportedType")
            case .tooLarge: LocalizedString.string("members.stickers.tooLarge")
            case .unreadable: LocalizedString.string("members.stickers.unreadable")
            }
        }
    }

    /// The MIME type for a supported file extension, or nil.
    static func mimeType(_ pathExtension: String) -> String? {
        switch pathExtension.lowercased() {
        case "png": "image/png"
        case "apng": "image/apng"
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

    /// Validates the name, the tags and the picked file, then uploads it.
    static func upload(_ url: URL, guild: Snowflake, name: String, description: String, tags: String,
                       service: any DiscordClientService) async throws -> Sticker {
        try StickerDraft.validate(name: name, tags: tags)
        let image = try dataURI(for: url)
        return try await service.createGuildSticker(guild: guild, name: name, description: description,
                                                    tags: tags, image: image)
    }
}

/// Guild sticker management: upload, rename, re-tag and delete the server's stickers.
struct StickerManagementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var stickers: [Sticker] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var uploading = false
    @State private var editing: Snowflake?
    @State private var editName = ""
    @State private var editDescription = ""
    @State private var editTags = ""
    @State private var confirming: Sticker?
    @State private var picker: NSOpenPanel?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.stickers.title")).font(.headline)
                Spacer()
                Button(uploading
                       ? LocalizedString.string("members.stickers.uploading")
                       : LocalizedString.string("members.stickers.upload"), systemImage: "plus") { chooseFile() }
                    .controlSize(.small)
                    .disabled(loading || uploading || busy != nil)
                Button(LocalizedString.string("members.stickers.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.stickers.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(error ?? LocalizedString.string("members.stickers.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button(LocalizedString.string("members.stickers.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(stickers, id: \.id) { sticker in
                            row(sticker)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("members.stickers.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { LocalizedString.string("members.stickers.deleteTitle", $0.name) }
                ?? LocalizedString.string("members.stickers.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let sticker = confirming {
                Button(LocalizedString.string("members.stickers.delete"), role: .destructive) { delete(sticker) }
            }
            Button(LocalizedString.string("members.stickers.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("members.stickers.deleteDetail"))
        }
    }

    private var showsList: Bool { !stickers.isEmpty }

    private func row(_ sticker: Sticker) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                thumbnail(sticker)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sticker.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if !sticker.description.isEmpty {
                        Text(sticker.description)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !sticker.tags.isEmpty {
                        Text(sticker.tags)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if editing != sticker.id {
                    Menu {
                        Button(LocalizedString.string("members.stickers.edit"), systemImage: "pencil") { beginEdit(sticker) }
                        Divider()
                        Button(LocalizedString.string("members.stickers.delete"), systemImage: "trash", role: .destructive) { confirming = sticker }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(busy != nil || uploading)
                    .help(LocalizedString.string("members.stickers.actions"))
                }
            }
            if editing == sticker.id {
                editor(sticker)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editor(_ sticker: Sticker) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(LocalizedString.string("members.stickers.nameField"), text: $editName).textFieldStyle(.roundedBorder)
            TextField(LocalizedString.string("members.stickers.descriptionField"), text: $editDescription).textFieldStyle(.roundedBorder)
            TextField(LocalizedString.string("members.stickers.tagsField"), text: $editTags).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Button(LocalizedString.string("members.stickers.save")) { commitEdit(sticker) }.controlSize(.small)
                Button(LocalizedString.string("members.stickers.cancel")) { editing = nil }.controlSize(.small)
            }
        }
        .padding(.leading, 40)
    }

    private func thumbnail(_ sticker: Sticker) -> some View {
        Group {
            if let url = sticker.url {
                RemoteImage(request: MediaRequest(url: url, maxPixel: 72, animated: sticker.format != .png),
                            fill: false, placeholder: .clear)
            } else {
                Image(systemName: "seal").font(.system(size: 16, weight: .light)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
    }

    private func load() async {
        loading = true
        error = nil
        do {
            stickers = try await model.service.guildStickers(guild: guild)
        } catch {
            if Task.isCancelled { return }
            stickers = []
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }

    private func chooseFile() {
        guard !uploading else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .gif]
        panel.prompt = LocalizedString.string("members.stickers.panelPrompt")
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
                let sticker = try await StickerUpload.upload(url, guild: guild, name: name, description: "",
                                                             tags: name.lowercased(), service: model.service)
                stickers.append(sticker)
            } catch let failure as StickerDraft.Failure {
                if !Task.isCancelled { self.error = failure.message }
            } catch let failure as StickerUpload.Failure {
                if !Task.isCancelled { self.error = failure.message }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            uploading = false
        }
    }

    private func beginEdit(_ sticker: Sticker) {
        editing = sticker.id
        editName = sticker.name
        editDescription = sticker.description
        editTags = sticker.tags
        error = nil
    }

    private func commitEdit(_ sticker: Sticker) {
        let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = editDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = editTags.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try StickerDraft.validate(name: name, tags: tags)
        } catch let failure as StickerDraft.Failure {
            error = failure.message
            return
        } catch {
            self.error = ServiceErrorMessage.text(error)
            return
        }
        editing = nil
        guard name != sticker.name || description != sticker.description || tags != sticker.tags else { return }
        busy = sticker.id
        error = nil
        Task {
            do {
                let updated = try await model.service.modifyGuildSticker(guild: guild, sticker: sticker.id,
                                                                        name: name, description: description, tags: tags)
                replace(updated)
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func delete(_ sticker: Sticker) {
        confirming = nil
        busy = sticker.id
        error = nil
        Task {
            do {
                try await model.service.deleteGuildSticker(guild: guild, sticker: sticker.id)
                stickers.removeAll { $0.id == sticker.id }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func replace(_ sticker: Sticker) {
        if let index = stickers.firstIndex(where: { $0.id == sticker.id }) {
            stickers[index] = sticker
        } else {
            stickers.append(sticker)
        }
    }
}
