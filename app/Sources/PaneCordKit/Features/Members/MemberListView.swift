import SwiftUI

/// The bulk moderation action the sheet is asking about.
private enum BulkAction: String, Identifiable {
    case nickname, timeout, kick, ban
    var id: String { rawValue }
}

struct MemberListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var bulkToken = UUID()
    @State private var moderationTask: Task<Void, Never>?
    @State private var cachedSections: [Section] = []

    /// What the list shows where there are no sections to draw. A nil presentation for a
    /// guild means the fetch has not landed yet, which used to read as a blank panel; a
    /// loaded-but-empty directory is the only case that may say empty.
    enum Status: Equatable {
        case loading, empty, noMatches, content
    }

    static func status(presentationLoading: Bool?, isGuildScope: Bool, hasSections: Bool,
                       hasSearchResults: Bool, isSearchLoading: Bool) -> Status {
        if hasSections { return .content }
        if isSearchLoading || presentationLoading == true || (presentationLoading == nil && isGuildScope) {
            return .loading
        }
        return hasSearchResults ? .noMatches : .empty
    }

    private var isGuildScope: Bool {
        if case .guild = model.scope { return true }
        return false
    }

    private struct MembersKey: Equatable {
        let revision: Int
        let scope: SidebarScope
        let channel: Snowflake?
        let dmRecipients: [Snowflake]
    }

    var body: some View {
        let members = results ?? model.currentMembers
        let sections = cachedSections.isEmpty && !members.isEmpty ? Self.sections(members) : cachedSections
        let status = Self.status(
            presentationLoading: model.memberPresentation?.isLoading,
            isGuildScope: isGuildScope,
            hasSections: !sections.isEmpty,
            hasSearchResults: results != nil,
            isSearchLoading: searching && results == nil)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if isSearching || !query.isEmpty {
                    ToolbarSearchField(
                        text: $query,
                        prompt: LocalizedString.string("members.list.searchPlaceholder"),
                        controlSize: .small
                    )
                    .transition(.opacity)
                    // Reserved width: the clear button stays put while a search runs.
                    ZStack {
                        if searching { ProgressView().controlSize(.mini).transition(.opacity) }
                    }
                    .frame(width: 16, height: 16)
                    .paneMotion(value: searching, duration: 0.15)
                    Button {
                        query = ""
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { isSearching = false }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plainHand)
                    .transition(.opacity)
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
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { isSearching = true }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHand)
                    .help(LocalizedString.string("members.list.searchPlaceholder"))
                    .accessibilityLabel(LocalizedString.string("members.list.searchPlaceholder"))
                    .transition(.opacity)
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
                    .buttonStyle(.plainHand)
                    .foregroundStyle(selecting ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .help(LocalizedString.string(selecting ? "members.list.endSelection" : "members.list.startSelection"))
                    .accessibilityLabel(LocalizedString.string(selecting ? "members.list.endSelection" : "members.list.startSelection"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
            if selecting { bulkBar.transition(.paneBanner) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                    if let error = model.memberLoadError {
                        Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .transition(.opacity)
                        Button(LocalizedString.string("members.list.retry")) { Task { await model.refreshMembers() } }
                            .transition(.opacity)
                    } else if status == .loading {
                        HStack { ProgressView().controlSize(.small); Text(LocalizedString.string("members.list.loading")).font(.caption) }
                            .padding(10)
                            .transition(.opacity)
                    }
                    if (status == .empty || status == .noMatches) && model.memberLoadError == nil {
                        Text(status == .noMatches
                             ? LocalizedString.string("members.list.noMatches")
                             : LocalizedString.string("members.list.empty"))
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                            .transition(.opacity)
                    }
                    ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                        Text(LocalizedString.string("members.list.sectionHeader",
                                                    section.title.uppercased(), section.members.count))
                            .contentTransition(.numericText())
                            .paneMotion(value: section.members.count, duration: 0.15)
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
                    if results == nil, let presentation = model.memberPresentation,
                       presentation.hasMore || presentation.isLoadingMore {
                        MoreMembersRow(isLoading: presentation.isLoadingMore,
                                       count: presentation.members.count)
                            // A row per channel: its timeout never carries over.
                            .id(model.selectedChannelID)
                    }
                }
                .paneMotion(value: status, duration: 0.18)
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .paneMotion(value: selecting, duration: 0.18)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .onAppear { cachedSections = Self.sections(members) }
        // A cheap key instead of comparing the whole member array on every body pass.
        .onChange(of: MembersKey(revision: model.membersRevision, scope: model.scope, channel: model.selectedChannelID,
                                 dmRecipients: model.selectedPrivateChannel?.recipients.map(\.id) ?? [])) { _, _ in
            cachedSections = Self.sections(results ?? model.currentMembers)
        }
        .onChange(of: results) { _, updated in cachedSections = Self.sections(updated ?? model.currentMembers) }
        .onChange(of: query) { _, value in scheduleSearch(value) }
        .onChange(of: model.scope) { resetBulkSelection() }
        .onChange(of: model.currentUser?.id) { resetBulkSelection() }
        .onDisappear { searchTask?.cancel(); resetBulkSelection() }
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
                    .contentTransition(.numericText())
                    .paneMotion(value: selection.count, duration: 0.15)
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
                if applyingRole {
                    Button(LocalizedString.string("members.list.bulkStopRemaining")) { stopModeration() }
                } else {
                    Button(LocalizedString.string("members.list.bulkClear")) { selection = [] }
                        .controlSize(.small)
                        .disabled(selection.isEmpty || applyingModeration)
                }
            }
            if let bulkResult {
                Text(!bulkResult.notAttempted.isEmpty
                     ? LocalizedString.string("members.list.bulkStopped", bulkResult.succeeded.count,
                                              bulkResult.failed.count, bulkResult.notAttempted.count)
                     : bulkResult.isComplete
                     ? LocalizedString.string("members.list.bulkAllApplied", bulkResult.succeeded.count)
                     : LocalizedString.string("members.list.bulkPartial", bulkResult.succeeded.count, bulkResult.failed.count))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let moderationResult {
                Text(Self.moderationResultText(moderationResult))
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

    /// Stopped members are neither done nor refused; they are reported as such.
    static func moderationResultText(_ result: BulkModerationResult) -> String {
        if result.isComplete {
            return LocalizedString.string("members.list.bulkAllDone", result.succeeded.count)
        }
        if !result.notAttempted.isEmpty {
            return LocalizedString.string("members.list.bulkStopped",
                                          result.succeeded.count, result.failed.count, result.notAttempted.count)
        }
        return LocalizedString.string("members.list.bulkPartialDone",
                                      result.succeeded.count, result.failed.count)
    }

    private func toggle(_ member: Member) {
        guard !applyingRole, !applyingModeration else { return }
        if selection.contains(member.id) { selection.remove(member.id) } else { selection.insert(member.id) }
        bulkResult = nil
        moderationResult = nil
    }

    private func resetBulkSelection() {
        bulkToken = UUID()
        moderationTask?.cancel()
        moderationTask = nil
        bulkAction = nil
        applyingRole = false
        applyingModeration = false
        selection = []
        bulkResult = nil
        moderationResult = nil
    }

    private func apply(_ role: Role, adding: Bool) {
        let members = selectedMembers
        guard !members.isEmpty, case .guild(let guild) = model.scope, let account = model.currentUser?.id else { return }
        let token = UUID()
        bulkToken = token
        applyingRole = true
        moderationTask = Task {
            defer { if token == bulkToken { applyingRole = false; moderationTask = nil } }
            guard token == bulkToken, account == model.currentUser?.id, model.scope == .guild(guild) else { return }
            let result = await model.applyRole(role, to: members, adding: adding, guild: guild)
            guard token == bulkToken, account == model.currentUser?.id, model.scope == .guild(guild) else { return }
            bulkResult = result
            selection = Set(result.failed)
        }
    }

    private func ready(_ action: BulkAction) -> Bool {
        guard case .guild(let guild) = model.scope, model.guildStandings[guild] != nil else { return false }
        switch action {
        case .nickname: return model.can(.manageNicknames, in: guild)
        case .timeout: return model.can(.moderateMembers, in: guild)
        case .kick: return model.can(.kickMembers, in: guild)
        case .ban: return model.can(.banMembers, in: guild)
        }
    }

    private func open(_ action: BulkAction) {
        bulkNickname = ""
        bulkTimeoutMinutes = 10
        bulkTimeoutClears = false
        bulkAction = action
    }

    private func perform(_ action: BulkAction) {
        // The confirmed set and its guild are frozen here: navigating to another server
        // before the series starts applies nowhere instead of landing on the new scope.
        let members = selectedMembers
        guard !members.isEmpty else { return }
        guard ready(action), case .guild(let guild) = model.scope, let account = model.currentUser?.id else { return }
        let token = UUID()
        bulkToken = token
        let nickname = bulkNickname
        let until = bulkTimeoutClears ? nil : Date().addingTimeInterval(TimeInterval(bulkTimeoutMinutes * 60))
        applyingModeration = true
        moderationTask?.cancel()
        moderationTask = Task {
            defer { if token == bulkToken { applyingModeration = false; moderationTask = nil } }
            guard token == bulkToken, account == model.currentUser?.id, model.scope == .guild(guild) else { return }
            let result: BulkModerationResult
            switch action {
            case .nickname:
                result = await model.applyNickname(nickname, to: members, guild: guild)
            case .timeout:
                result = await model.applyTimeout(until, to: members, guild: guild)
            case .kick:
                result = await model.kick(members, guild: guild)
            case .ban:
                result = await model.ban(members, guild: guild)
            }
            guard token == bulkToken, account == model.currentUser?.id, model.scope == .guild(guild) else { return }
            moderationResult = result
            bulkAction = nil
            // Stopped targets require an explicit new selection.
            selection = Set(result.failed)
        }
    }

    /// Stops the series between members. Members already done stay done; closing the
    /// sheet never promised to undo them.
    private func stopModeration() {
        model.cancelBulkSeries()
        moderationTask?.cancel()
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
                if applyingModeration {
                    Button(LocalizedString.string("members.list.bulkStopRemaining")) { stopModeration() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(LocalizedString.string("members.list.bulkCancel")) { bulkAction = nil }
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                if applyingModeration || !ready(action) { ProgressView().controlSize(.mini) }
                Button(role: action == .kick || action == .ban ? .destructive : nil) {
                    perform(action)
                } label: {
                    Text(LocalizedString.string(confirmTitle(for: action)))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(applyingModeration || !ready(action) || selectedMembers.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 340)
        .interactiveDismissDisabled(applyingModeration)
        .task { await model.refreshMenuState() }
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

/// The end of a partly loaded list. Coming into view asks for the next rows.
private struct MoreMembersRow: View {
    @Environment(AppModel.self) private var model
    var isLoading: Bool
    var count: Int
    @State private var timedOut = false
    @State private var attempt = 0

    private struct Key: Equatable {
        let isLoading: Bool
        let count: Int
        let attempt: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if timedOut {
                Text(LocalizedString.string("members.list.loadMoreFailed"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(LocalizedString.string("members.list.retry")) {
                    attempt += 1
                    Task { await model.requestMoreMembers(retry: true) }
                }
                .controlSize(.small)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(LocalizedString.string("members.list.loading")).font(.caption)
                }
            }
        }
        .padding(10)
        .task(id: Key(isLoading: isLoading, count: count, attempt: attempt)) {
            timedOut = false
            await model.requestMoreMembers()
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            timedOut = true
        }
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
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.paneBadge)
                        .accessibilityHidden(true)
                }
                AvatarView(user: member.user, size: LayoutMetrics.sidebarAvatar,
                           showsStatus: !offline, statusRing: .clear)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        StyledName(text: member.displayName, style: member.user.shownNameStyle,
                                   fallback: member.colorRole?.color.map { Color.roleColor($0, for: colorScheme) } ?? .primary)
                            .font(Typography.shared.style.label(.body.weight(.medium), size: 13, weight: .medium))
                            .lineLimit(1)
                        if let tag = member.user.guildTag { GuildTagChip(tag: tag, interactive: !selecting) }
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
                    if let until = member.timeoutUntil, until > Date() {
                        Text(LocalizedString.string("members.list.timedOutUntil",
                                                    until.localized(date: .abbreviated, time: .shortened)))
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
                if let nameplate = member.user.shownNameplate, nameplate.isActive() {
                    NameplateBackdrop(nameplate: nameplate, cornerRadius: LayoutMetrics.rowRadius,
                                      isHovered: hovering)
                        .opacity(offline && !hovering ? 0.2 : 1)
                }
            }
        }
        .buttonStyle(.plainHand)
        .paneMotion(value: selecting, duration: 0.18)
        .paneMotion(value: isSelected, duration: 0.12)
        .popover(isPresented: $showingProfile, arrowEdge: .trailing) {
            UserProfileView(user: member.user, member: member, developerMode: model.developerMode,
                            loadProfile: { await model.loadProfile(user: member.user.id) },
                            note: model.note(for: member.user.id),
                            saveNote: { await model.setUserNote(member.user.id, note: $0) },
                            loadBadges: { await model.loadUserBadges(member.user.id) },
                            loadProfileEffect: { await model.loadProfileEffect($0) },
                            sendMessage: member.user.id == model.currentUser?.id ? nil
                                : { await model.sendDirectMessage(to: member.user.id, text: $0) },
                            extras: ProfileCardLoaders(model, user: member.user.id))
        }
        .onChange(of: member.user.id) { _, _ in showingProfile = false }
        .onChange(of: selecting) { _, active in if active { showingProfile = false } }
        .contextMenu {
            if selecting {
                Button(LocalizedString.string(isSelected ? "members.list.deselect" : "members.list.select"),
                       systemImage: isSelected ? "circle" : "checkmark.circle") { onToggleSelection() }
            } else {
                UserMenuItems(model: model, user: member.user)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Discord caps a timeout at 28 days; these are the durations the client offers.
struct MemberTimeoutOption: Identifiable, Hashable {
    let id: String
    let title: String
    let seconds: TimeInterval

    static var all: [MemberTimeoutOption] { [
        .init(id: "60", title: LocalizedString.string("members.list.timeoutOption.60Seconds"), seconds: 60),
        .init(id: "300", title: LocalizedString.string("members.list.timeoutOption.5Minutes"), seconds: 300),
        .init(id: "600", title: LocalizedString.string("members.list.timeoutOption.10Minutes"), seconds: 600),
        .init(id: "3600", title: LocalizedString.string("members.list.timeoutOption.1Hour"), seconds: 3600),
        .init(id: "86400", title: LocalizedString.string("members.list.timeoutOption.1Day"), seconds: 86_400),
        .init(id: "604800", title: LocalizedString.string("members.list.timeoutOption.1Week"), seconds: 604_800),
        .init(id: "2419200", title: LocalizedString.string("members.list.timeoutOption.4Weeks"), seconds: 2_419_200),
    ] }

    func deadline(from now: Date) -> Date { now.addingTimeInterval(seconds) }
}
