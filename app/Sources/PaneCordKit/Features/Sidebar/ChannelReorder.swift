import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// Where a dragged channel or category lands.
enum ChannelReorder {
    enum Destination: Equatable {
        /// Immediately above this channel (or, for a category being moved, this category).
        case before(Snowflake)
        /// At the end of a category's channels; `nil` is the uncategorized block on top. For a
        /// category being moved it means directly after that category.
        case endOf(category: Snowflake?)
    }

    /// The placements that turn the current layout into the dropped one, or nil when the drop
    /// changes nothing or cannot be done (a category into a category, a thread, an unknown id).
    /// Only channels whose slot or category changes appear, numbered densely within their
    /// container, so one call carries the smallest change that keeps the list consistent.
    static func plan(moving id: Snowflake, to destination: Destination, channels: [Channel]) -> [ChannelPlacement]? {
        let all = channels.filter { $0.threadKind == nil }.sorted(by: Channel.listedBefore)
        guard let moving = all.first(where: { $0.id == id }) else { return nil }
        let categoryIDs = Set(all.filter { $0.kind == .category }.map(\.id))
        func parent(of channel: Channel) -> Snowflake? { channel.parentID.flatMap { categoryIDs.contains($0) ? $0 : nil } }

        if moving.kind == .category {
            var order = all.filter { $0.kind == .category }.map(\.id)
            order.removeAll { $0 == id }
            let index: Int
            switch destination {
            case .before(let target):
                guard target != id, let anchor = all.first(where: { $0.id == target }) else { return nil }
                let category = anchor.kind == .category ? anchor.id : parent(of: anchor)
                index = category.flatMap { order.firstIndex(of: $0) } ?? 0
            case .endOf(let category):
                guard let category, category != id, let anchor = order.firstIndex(of: category) else { return nil }
                index = anchor + 1
            }
            order.insert(id, at: index)
            let current = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let placements = order.enumerated().compactMap { slot, category in
                current[category]?.position == slot ? nil : ChannelPlacement(id: category, position: slot)
            }
            return placements.isEmpty ? nil : placements
        }

        // Containers keyed by category id; 0 is the uncategorized block.
        var containers: [Snowflake: [Snowflake]] = [0: []]
        for category in all where category.kind == .category { containers[category.id] = [] }
        // Voice channels are listed after the others and numbered on their own, so a channel only
        // moves among its own kind; anything else would tell Discord about a move nobody can see.
        for channel in all where channel.kind != .category && channel.kind.isVoiceLike == moving.kind.isVoiceLike {
            containers[parent(of: channel) ?? 0, default: []].append(channel.id)
        }
        let source = parent(of: moving) ?? 0
        containers[source]?.removeAll { $0 == id }
        let destinationKey: Snowflake
        switch destination {
        case .before(let target):
            guard target != id, let anchor = all.first(where: { $0.id == target }) else { return nil }
            if anchor.kind == .category {
                destinationKey = anchor.id
                containers[destinationKey, default: []].append(id)
            } else {
                destinationKey = parent(of: anchor) ?? 0
                let siblings = containers[destinationKey] ?? []
                // Dropped among the other kind, it stops at the edge nearest to them.
                let index = siblings.firstIndex(of: target) ?? (moving.kind.isVoiceLike ? 0 : siblings.count)
                containers[destinationKey, default: []].insert(id, at: index)
            }
        case .endOf(let category):
            if let category, !categoryIDs.contains(category) { return nil }
            destinationKey = category ?? 0
            containers[destinationKey, default: []].append(id)
        }
        let current = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var placements: [ChannelPlacement] = []
        for key in Set([source, destinationKey]).sorted() {
            for (slot, channel) in (containers[key] ?? []).enumerated() {
                let changesParent = channel == id && key != source
                if current[channel]?.position == slot, !changesParent { continue }
                placements.append(ChannelPlacement(id: channel, position: slot, changesParent: changesParent,
                                                   parentID: changesParent && key != 0 ? key : nil))
            }
        }
        return placements.isEmpty ? nil : placements
    }

    /// The destination that moves a channel or category one step up or down among its
    /// neighbours, for the keyboard and VoiceOver, which cannot drag.
    static func step(_ id: Snowflake, up: Bool, channels: [Channel]) -> Destination? {
        let all = channels.filter { $0.threadKind == nil }.sorted(by: Channel.listedBefore)
        guard let moving = all.first(where: { $0.id == id }) else { return nil }
        let categoryIDs = Set(all.filter { $0.kind == .category }.map(\.id))
        let siblings: [Channel]
        if moving.kind == .category {
            siblings = all.filter { $0.kind == .category }
        } else {
            let parent = moving.parentID.flatMap { categoryIDs.contains($0) ? $0 : nil }
            siblings = all.filter { $0.kind != .category && $0.kind.isVoiceLike == moving.kind.isVoiceLike && ($0.parentID.flatMap { categoryIDs.contains($0) ? $0 : nil }) == parent }
        }
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return nil }
        if up { return index > 0 ? .before(siblings[index - 1].id) : nil }
        guard index + 1 < siblings.count else { return nil }
        if index + 2 < siblings.count { return .before(siblings[index + 2].id) }
        // Moving past the last sibling: the end of its own container.
        return moving.kind == .category ? .endOf(category: siblings[index + 1].id)
            : .endOf(category: moving.parentID.flatMap { categoryIDs.contains($0) ? $0 : nil })
    }
}

