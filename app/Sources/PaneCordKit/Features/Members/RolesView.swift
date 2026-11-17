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

    /// A small fixed palette. A nil colour clears the role back to the default.
    private static let palette: [(name: String, color: UInt32?)] = [
        ("Default", nil), ("Red", 0xF2_3F43), ("Orange", 0xE6_7E22), ("Yellow", 0xF0_B232),
        ("Green", 0x23_A55A), ("Teal", 0x1A_BC9C), ("Blue", 0x58_65F2), ("Purple", 0x9B_59B6),
        ("Pink", 0xEB_459E),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Roles").font(.headline)
                Spacer()
                Button("New Role", systemImage: "plus") { startCreating() }
                    .controlSize(.small)
                    .disabled(loading || creating)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading roles…").frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(error ?? "This server has no roles yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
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
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { "Delete \($0.name)?" } ?? "Delete role?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let role = confirming {
                Button("Delete", role: .destructive) { delete(role) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text("Members lose this role. This cannot be undone.")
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
            TextField("New role name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            Button(savingNew ? "Creating…" : "Create") { create() }
                .controlSize(.small)
                .disabled(savingNew || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") { creating = false; newName = "" }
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
                TextField("Role name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { commitRename(role) }
                Button("Save") { commitRename(role) }.controlSize(.small)
                Button("Cancel") { renaming = nil }.controlSize(.small)
            } else {
                Text(role.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(role.color.map { Color(rgb: $0) } ?? .primary)
                    .lineLimit(1)
                if role.isHoisted { badge("Hoisted") }
                if role.isMentionable { badge("Mentionable") }
                if role.isManaged { badge("Managed") }
            }
            Spacer(minLength: 0)
            if recolorable && renaming != role.id {
                if editable {
                    Button { move(role, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain)
                        .disabled(busy != nil || !canMove(role, by: -1))
                        .help("Move up")
                    Button { move(role, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.plain)
                        .disabled(busy != nil || !canMove(role, by: 1))
                        .help("Move down")
                }
                Menu {
                    if editable {
                        Button("Rename…", systemImage: "pencil") { beginRename(role) }
                    }
                    Menu("Colour") {
                        ForEach(Self.palette, id: \.name) { entry in
                            Button(entry.name) { setColor(role, to: entry.color) }
                        }
                    }
                    if editable {
                        Button(role.isHoisted ? "Remove Hoist" : "Hoist", systemImage: "arrow.up.to.line") {
                            modify(role, hoist: !role.isHoisted)
                        }
                        Button(role.isMentionable ? "Disable Mention" : "Allow Mention", systemImage: "at") {
                            modify(role, mentionable: !role.isMentionable)
                        }
                        Menu("Permissions") {
                            ForEach(PermissionFlag.all) { flag in
                                Toggle(flag.name, isOn: Binding(
                                    get: { role.permissions & flag.bit != 0 },
                                    set: { _ in togglePermission(role, flag) }
                                ))
                            }
                        }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { confirming = role }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(busy != nil)
                .help("Role actions")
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
