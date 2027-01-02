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

    /// Which of loading, empty-for-this-filter, or the list is on screen, so the three
    /// crossfade instead of replacing each other in a jump.
    private var phaseKey: String {
        "\(model.friendsLoading && model.friends.isEmpty)|\(model.friends.filter { filter.includes($0.kind) }.isEmpty)|\(filter.rawValue)"
    }

    private func addFriend() {
        let input = addID
        guard AppModel.FriendTarget(input) != nil else { return }
        Task { await model.addFriend(input) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string("friends.title")).font(.title2.weight(.semibold))
            HStack {
                TextField(LocalizedString.string("friends.userIDField"), text: $addID).textFieldStyle(.roundedBorder)
                    .onSubmit(addFriend)
                Button(LocalizedString.string("friends.add"), action: addFriend)
                    .disabled(AppModel.FriendTarget(addID) == nil)
            }
            if case .id(let id)? = AppModel.FriendTarget(addID), let status = model.friendActions[id] {
                statusText(status).transition(.opacity).paneMotion(value: status, duration: 0.15)
            }
            if let notice = model.friendActionNotice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .paneMotion(value: notice, duration: 0.15)
                    .transition(.opacity)
            }
            Picker(LocalizedString.string("friends.filterLabel"), selection: $filter) {
                ForEach(Filter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }.pickerStyle(.segmented)
            let entries = model.friends.filter { filter.includes($0.kind) }
            if model.friendsLoading && model.friends.isEmpty {
                ProgressView(LocalizedString.string("friends.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else if entries.isEmpty {
                ContentUnavailableView(filter.emptyTitle, systemImage: "person.2",
                                       description: Text(LocalizedString.string("friends.empty.detail")))
                    .transition(.opacity)
            } else {
                List(entries) { entry in
                    HStack(spacing: 12) {
                        if let user = entry.user {
                            UserProfileButton(user: user, size: 36, developerMode: model.developerMode,
                                              showsStatus: user.status != .unknown,
                                              loadProfile: { await model.loadProfile(user: user.id) },
                                              note: model.note(for: user.id),
                                              saveNote: { await model.setUserNote(user.id, note: $0) },
                                              loadBadges: { await model.loadUserBadges(user.id) },
                                              loadProfileEffect: { await model.loadProfileEffect($0) },
                                              sendMessage: { await model.sendDirectMessage(to: user.id, text: $0) },
                                              extras: ProfileCardLoaders(model, user: user.id))
                            VStack(alignment: .leading) {
                                StyledName(text: entry.nickname ?? user.displayName, style: user.shownNameStyle)
                                    .fontWeight(.medium)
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
                        if let status = model.friendActions[entry.id] {
                            statusText(status).transition(.opacity).paneMotion(value: status, duration: 0.15)
                        }
                        rowActions(for: entry)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .contextMenu {
                        if let user = entry.user { UserMenuItems(model: model, user: user) }
                    }
                }
                .listStyle(.plain)
                // Let the window material show through, like the chat column.
                .scrollContentBackground(.hidden)
                .transition(.opacity)
            }
        }
        .paneMotion(value: phaseKey, duration: 0.18)
        .confirmationDialog(confirmation?.label ?? LocalizedString.string("friends.confirm"), isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { item in
            Button(item.label, role: .destructive) { Task { await model.performFriendAction(item.action, user: item.id, expectedKind: item.kind) } }
            Button(LocalizedString.string("common.cancel"), role: .cancel) {}
        } message: { item in Text(LocalizedString.string("friends.confirmDetail", item.label, String(item.id))) }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func rowActions(for entry: RelationshipEntry) -> some View {
        let busy = model.friendActions[entry.id] == .pending || model.friendActions[entry.id] == .waiting
        let kind = entry.kind.flatMap(RelationshipKind.init(rawValue:))
        Group {
            if kind == .friend {
                Button(LocalizedString.string("friends.message"), systemImage: "bubble.left") {
                    Task { await model.messageFriend(entry.id) }
                }
                .labelStyle(.iconOnly)
                .help(LocalizedString.string("friends.message"))
            } else if kind == .incoming {
                Button(LocalizedString.string("friends.accept")) {
                    Task { await model.performFriendAction(.accept, user: entry.id) }
                }
            }
        }
        .buttonStyle(.borderless).handPointer()
        .disabled(busy)

        if kind != nil || model.developerMode {
            Menu {
                if let kind {
                    Group {
                        Button(LocalizedString.string(kind.removeKey), role: kind == .blocked ? nil : .destructive) {
                            confirm(.remove, key: kind.removeKey, for: entry)
                        }
                        if kind != .blocked {
                            Button(LocalizedString.string("friends.block"), role: .destructive) {
                                confirm(.block, key: "friends.block", for: entry)
                            }
                        }
                        if entry.ignored {
                            Button(LocalizedString.string("friends.unignore")) {
                                confirm(.unignore, key: "friends.unignore", for: entry)
                            }
                        } else {
                            Button(LocalizedString.string("friends.ignore")) {
                                confirm(.ignore, key: "friends.ignore", for: entry)
                            }
                        }
                    }
                    .disabled(busy)
                }
                if model.developerMode {
                    Button(LocalizedString.string("friends.copyID")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(entry.id), forType: .string)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(LocalizedString.string("friends.actions", entry.nickname ?? entry.user?.displayName ?? String(entry.id)))
        }
    }

    private enum RelationshipKind: UInt64 {
        case friend = 1, blocked, incoming, outgoing

        var removeKey: String {
            switch self {
            case .friend: "friends.remove"
            case .blocked: "friends.unblock"
            case .incoming: "friends.reject"
            case .outgoing: "friends.cancelRequest"
            }
        }
    }

    private func confirm(_ action: FriendAction, key: String, for entry: RelationshipEntry) {
        confirmation = Confirmation(id: entry.id, action: action, label: LocalizedString.string(key), kind: entry.kind)
    }
    @ViewBuilder private func statusText(_ status: AppModel.FriendActionStatus) -> some View {
        switch status {
        case .pending: ProgressView().controlSize(.small)
        case .waiting: Text(LocalizedString.string("friends.waiting")).font(.caption).foregroundStyle(.secondary)
        case .failed(let message): Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
