import SwiftUI

/// ⌘K: jump to any channel or DM.
struct QuickSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var index = QuickSwitcherIndex()
    @State private var query = ""
    @State private var openTask: Task<Void, Never>?
    @State private var openGeneration = 0
    @State private var openError: String?
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    var body: some View {
        let entries = index.matches(query)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(.secondary)
                TextField("Where would you like to go?", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20, weight: .medium))
                    .focused($focused)
                    .onSubmit { open(entries) }
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(entries.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .onKeyPress(.escape) { dismiss(); return .handled }
            }
            .padding(18)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(query.isEmpty ? "UNREAD & RECENT" : "RESULTS")
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                        if index.isLoading {
                            ProgressView("Preparing channels…").padding(10)
                        } else if entries.isEmpty {
                            Text(query.isEmpty ? "No channels available" : "No matching channels")
                                .foregroundStyle(.secondary).padding(10)
                        }
                        if index.isPartial {
                            Text("Some servers have not supplied channel information yet.")
                                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                        }
                        if let openError {
                            Text(openError).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                        }
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            Button { highlighted = index; open(entries) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.isDM ? "at" : entry.kind?.symbol ?? "number")
                                        .frame(width: 18).foregroundStyle(.secondary)
                                    Text(entry.title).lineLimit(1).font(.system(size: 14, weight: entry.hasUnread ? .semibold : .regular))
                                    Spacer()
                                    Text(entry.subtitle).lineLimit(1).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(index == highlighted ? model.appearance.accent.color.opacity(0.22) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
            .frame(height: 340)
            HStack(spacing: 14) {
                Label("navigate", systemImage: "arrow.up.arrow.down")
                Label("open", systemImage: "return")
                Label("close", systemImage: "escape")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(10)
        }
        .frame(width: 560)
        .onChange(of: query) { highlighted = 0 }
        .onAppear { focused = true }
        .task {
            await index.build(service: model.service, guilds: model.allGuilds, cached: model.channelsByGuild, privateChannels: model.privateChannels)
        }
        .onDisappear { index.cancel(); openGeneration += 1; openTask?.cancel() }
    }

    private func open(_ entries: [QuickSwitcherIndex.Entry]) {
        guard entries.indices.contains(highlighted) else { return }
        let entry = entries[highlighted]
        openGeneration += 1
        let generation = openGeneration
        openTask?.cancel()
        openError = nil
        openTask = Task { @MainActor in
            let targetScope: SidebarScope = entry.guildID.map { .guild($0) } ?? .home
            if model.scope != targetScope {
                await model.select(scope: targetScope)
            }
            guard !Task.isCancelled, generation == openGeneration, model.scope == targetScope else { return }
            let available: Bool
            if let guild = entry.guildID {
                let selection = model.selectedChannelID
                let listing = await model.service.projectedChannels(guild: guild)
                let policy = await model.service.channelVisibilities(guild: guild)
                guard !Task.isCancelled, generation == openGeneration, model.scope == targetScope, model.selectedChannelID == selection else { return }
                if listing?.threads.contains(where: { $0.id == entry.id }) == true {
                    await model.refreshProjectedChannels(guild: guild)
                    guard !Task.isCancelled, generation == openGeneration, model.scope == targetScope, model.selectedChannelID == selection else { return }
                }
                available = listing?.guildExists != false && policy[entry.id] != .denied && ((model.channelsByGuild[guild] ?? []).contains { $0.id == entry.id } || listing?.threads.contains { $0.id == entry.id } == true)
            } else {
                available = model.privateChannels.contains { $0.id == entry.id }
            }
            guard available else {
                openError = "That channel is no longer available. Choose another result."
                return
            }
            await model.select(channel: entry.id)
            guard !Task.isCancelled, generation == openGeneration, model.scope == targetScope, model.selectedChannelID == entry.id else { return }
            dismiss()
        }
    }
}