/// What a drag carries: just which channel, in which server.
struct ChannelDragItem: Codable, Transferable {
    var guild: Snowflake
    var channel: Snowflake
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

extension AppModel {
    /// Whether the account may rearrange this server's channels.
    func canReorderChannels(in guild: Snowflake) -> Bool { can(.manageChannels, in: guild) }

    /// Moves a channel or category and tells Discord. The sidebar changes straight away, so the
    /// call to wrap in an animation is this one, and rolls back if Discord refuses.
    @discardableResult
    func moveChannel(_ id: Snowflake, to destination: ChannelReorder.Destination, guild: Snowflake) -> Task<Void, Never>? {
        guard canReorderChannels(in: guild), let visible = channelsByGuild[guild],
              let placements = ChannelReorder.plan(moving: id, to: destination, channels: visible) else { return nil }
        let before = (channelsByGuild[guild], unfilteredChannelsByGuild[guild])
        func apply(_ list: inout [Channel]) {
            for placement in placements {
                guard let index = list.firstIndex(where: { $0.id == placement.id }) else { continue }
                list[index].position = placement.position
                if placement.changesParent { list[index].parentID = placement.parentID }
            }
        }
        // Animated here (not only by the drop destination) so keyboard and menu moves
        // glide to their new slot instead of jumping.
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(still ? nil : .paneStandard) {
            if channelsByGuild[guild] != nil { apply(&channelsByGuild[guild]!) }
            if unfilteredChannelsByGuild[guild] != nil { apply(&unfilteredChannelsByGuild[guild]!) }
        }
        let reset = resetGeneration
        return Task { [service] in
            do {
                try await service.moveChannels(guild: guild, placements)
            } catch {
                guard reset == resetGeneration else { return }
                let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(still ? nil : .paneStandard) {
                    channelsByGuild[guild] = before.0
                    unfilteredChannelsByGuild[guild] = before.1
                }
                loadError = ServiceErrorMessage.text(error)
            }
        }
    }

    /// Moves a channel one step up or down, without a drag.
    func moveChannel(_ id: Snowflake, up: Bool, guild: Snowflake) {
        guard let destination = ChannelReorder.step(id, up: up, channels: channelsByGuild[guild] ?? []) else { return }
        moveChannel(id, to: destination, guild: guild)
    }

    func canMoveChannel(_ id: Snowflake, up: Bool, guild: Snowflake) -> Bool {
        canReorderChannels(in: guild) && ChannelReorder.step(id, up: up, channels: channelsByGuild[guild] ?? []) != nil
    }
}

/// Lets a sidebar row be dragged and be dropped on, with an accent line where a drop lands.
struct ChannelReorderRow: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let channel: Channel
    /// What a drop on this row means for a dragged channel and for a dragged category.
    let onChannel: ChannelReorder.Destination
    let onCategory: ChannelReorder.Destination
    var enabled = true
    @State private var targeted = false

    func body(content: Content) -> some View {
        if enabled && model.canReorderChannels(in: channel.guildID) {
            content
                .draggable(ChannelDragItem(guild: channel.guildID, channel: channel.id))
                .dropDestination(for: ChannelDragItem.self) { items, _ in
                    guard let item = items.first, item.guild == channel.guildID else { return false }
                    let dragged = model.channelsByGuild[item.guild]?.first { $0.id == item.channel }
                    let destination = dragged?.kind == .category ? onCategory : onChannel
                    withAnimation(reduceMotion ? nil : .paneStandard) {
                        model.moveChannel(item.channel, to: destination, guild: item.guild)
                    }
                    return true
                } isTargeted: { targeted = $0 }
                .overlay(alignment: .top) {
                    Capsule().fill(model.appearance.accent.color).frame(height: 2)
                        .padding(.horizontal, 4)
                        .opacity(targeted ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: targeted)
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

extension View {
    func channelReorder(_ channel: Channel, onChannel: ChannelReorder.Destination,
                        onCategory: ChannelReorder.Destination, enabled: Bool = true) -> some View {
        modifier(ChannelReorderRow(channel: channel, onChannel: onChannel, onCategory: onCategory, enabled: enabled))
    }
}

/// A thin strip after the last row of a section, where a drop means "at the end of it".
struct ChannelEndDropZone: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let guild: Snowflake
    let category: Snowflake?
    @State private var targeted = false

    var body: some View {
        if model.canReorderChannels(in: guild) {
            Color.clear
                .frame(height: 8)
                .contentShape(Rectangle())
                .dropDestination(for: ChannelDragItem.self) { items, _ in
                    guard let item = items.first, item.guild == guild else { return false }
                    withAnimation(reduceMotion ? nil : .paneStandard) {
                        model.moveChannel(item.channel, to: .endOf(category: category), guild: guild)
                    }
                    return true
                } isTargeted: { targeted = $0 }
                .overlay(alignment: .center) {
                    Capsule().fill(model.appearance.accent.color).frame(height: 2)
                        .padding(.horizontal, 4)
                        .opacity(targeted ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: targeted)
                        .allowsHitTesting(false)
                }
        }
    }
}
