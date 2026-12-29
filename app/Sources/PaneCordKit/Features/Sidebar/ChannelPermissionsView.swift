import SwiftUI

/// Who may do what in one channel: a private switch, then roles and members on the left and
/// the selected one's permissions on the right. Every edit stays in the draft until Save. The
/// core enforces the actual permissions; this sheet only shapes the request.
struct ChannelPermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var draft: ChannelPermissionDraft?
    @State private var roles: [Role] = []
    @State private var selection: Snowflake?
    @State private var ownAccess: OwnAccess?
    @State private var error: String?
    @State private var retry = 0
    @State private var busy = false
    @State private var adding = false
    @State private var confirmingClose = false

    /// The signed-in member's identity in this server, known only when overwrites bind them.
    private struct OwnAccess {
        var member: Snowflake
        var roles: Set<Snowflake>
    }

    private var isDirty: Bool { draft?.isDirty ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedString.string("sidebar.permissions.title")).font(.headline)
                Text(channel.name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(LocalizedString.string("common.done")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
            }
            if let draft {
                privateSwitch(draft)
                HStack(spacing: 0) {
                    sidebar(draft).frame(width: 220)
                    Divider()
                    detail(draft).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius).fill(.quaternary.opacity(0.35)))
                .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius))
                .overlay(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius).strokeBorder(.separator))
                .disabled(busy)
                if let error { notice(error, systemImage: "xmark.octagon.fill", color: .red) }
                saveBar
            } else if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LocalizedString.string("common.tryAgain")) { retry += 1 }.controlSize(.small)
                Spacer()
            } else {
                ProgressView(LocalizedString.string("sidebar.permissions.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(width: 700, height: 600)
        .task(id: retry) { await load() }
        .interactiveDismissDisabled(isDirty || busy)
        .confirmationDialog(LocalizedString.string("sidebar.permissions.closeTitle"),
                            isPresented: $confirmingClose, titleVisibility: .visible) {
            Button(LocalizedString.string("sidebar.permissions.save")) { save(closing: true) }
            Button(LocalizedString.string("sidebar.permissions.discard"), role: .destructive) { dismiss() }
            Button(LocalizedString.string("sidebar.permissions.keepEditing"), role: .cancel) {}
        }
    }

    // MARK: Private channel

    private func privateSwitch(_ draft: ChannelPermissionDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { draft.isPrivate }, set: { self.draft?.setPrivate($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(LocalizedString.string(channel.kind == .category
                                                 ? "sidebar.permissions.privateCategory"
                                                 : "sidebar.permissions.privateChannel"),
                          systemImage: "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(LocalizedString.string("sidebar.permissions.privateDetail"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .disabled(busy)
            if let ownAccess, draft.losesAccess(member: ownAccess.member, roles: ownAccess.roles) {
                notice(LocalizedString.string("sidebar.permissions.lockout"),
                       systemImage: "exclamationmark.triangle.fill", color: .orange)
            }
        }
    }

    private func notice(_ text: String, systemImage: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: systemImage).foregroundStyle(color).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }

    // MARK: Roles and members

    private func sidebar(_ draft: ChannelPermissionDraft) -> some View {
        VStack(spacing: 0) {
            // Clicking the empty area must not leave the right side without a selection.
            List(selection: Binding(get: { selection }, set: { if let target = $0 { selection = target } })) {
                Section(LocalizedString.string("sidebar.permissions.roles")) {
                    ForEach(roleEntries(draft)) { row($0, in: draft) }
                }
                let members = draft.entries.filter { !$0.isRole }
                if !members.isEmpty {
                    Section(LocalizedString.string("sidebar.permissions.members")) {
                        ForEach(members) { row($0, in: draft) }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .onDeleteCommand { if let selection { remove(selection) } }
            Divider()
            Button { adding = true } label: {
                Label(LocalizedString.string("sidebar.permissions.addOverwrite"), systemImage: "plus")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .help(LocalizedString.string("sidebar.permissions.addOverwriteHint"))
            .popover(isPresented: $adding, arrowEdge: .trailing) {
                ChannelPermissionTargetPicker(roles: availableRoles(draft), members: availableMembers(draft)) { target, isRole in
                    self.draft?.add(target, isRole: isRole)
                    selection = target
                    adding = false
                }
            }
        }
    }

    /// `@everyone` first, then the server's own role order.
    private func roleEntries(_ draft: ChannelPermissionDraft) -> [PermissionOverwrite] {
        let position = Dictionary(roles.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
        func rank(_ entry: PermissionOverwrite) -> Int {
            entry.target == draft.everyone ? .max : position[entry.target] ?? -1
        }
        return draft.entries.filter(\.isRole).sorted { rank($0) > rank($1) }
    }

    private func row(_ entry: PermissionOverwrite, in draft: ChannelPermissionDraft) -> some View {
        let removed = draft.isRemoved(entry.target)
        return HStack(spacing: 7) {
            icon(entry)
            Text(name(entry))
                .foregroundStyle(.primary)
                .strikethrough(removed)
                .opacity(removed ? 0.6 : 1)
                .lineLimit(1)
            Spacer(minLength: 0)
            if draft.hasChange(entry.target) {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(LocalizedString.string("sidebar.permissions.unsaved"))
            }
        }
        .accessibilityElement(children: .combine)
        .tag(entry.target)
        .help(name(entry))
        .contextMenu {
            if entry.target != draft.everyone { removeButton(entry, removed: removed) }
        }
    }

    @ViewBuilder private func icon(_ entry: PermissionOverwrite) -> some View {
        let color = entry.isRole ? roles.first { $0.id == entry.target }?.color : nil
        Image(systemName: entry.isRole ? "person.2.fill" : "person.fill")
            .font(.system(size: 11))
            .foregroundStyle(color.map { Color(rgb: $0) } ?? .secondary)
            .frame(width: 18)
            .accessibilityHidden(true)
    }

    private func name(_ entry: PermissionOverwrite) -> String {
        if entry.target == channel.guildID { return "@everyone" }
        if entry.isRole { return roles.first { $0.id == entry.target }?.name ?? String(entry.target) }
        return model.membersByGuild[channel.guildID]?.first { $0.id == entry.target }?.displayName
            ?? String(entry.target)
    }

    private func availableRoles(_ draft: ChannelPermissionDraft) -> [Role] {
        let taken = Set(draft.entries.map(\.target))
        return roles.filter { !taken.contains($0.id) }.sorted { $0.position > $1.position }
    }

    private func availableMembers(_ draft: ChannelPermissionDraft) -> [Member] {
        let taken = Set(draft.entries.map(\.target))
        return (model.membersByGuild[channel.guildID] ?? []).filter { !taken.contains($0.id) }
    }

    // MARK: Permissions of the selection

    private func detail(_ draft: ChannelPermissionDraft) -> some View {
        // Reset can take away the selected new entry.
        let entry = selection.flatMap(draft.entry) ?? draft.entries[0]
        let removed = draft.isRemoved(entry.target)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                icon(entry)
                Text(name(entry)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if entry.target == draft.everyone {
                    Button(LocalizedString.string("sidebar.permissions.clear")) { self.draft?.clear(entry.target) }
                        .disabled(entry.allow == 0 && entry.deny == 0)
                } else {
                    removeButton(entry, removed: removed)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if removed {
                Text(LocalizedString.string("sidebar.permissions.removed"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(LocalizedString.string("sidebar.permissions.neutralHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(ChannelPermissionGroup.groups(for: channel.kind), id: \.group) { group, flags in
                            Text(group.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 16)
                                .padding(.bottom, 4)
                            ForEach(flags) { flag in
                                permissionRow(flag, entry: entry)
                                if flag != flags.last { Divider() }
                            }
                        }
                    }
                    .padding(14)
                }
                // A new selection starts at the top of its list.
                .id(entry.target)
            }
        }
    }

    private func removeButton(_ entry: PermissionOverwrite, removed: Bool) -> some View {
        Button(LocalizedString.string(removed ? "sidebar.permissions.restore" : "sidebar.permissions.remove"),
               role: removed ? nil : .destructive) {
            if removed {
                draft?.restore(entry.target)
            } else {
                remove(entry.target)
            }
        }
    }

    private func remove(_ target: Snowflake) {
        draft?.remove(target)
        // An entry that was never saved is gone at once.
        if draft?.entry(target) == nil { selection = channel.guildID }
    }

    private func permissionRow(_ flag: PermissionFlag, entry: PermissionOverwrite) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(flag.name).font(.system(size: 12.5, weight: .medium))
                Text(flag.explanation).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            PermissionStateControl(name: flag.name, explanation: flag.explanation, state: Binding(
                get: { draft?.entry(entry.target)?.state(of: flag) ?? .inherit },
                set: { draft?.setState($0, of: flag, for: entry.target) }))
        }
        .padding(.vertical, 7)
    }

    // MARK: Saving

    private var saveBar: some View {
        HStack(spacing: 8) {
            if isDirty {
                Label(LocalizedString.string("sidebar.permissions.unsaved"), systemImage: "pencil.circle.fill")
                    .font(.callout)
            }
            Spacer()
            Button(LocalizedString.string("sidebar.permissions.reset")) {
                draft?.reset()
                if selection.flatMap({ draft?.entry($0) }) == nil { selection = channel.guildID }
                error = nil
            }
            .disabled(!isDirty || busy)
            Button(LocalizedString.string(busy ? "sidebar.permissions.saving" : "sidebar.permissions.save")) {
                save(closing: false)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!isDirty || busy)
        }
    }

    private func close() {
        if isDirty { confirmingClose = true } else { dismiss() }
    }

    private func save(closing: Bool) {
        guard var working = draft, !busy else { return }
        busy = true
        error = nil
        Task {
            let failures = await working.save { try await $0.send(to: model.service, channel: channel.id) }
            draft = working
            busy = false
            if failures.isEmpty {
                if closing { dismiss() }
            } else {
                error = failures.map { failure in
                    LocalizedString.string("sidebar.permissions.saveFailed",
                                           working.entry(failure.target).map(name) ?? String(failure.target),
                                           ServiceErrorMessage.text(failure.error))
                }.joined(separator: "\n")
                selection = failures[0].target
            }
        }
    }

    private func load() async {
        error = nil
        do {
            let overwrites = try await model.service.channelPermissionOverwrites(channel: channel.id)
            roles = (try? await model.service.guildRoles(guild: channel.guildID)) ?? []
            ownAccess = await readOwnAccess()
            draft = ChannelPermissionDraft(guild: channel.guildID, kind: channel.kind, overwrites: overwrites)
            selection = channel.guildID
        } catch {
            if Task.isCancelled { return }
            self.error = ServiceErrorMessage.text(error)
        }
    }

    /// Nil, so no lockout warning, for the owner and administrators, whom overwrites do not
    /// bind, and whenever the projection cannot say.
    private func readOwnAccess() async -> OwnAccess? {
        guard let me = model.currentUser?.id,
              let member = model.membersByGuild[channel.guildID]?.first(where: { $0.id == me }),
              await model.service.channelPermission(channel: channel.id, flag: .administrator) == .denied
        else { return nil }
        return OwnAccess(member: me, roles: Set(member.roles.map(\.id)))
    }
}

/// Deny, neutral or allow, as a cross, a slash and a check. The arrow keys move between them,
/// and VoiceOver reads it as one picker.
struct PermissionStateControl: View {
    var name: String
    var explanation: String
    @Binding var state: PermissionState
    @Environment(\.isEnabled) private var isEnabled

    private static let order: [PermissionState] = [.deny, .inherit, .allow]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.order, id: \.self) { option in
                let selected = option == state
                Button { state = option } label: {
                    symbol(option)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(selected ? selectedTint(option) : tint(option))
                        .frame(width: 32, height: 22)
                        .background(selected ? fill(option) : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(title(option))
                if option != Self.order.last { Divider().frame(height: 22) }
            }
        }
        .background(.quaternary.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        .opacity(isEnabled ? 1 : 0.5)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 6))
        .focusable(interactions: .edit)
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .accessibilityRepresentation {
            Picker(name, selection: $state) {
                ForEach(Self.order, id: \.self) { Text(title($0)).tag($0) }
            }
            .accessibilityHint(explanation)
        }
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard let index = Self.order.firstIndex(of: state),
              Self.order.indices.contains(index + offset) else { return .ignored }
        state = Self.order[index + offset]
        return .handled
    }

    @ViewBuilder private func symbol(_ option: PermissionState) -> some View {
        switch option {
        case .deny: Image(systemName: "xmark")
        case .inherit: Text(verbatim: "/")
        case .allow: Image(systemName: "checkmark")
        }
    }

    private func title(_ option: PermissionState) -> String {
        switch option {
        case .deny: LocalizedString.string("sidebar.permissions.deny")
        case .inherit: LocalizedString.string("sidebar.permissions.inherit")
        case .allow: LocalizedString.string("sidebar.permissions.allow")
        }
    }

    private func tint(_ option: PermissionState) -> Color {
        switch option {
        case .deny: .red
        case .inherit: .secondary
        case .allow: .green
        }
    }

    private func selectedTint(_ option: PermissionState) -> Color { option == .inherit ? .primary : .white }

    /// Red and green are dark enough for a white symbol in both appearances. Neutral is the
    /// usual state, so it stays quiet.
    private func fill(_ option: PermissionState) -> Color {
        switch option {
        case .deny: Color(rgb: 0xC9_3034)
        case .inherit: .primary.opacity(0.18)
        case .allow: Color(rgb: 0x24_8046)
        }
    }
}

/// The searchable list behind "Add Role or Member".
struct ChannelPermissionTargetPicker: View {
    var roles: [Role]
    var members: [Member]
    var choose: (_ target: Snowflake, _ isRole: Bool) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    private var matchingRoles: [Role] {
        query.isEmpty ? roles : roles.filter { $0.name.localizedStandardContains(query) }
    }

    private var matchingMembers: [Member] {
        query.isEmpty ? members : members.filter {
            $0.displayName.localizedStandardContains(query) || $0.user.username.localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(LocalizedString.string("sidebar.permissions.search"), text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onSubmit(chooseFirst)
            if matchingRoles.isEmpty && matchingMembers.isEmpty {
                Text(LocalizedString.string("sidebar.permissions.noMatches"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !matchingRoles.isEmpty { header("sidebar.permissions.roles") }
                        ForEach(matchingRoles) { role in
                            option(role.name, systemImage: "person.2.fill", color: role.color) { choose(role.id, true) }
                        }
                        if !matchingMembers.isEmpty { header("sidebar.permissions.members") }
                        ForEach(matchingMembers) { member in
                            option(member.displayName, systemImage: "person.fill", color: nil) { choose(member.id, false) }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 260, height: 320)
        .onAppear { searching = true }
    }

    private func chooseFirst() {
        guard !query.isEmpty else { return }
        if let role = matchingRoles.first {
            choose(role.id, true)
        } else if let member = matchingMembers.first {
            choose(member.id, false)
        }
    }

    private func header(_ key: String) -> some View {
        Text(LocalizedString.string(key))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func option(_ title: String, systemImage: String, color: UInt32?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(color.map { Color(rgb: $0) } ?? .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
