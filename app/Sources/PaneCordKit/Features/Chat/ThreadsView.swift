import SwiftUI

struct ThreadsView: View {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @State private var creatingStandalone = false
    @State private var list: ThreadListModel
    @State private var kind: ThreadListKind = .active
    @State private var retry = 0
    @State private var reloadID = 0
    @State private var membershipTasks: [Snowflake: Task<Void, Never>] = [:]
    @State private var leaving: Channel?
    @State private var confirmLeave = false
    @State private var renaming: Channel?
    @State private var participantsOf: Snowflake?
    @State private var renameDraft = ""
    /// Rosters the gateway has named, keyed by thread id. A thread whose roster never
    /// arrived simply shows no count.
    @State private var rosters: [Snowflake: ThreadRoster] = [:]
    @FocusState private var renameFocused: Bool

    init(guild: Snowflake, parent: Snowflake, service: any DiscordClientService, isPresented: Binding<Bool>) {
        _isPresented = isPresented
        _list = State(initialValue: ThreadListModel(service: service, guild: guild, parent: parent))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(LocalizedString.string("chat.threads.title")).font(.headline)
                Spacer()
                if model.selectedChannel?.kind == .text, model.selectedChannel?.threadKind == nil, model.service is any ThreadAdministrationService {
                    Button(LocalizedString.string("chat.threads.new")) { creatingStandalone = true }
                }
            }.padding()
            Picker(LocalizedString.string("chat.threads.title"), selection: $kind) {
                ForEach(ThreadListKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom)
            Divider()
            if list.loading && list.threads.isEmpty {
                ProgressView(LocalizedString.string("chat.threads.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else if list.threads.isEmpty && list.error == nil {
                ContentUnavailableView(LocalizedString.string("chat.threads.emptyTitle"), systemImage: "number.square", description: Text(kind == .active ? LocalizedString.string("chat.threads.emptyActive") : LocalizedString.string("chat.threads.emptyArchive")))
                    .transition(.opacity)
            } else {
                List {
                    ForEach(list.threads) { thread in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Button(thread.name) {
                                    Task { await model.openThread(thread, parent: list.parent, guild: list.guild) }
                                    isPresented = false
                                }.buttonStyle(.plainHand).frame(maxWidth: .infinity, alignment: .leading)
                                if model.threadActions[thread.id] == .pending {
                                    ProgressView().controlSize(.mini).accessibilityLabel(LocalizedString.string("chat.threads.updating"))
                                }
                                Menu {
                                    Button(LocalizedString.string("chat.threads.rename")) { renaming = thread; renameDraft = thread.name; renameFocused = true }
                                    if let archived = thread.threadArchived {
                                        Button(LocalizedString.string(archived ? "chat.threads.unarchive" : "chat.threads.archive")) { changeThread(thread, action: .archive(!archived)) }
                                    } else {
                                        Button(LocalizedString.string("chat.threads.archiveUnavailable")) {}.disabled(true)
                                    }
                                    if model.canModerateThreads(in: thread.guildID) {
                                        let locked = thread.threadLocked == true
                                        Button(LocalizedString.string(locked ? "chat.threads.unlock" : "chat.threads.lock")) { changeThread(thread, action: .lock(!locked)) }
                                    }
                                    Divider()
                                    if thread.isThreadMember {
                                        Button(LocalizedString.string("chat.threads.leave")) { leaving = thread; confirmLeave = true }
                                    } else {
                                        Button(LocalizedString.string("chat.threads.join")) { changeMembership(thread, join: true) }
                                    }
                                } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).fixedSize()
                                .accessibilityLabel(LocalizedString.string("chat.threads.actions", thread.name))
                                .disabled(list.loading || membershipTasks[thread.id] != nil || model.threadActions[thread.id] == .pending || !model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild))
                            }
                            Button {
                                participantsOf = thread.id
                            } label: {
                                if let roster = rosters[thread.id], !roster.isEmpty {
                                    Text(LocalizedString.string("threads.rosterCount", roster.displayCount))
                                } else {
                                    Text(LocalizedString.string("chat.threads.participants"))
                                }
                            }
                            .buttonStyle(.link).font(.caption)
                            .popover(isPresented: Binding(get: { participantsOf == thread.id }, set: { if !$0 && participantsOf == thread.id { participantsOf = nil } }),
                                     arrowEdge: .trailing) {
                                ThreadParticipantsView(thread: thread.id)
                            }
                            if renaming?.id == thread.id {
                                TextField(LocalizedString.string("chat.threads.nameField"), text: $renameDraft)
                                    .textFieldStyle(.roundedBorder).focused($renameFocused).transition(.opacity)
                                    .accessibilityLabel(LocalizedString.string("chat.threads.newNameField"))
                                    .onSubmit { saveName(thread) }
                                HStack {
                                    Button(LocalizedString.string("common.cancel")) { renaming = nil }
                                    Spacer()
                                    Button(LocalizedString.string("chat.threads.saveName")) { saveName(thread) }
                                        .disabled(!validName || membershipTasks[thread.id] != nil || !model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild))
                                }
                            }
                            if let status = model.threadActions[thread.id] {
                                switch status {
                                case .pending: EmptyView()
                                case .accepted:
                                    Text(LocalizedString.string("chat.threads.requestAccepted")).font(.caption).foregroundStyle(.secondary).transition(.opacity)
                                case .failed(let error):
                                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).transition(.opacity)
                                }
                            }
                        }.padding(.vertical, 3)
                    }
                    if let error = list.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(LocalizedString.string("chat.threads.loadFailed")).font(.headline)
                            Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                            Button(LocalizedString.string("common.retry")) { retry += 1 }
                        }.padding(.vertical, 8)
                    }
                    if list.canLoadMore && list.error == nil {
                        Button { retry += 1 } label: {
                            if list.loading { ProgressView(LocalizedString.string("chat.threads.loading")).controlSize(.small) } else { Text(LocalizedString.string("common.loadMore")) }
                        }.disabled(list.loading)
                    }
                }.transition(.opacity)
            }
            if let notice = list.paginationNotice {
                VStack(alignment: .leading, spacing: 8) {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                    Button(LocalizedString.string("common.reload")) { reloadID += 1 }
                }.padding().transition(.opacity)
            }
        }
        .paneMotion(value: "\(list.loading && list.threads.isEmpty)|\(list.threads.isEmpty && list.error == nil)|\(list.paginationNotice ?? "")|\(renaming?.id ?? 0)", duration: 0.18)
        .frame(width: 420, height: 520)
        .task(id: "\(kind.rawValue)-\(reloadID)") { await list.reload(kind) }
        .task(id: retry) { if retry > 0 { await list.load() } }
        .task(id: list.threads.map(\.id)) { await loadRosters() }
        .confirmationDialog(LocalizedString.string("chat.threads.leaveTitle"), isPresented: $confirmLeave, titleVisibility: .visible) {
            if let leaving { Button(LocalizedString.string("chat.threads.leaveConfirm"), role: .destructive) { changeMembership(leaving, join: false) } }
            Button(LocalizedString.string("common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("chat.threads.privateHint"))
        }
        .sheet(isPresented: $creatingStandalone, onDismiss: { reloadID += 1 }) {
            if let parent = model.selectedChannel, parent.id == list.parent { StandaloneThreadView(parent: parent) }
        }
        .onChange(of: kind) { _, _ in renaming = nil }
        .onDisappear {
            list.cancel()
            for task in membershipTasks.values { task.cancel() }
            membershipTasks = [:]
        }
    }
    private var validName: Bool { (1...100).contains(renameDraft.unicodeScalars.count) }
    private func saveName(_ thread: Channel) {
        guard validName, membershipTasks[thread.id] == nil, model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild) else { return }
        let name = renameDraft
        renaming = nil
        changeThread(thread, action: .rename(name))
    }
    /// Reads the roster of every listed thread once. A thread whose roster never arrived
    /// stays absent rather than showing a zero, because zero would claim the thread is empty.
    private func loadRosters() async {
        for thread in list.threads where rosters[thread.id] == nil {
            if let roster = await model.threadRoster(thread: thread.id) {
                rosters[thread.id] = roster
            }
        }
    }

    private func changeMembership(_ thread: Channel, join: Bool) {
        changeThread(thread, action: .membership(join))
    }
    private func changeThread(_ thread: Channel, action: AppModel.ThreadAction) {
        guard membershipTasks[thread.id] == nil else { return }
        let requestedKind = kind
        membershipTasks[thread.id] = Task {
            let accepted = await model.performThreadAction(action, thread: thread, parent: list.parent, guild: list.guild)
            guard !Task.isCancelled else { return }
            if accepted && kind == requestedKind { await list.reload(requestedKind) }
            membershipTasks[thread.id] = nil
        }
    }
}
