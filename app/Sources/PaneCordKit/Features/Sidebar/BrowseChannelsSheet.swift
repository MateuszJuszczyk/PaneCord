import AppKit
import SwiftUI

/// "Browse Channels" and "Hide Muted Channels" in a server menu.
struct ChannelListMenuItems: View {
    let model: AppModel
    let guild: Snowflake
    let browse: () -> Void

    var body: some View {
        if model.hasListableChannels(in: guild) {
            Button(LocalizedString.string("sidebar.browse.menu"), systemImage: "list.bullet.indent", action: browse)
            Toggle(LocalizedString.string("sidebar.browse.hideMuted"), isOn: Binding(
                get: { model.channelList.hidingMuted.contains(guild) },
                set: { value in withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .paneStandard) { model.channelList.setHidingMuted(value, guild: guild) } }))
        }
    }
}

/// "Remove from Channel List" and its way back, in a channel or category menu.
struct ChannelListItem: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        // The open channel stays listed, so it cannot be removed from under the user.
        Button(LocalizedString.string("sidebar.browse.remove"), systemImage: "eye.slash") {
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .paneStandard) { model.channelList.setRemoved(channel.id, guild: channel.guildID, true) }
        }
        .disabled(channel.id == model.selectedChannelID)
    }
}

/// Every channel of a server with a switch for whether the sidebar lists it.
struct BrowseChannelsSheet: View {
    let guild: Snowflake
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sections: [(category: Channel?, channels: [Channel])] {
        let all = (model.channelsByGuild[guild] ?? []).filter { $0.threadKind == nil }.sorted(by: Channel.listedBefore)
        var result: [(Channel?, [Channel])] = [(nil, all.filter { $0.kind != .category && $0.parentID == nil })]
        for category in all where category.kind == .category { result.append((category, all.filter { $0.parentID == category.id })) }
        return result.filter { $0.0 != nil || !$0.1.isEmpty }
    }

    var body: some View {
        let hiddenCount = model.channelList.removed[guild]?.count ?? 0
        VStack(spacing: 0) {
            HStack {
                Text(LocalizedString.string("sidebar.browse.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("sidebar.browse.showAll")) {
                    withAnimation(reduceMotion ? nil : .paneStandard) { model.channelList.showAll(guild: guild) }
                }
                .disabled(hiddenCount == 0)
            }
            .padding(16)
            Divider()
            if sections.isEmpty {
                ContentUnavailableView(LocalizedString.string("sidebar.browse.empty"), systemImage: "number")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(sections, id: \.category?.id) { section in
                        Section {
                            ForEach(section.channels) { channel in row(channel).listRowSeparator(.hidden) }
                        } header: {
                            if let category = section.category { row(category, isHeader: true).listRowSeparator(.hidden) }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text(LocalizedString.string("sidebar.browse.hint")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("common.done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 400, height: 460)
    }

    private func row(_ channel: Channel, isHeader: Bool = false) -> some View {
        Toggle(isOn: Binding(
            get: { !model.channelList.isRemoved(channel.id, guild: guild) },
            set: { listed in
                withAnimation(reduceMotion ? nil : .paneStandard) { model.channelList.setRemoved(channel.id, guild: guild, !listed) }
            })) {
            Label(channel.name, systemImage: channel.kind.symbol)
                .font(isHeader ? .subheadline.weight(.semibold) : .body)
                .lineLimit(1)
        }
        .toggleStyle(.checkbox)
        .disabled(channel.id == model.selectedChannelID)
    }
}
