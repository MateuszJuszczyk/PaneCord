import SwiftUI
import UniformTypeIdentifiers

/// The fields of the server profile editor, kept apart from the view so the patch rules can be tested.
struct ServerProfileDraft: Equatable {
    static let nickLimit = 32
    static let bioLimit = 190
    static let pronounsLimit = 40

    var nick: String
    var bio: String
    var pronouns: String
    /// A data URI to upload, or `.clear` to fall back to the global image.
    var avatar: ServerProfileChange?
    var banner: ServerProfileChange?

    init(_ profile: ServerProfile) {
        nick = profile.nick; bio = profile.bio; pronouns = profile.pronouns
    }

    var isValid: Bool {
        nick.count <= Self.nickLimit && bio.count <= Self.bioLimit && pronouns.count <= Self.pronounsLimit
    }

    /// Only what differs from what the service stored is written.
    func patch(from saved: ServerProfile, canChangeNickname: Bool) -> ServerProfilePatch {
        var patch = ServerProfilePatch(avatar: avatar, banner: banner)
        let nick = nick.trimmingCharacters(in: .whitespacesAndNewlines)
        if canChangeNickname, nick != saved.nick { patch.nick = nick.isEmpty ? .clear : .set(nick) }
        if bio != saved.bio { patch.bio = bio }
        if pronouns != saved.pronouns { patch.pronouns = pronouns }
        return patch
    }
}

/// The account's own profile in one server: nickname, avatar, banner, pronouns and bio.
struct ServerProfileEditor: View {
    let guild: Snowflake
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saved: ServerProfile?
    @State private var draft: ServerProfileDraft?
    @State private var error: String?
    @State private var isSaving = false
    @State private var attempt = 0
    @State private var picking: ImageSlot?

    private enum ImageSlot { case avatar, banner }

    private var canChangeNickname: Bool { model.can(.changeNickname, in: guild) }

    private var patch: ServerProfilePatch? {
        guard let saved, let draft, draft.isValid else { return nil }
        let patch = draft.patch(from: saved, canChangeNickname: canChangeNickname)
        return patch.isEmpty ? nil : patch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedString.string("serverProfile.title", model.guild(guild)?.name ?? ""))
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Group {
                if draft != nil {
                    fields.disabled(isSaving).transition(.opacity)
                } else if error == nil {
                    ProgressView(LocalizedString.string("profile.loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
            if let error {
                Text(error).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button(LocalizedString.string("members.list.cancel")) { model.menuRequest = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                if saved == nil, error != nil {
                    Button(LocalizedString.string("profile.retry")) { attempt += 1 }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(LocalizedString.string(isSaving ? "settings.common.saving" : "settings.common.save")) {
                        Task { await save() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || patch == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(isSaving)
        .task(id: attempt) { await load() }
        .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                      allowedContentTypes: [.png, .jpeg, .gif, .webP]) { result in
            let slot = picking
            picking = nil
            guard let slot, case .success(let url) = result else { return }
            do {
                let uri = try AvatarUpload.dataURI(for: url)
                if slot == .avatar { draft?.avatar = .set(uri) } else { draft?.banner = .set(uri) }
                error = nil
            } catch let failure as AvatarUpload.Failure {
                error = failure.message
            } catch {
                self.error = ServiceErrorMessage.text(error)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("serverProfile.nickname", count: draft?.nick.count ?? 0, limit: ServerProfileDraft.nickLimit) {
                TextField(model.currentUser?.displayName ?? "", text: binding(\.nick))
                    .disabled(!canChangeNickname)
            }
            if !canChangeNickname {
                Text(LocalizedString.string("serverProfile.nicknameForbidden"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            field("serverProfile.pronouns", count: draft?.pronouns.count ?? 0, limit: ServerProfileDraft.pronounsLimit) {
                TextField("", text: binding(\.pronouns))
            }
            field("serverProfile.bio", count: draft?.bio.count ?? 0, limit: ServerProfileDraft.bioLimit) {
                TextField("", text: binding(\.bio), axis: .vertical).lineLimit(3...5)
            }
            imageRow("serverProfile.avatar", slot: .avatar, hasImage: saved?.avatarURL != nil, change: draft?.avatar)
            imageRow("serverProfile.banner", slot: .banner, hasImage: saved?.bannerURL != nil, change: draft?.banner)
            Text(LocalizedString.string("serverProfile.nitroNote"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ key: String, count: Int, limit: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(LocalizedString.string(key)).font(.headline)
                Spacer()
                Text("\(count)/\(limit)").font(.caption2).monospacedDigit()
                    .foregroundStyle(count > limit ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
                    .contentTransition(.numericText())
            }
            content().textFieldStyle(.roundedBorder).labelsHidden()
                .accessibilityLabel(LocalizedString.string(key))
        }
    }

    private func imageRow(_ key: String, slot: ImageSlot, hasImage: Bool, change: ServerProfileChange?) -> some View {
        HStack {
            Text(LocalizedString.string(key)).font(.headline)
            Spacer()
            switch change {
            case .set: Text(LocalizedString.string("serverProfile.imageChosen")).font(.caption).foregroundStyle(.secondary)
            case .clear: Text(LocalizedString.string("serverProfile.imageRemoving")).font(.caption).foregroundStyle(.secondary)
            case nil:
                if !hasImage { Text(LocalizedString.string("serverProfile.imageGlobal")).font(.caption).foregroundStyle(.secondary) }
            }
            Button(LocalizedString.string("serverProfile.choose")) { picking = slot }
            if change != nil {
                Button(LocalizedString.string("serverProfile.undo")) { set(slot, nil) }
            } else if hasImage {
                Button(LocalizedString.string("serverProfile.remove")) { set(slot, .clear) }
            }
        }
        .controlSize(.small)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: change != nil)
    }

    private func set(_ slot: ImageSlot, _ change: ServerProfileChange?) {
        if slot == .avatar { draft?.avatar = change } else { draft?.banner = change }
    }

    private func binding(_ path: WritableKeyPath<ServerProfileDraft, String>) -> Binding<String> {
        Binding(get: { draft?[keyPath: path] ?? "" }, set: { draft?[keyPath: path] = $0 })
    }

    private func load() async {
        error = nil
        do {
            let profile = try await model.loadServerProfile(guild)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                saved = profile
                draft = ServerProfileDraft(profile)
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = ServiceErrorMessage.text(error)
        }
    }

    private func save() async {
        guard let patch else { return }
        isSaving = true
        error = nil
        do {
            _ = try await model.saveServerProfile(guild, patch: patch)
            isSaving = false
            model.menuRequest = nil
        } catch {
            isSaving = false
            self.error = ServiceErrorMessage.text(error)
        }
    }
}
