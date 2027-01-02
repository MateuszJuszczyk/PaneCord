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
    /// Opens a DM and sends the text there. Nil hides the card's message field.
    var sendMessage: ((String) async -> Bool)? = nil
    /// Frames, game boards and the server profile editor.
    var extras: ProfileCardLoaders? = nil
    /// Shared with something else that opens the same card, such as the name in a message.
    var presented: Binding<Bool>? = nil
    @State private var isPresented = false
    private var shown: Binding<Bool> { presented ?? $isPresented }

    var body: some View {
        Button {
            shown.wrappedValue.toggle()
        } label: {
            AvatarView(user: user, size: size, showsStatus: showsStatus, statusRing: statusRing,
                       animatesDecoration: animatesDecoration)
        }
        .buttonStyle(.plainHand)
        .accessibilityLabel(member.map {
            LocalizedString.string("profile.showForWithStatus", $0.displayName, user.status.label)
        } ?? LocalizedString.string("profile.showFor", user.displayName))
        .help(LocalizedString.string("profile.showHelp"))
        .popover(isPresented: shown, arrowEdge: .trailing) {
            UserProfileView(user: presentedUser, member: member, developerMode: developerMode,
                            animatesDecoration: animatesDecoration,
                            loadProfile: loadProfile, note: note, saveNote: saveNote,
                            loadBadges: loadBadges, loadProfileEffect: loadProfileEffect,
                            sendMessage: sendMessage, extras: extras)
        }
        .onChange(of: user.id) { _, _ in shown.wrappedValue = false }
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
    /// Opens a DM and sends the text there. Nil hides the message field.
    var sendMessage: ((String) async -> Bool)? = nil
    var extras: ProfileCardLoaders? = nil
    @State private var badges: [UserBadge] = []
    @State private var profileFrame: ProfileFrame?
    @State private var loadAttempt = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var showsDetails = false
    @State private var messageDraft = ""
    @State private var sendingMessage = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        ViewThatFits(in: .vertical) {
            profileContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { profileContent }
        }
        .frame(width: 300)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                if let theme {
                    LinearGradient(colors: [theme.primary, theme.accent], startPoint: .top, endPoint: .bottom)
                    // Discord darkens the theme so any colour pair keeps the text readable.
                    Color.black.opacity(0.35)
                }
                if let profileEffect { ProfileEffectBackdrop(effect: profileEffect) }
            }
            .ignoresSafeArea()
        }
        .overlay {
            if let theme {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [theme.primary, theme.accent], startPoint: .top, endPoint: .bottom),
                                  lineWidth: 2)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        // Frames overflow the card, so the popover grows by that margin to keep them on screen.
        .background { if let profileFrame { ProfileFrameDecoration(frame: profileFrame, front: false) } }
        .overlay { if let profileFrame { ProfileFrameDecoration(frame: profileFrame, front: true) } }
        .padding(.top, frameOverflow.top)
        .padding(.bottom, frameOverflow.bottom)
        .padding(.horizontal, frameOverflow.side)
        .environment(\.openURL, ExternalURLRouter.shared.action())
        .task(id: [user.id, UInt64(loadAttempt)]) { await load() }
        .task(id: user.id) {
            if let loadBadges {
                let loaded = await loadBadges()
                if !Task.isCancelled { badges = UserBadge.profileBadges(loaded) }
            }
        }
        .task(id: [user.id, profile?.profileEffectSKU ?? 0, UInt64(LocalCosmeticsStore.shared.revision)]) { await loadEffect() }
        .task(id: profile?.profileFrameSKU) { await loadFrame() }
    }

    private var frameOverflow: (top: CGFloat, bottom: CGFloat, side: CGFloat) {
        profileFrame?.overflow(forWidth: 300) ?? (0, 0, 0)
    }

    /// Discord's profile popout: banner, overlapping avatar, name, a one-line summary of what
    /// the account shares with this user, role chips and a message field. Longer lists
    /// (mutual friends and servers, connections, the private note) open on demand.
    private var profileContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                banner
                AvatarView(user: profileAvatar, size: 80, showsStatus: true, animatesDecoration: animatesDecoration)
                    .padding(4)
                    .background(Circle().fill(theme.map { AnyShapeStyle($0.primary.mix(with: .black, by: 0.35)) }
                                              ?? AnyShapeStyle(.background)))
                    .padding(.leading, 12)
                    .offset(y: 44)
            }
            .overlay(alignment: .topTrailing) { cardMenu }
            .zIndex(1)

            VStack(alignment: .leading, spacing: 12) {
                header
                notice
                if let profile, let pronouns = profile.pronouns, !pronouns.isEmpty {
                    Text(pronouns).font(.callout).foregroundStyle(.secondary)
                }
                presence
                if let bio = profile?.displayBio {
                    Text(bio).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if isLoading {
                    ProgressView().controlSize(.small)
                }
                summary
                roles
                if showsDetails { details }
                if let edit = extras?.editServerProfile, profile?.guildID != nil {
                    Button(LocalizedString.string("profile.editServerProfile"), systemImage: "person.crop.rectangle") {
                        dismiss(); edit()
                    }
                    .controlSize(.small)
                }
                if let report = extras?.report {
                    Button(LocalizedString.string("menu.user.report"), systemImage: "flag") {
                        dismiss(); report()
                    }
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                }
                messageField
            }
            .padding(.horizontal, 16)
            .padding(.top, 52)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Sections arriving with the profile fade in instead of popping.
        .animation(reduceMotion ? nil : .paneStandard, value: profile?.user.id)
        .animation(reduceMotion ? nil : .paneStandard, value: loadError)
    }

    @ViewBuilder private var notice: some View {
        if profile?.isPrivate == true {
            ProfileNoticeStrip(symbol: "lock.fill", text: LocalizedString.string("profile.private"))
                .transition(.opacity)
        } else if loadError != nil {
            ProfileNoticeStrip(symbol: "exclamationmark.triangle", text: LocalizedString.string("profile.partial"),
                               retry: { loadAttempt += 1 })
                .transition(.opacity)
        } else if profile?.isPartial == true {
            ProfileNoticeStrip(symbol: "info.circle", text: LocalizedString.string("profile.partial"))
                .transition(.opacity)
        }
    }

    /// A banner picked on this Mac, then the profile's own.
    private var bannerRequest: MediaRequest? {
        if let local = LocalCosmeticsStore.shared.banner(for: user.id) {
            return MediaRequest(url: local.url, maxPixel: 600, animated: local.isAnimated && !reduceMotion
                && model?.userSettings?.gifAutoPlay != false)
        }
        return profile?.bannerURL.map { MediaRequest(url: $0, maxPixel: 600, animated: false) }
    }

    @ViewBuilder private var banner: some View {
        let request = bannerRequest
        if request != nil || profile?.accentColor != nil || theme != nil {
            RemoteImage(request: request, cornerRadius: 0,
                        placeholder: theme?.primary ?? profile?.accentColor.map { Color(rgb: $0) } ?? .secondary.opacity(0.12))
                .frame(height: 96)
                .frame(maxWidth: .infinity)
                .clipped()
                .accessibilityHidden(true)
        } else {
            Rectangle().fill(member?.colorRole?.color.map { Color(rgb: $0).opacity(0.5) } ?? Color.secondary.opacity(0.15))
                .frame(height: 96)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var cardMenu: some View {
        if developerMode {
            Menu {
                Button(LocalizedString.string("profile.copyUserID"), systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(user.id), forType: .string)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.borderless).handPointer()
            .glassEffect(.regular, in: .circle)
            .padding(10)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            StyledName(text: displayName, style: profile?.user.nameStyle ?? user.nameStyle,
                       fallback: member?.colorRole?.color.map { Color.roleColor($0, for: colorScheme) } ?? .primary)
                .font(.title2.weight(.bold))
                .textSelection(.enabled)
                .padding(.horizontal, activeNameplate == nil ? 0 : 8)
                .padding(.vertical, activeNameplate == nil ? 0 : 2)
                // The artwork sits at the trailing edge, so it needs the card's width beside a short name.
                .frame(maxWidth: activeNameplate == nil ? nil : .infinity, alignment: .leading)
                .background {
                    if let nameplate = activeNameplate { NameplateBackdrop(nameplate: nameplate) }
                }
            HStack(spacing: 6) {
                Text(user.username).font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                if let tag = profile?.user.guildTag ?? user.guildTag { GuildTagChip(tag: tag) }
                if user.isBot {
                    Text(LocalizedString.string("profile.botBadge")).font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(.secondary.opacity(0.25)))
                }
                if !badges.isEmpty {
                    Button { extras?.viewBadges?() } label: {
                        HStack(spacing: 3) {
                            ForEach(badges) { badge in BadgeChip(badge: badge) }
                        }
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.separator))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHand)
                    .disabled(extras?.viewBadges == nil)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(LocalizedString.string(
                        "profile.badgesLabel", badges.map(\.title).joined(separator: ", ")))
                    .accessibilityHint(LocalizedString.string("profile.viewBadges"))
                    .accessibilityAction { extras?.viewBadges?() }
                }
            }
        }
    }

    @ViewBuilder private var presence: some View {
        if !plainActivities.isEmpty || !user.richActivities.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(plainActivities.enumerated()), id: \.offset) { _, activity in
                    Text(activity).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(user.richActivities, id: \.self) { activity in
                    RichActivityBlock(activity: activity)
                }
            }
        }
    }

    /// "3 mutual friends • 7 mutual servers", with the first friends' avatars; it opens the
    /// full lists, the connections and the note.
    @ViewBuilder private var summary: some View {
        let friends = profile.map { $0.mutualFriendsCount ?? $0.mutualFriends.count } ?? 0
        let servers = profile?.mutualGuilds.count ?? 0
        let hasDetails = friends > 0 || servers > 0 || !(profile?.connectedAccounts.isEmpty ?? true) || saveNote != nil
            || !(profile?.boards.isEmpty ?? true) || profile?.mutualsAvailable == false
            || profile?.connectionsAvailable == false
        if hasDetails {
            Button {
                withAnimation(reduceMotion ? nil : .paneStandard) { showsDetails.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if let mutuals = profile?.mutualFriends.prefix(3), !mutuals.isEmpty {
                        HStack(spacing: -6) {
                            ForEach(Array(mutuals)) { friend in
                                AvatarView(user: friend, size: 18)
                                    .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                            }
                        }
                    }
                    Text(summaryText(friends: friends, servers: servers))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsDetails ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plainHand)
            .help(LocalizedString.string(showsDetails ? "profile.hideDetails" : "profile.showDetails"))
        }
    }

    private func summaryText(friends: Int, servers: Int) -> String {
        var parts: [String] = []
        if friends > 0 {
            parts.append(friends == 1 ? LocalizedString.string("profile.mutualFriends.one")
                                      : LocalizedString.string("profile.mutualFriends.other", friends))
        }
        if servers > 0 {
            parts.append(servers == 1 ? LocalizedString.string("profile.mutualServers.one")
                                      : LocalizedString.string("profile.mutualServers.other", servers))
        }
        return parts.isEmpty ? LocalizedString.string("profile.showDetails") : parts.joined(separator: " • ")
    }

    @ViewBuilder private var roles: some View {
        if let member, !member.roles.isEmpty {
            WrapLayout(spacing: 6, lineSpacing: 6) {
                ForEach(member.roles) { role in
                    HStack(spacing: 5) {
                        Circle().fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                            .frame(width: 10, height: 10)
                        Text(role.name).font(.caption).lineLimit(1)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(LocalizedString.string("profile.rolesSection") + ": "
                                + member.roles.map(\.name).joined(separator: ", "))
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let profile {
                if !profile.mutualsAvailable {
                    Text(LocalizedString.string("profile.mutualsUnavailable")).font(.caption).foregroundStyle(.secondary)
                }
                ProfileMutualsView(profile: profile)
                if !profile.connectionsAvailable {
                    Text(LocalizedString.string("profile.connectionsUnavailable")).font(.caption).foregroundStyle(.secondary)
                }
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
                if !profile.boards.isEmpty, let extras {
                    ProfileBoardsView(boards: profile.boards, load: extras.games)
                }
            }
            if saveNote != nil { noteSection }
        }
        .transition(.opacity)
    }

    @ViewBuilder private var messageField: some View {
        if let sendMessage {
            TextField(LocalizedString.string("profile.messagePlaceholder", displayName), text: $messageDraft)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
                .disabled(sendingMessage)
                .onSubmit {
                    let text = messageDraft
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !sendingMessage else { return }
                    sendingMessage = true
                    Task {
                        let sent = await sendMessage(text)
                        sendingMessage = false
                        if sent { messageDraft = ""; dismiss() }
                    }
                }
        }
    }

    /// The Nitro profile theme, when the user set one.
    private var theme: (primary: Color, accent: Color)? {
        guard let colors = profile.map(PluginHost.shared.displayProfile)?.themeColors, colors.count >= 2 else { return nil }
        return (Color(rgb: colors[0]), Color(rgb: colors[1]))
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
                    .buttonStyle(.plainHand)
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
                .font(.caption2).foregroundStyle(.secondary)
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
        guard let nameplate = profile?.user.shownNameplate ?? user.shownNameplate, nameplate.isActive() else { return nil }
        return nameplate
    }

    private var displayName: String {
        profile?.guildNick ?? member?.displayName ?? extras?.friendNickname ?? user.displayName
    }

    /// Fetches the effect artwork once the profile names a SKU or this Mac has its own effect for
    /// the user. A profile without either clears any effect left over from a previous user.
    private func loadEffect() async {
        let sku = CosmeticPreferences.shared.allows(.effects, for: user.id) ? profile?.profileEffectSKU : nil
        let loaded = await LocalCosmeticsStore.shared.profileEffect(for: user.id, equipped: sku, load: loadProfileEffect)
        if !Task.isCancelled { profileEffect = loaded }
    }

    private func loadFrame() async {
        guard let extras, CosmeticPreferences.shared.allows(.effects, for: user.id),
              let sku = profile?.profileFrameSKU else {
            profileFrame = nil
            return
        }
        let loaded = await extras.frame(sku)
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .paneStandard) { profileFrame = loaded }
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
struct RichActivityBlock: View {
    var activity: RichActivity

    var body: some View {
        if activity.isSpotify {
            SpotifyActivityCard(activity: activity)
        } else {
            standard
        }
    }

    private var standard: some View {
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
