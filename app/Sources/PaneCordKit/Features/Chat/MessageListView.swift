import AppKit
import SwiftUI

/// Message list backed by AppKit (D8): NSTableView with explicit, cached row heights so the
/// scroll position can be anchored exactly when history is prepended or rows change height.
/// Rows are SwiftUI views hosted in `NSHostingView`.
struct MessageListView: NSViewRepresentable {
    var channelID: Snowflake
    var items: [TimelineItem]
    var revision: Int
    var change: TimelineChange
    var context: RowContext
    var topInset: CGFloat
    var bottomInset: CGFloat
    var actions: RowActions
    var focus: ChannelTimeline.Focus? = nil
    /// Last-read message id for this channel; nil when read state is unknown.
    var lastReadID: Snowflake? = nil
    var hasUnread: Bool = false
    /// The guild-scoped choices a select menu resolves from.
    var selectOptions: MessageSelectOptions = .none
    var onNearTop: () -> Void
    var onVisibleNewest: (Snowflake?, NSWindow?) -> Void = { _, _ in }

    func makeCoordinator() -> MessageListController { MessageListController() }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let controller = context.coordinator
        controller.onNearTop = onNearTop
        controller.onVisibleNewest = onVisibleNewest
        controller.actions = actions
        controller.actions.hover = { [weak controller] message, inside in controller?.rowHover(message, inside: inside) }
        controller.actions.spoilers.didReveal = { [weak controller] in controller?.spoilerDidReveal() }
        controller.selectOptions = selectOptions
        controller.update(channelID: channelID, items: items, revision: revision, change: change, rowContext: self.context, topInset: topInset, bottomInset: bottomInset, lastReadID: lastReadID, hasUnread: hasUnread)
        controller.focusMessage(focus)
        controller.queueVisibilityReport()
    }
}

final class AnchoredScrollView: NSScrollView {
    var onEndLiveResize: (() -> Void)?
    var onWindowChange: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onEndLiveResize?()
    }
}

/// Table that owns the list's keyboard path: it takes first responder so the list joins the
/// window's key view loop, and turns the navigation keys into selection moves.
final class MessageTable: NSTableView {

    var onNavigate: ((MessageListKeyboard.Key) -> Void)?
    var onDeleteSelection: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// True when Tab moves backwards out of the list.
    var onLeave: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control, .option]), let special = event.specialKey else {
            return super.keyDown(with: event)
        }
        switch special {
        case .backspace, .delete, .deleteForward:
            if !event.isARepeat, !modifiers.contains(.shift) { onDeleteSelection?() }
        case .tab: onLeave?(false)
        case .backTab: onLeave?(true)
        case .upArrow: onNavigate?(.up)
        case .downArrow: onNavigate?(.down)
        case .pageUp: onNavigate?(.pageUp)
        case .pageDown: onNavigate?(.pageDown)
        case .home: onNavigate?(.home)
        case .end: onNavigate?(.end)
        default: super.keyDown(with: event)
        }
    }
}

/// Row background that draws the list's keyboard focus ring: the accent stroke the search
/// results use for their selected row, so the list matches the rest of the app.
final class MessageRowBackground: NSTableRowView {
    var showsFocusRing = false { didSet { if showsFocusRing != oldValue { needsDisplay = true } } }
    var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsFocusRing else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1),
                                xRadius: LayoutMetrics.rowRadius, yRadius: LayoutMetrics.rowRadius)
        ring.lineWidth = 1.5
        accent.withAlphaComponent(0.8).setStroke()
        ring.stroke()
    }
}

