import SwiftUI

/// The bulk moderation action the sheet is asking about.
private enum BulkAction: String, Identifiable {
    case nickname, timeout, kick, ban
    var id: String { rawValue }
}

struct MemberListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSearching = false
    @State private var query = ""
    @State private var results: [Member]?
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var selecting = false
    @State private var selection: Set<Snowflake> = []
    @State private var bulkResult: BulkRoleResult?
    @State private var applyingRole = false
    @State private var moderationResult: BulkModerationResult?
    @State private var bulkAction: BulkAction?
    @State private var bulkNickname = ""
    @State private var bulkTimeoutMinutes = 10
    @State private var bulkTimeoutClears = false
    @State private var applyingModeration = false

    var body: some View {
        let members = results ?? model.currentMembers
        let sections = Self.sections(members)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if isSearching || !query.isEmpty {
                    ToolbarSearchField(
                        text: $query,
                        prompt: LocalizedString.string("members.list.searchPlaceholder"),
                        controlSize: .small
                    )
                    if searching { ProgressView().controlSize(.mini) }
                    Button {
                        query = ""
                        withAnimation(.smooth(duration: 0.18)) { isSearching = false }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    if model.memberPresentation?.isPartial == true && results == nil {
                        Text(model.memberPresentation?.isLoading == true
                             ? LocalizedString.string("members.list.loadingFullDirectory")
                             : LocalizedString.string("members.list.partialDirectory"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.smooth(duration: 0.18)) { isSearching = true }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(LocalizedString.string("members.list.searchPlaceholder"))
                    .accessibilityLabel(LocalizedString.string("members.list.searchPlaceholder"))
                }
                if canSelect {
                    Button {
                        selecting.toggle()
                        if !selecting { selection = []; bulkResult = nil; moderationResult = nil }
                    } label: {
                        Image(systemName: selecting ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.callout)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selecting ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .help(LocalizedString.string(selecting ? "members.list.endSelection" : "members.list.startSelection"))
                    .accessibilityLabel(LocalizedString.string(selecting ? "members.list.endSelection" : "members.list.startSelection"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
            if selecting { bulkBar }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                    if let error = model.memberLoadError {
                        Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(LocalizedString.string("members.list.retry")) { Task { await model.refreshMembers() } }
                    } else if model.memberPresentation?.isLoading == true && results == nil {
                        HStack { ProgressView().controlSize(.small); Text(LocalizedString.string("members.list.loading")).font(.caption) }
                            .padding(10)
                    }
                    if sections.isEmpty && model.memberPresentation?.isLoading == false && model.memberLoadError == nil {
                        Text(results == nil
                             ? LocalizedString.string("members.list.empty")
                             : LocalizedString.string("members.list.noMatches"))
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                    ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                        Text(LocalizedString.string("members.list.sectionHeader",
                                                    section.title.uppercased(), section.members.count))
                            .font(.caption.weight(.semibold))
                            .tracking(0.4)
                            .foregroundStyle(section.color.map { Color.roleColor($0, for: colorScheme).opacity(0.9) } ?? .secondary)
                            .padding(.horizontal, 10)
                            .padding(.top, index == 0 ? 6 : 14)
                            .padding(.bottom, 4)
                        ForEach(section.members) { member in
                            MemberRow(member: member, offline: section.isOffline,
                                      selecting: selecting,
                                      isSelected: selection.contains(member.id),
                                      onToggleSelection: { toggle(member) })
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .onChange(of: query) { _, value in scheduleSearch(value) }
        .onDisappear { searchTask?.cancel() }
        .sheet(item: $bulkAction) { action in bulkSheet(action) }
        // The inspector container (RootView) draws the `.panel` veil once for both this list and
        // the search panel, so crossfading them never doubles or dips the veil.
    }

    /// Selection is offered where the account can change a member's roles or moderate them.
    private var canSelect: Bool {
        guard case .guild(let guild) = model.scope else { return false }
        return !model.assignableRoles(guild: guild).isEmpty
            || model.moderationPermissions(guild: guild).canModerate
    }

    private var permissions: ModerationPermissions {
        guard case .guild(let guild) = model.scope else { return ModerationPermissions() }
        return model.moderationPermissions(guild: guild)
    }

    private var selectedMembers: [Member] {
        let members = results ?? model.currentMembers
        return members.filter { selection.contains($0.id) }
    }

    /// One role applied to every selected member. Discord has no bulk route, so the model
    /// issues one call per member and reports the refusals.
    private var bulkBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(LocalizedString.string("members.list.selectedCount", selection.count))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if applyingRole || applyingModeration { ProgressView().controlSize(.mini) }
                Menu(LocalizedString.string("members.list.bulkAddRole")) {
                    roleButtons(adding: true)
                }
                .controlSize(.small)
                .disabled(selection.isEmpty || applyingRole || applyingModeration)
                Menu(LocalizedString.string("members.list.bulkRemoveRole")) {
                    roleButtons(adding: false)
                }
                .controlSize(.small)
                .disabled(selection.isEmpty || applyingRole || applyingModeration)
                if permissions.canModerate {
                    Menu(LocalizedString.string("members.list.bulkMore")) {
                        moderationButtons
                    }
                    .controlSize(.small)
                    .disabled(selection.isEmpty || applyingRole || applyingModeration)
                }
                Button(LocalizedString.string("members.list.bulkClear")) { selection = [] }
                    .controlSize(.small)
                    .disabled(selection.isEmpty)
            }
            if let bulkResult {
                Text(bulkResult.isComplete
                     ? LocalizedString.string("members.list.bulkAllApplied", bulkResult.succeeded.count)
                     : LocalizedString.string("members.list.bulkPartial", bulkResult.succeeded.count, bulkResult.failed.count))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let moderationResult {
                Text(moderationResult.isComplete
                     ? LocalizedString.string("members.list.bulkAllDone", moderationResult.succeeded.count)
                     : LocalizedString.string("members.list.bulkPartialDone", moderationResult.succeeded.count, moderationResult.failed.count))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var moderationButtons: some View {
        if permissions.canRename {
            Button(LocalizedString.string("members.list.bulkNickname")) { open(.nickname) }
        }
        if permissions.canTimeout {
            Button(LocalizedString.string("members.list.bulkTimeout")) { open(.timeout) }
        }
        if permissions.canKick {
            Button(LocalizedString.string("members.list.bulkKick")) { open(.kick) }
        }
        if permissions.canBan {
            Button(LocalizedString.string("members.list.bulkBan")) { open(.ban) }
        }
    }

    @ViewBuilder
    private func roleButtons(adding: Bool) -> some View {
        if case .guild(let guild) = model.scope {
            let roles = model.assignableRoles(guild: guild)
            if roles.isEmpty {
                Button(LocalizedString.string("members.list.noAssignableRoles")) {}.disabled(true)
            } else {
                ForEach(roles) { role in
                    Button(role.name) { apply(role, adding: adding) }
                }
            }
        }
    }

    private func toggle(_ member: Member) {
        if selection.contains(member.id) { selection.remove(member.id) } else { selection.insert(member.id) }
        bulkResult = nil
        moderationResult = nil
    }

    private func apply(_ role: Role, adding: Bool) {
        let members = selectedMembers
        guard !members.isEmpty else { return }
        applyingRole = true
        Task {
            let result = await model.applyRole(role, to: members, adding: adding)
            applyingRole = false
            bulkResult = result
            // A member the service refused stays selected so the failure is visible.
            selection = Set(result.failed)
        }
    }

    private func open(_ action: BulkAction) {
        bulkNickname = ""
        bulkTimeoutMinutes = 10
        bulkTimeoutClears = false
        bulkAction = action
    }

    private func perform(_ action: BulkAction) {
        let members = selectedMembers
        guard !members.isEmpty else { return }
        applyingModeration = true
        Task {
            let result: BulkModerationResult
            switch action {
            case .nickname:
                result = await model.applyNickname(bulkNickname, to: members)
            case .timeout:
                let until = bulkTimeoutClears
                    ? nil
                    : Date().addingTimeInterval(TimeInterval(bulkTimeoutMinutes * 60))
                result = await model.applyTimeout(until, to: members)
            case .kick:
                result = await model.kick(members)
            case .ban:
                result = await model.ban(members)
            }
            applyingModeration = false
            moderationResult = result
            bulkAction = nil
            // A member the service refused stays selected so the failure is visible.
            selection = Set(result.failed)
        }
    }

    /// The bulk moderation sheet. A nickname and a timeout take a value; a kick and a ban
    /// only ask for confirmation, because neither can be undone from the client.
    @ViewBuilder
    private func bulkSheet(_ action: BulkAction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title(for: action)).font(.headline)
            switch action {
            case .nickname:
                TextField(LocalizedString.string("members.list.bulkNicknameField"), text: $bulkNickname)
                    .textFieldStyle(.roundedBorder)
                Text(LocalizedString.string("members.list.bulkNicknameHelp"))
                    .font(.caption).foregroundStyle(.secondary)
            case .timeout:
                Picker(LocalizedString.string("members.list.bulkTimeoutDuration"),
                       selection: $bulkTimeoutMinutes) {
                    ForEach(Self.timeoutChoices, id: \.self) { minutes in
                        Text(Self.durationTitle(minutes)).tag(minutes)
                    }
                }
                .pickerStyle(.menu)
                .disabled(bulkTimeoutClears)
                Toggle(LocalizedString.string("members.list.bulkTimeoutClear"), isOn: $bulkTimeoutClears)
                    .toggleStyle(.checkbox)
            case .kick, .ban:
                Text(LocalizedString.string(action == .kick
                                            ? "members.list.bulkKickMessage"
                                            : "members.list.bulkBanMessage"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(LocalizedString.string("members.list.bulkCancel")) { bulkAction = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if applyingModeration { ProgressView().controlSize(.mini) }
                Button(role: action == .kick || action == .ban ? .destructive : nil) {
                    perform(action)
                } label: {
                    Text(LocalizedString.string(confirmTitle(for: action)))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(applyingModeration)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func title(for action: BulkAction) -> String {
        switch action {
        case .nickname: LocalizedString.string("members.list.bulkNicknameTitle", selection.count)
        case .timeout: LocalizedString.string("members.list.bulkTimeoutTitle", selection.count)
        case .kick: LocalizedString.string("members.list.bulkKickTitle", selection.count)
        case .ban: LocalizedString.string("members.list.bulkBanTitle", selection.count)
        }
    }

    private func confirmTitle(for action: BulkAction) -> String {
        switch action {
        case .nickname: LocalizedString.string("members.list.bulkConfirmNickname")
        case .timeout: LocalizedString.string("members.list.bulkConfirmTimeout")
        case .kick: LocalizedString.string("members.list.bulkConfirmKick")
        case .ban: LocalizedString.string("members.list.bulkConfirmBan")
        }
    }

    /// The timeout lengths the sheet offers, in minutes.
    static let timeoutChoices = [1, 5, 10, 60, 1_440, 10_080]

    static func durationTitle(_ minutes: Int) -> String {
        if minutes < 60 { return LocalizedString.string("members.list.bulkDurationMinutes", minutes) }
        if minutes < 1_440 { return LocalizedString.string("members.list.bulkDurationHours", minutes / 60) }
        return LocalizedString.string("members.list.bulkDurationDays", minutes / 1_440)
    }

    private func scheduleSearch(_ value: String) {
        searchTask?.cancel()
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = nil
            searching = false
            return
        }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = await model.searchMembers(trimmed)
            guard !Task.isCancelled else { return }
            results = found
            searching = false
        }
    }

    struct Section { let title: String; let members: [Member]; let isOffline: Bool; var color: UInt32? = nil }

    static func sections(_ members: [Member]) -> [Section] {
        let online = members.filter { $0.user.status != .offline && $0.user.status != .unknown }
        let unknown = members.filter { $0.user.status == .unknown }
        let offline = members.filter { $0.user.status == .offline }
        var result: [Section] = []
        let hoisted = Dictionary(grouping: online.filter { $0.hoistRole != nil }) { $0.hoistRole! }
        for role in hoisted.keys.sorted(by: { $0.position > $1.position }) {
            result.append(Section(title: role.name, members: hoisted[role]!.sorted { $0.displayName < $1.displayName }, isOffline: false, color: role.color))
        }
        let rest = online.filter { $0.hoistRole == nil }.sorted { $0.displayName < $1.displayName }
        if !rest.isEmpty {
            result.append(Section(title: LocalizedString.string("members.list.sectionOnline"), members: rest, isOffline: false))
        }
        if !offline.isEmpty {
            result.append(Section(title: LocalizedString.string("members.list.sectionOffline"),
                                  members: offline.sorted { $0.displayName < $1.displayName }, isOffline: true))
        }
        if !unknown.isEmpty {
            result.append(Section(title: LocalizedString.string("members.list.sectionUnknown"),
                                  members: unknown.sorted { $0.displayName < $1.displayName }, isOffline: false))
        }
        return result
    }
}

private struct MemberRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    var member: Member
    var offline: Bool
    var selecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: () -> Void = {}
    @State private var hovering = false
    @State private var showingProfile = false
    @State private var renaming = false
    @State private var nickname = ""
    @State private var confirmingKick = false
    @State private var confirmingBan = false
    @State private var confirmingServerMute = false
    @State private var confirmingServerDeafen = false
    @State private var timeoutNotice: String?

    var body: some View {
        Button {
            if selecting {
                onToggleSelection()
            } else {
                showingProfile.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                }
                AvatarView(user: member.user, size: LayoutMetrics.sidebarAvatar,
                           showsStatus: !offline, statusRing: .clear)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        StyledName(text: member.displayName, style: member.user.nameStyle,
                                   fallback: member.colorRole?.color.map { Color.roleColor($0, for: colorScheme) } ?? .primary)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if member.user.isBot {
                            Text(LocalizedString.string("members.list.botBadge"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(model.appearance.accent.contrastingForeground)
                                .padding(.horizontal, 3).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 3).fill(model.appearance.accent == .monochrome ? Color.primary.opacity(0.16) : model.appearance.accent.color))
                        }
                    }
                    if let activity = member.user.richActivities.first?.name, !activity.isEmpty {
                        Text(activity).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    if let notice = timeoutNotice {
                        Text(notice).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if let until = member.timeoutUntil, until > Date() {
                        Text(LocalizedString.string("members.list.timedOutUntil",
                                                    until.formatted(date: .abbreviated, time: .shortened)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if member.isServerMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(LocalizedString.string("members.list.serverMuted"))
                }
                if member.isServerDeafened {
                    Image(systemName: "ear.badge.waveform")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(LocalizedString.string("members.list.serverDeafened"))
                }
            }
            .opacity(offline && !hovering ? 0.7 : 1)
            .padding(.horizontal, 8)
            .frame(height: LayoutMetrics.sidebarRow)
            .hoverHighlight(cornerRadius: LayoutMetrics.rowRadius, isSelected: isSelected) { hovering = $0 }
            .background {
                if let nameplate = member.user.nameplate, nameplate.isActive() {
                    NameplateBackdrop(nameplate: nameplate, cornerRadius: LayoutMetrics.rowRadius,
                                      isHovered: hovering)
                        .opacity(offline && !hovering ? 0.2 : 1)
                }
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingProfile, arrowEdge: .trailing) {
            UserProfileView(user: member.user, member: member, developerMode: model.developerMode,
                            loadProfile: { await model.loadProfile(user: member.user.id) },
                            note: model.note(for: member.user.id),
                            saveNote: { await model.setUserNote(member.user.id, note: $0) },
                            loadBadges: { await model.loadUserBadges(member.user.id) },
                            loadProfileEffect: { await model.loadProfileEffect($0) },
                            sendMessage: member.user.id == model.currentUser?.id ? nil
                                : { await model.sendDirectMessage(to: member.user.id, text: $0) })
        }
        .onChange(of: member.user.id) { _, _ in showingProfile = false }
        .onChange(of: selecting) { _, active in if active { showingProfile = false } }
        .contextMenu {
            if selecting {
                Button(LocalizedString.string(isSelected ? "members.list.deselect" : "members.list.select"),
                       systemImage: isSelected ? "circle" : "checkmark.circle") { onToggleSelection() }
            } else {
            Button(LocalizedString.string("members.list.changeNickname"), systemImage: "pencil") {
                nickname = member.nickname ?? ""
                renaming = true
            }
            Divider()
            Menu(LocalizedString.string("members.list.timeoutMenu")) {
                ForEach(MemberTimeoutOption.all) { option in
                    Button(option.title) { applyTimeout(option) }
                }
                Divider()
                Button(LocalizedString.string("members.list.removeTimeout")) { applyTimeout(nil) }
            }
            .disabled(member.id == model.currentUser?.id)
            Menu(LocalizedString.string("members.list.voiceMenu")) {
                Button(LocalizedString.string("members.list.serverMute")) { confirmingServerMute = true }
                    .disabled(member.isServerMuted)
                Button(LocalizedString.string("members.list.serverDeafen")) { confirmingServerDeafen = true }
                    .disabled(member.isServerDeafened)
                Divider()
                Button(LocalizedString.string("members.list.removeServerMute")) { Task { await applyVoiceState(mute: false, deaf: nil) } }
                    .disabled(!member.isServerMuted)
                Button(LocalizedString.string("members.list.removeServerDeafen")) { Task { await applyVoiceState(mute: nil, deaf: false) } }
                    .disabled(!member.isServerDeafened)
                Divider()
                Menu(LocalizedString.string("members.list.moveMenu")) {
                    let targets = model.voiceChannels(guild: guildID)
                    if targets.isEmpty {
                        Button(LocalizedString.string("members.list.noVoiceChannels")) {}.disabled(true)
                    } else {
                        ForEach(targets) { channel in
                            Button(channel.name) { Task { await applyMove(to: channel.id) } }
                        }
                    }
                    Divider()
                    Button(LocalizedString.string("members.list.disconnectVoice")) {
                        Task { await applyMove(to: nil) }
                    }
                }
            }
            .disabled(member.id == model.currentUser?.id)
            Menu(LocalizedString.string("members.list.rolesMenu")) {
                let assignable = model.assignableRoles(guild: guildID)
                if assignable.isEmpty {
                    Button(LocalizedString.string("members.list.noAssignableRoles")) {}.disabled(true)
                } else {
                    ForEach(assignable) { role in
                        Button {
                            toggleRole(role)
                        } label: {
                            if hasRole(role) {
                                Label(role.name, systemImage: "checkmark")
                            } else {
                                Text(role.name)
                            }
                        }
                    }
                }
            }
            .disabled(member.id == model.currentUser?.id)
            Divider()
            Button(LocalizedString.string("members.list.kick"), systemImage: "person.badge.minus", role: .destructive) {
                confirmingKick = true
            }
            .disabled(member.id == model.currentUser?.id)
            Button(LocalizedString.string("members.list.ban"), systemImage: "hand.raised", role: .destructive) {
                confirmingBan = true
            }
            .disabled(member.id == model.currentUser?.id)
            }
        }
        .sheet(isPresented: $renaming) {
            VStack(alignment: .leading, spacing: 12) {
                Text(LocalizedString.string("members.list.nicknameTitle")).font(.headline)
                TextField(LocalizedString.string("members.list.nicknameField"), text: $nickname)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveNickname)
                Text(LocalizedString.string("members.list.nicknameHint")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(LocalizedString.string("members.list.cancel")) { renaming = false }.keyboardShortcut(.cancelAction)
                    Button(LocalizedString.string("members.list.save")) { saveNickname() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
        .confirmationDialog(LocalizedString.string("members.list.kickTitle", member.displayName),
                            isPresented: $confirmingKick, titleVisibility: .visible) {
            Button(LocalizedString.string("members.list.kick"), role: .destructive) {
                Task { _ = await model.kickMember(member) }
            }
            Button(LocalizedString.string("members.list.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("members.list.kickDetail"))
        }
        .confirmationDialog(LocalizedString.string("members.list.banTitle", member.displayName),
                            isPresented: $confirmingBan, titleVisibility: .visible) {
            Button(LocalizedString.string("members.list.ban"), role: .destructive) {
                Task { _ = await model.banMember(member) }
            }
            Button(LocalizedString.string("members.list.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("members.list.banDetail"))
        }
        .confirmationDialog(LocalizedString.string("members.list.serverMuteTitle", member.displayName),
                            isPresented: $confirmingServerMute, titleVisibility: .visible) {
            Button(LocalizedString.string("members.list.serverMute"), role: .destructive) {
                Task { await applyVoiceState(mute: true, deaf: nil) }
            }
            Button(LocalizedString.string("members.list.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("members.list.serverMuteDetail"))
        }
        .confirmationDialog(LocalizedString.string("members.list.serverDeafenTitle", member.displayName),
                            isPresented: $confirmingServerDeafen, titleVisibility: .visible) {
            Button(LocalizedString.string("members.list.serverDeafen"), role: .destructive) {
                Task { await applyVoiceState(mute: nil, deaf: true) }
            }
            Button(LocalizedString.string("members.list.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("members.list.serverDeafenDetail"))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var guildID: Snowflake {
        if case .guild(let id) = model.scope { id } else { 0 }
    }

    private func hasRole(_ role: Role) -> Bool {
        member.roles.contains { $0.id == role.id }
    }

    /// Adds or removes one role, sending the member's whole set because the service
    /// replaces it rather than patching a single entry.
    private func toggleRole(_ role: Role) {
        timeoutNotice = nil
        var next = Set(member.roles.map(\.id))
        let adding = !next.contains(role.id)
        if adding { next.insert(role.id) } else { next.remove(role.id) }
        Task {
            guard await model.setMemberRoles(member, roles: Array(next)) else {
                timeoutNotice = model.memberLoadError ?? LocalizedString.string("members.list.rolesFailed")
                return
            }
            timeoutNotice = adding
                ? LocalizedString.string("members.list.roleAdded", role.name)
                : LocalizedString.string("members.list.roleRemoved", role.name)
        }
    }

    private func saveNickname() {
        let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = false
        Task {
            _ = await model.modifyMember(member, nick: value.isEmpty ? nil : value, clearNick: value.isEmpty)
        }
    }

    private func applyTimeout(_ option: MemberTimeoutOption?) {
        timeoutNotice = nil
        Task {
            let until = option?.deadline(from: Date())
            guard await model.timeoutMember(member, until: until) else {
                timeoutNotice = model.memberLoadError ?? LocalizedString.string("members.list.timeoutFailed")
                return
            }
            timeoutNotice = option.map { LocalizedString.string("members.list.timeoutApplied", $0.title) }
                ?? LocalizedString.string("members.list.timeoutRemoved")
        }
    }

    private func applyMove(to channel: Snowflake?) async {
        timeoutNotice = nil
        guard await model.moveMemberVoice(member, to: channel) else {
            timeoutNotice = model.memberLoadError ?? LocalizedString.string("members.list.voiceFailed")
            return
        }
        timeoutNotice = channel.map { id in
            LocalizedString.string("members.list.movedNotice",
                                   model.voiceChannels(guild: guildID).first { $0.id == id }?.name ?? "")
        } ?? LocalizedString.string("members.list.disconnectedNotice")
    }

    private func applyVoiceState(mute: Bool?, deaf: Bool?) async {        timeoutNotice = nil
        guard await model.setMemberVoiceState(member, mute: mute, deaf: deaf) else {
            timeoutNotice = model.memberLoadError ?? LocalizedString.string("members.list.voiceFailed")
            return
        }
        switch (mute, deaf) {
        case (true, _): timeoutNotice = LocalizedString.string("members.list.serverMutedNotice")
        case (false, _): timeoutNotice = LocalizedString.string("members.list.serverMuteRemoved")
        case (_, true): timeoutNotice = LocalizedString.string("members.list.serverDeafenedNotice")
        default: timeoutNotice = LocalizedString.string("members.list.serverDeafenRemoved")
        }
    }
}

/// Discord caps a timeout at 28 days; these are the durations the client offers.
struct MemberTimeoutOption: Identifiable, Hashable {
    let id: String
    let title: String
    let seconds: TimeInterval

    static let all: [MemberTimeoutOption] = [
        .init(id: "60", title: LocalizedString.string("members.list.timeoutOption.60Seconds"), seconds: 60),
        .init(id: "300", title: LocalizedString.string("members.list.timeoutOption.5Minutes"), seconds: 300),
        .init(id: "600", title: LocalizedString.string("members.list.timeoutOption.10Minutes"), seconds: 600),
        .init(id: "3600", title: LocalizedString.string("members.list.timeoutOption.1Hour"), seconds: 3600),
        .init(id: "86400", title: LocalizedString.string("members.list.timeoutOption.1Day"), seconds: 86_400),
        .init(id: "604800", title: LocalizedString.string("members.list.timeoutOption.1Week"), seconds: 604_800),
        .init(id: "2419200", title: LocalizedString.string("members.list.timeoutOption.4Weeks"), seconds: 2_419_200),
    ]

    func deadline(from now: Date) -> Date { now.addingTimeInterval(seconds) }
}
