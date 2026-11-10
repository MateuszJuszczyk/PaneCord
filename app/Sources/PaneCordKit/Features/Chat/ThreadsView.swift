import SwiftUI

struct ThreadsView: View {
    let guild: Snowflake
    let parent: Snowflake
    let service: any DiscordClientService
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @State private var threads: [Channel] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Threads").font(.headline).padding()
            Divider()
            if loading {
                ProgressView("Loading threads…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                VStack(spacing: 12) {
                    Text("Couldn’t load threads").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if threads.isEmpty {
                ContentUnavailableView("No active threads", systemImage: "number.square", description: Text("Active threads in this channel will appear here."))
            } else {
                List(threads) { thread in
                    Button(thread.name) {
                        Task { await model.openThread(thread, parent: parent, guild: guild) }
                        isPresented = false
                    }.buttonStyle(.plain)
                }
            }
        }
        .frame(width: 420, height: 520)
        .task(id: retry) {
            loading = true
            error = nil
            do {
                let result = try await service.activeThreads(guild: guild, parent: parent)
                try Task.checkCancellation()
                threads = result
            } catch {
                if Task.isCancelled { return }
                self.error = ServiceErrorMessage.text(error)
            }
            loading = false
        }
    }
}
