import SwiftUI

struct ThreadsView: View {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @State private var list: ThreadListModel
    @State private var kind: ThreadListKind = .active
    @State private var retry = 0
    @State private var reloadID = 0
    @State private var membershipTasks: [Snowflake: Task<Void, Never>] = [:]
    @State private var leaving: Channel?
    @State private var confirmLeave = false

    init(guild: Snowflake, parent: Snowflake, service: any DiscordClientService, isPresented: Binding<Bool>) {
        _isPresented = isPresented
        _list = State(initialValue: ThreadListModel(service: service, guild: guild, parent: parent))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Threads").font(.headline).padding()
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
                                    ProgressView().controlSize(.mini).accessibilityLabel("Updating thread membership")
                                }
                                Menu {
                                    Button("Join thread") { changeMembership(thread, join: true) }
                                    Button("Leave thread…") { leaving = thread; confirmLeave = true }
                                } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).fixedSize()
                                .accessibilityLabel("Actions for \(thread.name)")
                                .disabled(list.loading || membershipTasks[thread.id] != nil || model.threadActions[thread.id] == .pending || !model.canChangeThreadMembership(thread, parent: list.parent, guild: list.guild))
                            }
                            if let status = model.threadActions[thread.id] {
                                switch status {
                                case .pending: EmptyView()
                                case .accepted:
                                    Text("Request accepted. Membership is updated by the server.").font(.caption).foregroundStyle(.secondary)
                                case .failed(let error):
                                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }.padding(.vertical, 3)
                    }
                    if let error = list.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Couldn’t load threads").font(.headline)
                            Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                            Button("Retry") { retry += 1 }
                        }.padding(.vertical, 8)
                    }
                    if list.canLoadMore && list.error == nil {
                        Button { retry += 1 } label: {
                            if list.loading { ProgressView("Loading threads…").controlSize(.small) } else { Text("Load more") }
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
        .confirmationDialog("Leave this thread?", isPresented: $confirmLeave, titleVisibility: .visible) {
            if let leaving { Button("Leave thread", role: .destructive) { changeMembership(leaving, join: false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You may need an invitation to rejoin a private thread.")
        }
        .onDisappear {
            list.cancel()
            for task in membershipTasks.values { task.cancel() }
            membershipTasks = [:]
        }
    }
    private func changeMembership(_ thread: Channel, join: Bool) {
        guard membershipTasks[thread.id] == nil else { return }
        let requestedKind = kind
        membershipTasks[thread.id] = Task {
            let accepted = await model.setThreadMembership(thread, parent: list.parent, guild: list.guild, join: join)
            guard !Task.isCancelled else { return }
            if accepted && kind == requestedKind { await list.reload(requestedKind) }
            membershipTasks[thread.id] = nil
        }
    }
}
