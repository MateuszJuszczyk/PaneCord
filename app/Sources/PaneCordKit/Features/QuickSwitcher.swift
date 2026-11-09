import SwiftUI

/// ⌘K: jump to any channel or DM.
struct QuickSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    var body: some View {
        let entries = model.switcherEntries(matching: query)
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
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            Button { highlighted = index; open(entries) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.isDM ? "at" : entry.kind?.symbol ?? "number")
                                        .frame(width: 18).foregroundStyle(.secondary)
                                    Text(entry.title).font(.system(size: 14, weight: entry.hasUnread ? .semibold : .regular))
                                    Spacer()
                                    Text(entry.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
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
    }

    private func open(_ entries: [AppModel.SwitcherEntry]) {
        guard entries.indices.contains(highlighted) else { return }
        let id = entries[highlighted].id
        dismiss()
        Task { await model.open(channel: id) }
    }
}
