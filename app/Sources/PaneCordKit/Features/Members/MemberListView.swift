import SwiftUI

struct MemberListView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [Member]?
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        let members = results ?? model.currentMembers
        let sections = Self.sections(members)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Search members", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if searching { ProgressView().controlSize(.mini) }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Clear member search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                    if let error = model.memberLoadError {
                        Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Retry") { Task { await model.refreshMembers() } }
                    } else if model.memberPresentation?.isLoading == true && results == nil {
                        HStack { ProgressView().controlSize(.small); Text("Loading members…").font(.caption) }
                            .padding(10)
                    }
                    if model.memberPresentation?.isPartial == true && results == nil {
                        Text(model.memberPresentation?.isLoading == true
                             ? "Loading the full member directory…"
                             : "Partial member list · full directory unavailable")
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                    if sections.isEmpty && model.memberPresentation?.isLoading == false && model.memberLoadError == nil {
                        Text(results == nil ? "No members loaded" : "No matching members")
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                    ForEach(sections, id: \.title) { section in
                        Text("\(section.title.uppercased()) — \(section.members.count)")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.top, 16)
                            .padding(.bottom, 4)
                        ForEach(section.members) { member in MemberRow(member: member, offline: section.isOffline) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .onChange(of: query) { _, value in scheduleSearch(value) }
        .onDisappear { searchTask?.cancel() }
        // The inspector container (RootView) draws the `.panel` veil once for both this list and
        // the search panel, so crossfading them never doubles or dips the veil.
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

    struct Section { let title: String; let members: [Member]; let isOffline: Bool }

    static func sections(_ members: [Member]) -> [Section] {
        let online = members.filter { $0.user.status != .offline && $0.user.status != .unknown }
        let unknown = members.filter { $0.user.status == .unknown }
        let offline = members.filter { $0.user.status == .offline }
        var result: [Section] = []
        let hoisted = Dictionary(grouping: online.filter { $0.hoistRole != nil }) { $0.hoistRole! }
        for role in hoisted.keys.sorted(by: { $0.position > $1.position }) {
            result.append(Section(title: role.name, members: hoisted[role]!.sorted { $0.displayName < $1.displayName }, isOffline: false))
        }
        let rest = online.filter { $0.hoistRole == nil }.sorted { $0.displayName < $1.displayName }
        if !rest.isEmpty { result.append(Section(title: "Online", members: rest, isOffline: false)) }
        if !offline.isEmpty { result.append(Section(title: "Offline", members: offline.sorted { $0.displayName < $1.displayName }, isOffline: true)) }
        if !unknown.isEmpty { result.append(Section(title: "Presence unknown", members: unknown.sorted { $0.displayName < $1.displayName }, isOffline: false)) }
        return result
    }
}

private struct MemberRow: View {
    @Environment(AppModel.self) private var model
    var member: Member
    var offline: Bool
    @State private var hovering = false
    @State private var renaming = false
    @State private var nickname = ""
    @State private var confirmingKick = false
    @State private var confirmingBan = false
    @State private var confirmingServerMute = false
    @State private var confirmingServerDeafen = false
    @State private var timeoutNotice: String?

    var body: some View {
        HStack(spacing: 8) {
            UserProfileButton(user: member.user, member: member, size: LayoutMetrics.sidebarAvatar,
                              showsStatus: !offline, statusRing: .clear,
                              loadProfile: { await model.loadProfile(user: member.user.id) })
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(member.displayName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(member.colorRole?.color.map { Color(rgb: $0) } ?? .primary)
                        .lineLimit(1)
                    if member.user.isBot {
                        Text("APP").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.accentColor))
                    }
                }
                if member.user.status == .dnd {
                    Text(member.user.status.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                if let activity = member.user.richActivities.first?.name, !activity.isEmpty {
                    Text(activity).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                if let notice = timeoutNotice {
                    Text(notice).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                } else if let until = member.timeoutUntil, until > Date() {
                    Text("Timed out until \(until.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if member.isServerMuted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .help("Server muted")
            }
            if member.isServerDeafened {
                Image(systemName: "ear.badge.waveform")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .help("Server deafened")
            }
        }
        .opacity(offline && !hovering ? 0.7 : 1)
        .padding(.horizontal, 8)
        .frame(height: LayoutMetrics.sidebarRow)
        .background(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Change Nickname…", systemImage: "pencil") {
                nickname = member.nickname ?? ""
                renaming = true
            }
            Divider()
            Menu("Timeout") {
                ForEach(MemberTimeoutOption.all) { option in
                    Button(option.title) { applyTimeout(option) }
                }
                Divider()
                Button("Remove Timeout") { applyTimeout(nil) }
            }
            .disabled(member.id == model.currentUser?.id)
            Menu("Voice") {
                Button("Server Mute") { confirmingServerMute = true }
                    .disabled(member.isServerMuted)
                Button("Server Deafen") { confirmingServerDeafen = true }
                    .disabled(member.isServerDeafened)
                Divider()
                Button("Remove Server Mute") { Task { await applyVoiceState(mute: false, deaf: nil) } }
                    .disabled(!member.isServerMuted)
                Button("Remove Server Deafen") { Task { await applyVoiceState(mute: nil, deaf: false) } }
                    .disabled(!member.isServerDeafened)
            }
            .disabled(member.id == model.currentUser?.id)
            Menu("Roles") {
                let assignable = model.assignableRoles(guild: guildID)
                if assignable.isEmpty {
                    Button("No assignable roles") {}.disabled(true)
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
            Button("Kick Member", systemImage: "person.badge.minus", role: .destructive) {
                confirmingKick = true
            }
            .disabled(member.id == model.currentUser?.id)
            Button("Ban Member", systemImage: "hand.raised", role: .destructive) {
                confirmingBan = true
            }
            .disabled(member.id == model.currentUser?.id)
        }
        .sheet(isPresented: $renaming) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Change Nickname").font(.headline)
                TextField("Nickname", text: $nickname)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveNickname)
                Text("Leave empty to clear the server nickname.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { saveNickname() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
        .confirmationDialog("Kick \(member.displayName)?", isPresented: $confirmingKick, titleVisibility: .visible) {
            Button("Kick Member", role: .destructive) {
                Task { _ = await model.kickMember(member) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will be removed from the server and can rejoin with an invite.")
        }
        .confirmationDialog("Ban \(member.displayName)?", isPresented: $confirmingBan, titleVisibility: .visible) {
            Button("Ban Member", role: .destructive) {
                Task { _ = await model.banMember(member) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will be removed and blocked from rejoining until unbanned.")
        }
        .confirmationDialog("Server mute \(member.displayName)?", isPresented: $confirmingServerMute, titleVisibility: .visible) {
            Button("Server Mute", role: .destructive) {
                Task { await applyVoiceState(mute: true, deaf: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They stay in voice channels but cannot speak until unmuted.")
        }
        .confirmationDialog("Server deafen \(member.displayName)?", isPresented: $confirmingServerDeafen, titleVisibility: .visible) {
            Button("Server Deafen", role: .destructive) {
                Task { await applyVoiceState(mute: nil, deaf: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They stay in voice channels but cannot hear anyone until undeafened.")
        }
        .accessibilityElement(children: .contain)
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
                timeoutNotice = model.memberLoadError ?? "The roles could not be changed."
                return
            }
            timeoutNotice = adding ? "Added \(role.name)." : "Removed \(role.name)."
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
                timeoutNotice = model.memberLoadError ?? "The timeout could not be applied."
                return
            }
            timeoutNotice = option.map { "Timed out for \($0.title.lowercased())." } ?? "Timeout removed."
        }
    }

    private func applyVoiceState(mute: Bool?, deaf: Bool?) async {
        timeoutNotice = nil
        guard await model.setMemberVoiceState(member, mute: mute, deaf: deaf) else {
            timeoutNotice = model.memberLoadError ?? "The voice state could not be changed."
            return
        }
        switch (mute, deaf) {
        case (true, _): timeoutNotice = "Server muted."
        case (false, _): timeoutNotice = "Server mute removed."
        case (_, true): timeoutNotice = "Server deafened."
        default: timeoutNotice = "Server deafen removed."
        }
    }
}

/// Discord caps a timeout at 28 days; these are the durations the client offers.
struct MemberTimeoutOption: Identifiable, Hashable {
    let id: String
    let title: String
    let seconds: TimeInterval

    static let all: [MemberTimeoutOption] = [
        .init(id: "60", title: "60 seconds", seconds: 60),
        .init(id: "300", title: "5 minutes", seconds: 300),
        .init(id: "600", title: "10 minutes", seconds: 600),
        .init(id: "3600", title: "1 hour", seconds: 3600),
        .init(id: "86400", title: "1 day", seconds: 86_400),
        .init(id: "604800", title: "1 week", seconds: 604_800),
        .init(id: "2419200", title: "4 weeks", seconds: 2_419_200),
    ]

    func deadline(from now: Date) -> Date { now.addingTimeInterval(seconds) }
}
