import SwiftUI

/// Guild role management: create, rename, recolour, hoist, mention and reorder roles.
/// The @everyone role carries the guild ID, so it is pinned last and cannot be deleted or
/// reordered. Managed roles belong to an integration and are read-only.
struct RolesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var roles: [Role] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var creating = false
    @State private var savingNew = false
    @State private var newName = ""
    @State private var renaming: Snowflake?
    @State private var renameText = ""
    @State private var confirming: Role?
    /// How many members hold each role. A role Discord omits has no entry, so the row shows
    /// nothing rather than a zero it cannot vouch for.
    @State private var counts: [Snowflake: Int] = [:]
    /// The role whose holders are being listed, if any.
    @State private var holders: Role?

    /// A small fixed palette. A nil colour clears the role back to the default.
    private static let palette: [(name: String, color: UInt32?)] = [
        (LocalizedString.string("members.roles.color.default"), nil),
        (LocalizedString.string("members.roles.color.red"), 0xF2_3F43),
        (LocalizedString.string("members.roles.color.orange"), 0xE6_7E22),
        (LocalizedString.string("members.roles.color.yellow"), 0xF0_B232),
        (LocalizedString.string("members.roles.color.green"), 0x23_A55A),
        (LocalizedString.string("members.roles.color.teal"), 0x1A_BC9C),
        (LocalizedString.string("members.roles.color.blue"), 0x58_65F2),
        (LocalizedString.string("members.roles.color.purple"), 0x9B_59B6),
        (LocalizedString.string("members.roles.color.pink"), 0xEB_459E),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.roles.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.roles.newRole"), systemImage: "plus") { startCreating() }
                    .controlSize(.small)
                    .disabled(loading || creating)
                Button(LocalizedString.string("members.roles.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.roles.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(error ?? LocalizedString.string("members.roles.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button(LocalizedString.string("members.roles.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if creating { draftRow }
                        ForEach(ordered) { role in
                            row(role)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("members.roles.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .sheet(item: $holders) { role in
            RoleMembersView(guild: guild, role: role)
                .environment(model)
        }
        .confirmationDialog(
            confirming.map { LocalizedString.string("members.roles.deleteTitle", $0.name) }
                ?? LocalizedString.string("members.roles.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let role = confirming {
                Button(LocalizedString.string("members.roles.delete"), role: .destructive) { delete(role) }
            }
            Button(LocalizedString.string("members.roles.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("members.roles.deleteDetail"))
        }
    }

    /// Highest position first, with @everyone pinned last.
    private var ordered: [Role] {
        roles.filter { $0.id != guild }.sorted { $0.position > $1.position }
            + roles.filter { $0.id == guild }
    }

    /// The list is drawn while a new role is being drafted, even with no roles yet.
    private var showsList: Bool { !ordered.isEmpty || creating }

    private var draftRow: some View {
        HStack(spacing: 8) {
            TextField(LocalizedString.string("members.roles.newNameField"), text: $newName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            Button(savingNew
                   ? LocalizedString.string("members.roles.creating")
                   : LocalizedString.string("members.roles.create")) { create() }
                .controlSize(.small)
                .disabled(savingNew || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(LocalizedString.string("members.roles.cancel")) { creating = false; newName = "" }
                .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func row(_ role: Role) -> some View {
        let editable = !role.isManaged && role.id != guild
        // @everyone keeps its name, position and existence, but its colour is editable.
        let recolorable = !role.isManaged
        return HStack(spacing: 8) {
            Circle()
                .fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                .frame(width: 8, height: 8)
            if renaming == role.id {
                TextField(LocalizedString.string("members.roles.nameField"), text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { commitRename(role) }
                Button(LocalizedString.string("members.roles.save")) { commitRename(role) }.controlSize(.small)
                Button(LocalizedString.string("members.roles.cancel")) { renaming = nil }.controlSize(.small)
            } else {
                Text(role.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(role.color.map { Color(rgb: $0) } ?? .primary)
                    .lineLimit(1)
                if let count = counts[role.id] {
                    Text(LocalizedString.string("members.roles.memberCount", count))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if role.isHoisted { badge(LocalizedString.string("members.roles.badgeHoisted")) }
                if role.isMentionable { badge(LocalizedString.string("members.roles.badgeMentionable")) }
                if role.isManaged { badge(LocalizedString.string("members.roles.badgeManaged")) }
            }
            Spacer(minLength: 0)
            if recolorable && renaming != role.id {
                if editable {
                    Button { move(role, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain)
                        .disabled(busy != nil || !canMove(role, by: -1))
                        .help(LocalizedString.string("members.roles.moveUp"))
                    Button { move(role, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.plain)
                        .disabled(busy != nil || !canMove(role, by: 1))
                        .help(LocalizedString.string("members.roles.moveDown"))
                }
                Menu {
                    Button(LocalizedString.string("members.roles.showMembers"), systemImage: "person.2") {
                        holders = role
                    }
                    if editable {
                        Button(LocalizedString.string("members.roles.rename"), systemImage: "pencil") { beginRename(role) }
                    }
                    Menu(LocalizedString.string("members.roles.colourMenu")) {
                        ForEach(Self.palette, id: \.name) { entry in
                            Button(entry.name) { setColor(role, to: entry.color) }
                        }
                    }
                    if editable {
                        Button(role.isHoisted
                               ? LocalizedString.string("members.roles.removeHoist")
                               : LocalizedString.string("members.roles.hoist"),
                               systemImage: "arrow.up.to.line") {
                            modify(role, hoist: !role.isHoisted)
                        }
                        Button(role.isMentionable
                               ? LocalizedString.string("members.roles.disableMention")
                               : LocalizedString.string("members.roles.allowMention"),
                               systemImage: "at") {
                            modify(role, mentionable: !role.isMentionable)
                        }
                        Menu(LocalizedString.string("members.roles.permissionsMenu")) {
                            ForEach(PermissionFlag.all) { flag in
                                Toggle(flag.name, isOn: Binding(
                                    get: { role.permissions & flag.bit != 0 },
                                    set: { _ in togglePermission(role, flag) }
                                ))
                            }
                        }
                        Divider()
                        Button(LocalizedString.string("members.roles.delete"), systemImage: "trash", role: .destructive) { confirming = role }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(busy != nil)
                .help(LocalizedString.string("members.roles.actions"))
            }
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

    private func load() async {
        loading = true
        error = nil
        do {
            roles = try await model.service.guildRoles(guild: guild)
        } catch {
            if Task.isCancelled { return }
            roles = []
            self.error = ServiceErrorMessage.text(error)
        }
        // The counts are a separate route, so a failure there leaves the list usable.
        counts = (try? await model.service.guildRoleMemberCounts(guild: guild)) ?? [:]
        loading = false
    }

    private func startCreating() {
        creating = true
        newName = ""
        error = nil
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !savingNew else { return }
        savingNew = true
        error = nil
        Task {
            do {
                let role = try await model.service.createGuildRole(guild: guild, name: name, color: nil,
                                                                   hoist: false, mentionable: false)
                roles.append(role)
                await model.refreshRoles(guild: guild)
                creating = false
                newName = ""
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            savingNew = false
        }
    }

    private func beginRename(_ role: Role) {
        renaming = role.id
        renameText = role.name
        error = nil
    }

    private func commitRename(_ role: Role) {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != role.name else { return }
        modify(role, name: name)
    }

    private func setColor(_ role: Role, to color: UInt32?) {
        // The service reads nil as "leave unchanged", so clearing sends 0.
        modify(role, color: color ?? 0)
    }

    private func togglePermission(_ role: Role, _ flag: PermissionFlag) {
        modify(role, permissions: role.permissions ^ flag.bit)
    }

    private func modify(_ role: Role, name: String? = nil, color: UInt32? = nil, hoist: Bool? = nil, mentionable: Bool? = nil, permissions: UInt64? = nil) {
        busy = role.id
        error = nil
        Task {
            do {
                let updated = try await model.service.modifyGuildRole(guild: guild, role: role.id, name: name,
                                                                      color: color, hoist: hoist, mentionable: mentionable,
                                                                      permissions: permissions)
                replace(updated)
                await model.refreshRoles(guild: guild)
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func delete(_ role: Role) {
        confirming = nil
        busy = role.id
        error = nil
        Task {
            do {
                try await model.service.deleteGuildRole(guild: guild, role: role.id)
                roles.removeAll { $0.id == role.id }
                await model.refreshRoles(guild: guild)
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    /// Swaps positions with the neighbour one step up (-1) or down (+1).
    private func move(_ role: Role, by delta: Int) {
        let movable = ordered.filter { $0.id != guild && !$0.isManaged }
        guard let index = movable.firstIndex(where: { $0.id == role.id }) else { return }
        let target = index + delta
        guard movable.indices.contains(target) else { return }
        let other = movable[target]
        busy = role.id
        error = nil
        Task {
            do {
                let updated = try await model.service.modifyGuildRolePositions(
                    guild: guild,
                    positions: [(role: role.id, position: other.position), (role: other.id, position: role.position)])
                roles = updated.isEmpty ? try await model.service.guildRoles(guild: guild) : updated
                await model.refreshRoles(guild: guild)
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            busy = nil
        }
    }

    private func canMove(_ role: Role, by delta: Int) -> Bool {
        guard !role.isManaged, role.id != guild else { return false }
        let movable = ordered.filter { $0.id != guild && !$0.isManaged }
        guard let index = movable.firstIndex(where: { $0.id == role.id }) else { return false }
        return movable.indices.contains(index + delta)
    }

    private func replace(_ role: Role) {
        if let index = roles.firstIndex(where: { $0.id == role.id }) {
            roles[index] = role
        } else {
            roles.append(role)
        }
    }
}
