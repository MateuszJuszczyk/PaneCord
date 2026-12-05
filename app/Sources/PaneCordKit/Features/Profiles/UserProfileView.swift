import AppKit
import SwiftUI

/// Owns its presentation locally so it also works in independently hosted message rows.
struct UserProfileButton: View {
    var user: User
    var member: Member? = nil
    var size: CGFloat
    let developerMode: Bool
    var showsStatus = false
    var statusRing: Color = .clear
    var animatesDecoration = true
    /// Current presence for a user drawn from older data; read when the card opens.
    var liveUser: (() -> User?)? = nil
    var loadProfile: (() async -> UserProfile?)? = nil
    /// The note the account keeps about this user, or nil when it has none.
    var note: String? = nil
    /// Saves a note. Nil hides the note editor, which is the case where no model is reachable.
    var saveNote: ((String) async -> Bool)? = nil
    /// The user's badge catalog. Nil hides the badge row.
    var loadBadges: (() async -> [UserBadge])? = nil
    /// The catalog artwork for one profile effect SKU. Nil hides the effect.
    var loadProfileEffect: ((Snowflake) async -> ProfileEffect?)? = nil
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            AvatarView(user: user, size: size, showsStatus: showsStatus, statusRing: statusRing,
                       animatesDecoration: animatesDecoration)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(member.map {
            LocalizedString.string("profile.showForWithStatus", $0.displayName, user.status.label)
        } ?? LocalizedString.string("profile.showFor", user.displayName))
        .help(LocalizedString.string("profile.showHelp"))
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            UserProfileView(user: presentedUser, member: member, developerMode: developerMode,
                            animatesDecoration: animatesDecoration,
                            loadProfile: loadProfile, note: note, saveNote: saveNote,
                            loadBadges: loadBadges, loadProfileEffect: loadProfileEffect)
        }
        .onChange(of: user.id) { _, _ in isPresented = false }
    }

    private var presentedUser: User {
        guard let live = liveUser?(), live.id == user.id else { return user }
        var merged = user
        merged.status = live.status
        merged.activities = live.activities
        merged.richActivities = live.richActivities
        return merged
    }
}

struct UserProfileView: View {
    var user: User
    var member: Member? = nil
    let developerMode: Bool
    var animatesDecoration = true
    var loadProfile: (() async -> UserProfile?)? = nil
    var note: String? = nil
    var saveNote: ((String) async -> Bool)? = nil
    /// The user's badge catalog. Nil hides the badge row.
    var loadBadges: (() async -> [UserBadge])? = nil
    /// The catalog artwork for one profile effect SKU. Nil hides the effect.
    var loadProfileEffect: ((Snowflake) async -> ProfileEffect?)? = nil
    @State private var badges: [UserBadge] = []
    @State private var profileEffect: ProfileEffect?
    var initialProfile: UserProfile? = nil
    @State private var fetchedProfile: UserProfile?
    private var profile: UserProfile? { initialProfile ?? fetchedProfile }
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var noteDraft = ""
    @State private var editingNote = false
    @State private var savingNote = false
    @State private var noteFailure: String?

