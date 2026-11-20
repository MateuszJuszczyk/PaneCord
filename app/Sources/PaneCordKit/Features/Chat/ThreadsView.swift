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
                    Button("New thread…") { creatingStandalone = true }
                }
            }.padding()
            Picker("Thread list", selection: $kind) {
                ForEach(ThreadListKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom)
            Divider()
            if list.loading && list.threads.isEmpty {
                ProgressView("Loading threads…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if list.threads.isEmpty && list.error == nil {
                ContentUnavailableView("No threads", systemImage: "number.square", description: Text(kind == .active ? "Active threads in this channel will appear here." : "No accessible threads were returned for this archive."))
            } else {
                List {
                    ForEach(list.threads) { thread in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Button(thread.name) {
                                    Task { await model.openThread(thread, parent: list.parent, guild: list.guild) }
                                    isPresented = false
                                }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
                                if model.threadActions[thread.id] == .pending {
                                    ProgressView().controlSize(.mini).accessibilityLabel("Updating thread")
                                }
                                Menu {
                                    Button("Rename thread…") { renaming = thread; renameDraft = thread.name; renameFocused = true }
                                    if let archived = thread.threadArchived {
                                        Button(archived ? "Unarchive thread" : "Archive thread") { changeThread(thread, action: .archive(!archived)) }
                                    } else {
                                        Button("Archive status unavailable") {}.disabled(true)
                                    }
                                    if model.service is any ThreadAdministrationService {
                                        Button("Lock thread") { changeThread(thread, action: .lock(true)) }
                                        Button("Unlock thread") { changeThread(thread, action: .lock(false)) }
                                    }
                                    Divider()
                                    if thread.isThreadMember {
                                        Button("Leave thread…") { leaving = thread; confirmLeave = true }
                                    } else {
                                        Button("Join thread") { changeMembership(thread, join: true) }
                                    }
                                } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).fixedSize()
                                .accessibilityLabel("Actions for \(thread.name)")
                                .disabled(list.loading || membershipTasks[thread.id] != nil || model.threadActions[thread.id] == .pending || !model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild))
                            }
                            if let roster = rosters[thread.id], !roster.isEmpty {
                                Text(LocalizedString.string("threads.rosterCount", roster.displayCount))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if renaming?.id == thread.id {
                                TextField("Thread name", text: $renameDraft)
                                    .textFieldStyle(.roundedBorder).focused($renameFocused)
                                    .accessibilityLabel("New thread name")
                                    .onSubmit { saveName(thread) }
                                HStack {
                                    Button("Cancel") { renaming = nil }
                                    Spacer()
                                    Button("Save name") { saveName(thread) }
                                        .disabled(!validName || membershipTasks[thread.id] != nil || !model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild))
                                }
                            }
                            if let status = model.threadActions[thread.id] {
                                switch status {
                                case .pending: EmptyView()
                                case .accepted:
                                    Text(LocalizedString.string("chat.threads.requestAccepted")).font(.caption).foregroundStyle(.secondary)
                                case .failed(let error):
                                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }.padding(.vertical, 3)
                    }
                    if let error = list.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(LocalizedString.string("chat.threads.loadFailed")).font(.headline)
                            Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                            Button("Retry") { retry += 1 }
                        }.padding(.vertical, 8)
                    }
                    if list.canLoadMore && list.error == nil {
                        Button { retry += 1 } label: {
                            if list.loading { ProgressView(LocalizedString.string("chat.threads.loading")).controlSize(.small) } else { Text(LocalizedString.string("common.loadMore")) }
                        }.disabled(list.loading)
                    }
                }
            }
            if let notice = list.paginationNotice {
                VStack(alignment: .leading, spacing: 8) {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                    Button("Reload") { reloadID += 1 }
                }.padding()
            }
        }
        .frame(width: 420, height: 520)
        .task(id: "\(kind.rawValue)-\(reloadID)") { await list.reload(kind) }
        .task(id: retry) { if retry > 0 { await list.load() } }
        .task(id: list.threads.map(\.id)) { await loadRosters() }
        .confirmationDialog("Leave this thread?", isPresented: $confirmLeave, titleVisibility: .visible) {
            if let leaving { Button("Leave thread", role: .destructive) { changeMembership(leaving, join: false) } }
            Button("Cancel", role: .cancel) {}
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
