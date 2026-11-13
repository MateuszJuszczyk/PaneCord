import SwiftUI

struct ThreadsView: View {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @State private var list: ThreadListModel
    @State private var kind: ThreadListKind = .active
    @State private var retry = 0
    @State private var reloadID = 0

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
                        Button(thread.name) {
                            Task { await model.openThread(thread, parent: list.parent, guild: list.guild) }
                            isPresented = false
                        }.buttonStyle(.plain)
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
        .onDisappear { list.cancel() }
    }
}