    var body: some View {
        ViewThatFits(in: .vertical) {
            profileContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { profileContent }
        }
        .frame(width: 300)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if let profileEffect { ProfileEffectBackdrop(effect: profileEffect) }
        }
        .environment(\.openURL, ExternalURLRouter.shared.action())
        .task(id: user.id) { await load() }
        .task(id: user.id) {
            if let loadBadges {
                let loaded = await loadBadges()
                if !Task.isCancelled { badges = UserBadge.profileBadges(loaded) }
            }
        }
        .task(id: profile?.profileEffectSKU) { await loadEffect() }
    }

    private var profileContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let profile, profile.bannerURL != nil || profile.accentColor != nil {
                RemoteImage(request: profile.bannerURL.map { MediaRequest(url: $0, maxPixel: 600, animated: false) },
                            cornerRadius: 9, placeholder: profile.accentColor.map { Color(rgb: $0) } ?? .secondary.opacity(0.12))
                    .frame(height: 76)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 12) {
                AvatarView(user: profileAvatar, size: 56, showsStatus: true, animatesDecoration: animatesDecoration)
                VStack(alignment: .leading, spacing: 3) {
                    StyledName(text: displayName, style: profile?.user.nameStyle ?? user.nameStyle,
                               fallback: member?.colorRole?.color.map { Color(rgb: $0) } ?? .primary)
                        .font(.headline)
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if let nameplate = activeNameplate {
                                NameplateBackdrop(nameplate: nameplate)
                            }
                        }
                    if member?.nickname != nil && member?.displayName != user.displayName {
                        Text(user.displayName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text("@\(user.username)").font(.subheadline).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if user.isBot {
                        Text(LocalizedString.string("profile.botBadge")).font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !badges.isEmpty {
                HStack(spacing: 5) {
                    ForEach(badges) { badge in
                        BadgeChip(badge: badge)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(LocalizedString.string(
                    "profile.badgesLabel", badges.map(\.title).joined(separator: ", ")))
            }

            if let profile, let pronouns = profile.pronouns, !pronouns.isEmpty {
                Text(pronouns).font(.callout).foregroundStyle(.secondary)
            }
            if let bio = profile?.displayBio {
                Text(bio).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isLoading {
                HStack { ProgressView().controlSize(.small); Text(LocalizedString.string("profile.loading")).font(.caption) }
            } else if let loadError {
                Text(loadError).font(.caption).foregroundStyle(.secondary)
            }

            if user.status != .unknown || !plainActivities.isEmpty || !user.richActivities.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if user.status != .unknown {
                        HStack(spacing: 6) {
                            StatusDot(status: user.status, size: 9)
                            Text(user.status.label)
                        }
                        .font(.callout)
                    }
                    ForEach(Array(plainActivities.enumerated()), id: \.offset) { _, activity in
                        Text(activity).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(user.richActivities, id: \.self) { activity in
                        RichActivityBlock(activity: activity)
                    }
                }
            }

            if let member, !member.roles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedString.string("profile.rolesSection")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(member.roles) { role in
                                HStack(spacing: 6) {
                                    Circle().fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                                        .frame(width: 7, height: 7)
                                    Text(role.name).font(.callout)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
            }

            if let profile {
                ProfileMutualsView(profile: profile)
                if !profile.connectedAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedString.string("profile.connectionsSection")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(profile.connectedAccounts, id: \.self) { account in
                            HStack(spacing: 4) {
                                Text(account.name ?? account.id).font(.callout)
                                if account.verified {
                                    Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }

            if saveNote != nil || developerMode { Divider() }
            if saveNote != nil { noteSection }
            if developerMode {
                Button(LocalizedString.string("profile.copyUserID"), systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(user.id), forType: .string)
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var profileAvatar: User {
        var avatar = user
        avatar.avatarURL = profile?.guildAvatarURL ?? profile?.user.avatarURL ?? user.avatarURL
        avatar.avatarDecoration = profile?.user.avatarDecoration ?? user.avatarDecoration
        return avatar
    }

    /// The account's private note about this user, editable in place. Only the account
    /// can read it, so the section says so.
    @ViewBuilder private var noteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(LocalizedString.string("profile.noteSection"))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !editingNote {
                    Button(LocalizedString.string(note == nil ? "profile.noteAdd" : "profile.noteEdit")) {
                        noteDraft = note ?? ""
                        noteFailure = nil
                        editingNote = true
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                }
            }
            if editingNote {
                TextEditor(text: $noteDraft)
                    .font(.callout)
                    .frame(height: 56)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.06)))
                    .accessibilityLabel(LocalizedString.string("profile.noteField"))
                HStack(spacing: 8) {
                    Text("\(noteDraft.count)/256")
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(noteDraft.count > 256 ? .red : .secondary)
                    Spacer(minLength: 0)
                    Button(LocalizedString.string("profile.noteCancel")) {
                        editingNote = false
                        noteFailure = nil
                    }
                    .controlSize(.small)
                    Button(LocalizedString.string("profile.noteSave")) {
                        Task { await commitNote() }
                    }
                    .controlSize(.small)
                    .disabled(savingNote || noteDraft.count > 256)
                }
            } else if let note, !note.isEmpty {
                Text(note).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(LocalizedString.string("profile.noteEmpty"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let noteFailure {
                Text(noteFailure).font(.caption).foregroundStyle(.red)
            }
            Text(LocalizedString.string("profile.notePrivate"))
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func commitNote() async {
        guard let saveNote else { return }
        savingNote = true
        let ok = await saveNote(noteDraft)
        savingNote = false
        if ok {
            editingNote = false
            noteFailure = nil
        } else {
            noteFailure = LocalizedString.string("profile.noteFailed")
        }
    }

    /// Activity lines a rich block does not already cover, so a custom status keeps its
    /// plain line and a playing activity is not drawn twice.
    private var plainActivities: [String] {
        let covered = Set(user.richActivities.compactMap(\.summary))
        return user.activities.filter { !covered.contains($0) }
    }

    /// The nameplate to draw, or nil when the user has none or the rental ran out.
    private var activeNameplate: Nameplate? {
        guard let nameplate = profile?.user.nameplate ?? user.nameplate, nameplate.isActive() else { return nil }
        return nameplate
    }

    private var displayName: String {
        profile?.guildNick ?? member?.displayName ?? user.displayName
    }

    /// Fetches the effect artwork once the profile names a SKU. A profile without one
    /// clears any effect left over from a previous user.
    private func loadEffect() async {
        guard let loadProfileEffect else { return }
        let sku = profile?.profileEffectSKU
        guard let sku else {
            profileEffect = nil
            return
        }
        let loaded = await loadProfileEffect(sku)
        if !Task.isCancelled { profileEffect = loaded }
    }

    private func load() async {
        guard let loadProfile, profile == nil, !isLoading else { return }
        isLoading = true
        loadError = nil
        let value = await loadProfile()
        isLoading = false
        guard !Task.isCancelled else { return }
        if let value, value.user.id == user.id { fetchedProfile = value }
        else { loadError = LocalizedString.string("profile.unavailable") }
    }
}

/// One badge in the profile header: its artwork when Discord sent a usable URL, otherwise
/// its initial, tinted by rarity.
private struct BadgeChip: View {
    var badge: UserBadge

    private var tint: Color {
        switch badge.rarity {
        case .mythic: .orange
        case .epic: .purple
        case .rare: .blue
        case .common, nil: .secondary
        }
    }

    var body: some View {
        Group {
            if let url = badge.iconURL {
                MediaImage(url: url, size: 18, initials: String(badge.title.prefix(1)))
            } else {
                Text(String(badge.title.prefix(1)).uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(tint.opacity(0.25)))
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(Circle())
        .help(badge.description ?? badge.title)
        .accessibilityLabel(badge.title)
    }
}

/// One Rich Presence activity: image, name, details, state, timer, party and buttons.
private struct RichActivityBlock: View {
    var activity: RichActivity

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ActivityImage(activity: activity, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                if let name = activity.name, !name.isEmpty {
                    HStack(spacing: 5) {
                        if let symbol = activity.type.symbolName {
                            Image(systemName: symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(activity.type.isLive ? AnyShapeStyle(.purple) : AnyShapeStyle(.secondary))
                                .accessibilityHidden(true)
                        }
                        Text(name).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                }
                if let details = activity.details, !details.isEmpty {
                    Text(details).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let state = activity.state, !state.isEmpty {
                    Text(state).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let party = activity.partyText {
                    Text(party).font(.caption).foregroundStyle(.secondary)
                }
                if activity.start != nil {
                    if activity.end == nil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            timerLine(now: context.date)
                        }
                    } else {
                        timerLine(now: Date())
                    }
                }
                ForEach(activity.buttons) { button in
                    Link(button.label, destination: button.url).font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func timerLine(now: Date) -> some View {
        if let text = RichActivity.timerText(start: activity.start, end: activity.end, now: now) {
            Text(text).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// Activity art through the avatar media pipeline, with a placeholder when the core could
/// not resolve an image URL. The small image sits on the art's bottom-trailing corner, the
/// way Discord draws it, so a game's platform badge reads as part of the same tile.
private struct ActivityImage: View {
    var activity: RichActivity
    var size: CGFloat

    private var smallSize: CGFloat { max(14, (size * 0.42).rounded()) }

    var body: some View {
        Group {
            if let url = activity.largeImage {
                MediaImage(url: url, size: size, initials: "")
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(0.08))
                    .overlay {
                        if let emoji = activity.emojiName, !emoji.isEmpty {
                            Text(emoji).font(.system(size: size * 0.42))
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: size * 0.34))
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if let url = activity.smallImage {
                MediaImage(url: url, size: smallSize, initials: "")
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                    .offset(x: 3, y: 3)
                    .help(activity.smallText ?? "")
            }
        }
        .help(activity.largeText ?? "")
    }
}
