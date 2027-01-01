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
    /// `ChannelTimeline.tailAppendBase`: the revision this change appended onto, if any.
    var appendBase: Int? = nil
    var context: RowContext
    var topInset: CGFloat
    var bottomInset: CGFloat
    var actions: RowActions
    var focus: ChannelTimeline.Focus? = nil
    var focusSource: ChannelTimeline? = nil
    /// The message the composer edits, and how often it was to be brought into view.
    var editing: Snowflake? = nil
    var editReveal = 0
    /// Last-read message id for this channel; nil when read state is unknown.
    var lastReadID: Snowflake? = nil
    var hasUnread: Bool = false
    /// The guild-scoped choices a select menu resolves from.
    var selectOptions: MessageSelectOptions = .none
    var onNearTop: () -> Void
    var onVisibleNewest: (Snowflake?, NSWindow?) -> Void = { _, _ in }
    /// Counts how often the reader asked for the newest message.
    var newestRequest = 0
    var onDistance: (MessageListController.Distance) -> Void = { _ in }

    func makeCoordinator() -> MessageListController { MessageListController() }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

    /// Always the size on offer. By default the empty space above a short conversation, which is
    /// a content inset, counts as the least height of the list. The list could then not shrink for
    /// a banner. It pushed the window taller, that made more empty space, and AppKit ended the
    /// endless layout with an exception.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    /// The controller goes away with the view (a guild switch rebuilds it), so its channel's
    /// heights go to the shared store first.
    static func dismantleNSView(_ view: NSScrollView, coordinator: MessageListController) {
        coordinator.dismantle()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let controller = context.coordinator
        controller.onNearTop = onNearTop
        controller.onVisibleNewest = onVisibleNewest
        controller.onDistance = onDistance
        controller.actions = actions
        controller.actions.selectedText = { [weak controller] message in controller?.tableView.textSelection.text(touching: message) }
        controller.actions.spoilers.didRevealMessage = { [weak controller] identity in controller?.spoilerDidReveal(identity) }
        controller.selectOptions = selectOptions
        controller.update(channelID: channelID, items: items, revision: revision, change: change, appendBase: appendBase, rowContext: self.context, topInset: topInset, bottomInset: bottomInset, lastReadID: lastReadID, hasUnread: hasUnread)
        controller.focusMessage(focus, source: focusSource)
        controller.revealEdited(editing, request: editReveal)
        controller.scrollToNewest(request: newestRequest)
        controller.queueVisibilityReport()
    }
}

final class AnchoredScrollView: NSScrollView {
    // While AppKit sizes the table it briefly clamps the clip to the document
    // edge, excluding the composer inset. This is not a user scroll.
    private(set) var isSizingContent = false
    override func setFrameSize(_ newSize: NSSize) {
        let wasSizing = isSizingContent
        isSizingContent = true
        defer { isSizingContent = wasSizing }
        super.setFrameSize(newSize)
    }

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

    /// The pointer came, moved or left.
    var onPointer: (() -> Void)?
    private var pointerArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerArea = area
    }
    override func mouseMoved(with event: NSEvent) { onPointer?() }
    override func mouseEntered(with event: NSEvent) { onPointer?() }
    override func mouseExited(with event: NSEvent) { onPointer?() }
}

/// Table that owns the list's keyboard path: it takes first responder so the list joins the
/// window's key view loop, and turns the navigation keys into selection moves.
final class MessageTable: NSTableView {
    let textSelection = MessageTextSelection()