@MainActor
final class MessageListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = AnchoredScrollView()
    let tableView = MessageTable()
    var onNearTop: () -> Void = {}
    var actions = RowActions()
    var selectOptions: MessageSelectOptions = .none
    var onVisibleNewest: (Snowflake?, NSWindow?) -> Void = { _, _ in }

    private(set) var items: [TimelineItem] = []
    /// Row that carries the unread divider above its content; nil when there is none.
    private(set) var dividerIndex: Int?
    private var channelID: Snowflake?
    private var revision = -1
    private var rowContext: RowContext?
    private var bottomInset: CGFloat = 0
    private var topPadding: CGFloat = 0
    private var topInset: CGFloat = 0
    private var minOriginY: CGFloat { -(topInset + topPadding) }
    /// True while the user is parked at the newest message; kept across programmatic changes.
    private(set) var pinnedToBottom = true
    private var isAdjusting = false
    private var isAnimatingToBottom = false
    /// Row carrying the keyboard focus ring; nil when the list has no keyboard selection.
    private var ringRow: Int?
    /// Message under the keyboard selection, so a prepend or a delete keeps it on the same row.
    private var selectedItemID: TimelineItem.ID?
    private var hasKeyboardFocus = false

    private struct HeightKey: Hashable { let id: TimelineItem.ID; let revision: Int; let layout: RowLayoutKey; let width: CGFloat; let divider: Bool }
    private var rowVersions: [TimelineItem.ID: Int] = [:]
    var retainedHeightCount: Int { heights.count + staleHeights.count }
    private var heights: [TimelineItem.ID: (key: HeightKey, height: CGFloat)] = [:]
    private var staleHeights: [TimelineItem.ID: CGFloat] = [:]
    private var daySeparatorHeight: (width: CGFloat, layout: RowLayoutKey, height: CGFloat)?
    private var measuredWidth: CGFloat = 0
    private var isLiveWidthResizing = false
    private var settleResizeTask: Task<Void, Never>?
    private let sizer = NSHostingController(rootView: MeasuringRowHost())
    private var sizerClearScheduled = false
    private static let cellID = NSUserInterfaceItemIdentifier("MessageCell")

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.usesAutomaticRowHeights = false
        tableView.allowsColumnReordering = false
        tableView.focusRingType = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onNavigate = { [weak self] key in self?.navigate(key) }
        tableView.onDeleteSelection = { [weak self] in self?.requestSelectedDeletion() }
        tableView.onFocusChange = { [weak self] focused in self?.setKeyboardFocus(focused) }
        tableView.onLeave = { [weak self] backwards in self?.leaveList(backwards: backwards) }

        scrollView.documentView = tableView
        // Fully transparent AppKit stack so the SwiftUI reading veil and the behind-window
        // material show through (no opaque clip view / table fill).
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.onEndLiveResize = { [weak self] in
            guard let self else { return }
            self.settleResizeTask?.cancel()
            self.settleResizeTask = nil
            self.isLiveWidthResizing = false
            self.relayout(full: true)
        }
        scrollView.onWindowChange = { [weak self] in
            self?.queueVisibilityReport()
            self?.joinKeyViewLoop()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    }

    deinit {
        settleResizeTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func visibilityChanged() { queueVisibilityReport() }
    func queueVisibilityReport() {
        DispatchQueue.main.async { [weak self] in self?.reportVisibility() }
    }
    private func reportVisibility() {
        guard NSApp?.isActive == true, let window = scrollView.window, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible),
              clip.bounds.height > 0, clip.bounds.maxY >= documentHeight + bottomInset - 1,
              let row = items.lastIndex(where: {
                  if case .message(let message, _) = $0 { return message.delivery == .sent }
                  return false
              }) else { onVisibleNewest(nil, nil); return }
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height -= topInset + bottomInset
        let rect = tableView.rect(ofRow: row)
        guard visible.height > 0, rect.intersects(visible), rect.maxY <= visible.maxY + 1,
              case .message(let message, _) = items[row] else { onVisibleNewest(nil, nil); return }
        onVisibleNewest(message.id, scrollView.window)
    }

    // MARK: Updates

    func update(channelID newChannel: Snowflake, items newItems: [TimelineItem], revision newRevision: Int, change: TimelineChange, rowContext newContext: RowContext, topInset newTop: CGFloat, bottomInset newInset: CGFloat, lastReadID: Snowflake? = nil, hasUnread: Bool = false) {
        let trace = PerformanceTrace.begin(.tableUpdate)
        defer { PerformanceTrace.end(.tableUpdate, trace) }
        let contextChanged = rowContext.map { !$0.sharesRows(with: newContext) } ?? true
        let layoutChanged = rowContext?.layoutKey != newContext.layoutKey
        let people = rowContext.map { newContext.peopleChanged(from: $0) } ?? []
        let landings = rowContext.map { newContext.pluginLandingsChanged(from: $0) } ?? []
        // Handled below (or by the full reloads on a channel/layout change), so drop them
        // from the host now: each landing reloads its row once.
        PluginHost.shared.consumeLandedDisplayMessages(newContext.pluginDisplayLandings)
        // Before the spoiler table is pruned to the next channel, so revealed rows are known.
        if let channelID, channelID != newChannel { saveHeights(channel: channelID) }
        rowContext = newContext
        defer { refreshHoverBar() } // The hovered message may have changed or gone.
        let divider = MessageListPlan.unreadDividerIndex(items: newItems, lastRead: lastReadID, hasUnread: hasUnread)
        let dividerChanged = divider != dividerIndex
        if newInset != bottomInset || newTop != topInset {
            bottomInset = newInset
            topInset = newTop
            applyInsets()
            if pinnedToBottom { scrollToBottom(animated: false) }
        }

        if !actions.spoilers.revealed.isEmpty {
            actions.spoilers.retain(messages: Set(newItems.compactMap {
                if case .message(let message, _) = $0 {
                    return MessagePresentationIdentity(channelID: message.channelID, messageID: message.id)
                }
                return nil
            }))
        }
        if channelID != newChannel {
            channelID = newChannel
            revision = newRevision
            items = newItems
            dividerIndex = divider
            var versions = Dictionary<TimelineItem.ID, Int>(minimumCapacity: newItems.count)
            for item in newItems {
                if versions[item.id] == nil { versions[item.id] = 0 }
            }
            rowVersions = versions
            heights.removeAll()
            staleHeights.removeAll()
            restoreHeights(channel: newChannel, context: newContext)
            reloadTable()
            clearSelection()
            applyInsets()
            scrollToBottom(animated: false)
            return
        }
        defer { debugScrollToTopIfRequested(); debugScrollUpIfRequested() }

        if newRevision == revision {
            if layoutChanged {
                let atBottom = pinnedToBottom
                let anchor = captureAnchor()
                dividerIndex = divider
                heights.removeAll()
                staleHeights.removeAll()
                reloadTable()
                applyInsets()
                if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
            } else if contextChanged {
                let atBottom = pinnedToBottom
                let anchor = captureAnchor()
                dividerIndex = divider
                heights.removeAll()
                staleHeights.removeAll()
                reloadVisibleCells()
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(items.indices))
                refreshFocusRing()
                applyInsets()
                if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
            } else if dividerChanged || !people.isEmpty || !landings.isEmpty {
                let atBottom = pinnedToBottom
                let anchor = captureAnchor()
                if dividerChanged { setDivider(divider) }
                reloadRows(for: people)
                reloadRows(forMessageIDs: landings)
                applyInsets()
                if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
            }
            return
        }

        let wasAtBottom = pinnedToBottom
        var anchor = captureAnchor()
        let wasEmpty = items.isEmpty
        revision = newRevision
        let plan = change == .reload ? nil : MessageListPlan.make(old: items, new: newItems, assumeUniqueOld: rowVersions.count == items.count)
        if let captured = anchor, (plan == nil || !plan!.removals.isEmpty),
           !newItems.contains(where: { $0.id == captured.itemID }),
           let oldIndex = items.firstIndex(where: { $0.id == captured.itemID }) {
            let survivors = Set(newItems.map(\.id))
            let candidates = Array(items.indices.suffix(from: oldIndex)) + Array(items.indices.prefix(oldIndex).reversed())
            if let row = candidates.first(where: { survivors.contains(items[$0].id) }) {
                let offset = tableView.rect(ofRow: row).minY - clip.bounds.minY - topInset
                anchor = ScrollAnchor(itemID: items[row].id, offset: Double(offset))
            }
        }
        if let plan {
            for row in plan.removals {
                let id = items[row].id
                rowVersions.removeValue(forKey: id)
                heights.removeValue(forKey: id)
                staleHeights.removeValue(forKey: id)
            }
            for row in plan.insertions {
                let id = newItems[row].id
                rowVersions[id] = (rowVersions[id] ?? 0) + 1
            }
            for row in plan.reloads {
                let id = newItems[row].id
                rowVersions[id] = (rowVersions[id] ?? 0) + 1
                heights.removeValue(forKey: id)
                staleHeights.removeValue(forKey: id)
            }
            if contextChanged {
                heights.removeAll(keepingCapacity: true)
                staleHeights.removeAll(keepingCapacity: true)
            }
        } else {
            let previous = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var nextVersions = Dictionary<TimelineItem.ID, Int>(minimumCapacity: newItems.count)
            for item in newItems where nextVersions[item.id] == nil {
                nextVersions[item.id] = (rowVersions[item.id] ?? 0) + (previous[item.id] == item ? 0 : 1)
            }
            rowVersions = nextVersions
            if contextChanged {
                heights.removeAll(keepingCapacity: true)
                staleHeights.removeAll(keepingCapacity: true)
            } else {
                if !heights.isEmpty {
                    heights = heights.filter { rowVersions[$0.key] == $0.value.key.revision }
                }
                if !staleHeights.isEmpty {
                    let unchangedIDs = Set(newItems.filter { previous[$0.id] == $0 }.map(\.id))
                    staleHeights = staleHeights.filter { unchangedIDs.contains($0.key) }
                }
            }
        }
        // Publish the final data source before AppKit's atomic structural transaction.
        items = newItems
        if let plan {
            let trace = PerformanceTrace.begin(.tableDiff)
            if !plan.removals.isEmpty || !plan.insertions.isEmpty {
                tableView.beginUpdates()
                if !plan.removals.isEmpty {
                    let operation = PerformanceTrace.begin(.rowRemoval)
                    tableView.removeRows(at: plan.removals, withAnimation: [])
                    PerformanceTrace.end(.rowRemoval, operation)
                }
                if !plan.insertions.isEmpty {
                    let operation = PerformanceTrace.begin(.rowInsertion)
                    tableView.insertRows(at: plan.insertions, withAnimation: [])
                    PerformanceTrace.end(.rowInsertion, operation)
                }
                tableView.endUpdates()
            }
            let reloads = contextChanged ? IndexSet(items.indices) : plan.reloads
            if !reloads.isEmpty {
                let operation = PerformanceTrace.begin(.rowReload)
                tableView.reloadData(forRowIndexes: reloads, columnIndexes: IndexSet(integer: 0))
                tableView.noteHeightOfRows(withIndexesChanged: reloads)
                PerformanceTrace.end(.rowReload, operation)
            }
            PerformanceTrace.end(.tableDiff, trace)
        } else {
            reloadTable()
        }
        if dividerChanged { setDivider(divider) }
        if !contextChanged {
            reloadRows(for: people)
            reloadRows(forMessageIDs: landings)
        }
        syncSelection()
        refreshFocusRing()
        applyInsets()

        switch change {
        case .reload:
            scrollToBottom(animated: false)
        case .append(let fromMe):
            if fromMe || wasAtBottom { scrollToBottom(animated: !wasEmpty) } else { restore(anchor) }
        case .update:
            if wasAtBottom { scrollToBottom(animated: false) } else { restore(anchor) }
        case .prepend:
            restore(anchor)
        }
    }

    /// Heights of recently shown channels, so returning to one does not re-measure every row.
    private struct SavedHeights {
        var width: CGFloat
        var context: RowContext
        var rows: [TimelineItem.ID: (hash: Int, divider: Bool, height: CGFloat)]
    }
    private var savedHeights: [Snowflake: SavedHeights] = [:]
    private var savedOrder: [Snowflake] = []
    private static let savedChannelLimit = 8

    private func saveHeights(channel: Snowflake) {
        guard let rowContext, !heights.isEmpty else { return }
        // A revealed spoiler is hidden again on return, so its measured height is not reusable.
        let revealed = Set(actions.spoilers.revealed.map(\.message.messageID))
        var rows: [TimelineItem.ID: (hash: Int, divider: Bool, height: CGFloat)] = [:]
        for item in items {
            guard let entry = heights[item.id], entry.key.revision == rowVersions[item.id],
                  entry.key.layout == rowContext.layoutKey, entry.key.width == measuredWidth else { continue }
            if case .message(let message, _) = item, revealed.contains(message.id) { continue }
            rows[item.id] = (item.hashValue, entry.key.divider, entry.height)
        }
        savedHeights[channel] = SavedHeights(width: measuredWidth, context: rowContext, rows: rows)
        savedOrder.removeAll { $0 == channel }
        savedOrder.append(channel)
        while savedOrder.count > Self.savedChannelLimit { savedHeights.removeValue(forKey: savedOrder.removeFirst()) }
    }

    /// Reuses a saved height only for a row whose content, divider, width, layout and
    /// author naming are unchanged since it was measured.
    private func restoreHeights(channel: Snowflake, context: RowContext) {
        guard let saved = savedHeights[channel], saved.width == measuredWidth,
              saved.context.layoutKey == context.layoutKey else { return }
        let people = context.peopleChanged(from: saved.context)
        for (index, item) in items.enumerated() {
            guard let row = saved.rows[item.id], row.divider == (index == dividerIndex), row.hash == item.hashValue else { continue }
            if case .message(let message, _) = item,
               people.contains(message.author.id) || message.reply.map({ people.contains($0.author.id) }) == true { continue }
            heights[item.id] = (HeightKey(id: item.id, revision: 0, layout: context.layoutKey, width: saved.width, divider: row.divider), row.height)
        }
    }

    /// Reloads and re-measures only the rows that show one of these people as author or
    /// reply author. Every other row keeps its cell and cached height.
    private func reloadRows(for people: Set<Snowflake>) {
        guard !people.isEmpty else { return }
        let rows = IndexSet(items.indices.filter { index in
            guard case .message(let message, _) = items[index] else { return false }
            return people.contains(message.author.id) || message.reply.map { people.contains($0.author.id) } == true
        })
        guard !rows.isEmpty else { return }
        for row in rows { heights.removeValue(forKey: items[row].id) }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        tableView.noteHeightOfRows(withIndexesChanged: rows)
    }

    /// Reloads and re-measures only the rows whose plugin display transform just landed.
    /// Heights for every other row stay cached, the landed row's does not.
    private func reloadRows(forMessageIDs ids: Set<Snowflake>) {
        guard !ids.isEmpty else { return }
        let rows = IndexSet(items.indices.filter { index in
            guard case .message(let message, _) = items[index] else { return false }
            return ids.contains(message.id)
        })
        guard !rows.isEmpty else { return }
        for row in rows { heights.removeValue(forKey: items[row].id) }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        tableView.noteHeightOfRows(withIndexesChanged: rows)
    }

    private func reloadTable() {
        let trace = PerformanceTrace.begin(.tableReload)
        defer { PerformanceTrace.end(.tableReload, trace) }
        tableView.reloadData()
    }

    /// The divider is drawn inside the first unread row, so only the rows that gained or lost
    /// it need a fresh height; every other row keeps its cached measurement.
    private func setDivider(_ index: Int?) {
        let rows = IndexSet([dividerIndex, index].compactMap { $0 }.filter { $0 < items.count })
        dividerIndex = index
        guard !rows.isEmpty else { return }
        for row in rows { heights.removeValue(forKey: items[row].id) }
        tableView.noteHeightOfRows(withIndexesChanged: rows)
    }

    /// A row is its message plus, for the first unread one, the divider above it. Keeping the
    /// divider inside the row leaves row identity, heights and the scroll anchor untouched.
    private func rowView(_ row: Int, context: RowContext) -> some View {
        rowContent(row, context: context).themedText(context.textColors)
    }

    @ViewBuilder private func rowContent(_ row: Int, context: RowContext) -> some View {
        if row == dividerIndex {
            VStack(spacing: 0) {
                UnreadDivider(accent: context.accent)
                MessageRowView(item: items[row], context: context, actions: actions, selectOptions: selectOptions)
            }
        } else {
            MessageRowView(item: items[row], context: context, actions: actions, selectOptions: selectOptions)
        }
    }

    private func reloadVisibleCells() {
        let range = tableView.rows(in: scrollView.contentView.bounds)
        guard range.length > 0 else { return }
        let trace = PerformanceTrace.begin(.visibleReload)
        defer { PerformanceTrace.end(.visibleReload, trace) }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: range.location..<NSMaxRange(range)), columnIndexes: IndexSet(integer: 0))
    }

    // MARK: Keyboard

    /// Rows the viewport shows; a page move is one viewport.
    private var pageSize: Int {
        max(1, tableView.rows(in: clip.bounds).length)
    }

    private func requestSelectedDeletion() {
        let row = tableView.selectedRow
        guard hasKeyboardFocus, items.indices.contains(row), let me = rowContext?.meID,
              let message = items[row].message, message.channelID == channelID,
              (message.author.id == me && message.delivery == .failed) ||
                (message.delivery == .sent && (message.author.id == me || actions.canModerate(message))) else { return }
        actions.delete(message)
    }

    private func navigate(_ key: MessageListKeyboard.Key) {
        let move = MessageListKeyboard.move(key, selection: tableView.selectedRow >= 0 ? tableView.selectedRow : nil,
                                            rowCount: items.count, pageSize: pageSize)
        guard let row = move.selection else { return }
        select(row, scroll: move.scroll)
    }

    /// The table's own selection carries the keyboard selection so VoiceOver reads the row's
    /// existing announcement; the ring replaces the system highlight.
    private func select(_ row: Int, scroll: MessageListKeyboard.Scroll) {
        guard row >= 0, row < items.count else { return }
        tableView.selectionHighlightStyle = .none
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        selectedItemID = items[row].id
        refreshFocusRing()
        if case .row = scroll { scrollRowIntoView(row) }
    }

    private func clearSelection() {
        selectedItemID = nil
        tableView.deselectAll(nil)
        refreshFocusRing()
    }

    /// Keeps the keyboard selection on the same message when rows are inserted or removed.
    private func syncSelection() {
        guard let id = selectedItemID else { return }
        guard let row = items.firstIndex(where: { $0.id == id }) else {
            clearSelection()
            return
        }
        if row != tableView.selectedRow { select(row, scroll: .none) }
    }

    private func setKeyboardFocus(_ focused: Bool) {
        hasKeyboardFocus = focused
        let fromMouse = NSApp.currentEvent.map { [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains($0.type) } ?? false
        if focused, !fromMouse, tableView.selectedRow < 0, !items.isEmpty {
            // Focus lands where the reader already is, without moving the scroll position.
            let range = tableView.rows(in: clip.bounds)
            select(min(max(range.length > 0 ? range.location : 0, 0), items.count - 1), scroll: .none)
        }
        refreshFocusRing()
    }

    private func refreshFocusRing() {
        let selected = hasKeyboardFocus ? tableView.selectedRow : -1
        for row in [ringRow ?? -1, selected] where row >= 0 {
            guard let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? MessageRowBackground else { continue }
            rowView.accent = NSColor(rowContext?.accent.color ?? AccentChoice.monochrome.color)
            rowView.showsFocusRing = row == selected
        }
        ringRow = selected >= 0 ? selected : nil
    }

    /// Scrolls the row into the viewport with the same clamping the anchor restore uses, so a
    /// keyboard move never leaves the list outside its scrollable range.
    private func scrollRowIntoView(_ row: Int) {
        guard row >= 0, row < items.count else { return }
        tableView.layoutSubtreeIfNeeded()
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height = max(1, visible.height - topInset - bottomInset)
        let rect = tableView.rect(ofRow: row)
        let target: CGFloat
        if rect.minY < visible.minY {
            target = rect.minY - topInset
        } else if rect.maxY > visible.maxY {
            target = rect.maxY - visible.height - topInset
        } else {
            return
        }
        isAdjusting = true
        let maxY = documentHeight + bottomInset - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: min(max(target, minOriginY), max(maxY, minOriginY))))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = false
        pinnedToBottom = isAtBottom
    }

    /// Tab leaves through the window's key view loop; without a neighbour the list gives the
    /// focus back to the window so the key is never swallowed.
    private func leaveList(backwards: Bool) {
        guard let window = scrollView.window else { return }
        let before = window.firstResponder
        if backwards { window.selectPreviousKeyView(tableView) } else { window.selectNextKeyView(tableView) }
        if window.firstResponder === before { window.makeFirstResponder(nil) }
    }

    /// The table joins the window's key view loop so Tab reaches the list from the composer.
    private func joinKeyViewLoop() {
        guard let window = scrollView.window, !window.autorecalculatesKeyViewLoop else { return }
        window.autorecalculatesKeyViewLoop = true
        window.recalculateKeyViewLoop()
    }

    // MARK: Scroll geometry

    private var clip: NSClipView { scrollView.contentView }
    /// The height of the rows, not of the table: AppKit stretches a short table to fill the
    /// scroll view, which would leave no room to push the conversation down to the composer.
    private var documentHeight: CGFloat {
        let rows = tableView.numberOfRows
        return rows > 0 ? tableView.rect(ofRow: rows - 1).maxY : 0
    }

    var isAtBottom: Bool {
        clip.bounds.maxY >= documentHeight + bottomInset - 32
    }

    /// Pads the top so a short conversation sits at the bottom, like every chat app.
    private func applyInsets() {
        let wasAdjusting = isAdjusting
        isAdjusting = true
        defer { isAdjusting = wasAdjusting }
        tableView.layoutSubtreeIfNeeded()
        let visible = clip.frame.height
        topPadding = max(0, visible - topInset - documentHeight - bottomInset)
        scrollView.contentInsets = NSEdgeInsets(top: topInset + topPadding, left: 0, bottom: bottomInset, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: -topPadding, left: 0, bottom: bottomInset, right: 0)
    }

    private var focusedToken: UUID?
    private var highlightTask: Task<Void, Never>?
    func focusMessage(_ request: ChannelTimeline.Focus?) {
        guard request?.token != focusedToken else { return }
        highlightTask?.cancel()
        tableView.deselectAll(nil)
        tableView.selectionHighlightStyle = .none
        selectedItemID = nil
        refreshFocusRing()
        focusedToken = request?.token
        guard let request, let row = items.firstIndex(where: {
            if case .message(let message, _) = $0 { return message.id == request.id }; return false
        }) else { return }
        tableView.layoutSubtreeIfNeeded()
        tableView.scrollRowToVisible(row)
        pinnedToBottom = false
        tableView.selectionHighlightStyle = .regular
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        highlightTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, focusedToken == request.token else { return }
            tableView.deselectAll(nil)
            tableView.selectionHighlightStyle = .none
        }
    }

    func scrollToBottom(animated: Bool) {
        pinnedToBottom = true
        isAnimatingToBottom = false
        tableView.layoutSubtreeIfNeeded()
        let y = max(minOriginY, documentHeight + bottomInset - clip.bounds.height)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isAnimatingToBottom = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isAnimatingToBottom = false
                    self.scrollView.reflectScrolledClipView(self.clip)
                }
            }
        } else {
            isAdjusting = true
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            isAdjusting = false
        }
    }

    func captureAnchor() -> ScrollAnchor? {
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height = max(1, visible.height - topInset)
        let range = tableView.rows(in: visible)
        guard range.length > 0 else { return nil }
        // Prefer the first message row that starts inside the viewport.
        var row = range.location
        for candidate in range.location..<NSMaxRange(range) where tableView.rect(ofRow: candidate).minY >= visible.minY {
            row = candidate; break
        }
        guard row < items.count else { return nil }
        return ScrollAnchor(itemID: items[row].id, offset: Double(tableView.rect(ofRow: row).minY - visible.minY))
    }

    private func restore(_ anchor: ScrollAnchor?) {
        guard let anchor else { return }
        isAdjusting = true
        defer { isAdjusting = false; pinnedToBottom = isAtBottom }
        tableView.layoutSubtreeIfNeeded()
        guard let restored = anchor.restoredOrigin(items: items, rowTop: { Double(self.tableView.rect(ofRow: $0).minY) }) else { return }
        let y = restored - Double(topInset)
        let maxY = documentHeight + bottomInset - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: min(max(CGFloat(y), minOriginY), max(maxY, minOriginY))))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Floating action bar

    /// The hovered message's action bar. A sibling above the clip view, not part of a row:
    /// rows are table cells that clip, and half the bar sits over the row above.
    private lazy var hoverHost: NSHostingView<AnyView> = {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = [.intrinsicContentSize]
        host.isHidden = true
        scrollView.addSubview(host, positioned: .above, relativeTo: clip)
        return host
    }()
    private var hoveredID: Snowflake?
    private var barHovered = false

    func rowHover(_ message: Message, inside: Bool) {
        // Deferred a tick: entering the bar also enters the row under its top half, and the
        // bar's own hover must win so the pointer can reach it.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.barHovered else { return }
            if inside { self.showHoverBar(for: message.id) }
            else if self.hoveredID == message.id { self.hideHoverBarSoon() }
        }
    }

    private func hideHoverBarSoon() {
        let id = hoveredID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.hoveredID == id, !self.barHovered else { return }
            self.hideHoverBar()
        }
    }

    private func hideHoverBar() {
        hoveredID = nil
        guard !hoverHost.isHidden else { return }
        hoverHost.isHidden = true
        hoverHost.rootView = AnyView(EmptyView())
    }

    private func hoveredRow(_ id: Snowflake) -> (Int, Message)? {
        for (row, item) in items.enumerated() {
            if case .message(let message, _) = item, message.id == id { return (row, message) }
        }
        return nil
    }

    private func showHoverBar(for id: Snowflake) {
        guard let rowContext, let (row, message) = hoveredRow(id), message.delivery == .sent else { hideHoverBar(); return }
        hoveredID = id
        hoverHost.rootView = AnyView(
            MessageHoverBar(message: message, context: rowContext, actions: actions)
                .onHover { [weak self] inside in
                    guard let self else { return }
                    self.barHovered = inside
                    if !inside { self.hideHoverBarSoon() }
                }
        )
        hoverHost.isHidden = false
        positionHoverBar(row: row)
    }

    private func positionHoverBar(row: Int) {
        let size = hoverHost.fittingSize
        let rowRect = scrollView.convert(tableView.rect(ofRow: row), from: tableView)
        let visible = scrollView.convert(clip.bounds, from: clip)
        // Centered on the row's top edge, like Discord; kept inside the visible list.
        let rowTop = scrollView.isFlipped ? rowRect.minY : rowRect.maxY
        let x = rowRect.maxX - 16 - size.width
        var frame = NSRect(x: x, y: 0, width: size.width, height: size.height)
        if scrollView.isFlipped {
            frame.origin.y = rowTop - size.height / 2
            frame.origin.y = max(visible.minY + topInset + 2, frame.origin.y)
        } else {
            frame.origin.y = rowTop - size.height / 2
            frame.origin.y = min(visible.maxY - topInset - 2 - size.height, frame.origin.y)
        }
        hoverHost.frame = frame.integral
    }

    private func refreshHoverBar() {
        guard let id = hoveredID else { return }
        if hoveredRow(id) == nil { hideHoverBar() } else { showHoverBar(for: id) }
    }

    @objc private func boundsChanged() {
        queueVisibilityReport()
        if let id = hoveredID, let (row, _) = hoveredRow(id) { positionHoverBar(row: row) }
        if !isAdjusting && !isAnimatingToBottom { pinnedToBottom = isAtBottom }
        if clip.bounds.minY + topInset < 1_400, !items.isEmpty { onNearTop() }
    }

    @objc private func frameChanged() {
        queueVisibilityReport()
        let width = clip.bounds.width
        guard abs(width - measuredWidth) > 0.5 else {
            applyInsets()
            if pinnedToBottom { scrollToBottom(animated: false) }
            return
        }
        // Sidebar / split-view drags resize the clip view without setting `inLiveResize`.
        // Re-measure only visible rows during rapid width changes and settle offscreen rows once dragging pauses.
        if scrollView.inLiveResize {
            relayout(full: false)
        } else {
            isLiveWidthResizing = true
            relayout(full: false)
            scheduleResizeSettle()
        }
    }

    private func scheduleResizeSettle() {
        settleResizeTask?.cancel()
        settleResizeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.settleResizeTask = nil
            self.isLiveWidthResizing = false
            self.relayout(full: true)
        }
    }

    /// Re-measures rows after a width change. During live resize only visible rows are
    /// re-measured; the rest keep their stale height until the resize ends.
    private func relayout(full: Bool) {
        let atBottom = pinnedToBottom
        let anchor = captureAnchor()
        if abs(clip.bounds.width - measuredWidth) > 0.5 {
            for (id, entry) in heights { staleHeights[id] = entry.height }
            heights.removeAll(keepingCapacity: true)
            daySeparatorHeight = nil
            measuredWidth = clip.bounds.width
        }
        if full {
            staleHeights.removeAll()
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        } else {
            let range = tableView.rows(in: clip.bounds)
            if range.length > 0 {
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: range.location..<NSMaxRange(range)))
            }
        }
        applyInsets()
        if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
    }

    /// `-PaneCordDebugScrollTop YES`: repeatedly jumps to the top to exercise paging and
    /// logs the anchor before/after each prepend (manual verification aid).
    private var debugTicks = 0
    private var debugOffsetApplied = false
    /// `-PaneCordDebugScrollUp <points>`: once after the first load, scrolls that far up from
    /// the newest message (screenshot aid for mock mode).
    private func debugScrollUpIfRequested() {
        guard MockDebugHooks.enabled else { return }
        let points = UserDefaults.standard.double(forKey: "PaneCordDebugScrollUp")
        guard points > 0, !debugOffsetApplied, items.count > 20 else { return }
        debugOffsetApplied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            let y = max(self.minOriginY, self.documentHeight + self.bottomInset - self.clip.bounds.height - CGFloat(points))
            self.clip.scroll(to: NSPoint(x: 0, y: y))
            self.scrollView.reflectScrolledClipView(self.clip)
        }
    }
    private func debugScrollToTopIfRequested() {
        guard MockDebugHooks.enabled, UserDefaults.standard.bool(forKey: "PaneCordDebugScrollTop"), debugTicks < 8, !items.isEmpty else { return }
        debugTicks += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            let before = self.captureAnchor()
            FileHandle.standardError.write(Data("rows=\(self.items.count) anchor=\(String(describing: before))\n".utf8))
            self.clip.scroll(to: NSPoint(x: 0, y: self.minOriginY))
            self.scrollView.reflectScrolledClipView(self.clip)
        }
    }

    func spoilerDidReveal() {
        // Defer AppKit layout out of the SwiftUI button action/update transaction.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let atBottom = self.pinnedToBottom
            let anchor = self.captureAnchor()
            self.heights.removeAll(keepingCapacity: true)
            self.staleHeights.removeAll(keepingCapacity: true)
            self.tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<self.items.count))
            self.applyInsets()
            if atBottom { self.scrollToBottom(animated: false) } else { self.restore(anchor) }
        }
    }

    // MARK: Data source & delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    private static func rowHasMedia(_ item: TimelineItem) -> Bool {
        guard case .message(let message, _) = item else { return false }
        return !message.attachments.isEmpty || !message.embeds.isEmpty || !message.stickers.isEmpty
            || message.forward != nil || !message.customEmoji.isEmpty
    }

    private func scheduleSizerReset() {
        guard !sizerClearScheduled else { return }
        sizerClearScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sizerClearScheduled = false
            self.sizer.rootView = MeasuringRowHost()
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < items.count, let rowContext else { return 44 }
        let width = clip.bounds.width > 10 ? clip.bounds.width : 700
        let liveResizing = scrollView.inLiveResize || isLiveWidthResizing
        if abs(width - measuredWidth) > 0.5 && !liveResizing {
            heights.removeAll(keepingCapacity: true)
            daySeparatorHeight = nil
            measuredWidth = width
        }
        let item = items[row]
        let isDivider = row == dividerIndex
        let key = HeightKey(id: item.id, revision: rowVersions[item.id] ?? 0, layout: rowContext.layoutKey, width: width, divider: isDivider)
        let uniqueIdentities = rowVersions.count == items.count
        if uniqueIdentities, let cached = heights[key.id], cached.key == key { return cached.height }
        if uniqueIdentities, liveResizing, clip.bounds.height > 0, let stale = staleHeights[key.id], !tableView.rows(in: clip.bounds).contains(row) { return stale }
        if case .day = item, !isDivider, let cachedDay = daySeparatorHeight,
           cachedDay.width == width, cachedDay.layout == rowContext.layoutKey {
            if uniqueIdentities {
                heights[key.id] = (key, cachedDay.height)
                staleHeights.removeValue(forKey: key.id)
            }
            return cachedDay.height
        }
        sizer.rootView = MeasuringRowHost(item: item, context: rowContext, actions: actions,
                                          selectOptions: selectOptions, hasDivider: isDivider)
        let trace = PerformanceTrace.begin(.heightCalculation)
        defer { PerformanceTrace.end(.heightCalculation, trace) }
        let height = max(ceil(sizer.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height), 1)
        // Media-bearing rows must never stay retained in the measuring host; plain rows
        // reuse the live host across back-to-back height calls and clear once after the pass.
        if Self.rowHasMedia(item) {
            sizer.rootView = MeasuringRowHost()
        } else {
            scheduleSizerReset()
        }
        if case .day = item, !isDivider {
            daySeparatorHeight = (width, rowContext.layoutKey, height)
        }
        if uniqueIdentities {
            heights[key.id] = (key, height)
            staleHeights.removeValue(forKey: key.id)
        }
        return height
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = MessageRowBackground()
        rowView.accent = NSColor(rowContext?.accent.color ?? AccentChoice.monochrome.color)
        rowView.showsFocusRing = hasKeyboardFocus && row == tableView.selectedRow
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count, let rowContext else { return nil }
        let root = AnyView(rowView(row, context: rowContext))
        if let cell = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? HostingCell {
            cell.host.rootView = root
            return cell
        }
        let cell = HostingCell(root: root)
        cell.identifier = Self.cellID
        return cell
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        // AppKit may retain removed/offscreen cells in its reuse pool. Release their
        // SwiftUI media consumers until viewFor installs the next row.
        for case let cell as HostingCell in rowView.subviews { cell.host.rootView = AnyView(EmptyView()) }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
}

