import SwiftUI

/// Channel permission overwrites: one row per role or member, with a tri-state
/// editor for the permissions the app offers. The core enforces the actual
/// permissions; this sheet only shapes the request.
struct ChannelPermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var overwrites: [PermissionOverwrite] = []
    @State private var roles: [Role] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0
    @State private var busy = false
    @State private var editing: PermissionOverwrite?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("sidebar.permissions.title")).font(.headline)
                Spacer()
                if editing == nil {
                    addMenu
                }
                Button(LocalizedString.string("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("sidebar.permissions.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if let editing {
                editor(editing)
            } else if !showsList {
                Text(error ?? "This channel has no permission overwrites yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button(LocalizedString.string("common.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !roleOverwrites.isEmpty {
                            sectionHeader("Roles")
                            ForEach(roleOverwrites) { row($0) }
                        }
                        if !memberOverwrites.isEmpty {
                            sectionHeader("Members")
                            ForEach(memberOverwrites) { row($0) }
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error, !loading, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("common.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
    }

    private var showsList: Bool { !overwrites.isEmpty }

    private var roleOverwrites: [PermissionOverwrite] { overwrites.filter(\.isRole) }

    private var memberOverwrites: [PermissionOverwrite] { overwrites.filter { !$0.isRole } }

    /// Roles without an overwrite yet, highest position first.
    private var availableRoles: [Role] {
        let taken = Set(roleOverwrites.map(\.target))
        return roles.filter { !taken.contains($0.id) }
    }

    /// Members without an overwrite yet.
    private var availableMembers: [Member] {
        let taken = Set(memberOverwrites.map(\.target))
        return (model.membersByGuild[channel.guildID] ?? []).filter { !taken.contains($0.id) }
    }

    private var addMenu: some View {
        Menu {
            if !availableRoles.isEmpty {
                Menu("Role") {
                    ForEach(availableRoles) { role in
                        Button(role.name) {
                            begin(PermissionOverwrite(target: role.id, isRole: true, allow: 0, deny: 0))
                        }
                    }
                }
            }
            if !availableMembers.isEmpty {
                Menu("Member") {
                    ForEach(availableMembers) { member in
                        Button(member.displayName) {
                            begin(PermissionOverwrite(target: member.id, isRole: false, allow: 0, deny: 0))
                        }
                    }
                }
            }
        } label: {
            Label(LocalizedString.string("sidebar.permissions.addOverwrite"), systemImage: "plus")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .disabled(loading || busy)
        .help(LocalizedString.string("sidebar.permissions.addOverwriteHint"))
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(_ overwrite: PermissionOverwrite) -> some View {
        Button { begin(overwrite) } label: {
            HStack(spacing: 8) {
                Image(systemName: overwrite.isRole ? "person.2" : "person")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
                    .foregroundStyle(.secondary)
                Text(name(for: overwrite))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(summary(overwrite))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(LocalizedString.string("permissions.overwriteLabel", name(for: overwrite),
                                                   LocalizedString.string(overwrite.isRole ? "permissions.overwriteKind.role" : "permissions.overwriteKind.member")))
    }

    private func editor(_ overwrite: PermissionOverwrite) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(name(for: overwrite))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                badge(overwrite.isRole ? "Role" : "Member")
                Spacer(minLength: 0)
                Button(LocalizedString.string("common.back")) { editing = nil }.controlSize(.small)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(PermissionFlag.all) { flag in
                        permissionRow(flag)
                    }
                }
            }
            .frame(height: 320)
            HStack(spacing: 8) {
                Button(LocalizedString.string("common.delete"), role: .destructive) { delete(overwrite) }
                    .controlSize(.small)
                    .disabled(busy)
                Spacer()
                Button(busy ? "Saving…" : "Save") { save(overwrite) }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
    }

    private func permissionRow(_ flag: PermissionFlag) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(flag.name).font(.system(size: 12.5, weight: .medium))
                Text(flag.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Picker(flag.name, selection: stateBinding(flag)) {
                Text(LocalizedString.string("sidebar.permissions.inherit")).tag(PermissionState.inherit)
                Text(LocalizedString.string("sidebar.permissions.allow")).tag(PermissionState.allow)
                Text(LocalizedString.string("sidebar.permissions.deny")).tag(PermissionState.deny)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)
            .disabled(busy)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    /// The tri-state control reads and writes the working copy's allow/deny pair.
    private func stateBinding(_ flag: PermissionFlag) -> Binding<PermissionState> {
        Binding(get: { editing?.state(of: flag) ?? .inherit },
                set: { value in editing?.setState(value, for: flag) })
    }

    private func name(for overwrite: PermissionOverwrite) -> String {
        if overwrite.isRole {
            return roles.first { $0.id == overwrite.target }?.name ?? String(overwrite.target)
        }
        return model.membersByGuild[channel.guildID]?.first { $0.id == overwrite.target }?.displayName
            ?? String(overwrite.target)
    }

    private func summary(_ overwrite: PermissionOverwrite) -> String {
        let allowed = PermissionFlag.all.filter { overwrite.state(of: $0) == .allow }.count
        let denied = PermissionFlag.all.filter { overwrite.state(of: $0) == .deny }.count
        if allowed == 0 && denied == 0 { return "Inherited" }
        return "\(allowed) allowed, \(denied) denied"
    }

    private func load() async {
        loading = true
        error = nil
        do {
            overwrites = try await model.service.channelPermissionOverwrites(channel: channel.id)
            roles = (try? await model.service.guildRoles(guild: channel.guildID)) ?? []
        } catch {
            if Task.isCancelled { return }
            overwrites = []
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }

    private func begin(_ overwrite: PermissionOverwrite) {
        editing = overwrite
        error = nil
    }

    private func save(_ overwrite: PermissionOverwrite) {
        busy = true
        error = nil
        Task {
            do {
                try await model.service.setChannelPermissionOverwrite(channel: channel.id, target: overwrite.target,
                                                                      isRole: overwrite.isRole,
                                                                      allow: overwrite.allow, deny: overwrite.deny)
                replace(overwrite)
                editing = nil
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = false
        }
    }

    private func delete(_ overwrite: PermissionOverwrite) {
        busy = true
        error = nil
        Task {
            do {
                try await model.service.deleteChannelPermissionOverwrite(channel: channel.id, target: overwrite.target)
                overwrites.removeAll { $0.target == overwrite.target }
                editing = nil
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = false
        }
    }

    private func replace(_ overwrite: PermissionOverwrite) {
        if let index = overwrites.firstIndex(where: { $0.target == overwrite.target }) {
            overwrites[index] = overwrite
        } else {
            overwrites.append(overwrite)
        }
    }
}
