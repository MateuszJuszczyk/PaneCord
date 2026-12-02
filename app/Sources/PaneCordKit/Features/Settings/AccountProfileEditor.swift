import AppKit
import SwiftUI

struct AccountProfileEditor: View {
    let scope: AccountProfileScope
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var profile: AccountProfileDetails?
    @State private var draft: AccountProfileDraft?
    @State private var error: String?
    @State private var loadAttempt = 0
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(LocalizedString.string("settings.accountPersonalization.title"))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let profile, let draft, let user = model.currentUser, model.accountProfileScope == scope {
                HStack(alignment: .top, spacing: 24) {
                    editor(profile, draft: draft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(isSaving)
                    preview(user, profile: profile, draft: draft)
                        .frame(width: 218)
                }
            } else if error == nil {
                ProgressView(LocalizedString.string("profile.loading"))
                    .frame(maxWidth: .infinity, minHeight: 116)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button(LocalizedString.string("settings.accountPersonalization.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                if profile == nil && error != nil {
                    Button(LocalizedString.string("settings.accountPersonalization.retry")) { loadAttempt += 1 }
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
        .padding(24)
        .frame(width: 570)
        .interactiveDismissDisabled(isSaving)
        .task(id: loadAttempt) { await load() }
    }

    private func editor(_ profile: AccountProfileDetails, draft: AccountProfileDraft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedString.string("settings.accountPersonalization.pronouns")).font(.headline)
                TextField(LocalizedString.string("settings.accountPersonalization.pronouns"),
                          text: text(\.pronouns, limit: AccountProfileDraft.pronounsLimit))
                    .labelsHidden()
                counter(draft.pronouns, limit: AccountProfileDraft.pronounsLimit)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedString.string("settings.accountPersonalization.bio")).font(.headline)
                TextField(LocalizedString.string("settings.accountPersonalization.bio"),
                          text: text(\.bio, limit: AccountProfileDraft.bioLimit, multiline: true), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(4...6)
                counter(draft.bio, limit: AccountProfileDraft.bioLimit)
            }
            if profile.canEditAccentColor {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ColorPicker(LocalizedString.string("settings.accountPersonalization.accent"),
                                    selection: color, supportsOpacity: false)
                        if draft.accentColor != nil {
                            Button(LocalizedString.string("settings.accountPersonalization.useDefault")) {
                                self.draft?.accentColor = nil
                            }
                        }
                    }
                    if profile.bannerURL != nil {
                        Text(LocalizedString.string("settings.accountPersonalization.accentHelp"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func preview(_ user: User, profile: AccountProfileDetails, draft: AccountProfileDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("settings.accountPersonalization.preview")).font(.headline)
            VStack(alignment: .leading, spacing: 0) {
                RemoteImage(request: profile.bannerURL.map { MediaRequest(url: $0, maxPixel: 512, animated: false) },
                            placeholder: draft.accentColor.map { Color(rgb: $0) } ?? Color.secondary.opacity(0.16))
                    .frame(height: 58)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    AvatarView(user: user, size: 44).accessibilityHidden(true)
                    Text(user.displayName).font(.headline)
                    Text("@\(user.username)").font(.callout).foregroundStyle(.secondary)
                    if !draft.pronouns.isEmpty {
                        Text(draft.pronouns).font(.callout).foregroundStyle(.secondary)
                    }
                    if !draft.bio.isEmpty {
                        ViewThatFits(in: .vertical) {
                            Text(draft.bio).font(.callout).fixedSize(horizontal: false, vertical: true)
                            ScrollView { Text(draft.bio).font(.callout).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                        .frame(maxHeight: 112, alignment: .topLeading)
                        .padding(.top, 4)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    private var patch: AccountProfilePatch? {
        guard let profile else { return nil }
        return draft?.changes(from: profile)
    }

    private func text(_ keyPath: WritableKeyPath<AccountProfileDraft, String>, limit: Int,
                      multiline: Bool = false) -> Binding<String> {
        Binding(get: { draft?[keyPath: keyPath] ?? "" }, set: { value in
            draft?[keyPath: keyPath] = AccountProfileDraft.boundedText(value, limit: limit, multiline: multiline)
        })
    }

    private func counter(_ value: String, limit: Int) -> some View {
        Text(LocalizedString.string("settings.accountPersonalization.counter", value.unicodeScalars.count, limit))
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var color: Binding<Color> {
        Binding(get: { draft?.accentColor.map { Color(rgb: $0) } ?? .gray }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ component: CGFloat) -> UInt32 { UInt32((min(1, max(0, component)) * 255).rounded()) }
            draft?.accentColor = (byte(rgb.redComponent) << 16) | (byte(rgb.greenComponent) << 8) | byte(rgb.blueComponent)
        })
    }

    private func load() async {
        error = nil
        do {
            let loaded = try await model.accountProfile(scope: scope)
            profile = loaded
            draft = AccountProfileDraft(loaded)
        } catch {
            guard !Task.isCancelled, model.accountProfileScope == scope else { return }
            self.error = ServiceErrorMessage.text(error, fallback: LocalizedString.string("settings.accountPersonalization.loadError"))
        }
    }

    private func save() async {
        guard !isSaving, let patch else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            _ = try await model.accountProfile(scope: scope, patch: patch)
            dismiss()
        } catch {
            guard !Task.isCancelled, model.accountProfileScope == scope else { return }
            self.error = ServiceErrorMessage.text(error, fallback: LocalizedString.string("settings.accountPersonalization.saveError"))
        }
    }
}
