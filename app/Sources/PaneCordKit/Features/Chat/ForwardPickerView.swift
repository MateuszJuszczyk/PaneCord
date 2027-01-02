import SwiftUI

/// Destination picker for forwarding one loaded message. Only channels already known
/// to the local projection are offered; opening an unvisited server first is explicit.
struct ForwardPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var message: Message
    @State private var query = ""
    @State private var targets: [Target] = []
    @State private var isLoading = true
    @State private var sending: Snowflake?
    @State private var error: String?

    struct Target: Identifiable, Hashable {
        let id: Snowflake
        let title: String
        let subtitle: String
        let symbol: String
    }

    private var filtered: [Target] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return targets }
        return targets.filter {
            $0.title.localizedCaseInsensitiveContains(value) || $0.subtitle.localizedCaseInsensitiveContains(value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedString.string("chat.forward.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField(LocalizedString.string("chat.forward.search"), text: $query)
                .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if isLoading {
                HStack { ProgressView().controlSize(.small); Text(LocalizedString.string("chat.forward.loading")).font(.callout) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if filtered.isEmpty {
                ContentUnavailableView(LocalizedString.string("chat.forward.emptyTitle"), systemImage: "arrowshape.turn.up.right",
                                       description: Text(LocalizedString.string("chat.forward.openServer")))
                    .frame(minHeight: 160)
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered) { target in
                            Button {
                                send(to: target)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: target.symbol)
                                        .frame(width: 18)
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(target.title).font(.callout.weight(.medium)).lineLimit(1)
                                        Text(target.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    if sending == target.id { ProgressView().controlSize(.small) }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plainHand)
                            .disabled(sending != nil)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .padding(16)
        .frame(width: 420)
        .task { await load() }
    }

    private func load() async {
        var result: [Target] = []
        for dm in model.privateChannels where dm.id != message.channelID {
            result.append(Target(id: dm.id, title: dm.displayName,
                                 subtitle: dm.isGroup ? LocalizedString.string("chat.forward.groupDM")
                                     : LocalizedString.string("chat.forward.directMessage"),
                                 symbol: dm.isGroup ? "person.3" : "person"))
        }
        for guild in model.allGuilds {
            let policy = await model.service.channelVisibilities(guild: guild.id)
            let listing = await model.service.projectedChannels(guild: guild.id)
            let channels = listing?.channels ?? model.channelsByGuild[guild.id] ?? []
            for channel in channels
            where (channel.kind == .text || channel.kind == .announcement)
                && channel.id != message.channelID
                && policy[channel.id] != .denied {
                result.append(Target(id: channel.id, title: "#\(channel.name)", subtitle: guild.name, symbol: "number"))
            }
        }
        targets = result.sorted {
            if $0.subtitle != $1.subtitle { return $0.subtitle.localizedStandardCompare($1.subtitle) == .orderedAscending }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        isLoading = false
    }

    private func send(to target: Target) {
        guard sending == nil else { return }
        sending = target.id
        error = nil
        Task {
            if await model.forward(message, to: target.id) {
                dismiss()
            } else {
                error = LocalizedString.string("chat.forward.failed")
                sending = nil
            }
        }
    }
}
