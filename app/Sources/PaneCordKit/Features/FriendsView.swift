import SwiftUI
import AppKit

struct FriendsView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .friends
    @State private var addID = ""
    @State private var confirmation: Confirmation?
    struct Confirmation: Identifiable { let id: Snowflake; let action: FriendAction; let label: String; let kind: UInt64? }

    enum Filter: String, CaseIterable, Identifiable {
        case friends = "Friends", incoming = "Incoming", outgoing = "Outgoing", blocked = "Blocked", unknown = "Other"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .friends: LocalizedString.string("friends.filter.friends")
            case .incoming: LocalizedString.string("friends.filter.incoming")
            case .outgoing: LocalizedString.string("friends.filter.outgoing")
            case .blocked: LocalizedString.string("friends.filter.blocked")
            case .unknown: LocalizedString.string("friends.filter.other")
            }
        }
        var emptyTitle: String {
            switch self {
            case .friends: LocalizedString.string("friends.empty.friends")
            case .incoming: LocalizedString.string("friends.empty.incoming")
            case .outgoing: LocalizedString.string("friends.empty.outgoing")
            case .blocked: LocalizedString.string("friends.empty.blocked")
            case .unknown: LocalizedString.string("friends.empty.other")
            }
        }
        func includes(_ kind: UInt64?) -> Bool {
            switch self {
            case .friends: kind == 1
            case .incoming: kind == 3
            case .outgoing: kind == 4
            case .blocked: kind == 2
            case .unknown: kind == nil || ![1, 2, 3, 4].contains(kind!)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string("friends.title")).font(.title2.weight(.semibold))
            HStack {
                TextField(LocalizedString.string("friends.userIDField"), text: $addID).textFieldStyle(.roundedBorder)
                Button(LocalizedString.string("friends.add")) {
                    guard let id = UInt64(addID), id > 0 else { return }
                    Task { await model.performFriendAction(.add, user: id) }
                }.disabled(UInt64(addID) == nil || UInt64(addID) == 0)
            }
            if let id = UInt64(addID), let status = model.friendActions[id] { statusText(status) }
            if let notice = model.friendActionNotice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            Picker(LocalizedString.string("friends.filterLabel"), selection: $filter) {
                ForEach(Filter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }.pickerStyle(.segmented)
            let entries = model.friends.filter { filter.includes($0.kind) }
            if model.friendsLoading && model.friends.isEmpty {
                ProgressView(LocalizedString.string("friends.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView(filter.emptyTitle, systemImage: "person.2",
                                       description: Text(LocalizedString.string("friends.empty.detail")))
            } else {
                List(entries) { entry in
                    HStack(spacing: 12) {
                        if let user = entry.user {
                            UserProfileButton(user: user, size: 36, showsStatus: user.status != .unknown,
                                              loadProfile: { await model.loadProfile(user: user.id) },
                                              note: model.note(for: user.id),
                                              saveNote: { await model.setUserNote(user.id, note: $0) },
                                              loadBadges: { await model.loadUserBadges(user.id) },
                                              loadProfileEffect: { await model.loadProfileEffect($0) })
                            VStack(alignment: .leading) {
                                Text(entry.nickname ?? user.displayName).fontWeight(.medium)
                                if user.status != .unknown { Text(user.status.label).font(.caption).foregroundStyle(.secondary) }
                            }
                        } else {
                            Image(systemName: "person.crop.circle").font(.system(size: 32)).foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(entry.nickname ?? LocalizedString.string("friends.userFallback", String(entry.id)))
                                if entry.nickname != nil {
                                    Text(LocalizedString.string("friends.userFallback", String(entry.id)))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if let status = model.friendActions[entry.id] { statusText(status) }
                        Group {
                        if entry.kind == 1 { Button(LocalizedString.string("friends.message")) { Task { await model.messageFriend(entry.id) } } }
                        if entry.kind == 3 { Button(LocalizedString.string("friends.accept")) { Task { await model.performFriendAction(.accept, user: entry.id) } } }
                        if let kind = entry.kind, [1, 2, 3, 4].contains(kind) {
                            let label = kind == 1 ? LocalizedString.string("friends.remove")
                                : kind == 2 ? LocalizedString.string("friends.unblock")
                                : kind == 3 ? LocalizedString.string("friends.reject")
                                : LocalizedString.string("friends.cancelRequest")
                            Button(label) { confirmation = Confirmation(id: entry.id, action: .remove, label: label, kind: entry.kind) }
                            if kind != 2 {
                                Button(LocalizedString.string("friends.block")) {
                                    confirmation = Confirmation(id: entry.id, action: .block,
                                                                label: LocalizedString.string("friends.block"), kind: entry.kind)
                                }
                            }
                            // Ignoring hides a user's messages without blocking them, so it
                            // is offered for every relationship kind, blocked included.
                            if entry.ignored {
                                Button(LocalizedString.string("friends.unignore")) {
                                    confirmation = Confirmation(id: entry.id, action: .unignore,
                                                                label: LocalizedString.string("friends.unignore"), kind: entry.kind)
                                }
                            } else {
                                Button(LocalizedString.string("friends.ignore")) {
                                    confirmation = Confirmation(id: entry.id, action: .ignore,
                                                                label: LocalizedString.string("friends.ignore"), kind: entry.kind)
                                }
                            }
                        }
                        }.disabled(model.friendActions[entry.id] == .pending || model.friendActions[entry.id] == .waiting)
                        if model.developerMode {
                            Button(LocalizedString.string("friends.copyID")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(entry.id), forType: .string) }
                        }
                    }
                    .padding(.vertical, 4)
                }.listStyle(.plain)
            }
        }
        .confirmationDialog(confirmation?.label ?? LocalizedString.string("friends.confirm"), isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { item in
            Button(item.label, role: .destructive) { Task { await model.performFriendAction(item.action, user: item.id, expectedKind: item.kind) } }
        } message: { item in Text(LocalizedString.string("friends.confirmDetail", item.label, String(item.id))) }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    @ViewBuilder private func statusText(_ status: AppModel.FriendActionStatus) -> some View {
        switch status {
        case .pending: ProgressView().controlSize(.small)
        case .waiting: Text(LocalizedString.string("friends.waiting")).font(.caption).foregroundStyle(.secondary)
        case .failed(let message): Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
