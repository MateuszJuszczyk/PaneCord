import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Validates a picked sound file and turns it into the base64 data URI the core expects.
/// A rejected file never reaches the service.
enum SoundboardUpload {
    /// Discord's cap for one guild sound file.
    static let maxBytes = 512 * 1024

    enum Failure: Error, Equatable {
        case unsupportedType
        case tooLarge
        case unreadable

        var message: String {
            switch self {
            case .unsupportedType: "Pick an MP3 or OGG file."
            case .tooLarge: "That sound is larger than 512 KB."
            case .unreadable: "Couldn't read that file."
            }
        }
    }

    /// The MIME type for a supported file extension, or nil.
    static func mimeType(_ pathExtension: String) -> String? {
        switch pathExtension.lowercased() {
        case "mp3": "audio/mpeg"
        case "ogg": "audio/ogg"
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
}

/// Guild soundboard management: upload, rename, re-emoji, re-volume and delete the server's
/// sounds. Discord's default sounds are not editable, so the list holds only the guild's own.
struct SoundboardManagementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var uploading = false
    @State private var editing: Snowflake?
    @State private var editName = ""
    @State private var editVolume = 1.0
    @State private var editEmoji = ""
    @State private var confirming: SoundboardSound?
    @State private var picker: NSOpenPanel?
    /// A rejection this view made before any call, shown ahead of the model's last failure.
    @State private var localError: String?

    private var sounds: [SoundboardSound] { model.soundboardSoundsByGuild[guild] ?? [] }
    private var error: String? { localError ?? model.soundboardError }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Soundboard").font(.headline)
                Spacer()
                Button(uploading ? "Uploading…" : "Upload Sound", systemImage: "plus") { chooseFile() }
                    .controlSize(.small)
                    .disabled(loading || uploading || busy != nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading sounds…").frame(maxWidth: .infinity, alignment: .center)
            } else if sounds.isEmpty {
                Text(error ?? "This server has no sounds yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sounds) { sound in
                            row(sound)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error, !sounds.isEmpty {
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
            confirming.map { "Delete \($0.name)?" } ?? "Delete sound?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let sound = confirming {
                Button("Delete", role: .destructive) { delete(sound) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text("The sound leaves the picker for everyone. This cannot be undone.")
        }
    }

    private func row(_ sound: SoundboardSound) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                glyph(sound)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sound.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Text("\(Int((sound.volume * 100).rounded()))% volume")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if editing != sound.id {
                    Menu {
                        Button("Edit…", systemImage: "pencil") { beginEdit(sound) }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { confirming = sound }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(busy != nil || uploading)
                    .help("Sound actions")
                }
            }
            if editing == sound.id {
                editor(sound)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editor(_ sound: SoundboardSound) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Sound name", text: $editName).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Text("Volume").font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $editVolume, in: SoundboardSound.Limits.volumeRange)
                Text("\(Int((editVolume * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            TextField("Emoji", text: $editEmoji).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Button("Save") { commitEdit(sound) }.controlSize(.small)
                Button("Cancel") { editing = nil }.controlSize(.small)
            }
        }
        .padding(.leading, 40)
    }

    private func glyph(_ sound: SoundboardSound) -> some View {
        Group {
            if let emoji = sound.emojiName {
                Text(emoji).font(.system(size: 16))
            } else {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
    }

    private func load() async {
        loading = true
        localError = nil
        await model.loadSoundboard(guild: guild)
        loading = false
    }

    private func chooseFile() {
        guard !uploading else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.mp3, UTType(filenameExtension: "ogg")].compactMap { $0 }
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
        localError = nil
        Task {
            do {
                let sound = try SoundboardUpload.dataURI(for: url)
                await model.createSoundboardSound(guild, name: name, sound: sound, volume: nil, emojiName: nil)
            } catch let failure as SoundboardUpload.Failure {
                if !Task.isCancelled { localError = failure.message }
            } catch {
                if !Task.isCancelled { localError = ServiceErrorMessage.text(error) }
            }
            uploading = false
        }
    }

    private func beginEdit(_ sound: SoundboardSound) {
        editing = sound.id
        editName = sound.name
        editVolume = sound.volume
        editEmoji = sound.emojiName ?? ""
        localError = nil
    }

    private func commitEdit(_ sound: SoundboardSound) {
        let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        let emoji = editEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        if let failure = SoundboardSound.validationFailure(name: name) {
            localError = failure.message
            return
        }
        editing = nil
        localError = nil
        let emojiName = emoji.isEmpty ? nil : emoji
        guard name != sound.name || editVolume != sound.volume || emojiName != sound.emojiName else { return }
        busy = sound.id
        Task {
            await model.modifySoundboardSound(guild, sound: sound.id, name: name,
                                              volume: editVolume, emojiName: emojiName)
            busy = nil
        }
    }

    private func delete(_ sound: SoundboardSound) {
        confirming = nil
        busy = sound.id
        localError = nil
        Task {
            await model.deleteSoundboardSound(guild, sound: sound.id)
            busy = nil
        }
    }
}