/// "New Messages" marker above the first unread row: the day separator's rule-and-label
/// language, carried in the accent colour so it reads as state rather than as a date.
private struct UnreadDivider: View {
    var accent: AccentChoice
    var body: some View {
        HStack(spacing: 10) {
            line
            Text(LocalizedString.string("chat.newMessages")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(accent.color).fixedSize()
            line
        }
        .padding(.horizontal, LayoutMetrics.columnInset)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(LocalizedString.string("chat.newMessagesLabel"))
    }
    private var line: some View { Rectangle().fill(accent.color.opacity(0.45)).frame(height: 1) }
}

private struct MeasuringRowHost: View {
    var item: TimelineItem?
    var context: RowContext?
    var actions: RowActions?
    var selectOptions: MessageSelectOptions = .none
    var hasDivider: Bool = false

    var body: some View {
        if let item, let context {
            if hasDivider {
                VStack(spacing: 0) {
                    UnreadDivider(accent: context.accent)
                    MessageRowView(item: item, context: context, actions: actions, selectOptions: selectOptions, isMeasuring: true)
                }
            } else {
                MessageRowView(item: item, context: context, actions: actions, selectOptions: selectOptions, isMeasuring: true)
            }
        }
    }
}

final class HostingCell: NSTableCellView {
    let host: NSHostingView<AnyView>

    init(root: AnyView) {
        host = NSHostingView(rootView: root)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