    var onNavigate: ((MessageListKeyboard.Key) -> Void)?
    var onDeleteSelection: (() -> Void)?
    var onShowActions: (() -> Void)?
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
        if resigned {
            onFocusChange?(false)
            textSelection.clear()
        }
        return resigned
    }

    /// A plain press on a message's text belongs to the selection. Everything else goes to the
    /// row: a control-click opens its menu, an option-click marks it unread.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window,
           event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]) {
            if textSelection.accepts(convert(point, from: superview)) { return self }
            // Any other click lets go of the selected text.
            textSelection.clear()
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard textSelection.accepts(point) else { return super.mouseDown(with: event) }
        textSelection.begin(at: point, clicks: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) { textSelection.drag(to: event.locationInWindow) }
    override func mouseUp(with event: NSEvent) { textSelection.end(at: convert(event.locationInWindow, from: nil)) }

    @objc func copy(_ sender: Any?) {
        guard let text = textSelection.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? textSelection.hasSelection : super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if event.specialKey == nil, event.charactersIgnoringModifiers == "\u{1b}", textSelection.hasSelection {
            textSelection.clear()
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control, .option]), let special = event.specialKey else {
            return super.keyDown(with: event)
        }
        switch special {
        case .f10 where modifiers.contains(.shift):
            if !event.isARepeat { onShowActions?() }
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
    var actions = RowActions() {
        didSet { if actions !== oldValue { followRowParts() } }
    }
    private var rowParts = RowParts()
    var selectOptions: MessageSelectOptions = .none
    var onVisibleNewest: (Snowflake?, NSWindow?) -> Void = { _, _ in }

    /// How far the reader is from the newest message.
    struct Distance: Equatable {
        var isAtNewest = true
        /// More than half the height of the list away.
        var isFar = false
    }
    var onDistance: (Distance) -> Void = { _ in }
    private var distance = Distance()
    private var newestRequest: Int?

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
    /// Set once by `dismantle()`: pending deferred work (visibility reports, spoiler and
    /// hover re-measures, the resize settle, the focus highlight) must never fire again.
    /// `DispatchQueue` blocks cannot be cancelled once enqueued, so every deferred entry
    /// point re-checks this flag when it runs.
    private(set) var isDismantled = false
    private var isAdjusting = false
    private var isAnimatingToBottom = false
    /// The newest animated scroll, so the end of a superseded one is ignored.
    private var bottomAnimation = 0
    /// Row carrying the keyboard focus ring; nil when the list has no keyboard selection.
    private var ringRow: Int?
    /// Message under the keyboard selection, so a prepend or a delete keeps it on the same row.
    private var selectedItemID: TimelineItem.ID?
    private var hasKeyboardFocus = false

    private struct HeightKey: Hashable { let id: TimelineItem.ID; let revision: Int; let layout: RowLayoutKey; let width: CGFloat; let divider: Bool }
    private var rowVersions: [TimelineItem.ID: Int] = [:]
    var retainedHeightCount: Int { heights.count }
    private var heights: [TimelineItem.ID: (key: HeightKey, height: CGFloat)] = [:]
    private var daySeparatorHeight: (width: CGFloat, layout: RowLayoutKey, height: CGFloat)?
    private var measuredWidth: CGFloat = 0
    private var isLiveWidthResizing = false
    private var settleResizeTask: Task<Void, Never>?
    private let sizer = NSHostingController(rootView: MeasuringRowHost())
    private var sizerClearScheduled = false
    private struct ChromeKey: Hashable { let layout: RowLayoutKey; let type: TypographyStyle; let groupStart: Bool }
    /// Height a plain-text row adds around its paragraph, measured once per layout.
    private var fastChrome: [ChromeKey: (chrome: CGFloat, step: CGFloat, natural: CGFloat)] = [:]
    private static let cellID = NSUserInterfaceItemIdentifier("MessageCell")
    private static let rowID = NSUserInterfaceItemIdentifier("MessageRow")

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
        tableView.onShowActions = { [weak self] in self?.showSelectedActions() }
        tableView.onFocusChange = { [weak self] focused in self?.setKeyboardFocus(focused) }
        tableView.onLeave = { [weak self] backwards in self?.leaveList(backwards: backwards) }
        let selection = tableView.textSelection
        selection.table = tableView
        selection.items = { [weak self] in self?.items ?? [] }
        selection.visibleRect = { [weak self] in
            guard let self else { return .zero }
            var visible = clip.bounds
            visible.origin.y += topInset
            visible.size.height -= topInset + bottomInset
            return visible
        }
        selection.scroll = { [weak self] in self?.scrollForSelection(by: $0) }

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
        scrollView.onPointer = { [weak self] in
            self?.updateHover()
            self?.updateCursor()
        }
        pointer = { [weak self] in self?.pointerOverList() }
        scrollView.onWindowChange = { [weak self] in
            self?.queueVisibilityReport()
            self?.joinKeyViewLoop()
            self?.scheduleResultFocus()
            guard let self else { return }
            if scrollView.window != nil, !isDismantled { wheel.install() } else { wheel.uninstall() }
        }
        wheel.view = tableView
        wheel.actions = { [weak self] in self?.quickActions(at: $0) ?? [] }
        wheel.isSuspended = { [weak self] in self?.actions.talksWithShift() == true }
        wheel.willOpen = { [weak self] in
            guard let self else { return }
            hideHoverBar()
        }
        tableView.textSelection.willSelect = { [weak self] in self?.clearSelection() }

        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: nil)
        }
        // Notifications instead of a `scrollWheel` override, which would opt the list out of
        // responsive scrolling. A wheel without phases only posts the second one.
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(readerScrolled), name: name, object: scrollView)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    }

    deinit {
        settleResizeTask?.cancel()
        highlightTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    /// Tears the controller down when its view leaves the hierarchy. Idempotent: the
    /// shared height store is written exactly once, so a repeated dismantle cannot
    /// overwrite a second window's newer heights for the same channel with stale ones.
    /// Spoiler/hover callbacks on `actions` are deliberately left installed: they may be
    /// shared with another window's controller and capture this one weakly, and their
    /// entry points check `isDismantled` before doing any work.
    func dismantle() {
        guard !isDismantled else { return }
        persistHeights()
        isDismantled = true
        settleResizeTask?.cancel()
        settleResizeTask = nil
        highlightTask?.cancel()
        highlightTask = nil
        focusedToken = nil
        isLiveWidthResizing = false
        isAnimatingToBottom = false
        sizerClearScheduled = false
        sizer.rootView = MeasuringRowHost()
        NotificationCenter.default.removeObserver(self)
        scrollView.onEndLiveResize = nil
        scrollView.onWindowChange = nil
        scrollView.onPointer = nil
        hoverSettle?.cancel()
        tableView.onNavigate = nil
        tableView.onDeleteSelection = nil
        tableView.onShowActions = nil
        tableView.onFocusChange = nil
        tableView.onLeave = nil
        tableView.textSelection.clear()
        wheel.uninstall()
        onNearTop = {}
        onVisibleNewest = { _, _ in }
        onDistance = { _ in }
        actions = RowActions()
        if hoveredID != nil { hideHoverBar() }
    }

    @objc private func visibilityChanged() { queueVisibilityReport() }
    func queueVisibilityReport() {
        guard !isDismantled else { return }
        DispatchQueue.main.async { [weak self] in
            self?.reportVisibility()
            self?.reportDistance()
        }
    }
    private func reportDistance() {
        guard !isDismantled, clip.bounds.height > 0 else { return }
        let left = documentHeight + bottomInset - clip.bounds.maxY
        let next = Distance(isAtNewest: pinnedToBottom || isAtBottom, isFar: !pinnedToBottom && left > max(240, clip.bounds.height / 2))
        guard next != distance else { return }
        distance = next
        onDistance(next)
    }
    private func reportVisibility() {
        // While the newest row slides in it is not in place yet, but the reader has not left. The
        // end of the slide reports again.
        guard !isDismantled, !isAnimatingToBottom else { return }
        guard NSApp?.isActive == true, let window = scrollView.window, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible),
              clip.bounds.height > 0 else { onVisibleNewest(nil, nil); return }
        // Keep the focused conversation even when the newest row is offscreen.
        // Only a visible newest message may trigger an automatic acknowledgement.
        guard clip.bounds.maxY >= documentHeight + bottomInset - 1,
              let row = items.lastIndex(where: {
                  if case .message(let message, _) = $0 { return message.delivery == .sent }
                  return false
              }) else { onVisibleNewest(nil, window); return }
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height -= topInset + bottomInset
        let rect = tableView.rect(ofRow: row)
        guard visible.height > 0, rect.intersects(visible), rect.maxY <= visible.maxY + 1,
              case .message(let message, _) = items[row] else { onVisibleNewest(nil, window); return }
        onVisibleNewest(message.id, scrollView.window)
    }

    // MARK: Updates

    func update(channelID newChannel: Snowflake, items newItems: [TimelineItem], revision newRevision: Int, change: TimelineChange, appendBase: Int? = nil, rowContext newContext: RowContext, topInset newTop: CGFloat, bottomInset newInset: CGFloat, lastReadID: Snowflake? = nil, hasUnread: Bool = false) {
        guard !isDismantled else { return }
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
        wheel.accent = newContext.accent
        defer {
            // The hovered message and the selected text may have changed or gone.
            refreshHoverBar()
            settleHover()
            tableView.textSelection.itemsChanged()
        }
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
            tableView.textSelection.clear()
            wheel.close()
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
            restoreHeights(channel: newChannel, context: newContext)
            reloadTable()
            clearSelection()
            applyInsets()
            scrollToBottom(animated: false)
            return
        }
        defer { debugScrollToTopIfRequested(); debugScrollUpIfRequested() }

        // The start of the channel can appear without a change to the messages.
        if newRevision == revision, newItems.count == items.count {
            if layoutChanged {
                let atBottom = pinnedToBottom
                let anchor = captureAnchor()
                dividerIndex = divider
                heights.removeAll()
                reloadTable()
                applyInsets()
                if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
            } else if contextChanged {
                // Accent, colours, developer mode or the account changed: nothing that sets a
                // row's height, so every cached height stays and only the drawn rows redraw.
                if dividerChanged { setDivider(divider, reloadCells: false) }
                reloadLoadedCells()
                refreshFocusRing()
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
        let wasAnimating = isAnimatingToBottom
        var anchor = captureAnchor()
        let oldCount = items.count
        let oldLastID = items.last?.id
        // A tail append straight onto the revision on screen leaves every old row alone
        // (grouping only looks back), so no scan of the old rows is needed. Skipped
        // revisions, a moved divider or a context/layout change take the full diff.
        let directAppend = appendBase == revision && !dividerChanged && !contextChanged && !layoutChanged
            && newItems.count > items.count && rowVersions.count == items.count && newItems.first?.id == items.first?.id
        revision = newRevision
        let plan = change == .reload ? nil
            : directAppend ? MessageListPlan.tailAppend(oldCount: items.count, newCount: newItems.count)
            : MessageListPlan.make(old: items, new: newItems, assumeUniqueOld: rowVersions.count == items.count)
        if let captured = anchor, (plan == nil || !plan!.removals.isEmpty),
           !newItems.contains(where: { $0.id == captured.itemID }),
           let oldIndex = items.firstIndex(where: { $0.id == captured.itemID }) {
            let survivors = Set(newItems.map(\.id))
            let candidates = Array(items.indices.suffix(from: oldIndex)) + Array(items.indices.prefix(oldIndex).reversed())
            if let row = candidates.first(where: { items[$0].message != nil && survivors.contains(items[$0].id) }) {
                let offset = tableView.rect(ofRow: row).minY - clip.bounds.minY - topInset
                anchor = ScrollAnchor(itemID: items[row].id, offset: Double(offset))
            }
        }
        if let plan {
            for row in plan.removals {
                let id = items[row].id
                rowVersions.removeValue(forKey: id)
                heights.removeValue(forKey: id)
            }
            for row in plan.insertions {
                let id = newItems[row].id
                rowVersions[id] = (rowVersions[id] ?? 0) + 1
            }
            for row in plan.reloads {
                let id = newItems[row].id
                rowVersions[id] = (rowVersions[id] ?? 0) + 1
                heights.removeValue(forKey: id)
            }
            if layoutChanged {
                heights.removeAll(keepingCapacity: true)
            }
        } else {
            let previous = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var nextVersions = Dictionary<TimelineItem.ID, Int>(minimumCapacity: newItems.count)
            for item in newItems where nextVersions[item.id] == nil {
                nextVersions[item.id] = (rowVersions[item.id] ?? 0) + (previous[item.id] == item ? 0 : 1)
            }
            rowVersions = nextVersions
            if layoutChanged {
                heights.removeAll(keepingCapacity: true)
            } else {
                if !heights.isEmpty {
                    heights = heights.filter { rowVersions[$0.key] == $0.value.key.revision }
                }
            }
        }
        // Capture the item that previously held the divider before replacing `items`.
        let oldDividerID = dividerIndex.flatMap { items.indices.contains($0) ? items[$0].id : nil }
        // Publish the final data source and divider before AppKit's atomic structural transaction.
        items = newItems
        dividerIndex = divider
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
            var reloads = layoutChanged ? IndexSet(items.indices) : plan.reloads
            let newDividerID = divider.flatMap { items.indices.contains($0) ? items[$0].id : nil }
            if !layoutChanged, oldDividerID != newDividerID {
                if let oldID = oldDividerID, let oldRow = items.firstIndex(where: { $0.id == oldID }) {
                    heights.removeValue(forKey: oldID)
                    reloads.insert(oldRow)
                }
                if let newID = newDividerID, let newRow = divider {
                    heights.removeValue(forKey: newID)
                    reloads.insert(newRow)
                }
            }
            if contextChanged && !layoutChanged { reloadLoadedCells() }
            if !reloads.isEmpty {
                let operation = PerformanceTrace.begin(.rowReload)
                tableView.reloadData(forRowIndexes: reloads, columnIndexes: IndexSet(integer: 0))
                noteHeights(reloads)
                PerformanceTrace.end(.rowReload, operation)
            }
            PerformanceTrace.end(.tableDiff, trace)
        } else {
            let newDividerID = divider.flatMap { items.indices.contains($0) ? items[$0].id : nil }
            if oldDividerID != newDividerID {
                if let oldID = oldDividerID { heights.removeValue(forKey: oldID) }
                if let newID = newDividerID { heights.removeValue(forKey: newID) }
            }
            reloadTable()
        }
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
            // SwiftUI can deliver a page and a live message in one update. Only rows added
            // straight below the ones on screen may slide in; anything else is a new window.
            let extendsTail = oldCount > 0 && plan?.removals.isEmpty == true && plan?.insertions.first == oldCount
            if fromMe || wasAtBottom { scrollToBottom(animated: extendsTail) } else { restoreOrShowNewest(anchor) }
        case .update:
            if wasAtBottom { scrollToBottom(animated: false) } else { restoreOrShowNewest(anchor) }
        case .prepend:
            // A row that arrived with the page, or is still sliding in, must stay followed.
            if wasAtBottom, wasAnimating || items.last?.id != oldLastID { scrollToBottom(animated: false) } else { restore(anchor) }
        }
    }

    /// Heights of recently shown channels, so returning to one does not re-measure every row.
    private struct SavedHeights {
        var width: CGFloat
        var context: RowContext
        var rows: [TimelineItem.ID: (hash: Int, divider: Bool, height: CGFloat)]
    }
    /// Shared across controllers, so a list rebuilt on a guild switch still finds the
    /// heights of channels shown before it. Bounded LRU by channel.
    private static var savedHeights: [Snowflake: SavedHeights] = [:]
    private static var savedOrder: [Snowflake] = []
    static let savedChannelLimit = 24

    /// Drops every saved channel height, for logout and memory pressure.
    static func clearSavedHeights() {
        savedHeights.removeAll()
        savedOrder.removeAll()
    }

    static var savedHeightChannelCount: Int { savedHeights.count }

    /// Saves the current channel's measured heights to the shared store.
    func persistHeights() {
        if let channelID { saveHeights(channel: channelID) }
    }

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
        Self.savedHeights[channel] = SavedHeights(width: measuredWidth, context: rowContext, rows: rows)
        Self.savedOrder.removeAll { $0 == channel }
        Self.savedOrder.append(channel)
        while Self.savedOrder.count > Self.savedChannelLimit { Self.savedHeights.removeValue(forKey: Self.savedOrder.removeFirst()) }
    }

    /// Reuses a saved height only for a row whose content, divider, width, layout and
    /// author naming are unchanged since it was measured.
    private func restoreHeights(channel: Snowflake, context: RowContext) {
        guard let saved = Self.savedHeights[channel], saved.context.layoutKey == context.layoutKey else { return }
        // A fresh controller has not measured yet: adopt the width its first pass will use.
        if measuredWidth == 0 { measuredWidth = clip.bounds.width > 10 ? clip.bounds.width : 700 }
        guard saved.width == measuredWidth else { return }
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
        noteHeights(rows)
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
        noteHeights(rows)
    }

    /// Applies new row heights at once. AppKit otherwise slides the rows to their new place
    /// while the scroll position has already moved, so the conversation jumps and drifts back.
    private func noteHeights(_ rows: IndexSet) {
        NSAnimationContext.beginGrouping()
        defer { NSAnimationContext.endGrouping() }
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        tableView.noteHeightOfRows(withIndexesChanged: rows)
    }

    private func reloadTable() {
        let trace = PerformanceTrace.begin(.tableReload)
        defer { PerformanceTrace.end(.tableReload, trace) }
        tableView.reloadData()
    }

    /// The divider is drawn inside the first unread row, so only the rows that gained or lost
    /// it need a fresh height; every other row keeps its cached measurement.
    private func setDivider(_ index: Int?, reloadCells: Bool = true) {
        let rows = IndexSet([dividerIndex, index].compactMap { $0 }.filter { items.indices.contains($0) })
        dividerIndex = index
        guard !rows.isEmpty else { return }
        for row in rows { heights.removeValue(forKey: items[row].id) }
        if reloadCells {
            tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        }
        noteHeights(rows)
    }

    /// A row is its message plus, for the first unread one, the divider above it. Keeping the
    /// divider inside the row leaves row identity, heights and the scroll anchor untouched.
    private func rowView(_ row: Int, context: RowContext) -> some View {
        rowContent(row, context: context).themedText(context.textColors).environment(\.selectsAcrossMessages, true)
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

    /// Redraws every row the table currently holds a cell for, without re-measuring any.
    private func reloadLoadedCells() {
        guard !items.isEmpty else { return }
        let trace = PerformanceTrace.begin(.visibleReload)
        defer { PerformanceTrace.end(.visibleReload, trace) }
        tableView.reloadData(forRowIndexes: IndexSet(items.indices), columnIndexes: IndexSet(integer: 0))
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

    func selectedActions() -> MessageRowQuickActions? {
        let row = tableView.selectedRow
        guard !isDismantled, hasKeyboardFocus, items.indices.contains(row), let rowContext,
              let message = items[row].message, message.channelID == channelID,
              message.delivery == .sent else { return nil }
        return MessageRowQuickActions(message: message, context: rowContext, actions: actions,
                                      beginKeyboardAction: { [weak self] destination in
            guard let self, let window = tableView.window, selectedMessageMatches(message) else { return }
            actions.rememberKeyboardReturn(destination) { [weak self, weak window] in
                guard let self, let window, window === tableView.window, window.attachedSheet == nil,
                      selectedMessageMatches(message) else { return }
                window.makeFirstResponder(tableView)
            }
        })
    }

    private func selectedMessageMatches(_ message: Message) -> Bool {
        let row = tableView.selectedRow
        return !isDismantled && channelID == message.channelID && items.indices.contains(row)
            && items[row].message?.id == message.id
    }

    private func showSelectedActions() {
        guard let content = selectedActions(), tableView.window != nil else { return }
        let row = tableView.selectedRow
        tableView.scrollRowToVisible(row)
        let visible = tableView.rect(ofRow: row).intersection(tableView.visibleRect)
        guard !visible.isEmpty else { return }
        let menu = NSHostingMenu(rootView: content)
        menu.popUp(positioning: nil, at: NSPoint(x: visible.midX, y: visible.midY), in: tableView)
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
        // One selection at a time, so Delete and Copy never mean another message than the marked one.
        tableView.textSelection.clear()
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
        if hasKeyboardFocus && !focused && tableView.selectedRow >= 0 {
            // Once the reader has visited the search result, dismiss only
            // the flash. Its timer must not clear the selection mid-edit.
            tableView.selectionHighlightStyle = .none
        }
        hasKeyboardFocus = focused
        let fromMouse = NSApp.currentEvent.map { [.leftMouseDown, .leftMouseDragged, .rightMouseDown, .otherMouseDown].contains($0.type) } ?? false
        if focused, !fromMouse, tableView.selectedRow < 0, !items.isEmpty {
            // Focus lands where the reader already is, without moving the scroll position.
            let range = tableView.rows(in: clip.bounds)
            select(min(max(range.length > 0 ? range.location : 0, 0), items.count - 1), scroll: .none)
        }
        refreshFocusRing()
    }

    private func refreshFocusRing() {
        let selected = hasKeyboardFocus ? tableView.selectedRow : -1
        // The ring may stand on a row a shorter list no longer has. Asking the table for it raises
        // an exception, and one thrown through a SwiftUI update leaves the process corrupted.
        for row in [ringRow ?? -1, selected] where row >= 0 && row < tableView.numberOfRows {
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
        stopAnimatingToBottom()
        isAdjusting = true
        let maxY = documentHeight + bottomInset - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: min(max(target, minOriginY), max(maxY, minOriginY))))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = false
        pinnedToBottom = isAtBottom
    }

    private var editRequest = 0
    private var revealsEdited = false

    /// Keeps the edited message in view while the composer grows and messages arrive, until the
    /// reader scrolls. A new request brings it back.
    func revealEdited(_ id: Snowflake?, request: Int) {
        if request != editRequest { editRequest = request; revealsEdited = true }
        guard let id else { revealsEdited = false; return }
        guard revealsEdited, !isDismantled, let row = items.firstIndex(where: {
            if case .message(let message, _) = $0 { return message.id == id }; return false
        }) else { return }
        scrollRowIntoView(row)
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

    static let scrollBarMargin: CGFloat = 16

    /// Pads the top so a short conversation sits at the bottom, like every chat app.
    private func applyInsets() {
        let wasAdjusting = isAdjusting
        isAdjusting = true
        defer { isAdjusting = wasAdjusting }
        tableView.layoutSubtreeIfNeeded()
        let visible = clip.frame.height
        topPadding = max(0, visible - topInset - documentHeight - bottomInset)
        scrollView.contentInsets = NSEdgeInsets(top: topInset + topPadding, left: 0, bottom: bottomInset, right: 0)
        // These come on top of the insets above. The scroll bar runs past the composer, down to where
        // the corner of the window begins.
        scrollView.scrollerInsets = NSEdgeInsets(top: -topPadding, left: 0, bottom: Self.scrollBarMargin - bottomInset, right: 0)
    }

    private var focusedToken: UUID?
    private var highlightTask: Task<Void, Never>?
    private weak var focusSource: ChannelTimeline?

    private func scheduleResultFocus() {
        guard !isDismantled, let token = focusedToken, let source = focusSource,
              let window = tableView.window else { return }
        // SwiftUI can install a new composer and a table in the same update.
        // Wait for installation, then check the target again before moving focus.
        DispatchQueue.main.async { [weak self, weak source, weak window] in
            guard let self, let source, let window, !isDismantled, tableView.window === window,
                  window.attachedSheet == nil, focusedToken == token, source.channelID == channelID,
                  items.indices.contains(tableView.selectedRow),
                  items[tableView.selectedRow].message?.id == source.focus?.id,
                  source.takeKeyboardTarget(token) else { return }
            window.makeFirstResponder(tableView)
        }
    }

    func focusMessage(_ request: ChannelTimeline.Focus?, source: ChannelTimeline? = nil) {
        guard !isDismantled, request?.token != focusedToken else { return }
        focusSource = source
        highlightTask?.cancel()
        tableView.deselectAll(nil)
        tableView.selectionHighlightStyle = .none
        selectedItemID = nil
        refreshFocusRing()
        focusedToken = request?.token
        guard let request, source?.takeFocus(request.token) ?? true, let row = items.firstIndex(where: {
            if case .message(let message, _) = $0 { return message.id == request.id }; return false
        }) else { return }
        stopAnimatingToBottom()
        tableView.layoutSubtreeIfNeeded()
        tableView.scrollRowToVisible(row)
        pinnedToBottom = false
        tableView.selectionHighlightStyle = .regular
        selectedItemID = items[row].id
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        refreshFocusRing()
        scheduleResultFocus()
        highlightTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, focusedToken == request.token, tableView.selectionHighlightStyle == .regular else { return }
            tableView.selectionHighlightStyle = .none
            // A search flash may expire after keyboard navigation or while a
            // menu is open. Never discard the reader's selection in that case.
            if !hasKeyboardFocus { clearSelection() }
        }
    }

    /// A running animation keeps writing its own positions over every later scroll, so each
    /// other scroll ends it first.
    private func stopAnimatingToBottom() {
        guard isAnimatingToBottom else { return }
        isAnimatingToBottom = false
        bottomAnimation += 1
        let wasAdjusting = isAdjusting
        isAdjusting = true
        defer { isAdjusting = wasAdjusting }
        let origin = clip.bounds.origin
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            clip.animator().setBoundsOrigin(origin)
        }
        // The superseded slide no longer reports when it ends.
        queueVisibilityReport()
    }

    @objc private func readerScrolled() {
        revealsEdited = false
        guard !isDismantled, isAnimatingToBottom else { return }
        stopAnimatingToBottom()
        pinnedToBottom = isAtBottom
    }

    /// Slides there from nearby. From far away the rows on the way would all have to be built.
    func scrollToNewest(request: Int) {
        defer { newestRequest = request }
        guard let newestRequest, newestRequest != request else { return }
        scrollToBottom(animated: documentHeight + bottomInset - clip.bounds.maxY < 3 * clip.bounds.height)
        // The button goes with the click, not with the first step of the slide.
        queueVisibilityReport()
    }

    func scrollToBottom(animated: Bool) {
        pinnedToBottom = true
        if !animated { stopAnimatingToBottom() }
        tableView.layoutSubtreeIfNeeded()
        let y = max(minOriginY, documentHeight + bottomInset - clip.bounds.height)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isAnimatingToBottom = true
            bottomAnimation += 1
            let animation = bottomAnimation
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.bottomAnimation == animation else { return }
                    self.isAnimatingToBottom = false
                    self.scrollView.reflectScrolledClipView(self.clip)
                    self.queueVisibilityReport()
                }
            }
        } else {
            stopAnimatingToBottom()
            isAdjusting = true
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            isAdjusting = false
        }
    }

    /// Moves the list under a drag that selects text, within the same limits as a wheel.
    private func scrollForSelection(by distance: CGFloat) {
        stopAnimatingToBottom()
        let maxY = max(minOriginY, documentHeight + bottomInset - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(max(clip.bounds.minY + distance, minOriginY), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    func captureAnchor() -> ScrollAnchor? {
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height = max(1, visible.height - topInset)
        let range = tableView.rows(in: visible)
        guard range.length > 0 else { return nil }
        // Prefer the first message row that starts inside the viewport. A day separator is no
        // place to hold on to: older rows of the same day move it to the top of their page.
        var row = range.location
        for candidate in range.location..<NSMaxRange(range) where candidate < items.count
            && items[candidate].message != nil && tableView.rect(ofRow: candidate).minY >= visible.minY {
            row = candidate; break
        }
        guard row < items.count else { return nil }
        return ScrollAnchor(itemID: items[row].id, offset: Double(tableView.rect(ofRow: row).minY - visible.minY))
    }

    /// Keeps the reader's place, or shows the newest message when none of the rows they were
    /// looking at survived: the old offset would point at an arbitrary row of the new window.
    private func restoreOrShowNewest(_ anchor: ScrollAnchor?) {
        if !restore(anchor) { scrollToBottom(animated: false) }
    }

    @discardableResult private func restore(_ anchor: ScrollAnchor?) -> Bool {
        guard let anchor else { return false }
        stopAnimatingToBottom()
        isAdjusting = true
        defer { isAdjusting = false; pinnedToBottom = isAtBottom }
        tableView.layoutSubtreeIfNeeded()
        guard let restored = anchor.restoredOrigin(items: items, rowTop: { Double(self.tableView.rect(ofRow: $0).minY) }) else { return false }
        let y = restored - Double(topInset)
        let maxY = documentHeight + bottomInset - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: min(max(CGFloat(y), minOriginY), max(maxY, minOriginY))))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    // MARK: Action wheel

    let wheel = MessageActionWheel()

    /// The actions of the message at a point of the window, unless something floats above it.
    private func quickActions(at location: NSPoint) -> [MessageQuickAction] {
        guard let rowContext, !isDismantled, let message = message(at: tableView.convert(location, from: nil)),
              let content = tableView.window?.contentView,
              content.hitTest(content.superview?.convert(location, from: nil) ?? location)?.isDescendant(of: tableView) == true else { return [] }
        return MessageQuickAction.available(for: message, context: rowContext, actions: actions)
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
    /// The pointer in the scroll view, or nil while it is not over the list.
    var pointer: () -> NSPoint? = { nil }

    private func pointerOverList() -> NSPoint? {
        // Another window, such as a popover, may lie over the list.
        guard let window = scrollView.window,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber else { return nil }
        let point = scrollView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return scrollView.bounds.contains(point) ? point : nil
    }

    /// Shows the bar of the message under the pointer. It goes by where the pointer is, not by
    /// what it entered and left: the bar lies half over the row above, so the pointer can leave
    /// it into a row it was in all along, and a bar that is taken away never hears it was left.
    func updateHover() {
        guard !isDismantled else { return }
        let point = pointer()
        if let point, !hoverHost.isHidden, hoverHost.frame.contains(point) { return }
        guard let point, let message = message(at: tableView.convert(point, from: scrollView)) else { hideHoverBar(); return }
        if message.id != hoveredID { showHoverBar(for: message.id) }
    }

    private var setsCursor = false

    /// The hand over links and buttons, and the text cursor over the rest of a text.
    func updateCursor() {
        guard !isDismantled else { return }
        var cursor: NSCursor?
        if let point = pointer() {
            // The bar is nothing but buttons.
            cursor = !hoverHost.isHidden && hoverHost.frame.contains(point) ? .pointingHand
                : tableView.textSelection.cursor(at: tableView.convert(point, from: scrollView))
        }
        if let cursor { cursor.set() } else if setsCursor { NSCursor.arrow.set() }
        setsCursor = cursor != nil
    }

    /// The sent message at a point of the table, unless the composer or a header covers it.
    /// Notices such as "joined the server" have no actions.
    private func message(at point: NSPoint) -> Message? {
        var visible = clip.bounds
        visible.origin.y += topInset
        visible.size.height -= topInset + bottomInset
        guard visible.contains(point), tableView.numberOfRows == items.count else { return nil }
        let row = tableView.row(at: point)
        guard items.indices.contains(row), let message = items[row].message, message.delivery == .sent, message.systemText == nil else { return nil }
        return message
    }

    private var hoverSettle: Task<Void, Never>?
    private var hoverMoved = ContinuousClock.now
    private var hoverRest: Duration { .milliseconds(120) - (ContinuousClock.now - hoverMoved) }

    /// The rows moved and the pointer did not. Once they rest, the bar goes to the message that
    /// is under it now.
    private func settleHover() {
        hoverMoved = .now
        guard hoverSettle == nil, !isDismantled else { return }
        hoverSettle = Task { [weak self] in
            while let rest = self?.hoverRest, rest > .zero {
                do { try await Task.sleep(for: rest) } catch { return }
            }
            self?.hoverSettle = nil
            self?.updateHover()
        }
    }

    private func hideHoverBar() {
        hoveredID = nil
        guard !hoverHost.isHidden else { return }
        hoverHost.isHidden = true
        hoverHost.rootView = AnyView(EmptyView())
    }

    /// Last row the hovered message was found on, so a scroll re-checks one row instead of
    /// scanning the timeline.
    private var hoveredRowHint: Int?

    private func hoveredRow(_ id: Snowflake) -> (Int, Message)? {
        if let hint = hoveredRowHint, hint < items.count,
           case .message(let message, _) = items[hint], message.id == id { return (hint, message) }
        for (row, item) in items.enumerated() {
            if case .message(let message, _) = item, message.id == id { hoveredRowHint = row; return (row, message) }
        }
        hoveredRowHint = nil
        return nil
    }

    private func showHoverBar(for id: Snowflake) {
        guard let rowContext, let (row, message) = hoveredRow(id), message.delivery == .sent else { hideHoverBar(); return }
        hoveredID = id
        hoverHost.rootView = AnyView(
            MessageHoverBar(message: message, context: rowContext, actions: actions)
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
        guard !isDismantled else { return }
        queueVisibilityReport()
        if let id = hoveredID, let (row, _) = hoveredRow(id) { positionHoverBar(row: row) }
        settleHover()
        if !isAdjusting && !isAnimatingToBottom && !scrollView.isSizingContent {
            pinnedToBottom = isAtBottom
        }
        if clip.bounds.minY + topInset < 1_400, !items.isEmpty { onNearTop() }
    }

    @objc private func frameChanged() {
        guard !isDismantled else { return }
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
        guard !isDismantled else { return }
        settleResizeTask?.cancel()
        settleResizeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            guard let self, !self.isDismantled, !Task.isCancelled else { return }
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
            // The width is already part of each key. Keep the last measurement
            // in place instead of copying the entire history during a drag.
            daySeparatorHeight = nil
            measuredWidth = clip.bounds.width
        }
        if full {
            noteHeights(IndexSet(integersIn: 0..<items.count))
        } else {
            let range = tableView.rows(in: clip.bounds)
            if range.length > 0 {
                noteHeights(IndexSet(integersIn: range.location..<NSMaxRange(range)))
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
            guard let self, !self.isDismantled else { return }
            let y = max(self.minOriginY, self.documentHeight + self.bottomInset - self.clip.bounds.height - CGFloat(points))
            self.clip.scroll(to: NSPoint(x: 0, y: y))
            self.scrollView.reflectScrolledClipView(self.clip)
        }
    }
    private func debugScrollToTopIfRequested() {
        guard MockDebugHooks.enabled, UserDefaults.standard.bool(forKey: "PaneCordDebugScrollTop"), debugTicks < 8, !items.isEmpty else { return }
        debugTicks += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.isDismantled else { return }
            let before = self.captureAnchor()
            FileHandle.standardError.write(Data("rows=\(self.items.count) anchor=\(String(describing: before))\n".utf8))
            self.clip.scroll(to: NSPoint(x: 0, y: self.minOriginY))
            self.scrollView.reflectScrolledClipView(self.clip)
        }
    }

    func spoilerDidReveal() {
        guard !isDismantled else { return }
        // Defer AppKit layout out of the SwiftUI button action/update transaction.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isDismantled else { return }
            self.remeasure(rows: IndexSet(integersIn: 0..<self.items.count), clearAll: true)
        }
    }

    /// Every row showing this message: normally one, but a timeline can hold a reused
    /// message id twice, and both rows then change height. An identity whose row was
    /// removed between the reveal and this deferred pass matches nothing. Matching is a
    /// linear scan of ids/channel ids; an index maintained on every timeline update
    /// would cost an O(n) rebuild far more often than a spoiler tap happens.
    static func spoilerRows(in items: [TimelineItem], identity: MessagePresentationIdentity) -> IndexSet {
        IndexSet(items.indices.filter {
            guard case .message(let message, _) = items[$0] else { return false }
            return message.id == identity.messageID && message.channelID == identity.channelID
        })
    }

    /// A revealed spoiler changes only its own message's height, so only that row re-measures.
    func spoilerDidReveal(_ identity: MessagePresentationIdentity) {
        guard !isDismantled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isDismantled else { return }
            let rows = Self.spoilerRows(in: self.items, identity: identity)
            guard !rows.isEmpty else { return }
            self.remeasure(rows: rows, clearAll: false)
        }
    }

    /// The parts that only show once the chat has set their action, each making its row taller.
    private struct RowParts: Equatable {
        var polls = false
        var invites = false
        var threads = false
    }

    /// A new chat sets its actions after the list has measured its first rows. Those with a poll,
    /// an invite or a thread then grow, and would be cut off at their old height.
    private func followRowParts() {
        guard !isDismantled else { return }
        let parts = withObservationTracking {
            RowParts(polls: actions.pollVote != nil, invites: actions.invitePreview != nil, threads: actions.threadCard != nil)
        } onChange: { [weak self] in
            // The new value is not in place yet, and the other actions follow it.
            Task { @MainActor in self?.followRowParts() }
        }
        guard parts != rowParts else { return }
        rowParts = parts
        let rows = IndexSet(items.indices.filter {
            guard case .message(let message, _) = items[$0] else { return false }
            return message.poll != nil || !InviteLinks.codes(in: message.content).isEmpty || actions.threadCard?(message) != nil
        })
        if !rows.isEmpty { remeasure(rows: rows, clearAll: false) }
    }

    /// Rows whose height `spoilerDidReveal` dropped last, for tests.
    private(set) var lastRemeasuredRows = IndexSet()

    private func remeasure(rows: IndexSet, clearAll: Bool) {
        let atBottom = pinnedToBottom
        let anchor = captureAnchor()
        if clearAll {
            heights.removeAll(keepingCapacity: true)
        } else {
            for row in rows {
                heights.removeValue(forKey: items[row].id)
            }
        }
        lastRemeasuredRows = rows
        noteHeights(rows)
        applyInsets()
        if atBottom { scrollToBottom(animated: false) } else { restore(anchor) }
    }

    // MARK: Data source & delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    private func scheduleSizerReset() {
        guard !isDismantled, !sizerClearScheduled else { return }
        sizerClearScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isDismantled else { return }
            self.sizerClearScheduled = false
            self.sizer.rootView = MeasuringRowHost()
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < items.count, let rowContext else { return 44 }
        let width = clip.bounds.width > 10 ? clip.bounds.width : 700
        let liveResizing = scrollView.inLiveResize || isLiveWidthResizing
        if abs(width - measuredWidth) > 0.5 && !liveResizing {
            daySeparatorHeight = nil
            measuredWidth = width
        }
        let item = items[row]
        let isDivider = row == dividerIndex
        let key = HeightKey(id: item.id, revision: rowVersions[item.id] ?? 0, layout: rowContext.layoutKey, width: width, divider: isDivider)
        let uniqueIdentities = rowVersions.count == items.count
        if uniqueIdentities, let cached = heights[key.id] {
            if cached.key == key { return cached.height }
            // Only a width mismatch may be deferred, and only offscreen.
            if liveResizing, clip.bounds.height > 0, cached.key.revision == key.revision,
               cached.key.layout == key.layout, cached.key.divider == key.divider,
               !tableView.rows(in: clip.bounds).contains(row) { return cached.height }
        }
        if case .day = item, !isDivider, let cachedDay = daySeparatorHeight,
           cachedDay.width == width, cachedDay.layout == rowContext.layoutKey {
            if uniqueIdentities {
                heights[key.id] = (key, cachedDay.height)
            }
            return cachedDay.height
        }
        let trace = PerformanceTrace.begin(.heightCalculation)
        defer { PerformanceTrace.end(.heightCalculation, trace) }
        let height: CGFloat
        if !isDivider, let fast = fastHeight(item, context: rowContext, width: width) {
            height = fast
        } else {
            height = sizerHeight(item, context: rowContext, width: width, divider: isDivider)
        }
        // The measuring host is reused across back-to-back height calls and cleared once
        // after the layout pass, so a media row is not retained past the burst either.
        scheduleSizerReset()
        if case .day = item, !isDivider {
            daySeparatorHeight = (width, rowContext.layoutKey, height)
        }
        if uniqueIdentities {
            heights[key.id] = (key, height)
        }
        return height
    }

    private func sizerHeight(_ item: TimelineItem, context: RowContext, width: CGFloat, divider: Bool) -> CGFloat {
        sizer.rootView = MeasuringRowHost(item: item, context: context, actions: actions,
                                          selectOptions: selectOptions, hasDivider: divider)
        return max(ceil(sizer.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height), 1)
    }

    /// Core Text height of a plain-text row, or nil when the row needs the SwiftUI sizer.
    func fastHeight(_ item: TimelineItem, context: RowContext, width: CGFloat) -> CGFloat? {
        guard case .message(let message, let groupStart) = item else { return nil }
        let density = context.density
        let textWidth = RowHeightFastPath.textWidth(width, density: density)
        let type = Typography.shared.style
        guard textWidth >= 240, let font = RowHeightFastPath.font(type),
              !groupStart || (RowHeightFastPath.plainHeader(message, context: context)
                  && RowHeightFastPath.headerFits(name: context.displayNames[message.author.id] ?? message.author.displayName,
                                                  timestamp: MessageAnnouncement.timestamp(message.timestamp),
                                                  type: type, width: textWidth)),
              let text = RowHeightFastPath.plainText(message, actions: actions) else { return nil }
        let padding = RowHeightFastPath.padding(density, groupStart: groupStart)
        let key = ChromeKey(layout: context.layoutKey, type: type, groupStart: groupStart)
        let calibration: (chrome: CGFloat, step: CGFloat, natural: CGFloat)
        if let cached = fastChrome[key] {
            calibration = cached
        } else {
            // One-line and four-line references give SwiftUI's per-line step; four lines
            // always outgrow the avatar, so the rest is header + spacing.
            var reference = message
            reference.content = "Ag"
            let one = sizerHeight(.message(reference, groupStart: groupStart), context: context, width: width, divider: false)
            reference.content = "Ag\nAg\nAg\nAg"
            let four = sizerHeight(.message(reference, groupStart: groupStart), context: context, width: width, divider: false)
            scheduleSizerReset()
            let step = (four - one) / 3
            let natural = RowHeightFastPath.lineHeights("Ag", font: font, width: textWidth).first ?? 0
            calibration = (four - padding - 4 * step, step, natural)
            fastChrome[key] = calibration
        }
        let natural = calibration.natural
        let lines = RowHeightFastPath.lineHeights(text, font: font, width: textWidth)
        guard !lines.isEmpty else { return nil }
        // Each line costs SwiftUI's step, plus however much a fallback face is taller.
        let body = lines.reduce(0) { $0 + calibration.step + max(0, $1 - natural) } + 1
        let chrome = calibration.chrome
        let gutter = groupStart ? DensityMetrics(density).avatar : 1
        return max(ceil(padding + max(gutter, chrome + body)), 1)
    }

    /// The SwiftUI sizer's height for a row, for calibration tests.
    func swiftUIHeight(_ item: TimelineItem, context: RowContext, width: CGFloat) -> CGFloat {
        sizerHeight(item, context: context, width: width, divider: false)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        // The table never lets go of a view it cannot use again.
        let rowView = tableView.makeView(withIdentifier: Self.rowID, owner: nil) as? MessageRowBackground ?? MessageRowBackground()
        rowView.identifier = Self.rowID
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

/// Deterministic height for the common plain-text row, measured with Core Text instead of a
/// SwiftUI layout pass. Rows that could draw anything besides one plain paragraph return nil
/// and go through the hosting sizer. The row's chrome (padding, header, spacing) is taken from
/// one sizer measurement per layout, so only the paragraph height is computed here.
@MainActor
enum RowHeightFastPath {
    /// The paragraph a row draws when it is eligible, or nil.
    static func plainText(_ message: Message, actions: RowActions?) -> String? {
        guard !PluginHost.shared.hasActivePlugins,
              message.systemText == nil, message.delivery == .sent, message.reply == nil,
              message.forward == nil, message.attachments.isEmpty, message.embeds.isEmpty,
              message.stickers.isEmpty, message.reactions.isEmpty, message.components.isEmpty,
              message.poll == nil, message.editedAt == nil, !message.tts, !message.hideContent,
              !message.usesComponentsV2, message.pendingUploadNames.isEmpty, message.customEmoji.isEmpty,
              !message.content.isEmpty, !message.content.contains("||"),
              MessageContentRenderer.isPlainInlineText(message.content),
              !message.content.localizedCaseInsensitiveContains("discord"),
              MessageContentRenderer.jumbo(message.content, emoji: []) == nil,
              actions?.threadCard?(message) == nil
        else { return nil }
        let blocks = MessageContentRenderer.blocks(message.content, mentions: MessageContentRenderer.mentionTable(message),
                                                   emoji: message.customEmoji, accent: .monochrome)
        guard blocks.count == 1, case .paragraph(let text) = blocks[0], text.parts.count == 1,
              text.emoji.isEmpty, !text.segments.contains(where: \.concealed) else { return nil }
        return String(text.parts[0].characters)
    }

    /// True when the header is one plain line: no badge, tag or name style, Latin-only name.
    static func plainHeader(_ message: Message, context: RowContext) -> Bool {
        let author = message.author
        guard !author.isBot, author.guildTag == nil, author.shownNameStyle == nil else { return false }
        let name = context.displayNames[author.id] ?? author.displayName
        return name.count <= 32 && name.unicodeScalars.allSatisfy { $0.value < 0x250 }
    }

    /// True when the header's name and timestamp fit on one line at `width`, as the row
    /// lays them out (semibold 14.5 name, 8pt gap, 11.5 timestamp). A few points of slack
    /// cover rounding between Core Text and SwiftUI.
    static func headerFits(name: String, timestamp: String, type: TypographyStyle, width: CGFloat) -> Bool {
        let size = 14.5 * type.scale
        let nameFont: NSFont = type.textFont
            .flatMap { NSFont(name: $0, size: size) }
            .map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
            ?? .systemFont(ofSize: size, weight: .semibold)
        func lineWidth(_ text: String, _ font: NSFont) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        let reserve = 8 + lineWidth(timestamp, .systemFont(ofSize: 11.5)) + 4
        return ceil(lineWidth(name, nameFont)) + reserve <= width
    }

    static func font(_ type: TypographyStyle) -> NSFont? {
        let size = MessageContentRenderer.bodySize * type.scale
        guard let name = type.textFont else { return .systemFont(ofSize: size) }
        return NSFont(name: name, size: size)
    }

    /// Width of the body column for a table width.
    static func textWidth(_ width: CGFloat, density: Density) -> CGFloat {
        width - LayoutMetrics.columnInset - 24 - DensityMetrics(density).avatar - 12
    }

    /// Core Text lines of `text` at `width`: each line's natural height (ascent + descent +
    /// leading, so fallback CJK and emoji faces count).
    static func lineHeights(_ text: String, font: NSFont, width: CGFloat) -> [CGFloat] {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let string = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style])
        let setter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 1_000_000), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else { return [] }
        return lines.map { line in
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            return ascent + descent + leading
        }
    }

    /// Fixed vertical padding around the row stack.
    static func padding(_ density: Density, groupStart: Bool) -> CGFloat {
        let m = DensityMetrics(density)
        return groupStart ? m.groupSpacing + m.rowVertical : m.rowVertical * 2
    }
}
