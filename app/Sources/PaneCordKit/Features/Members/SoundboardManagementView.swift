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
            case .unsupportedType: LocalizedString.string("members.soundboard.unsupportedType")
            case .tooLarge: LocalizedString.string("members.soundboard.tooLarge")
            case .unreadable: LocalizedString.string("members.soundboard.unreadable")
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
    @State private var preview = SoundboardPreviewPlayer()

    private var sounds: [SoundboardSound] { model.soundboardSoundsByGuild[guild] ?? [] }
    private var error: String? { localError ?? model.soundboardError }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.soundboard.title")).font(.headline)
                Spacer()
                Button(uploading
                       ? LocalizedString.string("members.soundboard.uploading")
                       : LocalizedString.string("members.soundboard.upload"), systemImage: "plus") { chooseFile() }
                    .controlSize(.small)
                    .disabled(loading || uploading || busy != nil)
                Button(LocalizedString.string("members.soundboard.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.soundboard.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if sounds.isEmpty {
                Text(error ?? LocalizedString.string("members.soundboard.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button(LocalizedString.string("members.soundboard.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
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
                    Button(LocalizedString.string("members.soundboard.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .onChange(of: model.voice.outputBlocked) { _, blocked in if blocked { preview.stop() } }
        .onChange(of: model.voice.channel) { preview.stop() }
        .onDisappear { preview.stop() }
        .confirmationDialog(
            confirming.map { LocalizedString.string("members.soundboard.deleteTitle", $0.name) }
                ?? LocalizedString.string("members.soundboard.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let sound = confirming {
                Button(LocalizedString.string("members.soundboard.delete"), role: .destructive) { delete(sound) }
            }
            Button(LocalizedString.string("members.soundboard.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("members.soundboard.deleteDetail"))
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
                    Text(LocalizedString.string("members.soundboard.volumeSummary",
                                                Int((sound.volume * 100).rounded())))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if preview.phase(of: sound.id) == .failed {
                        Text(LocalizedString.string("members.soundboard.previewFailed"))
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
                previewButton(sound)
                if editing != sound.id {
                    Menu {
                        Button(LocalizedString.string("members.soundboard.edit"), systemImage: "pencil") { beginEdit(sound) }
                        Divider()
                        Button(LocalizedString.string("members.soundboard.delete"), systemImage: "trash", role: .destructive) { confirming = sound }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(busy != nil || uploading)
                    .help(LocalizedString.string("members.soundboard.actions"))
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

    private func previewButton(_ sound: SoundboardSound) -> some View {
        let phase = preview.phase(of: sound.id)
        let muted = model.voice.outputBlocked
        let label = muted ? LocalizedString.string("members.soundboard.previewMuted")
            : phase == .loading || phase == .playing ? LocalizedString.string("members.soundboard.stopPreview")
            : LocalizedString.string("members.soundboard.preview", sound.name)
        return Button {
            preview.toggle(sound, muted: muted)
        } label: {
            Group {
                if phase == .loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: phase == .playing ? "stop.fill" : "play.fill")
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(muted)
        .help(label)
        .accessibilityLabel(label)
    }

    private func editor(_ sound: SoundboardSound) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(LocalizedString.string("members.soundboard.nameField"), text: $editName).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Text(LocalizedString.string("members.soundboard.volumeField"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $editVolume, in: SoundboardSound.Limits.volumeRange)
                Text(LocalizedString.string("members.soundboard.volumeValue", Int((editVolume * 100).rounded())))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            TextField(LocalizedString.string("members.soundboard.emojiField"), text: $editEmoji).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Button(LocalizedString.string("members.soundboard.save")) { commitEdit(sound) }.controlSize(.small)
                Button(LocalizedString.string("members.soundboard.cancel")) { editing = nil }.controlSize(.small)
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
        panel.prompt = LocalizedString.string("members.soundboard.panelPrompt")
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
        if preview.soundID == sound.id { preview.stop() }
        busy = sound.id
        localError = nil
        Task {
            await model.deleteSoundboardSound(guild, sound: sound.id)
            busy = nil
        }
    }
}
