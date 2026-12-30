import SwiftUI

/// ⌘K: jump to any channel or DM. Stays in the window while closed, drawn but transparent, so
/// opening it only has to reveal it.
struct QuickSwitcher: View {
    @Environment(AppModel.self) private var model
    let index: QuickSwitcherIndex
    let isPresented: Bool
    let onClose: () -> Void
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
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField(LocalizedString.string("switcher.placeholder"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.medium))
                    .focused($focused)
                    // Out of the Tab order while closed.
                    .disabled(!isPresented)
                    .onSubmit { open(entries) }
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(entries.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .onKeyPress(.escape) { onClose(); return .handled }
            }
            .padding(18)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(query.isEmpty
                             ? LocalizedString.string("switcher.sectionRecent")
                             : LocalizedString.string("switcher.sectionResults"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                        if index.isLoading {
                            ProgressView(LocalizedString.string("switcher.preparing")).padding(10)
                        } else if entries.isEmpty {
                            Text(query.isEmpty
                                 ? LocalizedString.string("switcher.empty")
                                 : LocalizedString.string("switcher.noMatches"))
                                .foregroundStyle(.secondary).padding(10)
                        }
                        if index.isPartial {
                            Text(LocalizedString.string("switcher.partial"))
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
                                    Text(entry.title).lineLimit(1).font(.body.weight(entry.hasUnread ? .semibold : .regular))
                                    Spacer()
                                    Text(entry.subtitle).lineLimit(1).font(.callout).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .hoverHighlight(
                                    cornerRadius: LayoutMetrics.innerRadius(20, inset: 8),
                                    isSelected: index == highlighted,
                                    selectedFill: model.appearance.accent.selectionFill
                                )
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
                Label(LocalizedString.string("switcher.hint.navigate"), systemImage: "arrow.up.arrow.down")
                Label(LocalizedString.string("switcher.hint.open"), systemImage: "return")
                Label(LocalizedString.string("switcher.hint.close"), systemImage: "escape")
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .padding(10)
        }
        .frame(width: 560)
        .onChange(of: query) { highlighted = 0 }
        .onChange(of: isPresented, initial: true) { _, presented in
            if presented {
                // The field is enabled in this update; it can take focus in the next one.
                Task { @MainActor in focused = true }
            } else {
                reset()
            }
        }
        .task(id: isPresented) {
            guard isPresented else { return }
            await index.build(service: model.service, guilds: model.allGuilds, cached: model.channelsByGuild, privateChannels: model.privateChannels)
        }
        .onDisappear { reset() }
    }

    private func reset() {
        index.cancel()
        openGeneration += 1
        openTask?.cancel()
        openError = nil
        query = ""
        highlighted = 0
        focused = false
    }

    private func open(_ entries: [QuickSwitcherIndex.Entry]) {
        guard entries.indices.contains(highlighted) else { return }
        let entry = entries[highlighted]
        openGeneration += 1
        let generation = openGeneration
        openTask?.cancel()
        openError = nil
        let intent = model.beginNavigationIntent()
        openTask = Task { @MainActor in
            let result = await QuickSwitcherNavigation.open(entry, model: model, intent: intent)
            guard !Task.isCancelled, generation == openGeneration, model.navigationIntent == intent else { return }
            switch result {
            case .opened: onClose()
            case .unavailable: openError = LocalizedString.string("switcher.unavailable")
            case .superseded: break
            }
        }
    }
}
