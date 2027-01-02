import AppKit
import SwiftUI

// SwiftUI selects text inside one `Text` only, and every paragraph, list item and code block of a
// message is its own. Here the message list owns the selection instead, so a drag can run across
// all of them and across messages. The texts are still drawn by SwiftUI: a view behind each one
// knows where its characters are and paints the highlight.

// MARK: - What a text says

/// The characters of one drawn text, with what copying it should give.
struct SelectableContent {
    /// Custom emoji are images, which count as one character here and in the layout.
    private(set) var text = ""
    private(set) var links: [(range: Range<Int>, url: URL)] = []
    /// Mentions, with the colour behind them.
    private(set) var pills: [(range: Range<Int>, color: NSColor)] = []
    /// Names of the custom emoji by their place in the text.
    private(set) var emoji: [Int: String] = [:]
    /// What copying puts before the text: the empty lines above it, and the bullet or number drawn
    /// beside a list item, with its indentation.
    var marker = ""

    /// In UTF-16 units, like every offset into a text here and in the layout.
    var length: Int { text.utf16.count }

    init(code: String, marker: String = "") {
        text = code
        self.marker = marker
    }

    init(_ rich: RichText, marker: String = "") {
        self.marker = marker
        for (index, part) in rich.parts.enumerated() {
            for run in part.runs {
                let start = length
                text += String(part[run.range].characters)
                if let url = run.link { links.append((start..<length, url)) }
                if let color = run.swiftUI.backgroundColor { pills.append((start..<length, NSColor(color))) }
            }
            if index < rich.emoji.count {
                emoji[length] = ":\(rich.emoji[index].name):"
                text += "\u{FFFC}"
            }
        }
    }

    /// What a message says when no row draws it, for a selection that passed over it.
    static func contents(of blocks: [MessageBlock]) -> [SelectableContent] {
        blocks.enumerated().compactMap { index, block in
            let above = blocks.blankLines(above: index)
            return switch block {
            case .paragraph(let text), .heading(let text, _), .subtext(let text), .quote(let text, _):
                SelectableContent(text.presentation(revealed: []), marker: above)
            case .listItem(let text, let marker, let depth):
                SelectableContent(text.presentation(revealed: []), marker: above + Self.marker(marker, depth: depth))
            case .code(_, let body): SelectableContent(code: body, marker: above)
            case .spoiler, .blank: nil
            }
        }
    }

    static func marker(_ marker: String, depth: Int) -> String { String(repeating: "  ", count: depth) + marker + " " }

    /// The text to copy for a range: emoji by name, and without the padding inside mentions.
    func copied(_ range: Range<Int>) -> String {
        let all = text as NSString
        var result = "", cursor = range.lowerBound
        for offset in emoji.keys.filter(range.contains).sorted() {
            result += all.substring(with: NSRange(cursor..<offset)) + (emoji[offset] ?? "")
            cursor = offset + 1
        }
        result += all.substring(with: NSRange(cursor..<range.upperBound))
        return result.replacingOccurrences(of: "\u{2009}", with: "")
    }

    func word(at offset: Int) -> Range<Int> {
        guard length > 0 else { return 0..<0 }
        let range = NSAttributedString(string: text).doubleClick(at: min(max(0, offset), length - 1))
        return range.location..<NSMaxRange(range)
    }

    func paragraph(at offset: Int) -> Range<Int> {
        var start = 0, end = 0
        (text as NSString).getParagraphStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: min(max(0, offset), length), length: 0))
        return start..<end
    }
}

// MARK: - Where its characters are

/// The place of every character of a drawn text, read from the layout SwiftUI drew it with.
struct TextGeometry {
    struct Glyph { var range: Range<Int>; var rect: CGRect; var rightToLeft: Bool }
    struct Line { var rect: CGRect; var glyphs: [Glyph]; var range: Range<Int> }
    private(set) var lines: [Line] = []

    /// Nil when the layout does not match the text, so a selection never copies something else
    /// than what it highlights.
    init?(_ layout: Text.Layout, text: String, origin: CGPoint) {
        // The layout counts the characters of each paragraph from zero.
        let paragraphs = Self.paragraphs(text)
        guard let zero = layout.lazy.flatMap({ $0 }).flatMap(\.characterIndices).min() else { return nil }
        var paragraph = -1
        for line in layout {
            var glyphs: [Glyph] = []
            var isFirst = line.isEmpty
            for run in line {
                for slice in run {
                    guard let offset = slice.characterIndices.map({ zero.distance(to: $0) }).min() else { continue }
                    if offset == 0 { isFirst = true }
                    glyphs.append(Glyph(range: offset..<offset, rect: slice.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y),
                                        rightToLeft: run.layoutDirection == .rightToLeft))
                }
            }
            if isFirst || paragraph < 0 { paragraph += 1 }
            guard paragraphs.indices.contains(paragraph) else { return nil }
            let own = paragraphs[paragraph]
            // What follows the text itself, such as "(edited)", is not part of it.
            glyphs = glyphs.compactMap { glyph in
                let start = own.lowerBound + glyph.range.lowerBound
                return start < own.upperBound ? Glyph(range: start..<start, rect: glyph.rect, rightToLeft: glyph.rightToLeft) : nil
            }
            lines.append(Line(rect: line.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y), glyphs: glyphs, range: own))
        }
        guard paragraph == paragraphs.count - 1 else { return nil }
        // A glyph reaches to the next one that starts, which covers ligatures and joined emoji.
        let starts = Set(lines.flatMap(\.glyphs).map(\.range.lowerBound)).sorted()
        let next = Dictionary(uniqueKeysWithValues: zip(starts, starts.dropFirst()))
        for line in lines.indices {
            let own = lines[line].range
            for glyph in lines[line].glyphs.indices {
                let start = lines[line].glyphs[glyph].range.lowerBound
                lines[line].glyphs[glyph].range = start..<min(next[start] ?? own.upperBound, own.upperBound)
            }
            let ranges = lines[line].glyphs.map(\.range)
            if let low = ranges.map(\.lowerBound).min(), let high = ranges.map(\.upperBound).max() { lines[line].range = low..<high }
        }
    }

    private static func paragraphs(_ text: String) -> [Range<Int>] {
        let text = text as NSString
        var result: [Range<Int>] = [], location = 0
        while true {
            var end = 0, contentsEnd = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            result.append(location..<contentsEnd)
            if end == contentsEnd { return result }
            location = end
        }
    }

    /// The gap between characters nearest to a point.
    func offset(at point: CGPoint) -> Int {
        guard !lines.isEmpty else { return 0 }
        let index = lines.indices.first { $0 + 1 == lines.count || point.y < (lines[$0].rect.maxY + lines[$0 + 1].rect.minY) / 2 } ?? 0
        let line = lines[index]
        guard let glyph = line.glyphs.min(by: { Self.distance(point.x, $0.rect) < Self.distance(point.x, $1.rect) }) else { return line.range.lowerBound }
        return (point.x < glyph.rect.midX) != glyph.rightToLeft ? glyph.range.lowerBound : glyph.range.upperBound
    }

    private static func distance(_ x: CGFloat, _ rect: CGRect) -> CGFloat { max(rect.minX - x, x - rect.maxX, 0) }

    /// The character under a point, if there is one.
    func character(at point: CGPoint) -> Int? {
        lines.lazy.flatMap(\.glyphs).first { $0.rect.contains(point) }?.range.lowerBound
    }

    /// Where one character is drawn.
    func rect(of offset: Int) -> CGRect? {
        lines.lazy.flatMap(\.glyphs).first { $0.range.contains(offset) }?.rect
    }

    /// The areas behind a mention, as tall as its letters. An emoji in a channel's name makes the
    /// line taller, and the background must not grow with it.
    func pillRects(for range: Range<Int>) -> [CGRect] {
        lines.compactMap { line in
            let glyphs = line.glyphs.filter { $0.range.overlaps(range) }.map(\.rect)
            guard let first = glyphs.first, let letter = glyphs.min(by: { $0.height < $1.height }) else { return nil }
            let row = glyphs.reduce(first) { $0.union($1) }
            return CGRect(x: row.minX, y: letter.minY, width: row.width, height: letter.height)
        }
    }

    /// The areas to highlight. A selection that goes on past a line covers it to the edge.
    func rects(for range: Range<Int>, width: CGFloat) -> [CGRect] {
        guard !range.isEmpty else { return [] }
        var result: [CGRect] = []
        for (index, line) in lines.enumerated() {
            let goesOn = index + 1 < lines.count && range.upperBound > line.range.upperBound && range.lowerBound <= line.range.upperBound
            let bottom = goesOn ? max(line.rect.maxY, lines[index + 1].rect.minY) : line.rect.maxY
            var spans: [CGRect] = []
            for glyph in line.glyphs.filter({ $0.range.overlaps(range) }).sorted(by: { $0.rect.minX < $1.rect.minX }) {
                let rect = CGRect(x: glyph.rect.minX, y: line.rect.minY, width: glyph.rect.width, height: bottom - line.rect.minY)
                if let last = spans.last, rect.minX - last.maxX < 1 { spans[spans.count - 1] = last.union(rect) } else { spans.append(rect) }
            }
            if goesOn {
                if spans.isEmpty { spans = [CGRect(x: line.rect.minX, y: line.rect.minY, width: 0, height: bottom - line.rect.minY)] }
                spans[spans.count - 1].size.width = max(spans[spans.count - 1].width, width - spans[spans.count - 1].minX)
            }
            result += spans
        }
        return result
    }
}

// MARK: - The view behind a text

/// Sits behind one text of a message: knows where its characters are and paints the highlight.
final class SelectableTextView: NSView {
    enum Source: Equatable {
        case rich(RichText, marker: String)
        case code(String, marker: String)
    }
    private(set) var source = Source.code("", marker: "")
    private var layout: Text.Layout?
    private var origin = CGPoint.zero
    /// Where this text starts in the body of its message.
    var place = CGPoint.zero
    /// Gets the link and where it is in the body of the message.
    var openLink: (URL, CGRect?) -> Void = { _, _ in }
    /// Whether the text has mentions, whose background is drawn here with round corners.
    var hasPills = false
    private var parsed: SelectableContent?
    private var measured: TextGeometry?
    /// A text that could not be measured is not tried again until it changes.
    private var isMeasured = false
    var selection: Range<Int>? { didSet { if selection != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func configure(_ source: Source, layout: Text.Layout, origin: CGPoint) {
        if source != self.source { self.source = source; parsed = nil; measured = nil; isMeasured = false }
        if layout != self.layout || origin != self.origin { self.layout = layout; self.origin = origin; measured = nil; isMeasured = false }
        if selection != nil || hasPills { needsDisplay = true }
    }

    // Both are only worked out for a text the pointer or a selection has reached.
    var content: SelectableContent {
        if let parsed { return parsed }
        let content = switch source {
        case .rich(let text, let marker): SelectableContent(text, marker: marker)
        case .code(let code, let marker): SelectableContent(code: code, marker: marker)
        }
        parsed = content
        return content
    }
    var geometry: TextGeometry? {
        if !isMeasured, let layout {
            measured = TextGeometry(layout, text: content.text, origin: origin)
            isMeasured = true
        }
        return measured
    }

    func link(at point: CGPoint) -> URL? {
        guard let offset = geometry?.character(at: point) else { return nil }
        return content.links.first { $0.range.contains(offset) }?.url
    }

    /// Follows the link at a point. One that goes on in the next line is where it was clicked.
    func open(_ url: URL, at point: CGPoint) {
        let offset = geometry?.character(at: point)
        let range = offset.flatMap { offset in content.links.first { $0.range.contains(offset) }?.range }
        let rects = range.flatMap { geometry?.pillRects(for: $0) } ?? []
        let rect = rects.min { abs($0.midY - point.y) < abs($1.midY - point.y) }
        openLink(url, rect?.offsetBy(dx: place.x, dy: place.y))
    }

    private weak var owner: MessageTextSelection?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let next = MessageTextSelection.owner(of: self)
        guard owner !== next else { return }
        owner?.remove(self)
        owner = next
        owner?.add(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        if hasPills, let geometry {
            for pill in content.pills {
                pill.color.setFill()
                for rect in geometry.pillRects(for: pill.range) {
                    NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: -0.5), xRadius: 5, yRadius: 5).fill()
                }
            }
        }
        guard let selection, let geometry else { return }
        let active = window?.isKeyWindow == true && window?.firstResponder is MessageTable
        (active ? NSColor.selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor).setFill()
        for rect in geometry.rects(for: selection, width: bounds.width) { rect.fill() }
    }
}

/// The place of something in a message that can be clicked.
final class HandAreaView: NSView {
    private weak var owner: MessageTextSelection?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let next = MessageTextSelection.owner(of: self)
        guard owner !== next else { return }
        owner?.remove(self)
        owner = next
        owner?.add(self)
    }
}

private struct HandArea: NSViewRepresentable {
    func makeNSView(context: Context) -> HandAreaView { HandAreaView() }
    func updateNSView(_ view: HandAreaView, context: Context) {}
}

private struct HandPointer: ViewModifier {
    let active: Bool
    @Environment(\.selectsAcrossMessages) private var inList

    func body(content: Content) -> some View {
        content
            .background { if active, inList { HandArea().accessibilityHidden(true) } }
            .pointerStyle(active ? .link : nil)
    }
}

extension View {
    /// The hand over something in a message that can be clicked. The message list sets the pointer
    /// itself at every move, so there `pointerStyle` alone would lose to the arrow.
    func handPointer(_ active: Bool = true) -> some View { modifier(HandPointer(active: active)) }
}

private struct SelectionLayer: NSViewRepresentable {
    let source: SelectableTextView.Source
    let layout: Text.Layout
    let origin: CGPoint
    let place: CGPoint
    let openLink: (URL, CGRect?) -> Void
    let hasPills: Bool

    func makeNSView(context: Context) -> SelectableTextView { SelectableTextView() }
    func updateNSView(_ view: SelectableTextView, context: Context) {
        view.place = place
        view.openLink = openLink
        view.hasPills = hasPills
        view.configure(source, layout: layout, origin: origin)
    }
}

/// Makes a text selectable: by the message list inside it, and by SwiftUI anywhere else.
struct SelectableText: ViewModifier {
    let source: SelectableTextView.Source
    var openLink: (URL, CGRect?) -> Void = { _, _ in }
    var hasPills = false
    @Environment(\.selectsAcrossMessages) private var inList

    func body(content: Content) -> some View {
        if inList {
            content
                .backgroundPreferenceValue(Text.LayoutKey.self) { texts in
                    if let text = texts.first {
                        GeometryReader {
                            SelectionLayer(source: source, layout: text.layout, origin: $0[text.origin],
                                           place: $0.frame(in: .messageBody).origin, openLink: openLink, hasPills: hasPills)
                        }
                    }
                }
        } else {
            content.textSelection(.enabled)
        }
    }
}

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// The body of one message, for what opens from a place in its text.
    static var messageBody: NamedCoordinateSpace { .named("messageBody") }
}

/// A text as it was last drawn, which is only looked into when a link in it is clicked.
@MainActor final class DrawnText {
    fileprivate var layout: Text.Layout?
    fileprivate var origin = CGPoint.zero

    /// Where a link of `text` is, in the view that draws it.
    func place(of url: URL, in text: AttributedString) -> CGRect? {
        let content = SelectableContent(RichText(parts: [text], emoji: []))
        guard let layout, let range = content.links.first(where: { $0.url == url })?.range else { return nil }
        return TextGeometry(layout, text: content.text, origin: origin)?.pillRects(for: range).first
    }
}

extension View {
    func remembered(by drawn: DrawnText) -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { texts in
            if let text = texts.first {
                GeometryReader { geometry in
                    Color.clear.onChange(of: text.layout, initial: true) { (drawn.layout, drawn.origin) = (text.layout, geometry[text.origin]) }
                }
            }
        }
    }
}

private struct SelectsAcrossMessagesKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set on the rows of the message list, whose selection can span several texts.
    var selectsAcrossMessages: Bool {
        get { self[SelectsAcrossMessagesKey.self] }
        set { self[SelectsAcrossMessagesKey.self] = newValue }
    }
}

// MARK: - The selection

/// The text selection of one message list. It is kept by message and character, so it stays put
/// while rows are recycled, inserted and measured again.
@MainActor
final class MessageTextSelection {
    /// A gap between two characters: in a row, in the text with this place in the row.
    private struct Caret { var row: TimelineItem.ID; var block: Int; var offset: Int }
    private struct Span { var start: Caret; var end: Caret }
    private enum Unit { case character, word, paragraph }

    weak var table: MessageTable?
    var items: () -> [TimelineItem] = { [] }
    /// The part of the table that is not under the composer or a header.
    var visibleRect: () -> NSRect = { .zero }
    var scroll: (CGFloat) -> Void = { _ in }

    private let blocks = NSHashTable<SelectableTextView>.weakObjects()
    private let hands = NSHashTable<HandAreaView>.weakObjects()
    /// Where the drag began and where it is now. Both cover a whole word after a double click.
    private var anchor: Span?
    private var head: Span?
    private var unit = Unit.character
    private var press: (point: NSPoint, view: SelectableTextView, isClick: Bool)?
    /// What the selected rows say, for the ones that have scrolled away since.
    private var texts: [TimelineItem.ID: [SelectableContent]] = [:]
    private var refreshQueued = false

    var hasSelection: Bool { anchor != nil && head != nil }

    func add(_ view: SelectableTextView) { blocks.add(view); queueRefresh() }
    func remove(_ view: SelectableTextView) { blocks.remove(view); view.selection = nil }
    func add(_ view: HandAreaView) { hands.add(view) }
    func remove(_ view: HandAreaView) { hands.remove(view) }

    /// The selection of the message list a view is drawn in, once it is in a window.
    static func owner(of view: NSView) -> MessageTextSelection? {
        guard view.window != nil else { return nil }
        var ancestor = view.superview
        while let view = ancestor, !(view is MessageTable) { ancestor = view.superview }
        return (ancestor as? MessageTable)?.textSelection
    }

    func clear() {
        stopAutoscroll()
        press = nil
        guard anchor != nil || head != nil else { return }
        anchor = nil; head = nil
        texts = [:]
        for view in blocks.allObjects { view.selection = nil }
    }

    // MARK: Pointer

    /// Whether a click here is on a text. A little room around it makes the edges easier to hit.
    /// A text scrolled under the composer is not hit there.
    func accepts(_ point: NSPoint) -> Bool { visibleRect().contains(point) && block(near: point) != nil }

    private func block(near point: NSPoint) -> SelectableTextView? {
        guard let table else { return nil }
        return blocks.allObjects.first { view in
            // The place first: measuring a text is work, and only the one that was hit needs it.
            view.window != nil && view.convert(view.bounds, to: table).insetBy(dx: -4, dy: -2).contains(point) && view.geometry != nil
        }
    }

    /// A hand over a link or a button, the text cursor over other text, and nil elsewhere. The list asks for it
    /// at every move: SwiftUI only looks again when the pointer enters another view, and a link is
    /// part of the text around it.
    func cursor(at point: NSPoint) -> NSCursor? {
        guard let table, visibleRect().contains(point) else { return nil }
        if hands.allObjects.contains(where: { $0.window != nil && $0.convert($0.bounds, to: table).contains(point) }) { return .pointingHand }
        guard let view = block(near: point), view.convert(view.bounds, to: table).contains(point) else { return nil }
        return view.link(at: view.convert(point, from: table)) != nil ? .pointingHand : .iBeam
    }

    /// Points are in the table's coordinates.
    func begin(at point: NSPoint, clicks: Int = 1) {
        clear()
        guard let view = block(near: point), let caret = caret(at: point) else { return }
        unit = clicks == 1 ? .character : clicks == 2 ? .word : .paragraph
        press = (point, view, clicks == 1)
        anchor = span(caret, point: point)
        if unit != .character { head = anchor; selectionChanged() }
    }

    func extend(to point: NSPoint) {
        guard let press, anchor != nil else { return }
        // A click with an unsteady hand is still a click.
        guard head != nil || hypot(point.x - press.point.x, point.y - press.point.y) >= 3 else { return }
        self.press?.isClick = false
        guard let caret = caret(at: point) else { return }
        head = span(caret, point: point)
        selectionChanged()
    }

    /// Ends the drag. A plain click on a link opens it.
    func end(at point: NSPoint) {
        stopAutoscroll()
        guard let press else { return }
        self.press = nil
        if head == nil { anchor = nil }
        guard press.isClick, let table else { return }
        let start = press.view.convert(press.point, from: table)
        if let url = press.view.link(at: start), url == press.view.link(at: press.view.convert(point, from: table)) {
            press.view.open(url, at: start)
        }
    }

    /// Called before a selection appears, for the list to give up its own.
    var willSelect: () -> Void = {}

    private func selectionChanged() {
        willSelect()
        if let table, let window = table.window, window.firstResponder !== table { window.makeFirstResponder(table) }
        refresh()
    }

    // MARK: Autoscroll

    private var autoscroll: Timer?
    private var dragLocation = NSPoint.zero

    /// `location` is in the window, so the drag goes on while the list moves under the pointer.
    func drag(to location: NSPoint) {
        guard let table else { return }
        dragLocation = location
        extend(to: table.convert(location, from: nil))
        guard hasSelection, autoscrollStep != 0 else { stopAutoscroll(); return }
        guard autoscroll == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 != 0 else { self?.stopAutoscroll(); return }
                self.autoscrollTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoscroll = timer
    }

    /// Faster the further the pointer is past the edge.
    private var autoscrollStep: CGFloat {
        guard let table else { return 0 }
        let visible = visibleRect(), y = table.convert(dragLocation, from: nil).y
        if y < visible.minY { return -min(30, 1 + (visible.minY - y) / 4) }
        if y > visible.maxY { return min(30, 1 + (y - visible.maxY) / 4) }
        return 0
    }

    func autoscrollTick() {
        guard let table, autoscrollStep != 0 else { stopAutoscroll(); return }
        scroll(autoscrollStep)
        table.layoutSubtreeIfNeeded()
        extend(to: table.convert(dragLocation, from: nil))
    }

    private func stopAutoscroll() { autoscroll?.invalidate(); autoscroll = nil }

    // MARK: Places

    /// The texts of a row in reading order.
    private func views(in row: Int) -> [SelectableTextView] {
        guard let table else { return [] }
        return sorted(blocks.allObjects.filter { $0.window != nil && table.row(for: $0) == row })
    }

    private func sorted(_ views: [SelectableTextView]) -> [SelectableTextView] {
        guard let table else { return views }
        let placed: [(view: SelectableTextView, frame: NSRect)] = views.map { ($0, $0.convert($0.bounds, to: table)) }
        return placed.sorted { a, b in
            abs(a.frame.minY - b.frame.minY) > 1 ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX
        }.map(\.view)
    }

    private func caret(at point: NSPoint) -> Caret? {
        let items = items()
        guard let table, table.numberOfRows == items.count, let last = items.indices.last else { return nil }
        if point.y < 0 { return Caret(row: items[0].id, block: 0, offset: 0) }
        let row = table.row(at: NSPoint(x: table.bounds.midX, y: point.y))
        guard row >= 0 else { return Caret(row: items[last].id, block: .max, offset: .max) }
        let id = items[row].id
        let frames = views(in: row).map { ($0, $0.convert($0.bounds, to: table)) }
        guard let first = frames.first, point.y >= first.1.minY else { return Caret(row: id, block: 0, offset: 0) }
        // The last text that starts above the point. Texts side by side go by the nearer one.
        var index = frames.lastIndex { $0.1.minY <= point.y } ?? 0
        let beside = frames.indices.filter { frames[$0].1.minY <= point.y && point.y <= frames[$0].1.maxY }
        if let nearest = beside.min(by: { distance(point.x, frames[$0].1) < distance(point.x, frames[$1].1) }) { index = nearest }
        let (view, frame) = frames[index]
        if point.y > frame.maxY { return Caret(row: id, block: index, offset: view.content.length) }
        return Caret(row: id, block: index, offset: view.geometry?.offset(at: view.convert(point, from: table)) ?? 0)
    }

    private func distance(_ x: CGFloat, _ rect: NSRect) -> CGFloat { max(rect.minX - x, x - rect.maxX, 0) }

    /// The caret, or the whole word or paragraph around it.
    private func span(_ caret: Caret, point: NSPoint) -> Span {
        guard unit != .character, let table, let row = items().firstIndex(where: { $0.id == caret.row }) else { return Span(start: caret, end: caret) }
        let views = views(in: row)
        guard views.indices.contains(caret.block) else { return Span(start: caret, end: caret) }
        let view = views[caret.block]
        let character = view.geometry?.character(at: view.convert(point, from: table)) ?? caret.offset
        let range = unit == .word ? view.content.word(at: character) : view.content.paragraph(at: character)
        return Span(start: Caret(row: caret.row, block: caret.block, offset: range.lowerBound),
                    end: Caret(row: caret.row, block: caret.block, offset: range.upperBound))
    }

    /// A caret with the row's place in the list, so two of them can be compared.
    private struct Place: Comparable {
        var row: Int, block: Int, offset: Int
        static func < (a: Place, b: Place) -> Bool {
            if a.row != b.row { return a.row < b.row }
            if a.block != b.block { return a.block < b.block }
            return a.offset < b.offset
        }
    }

    private struct Bounds {
        var start: Place, end: Place
        var rows: ClosedRange<Int> { start.row...end.row }
        /// The selected part of one text; nil when none of it is.
        func range(row: Int, block: Int, length: Int) -> Range<Int>? {
            let first = max(start, Place(row: row, block: block, offset: 0))
            let last = min(end, Place(row: row, block: block, offset: length))
            return first < last ? first.offset..<last.offset : nil
        }
    }

    private func bounds(_ items: [TimelineItem]) -> Bounds? {
        guard let anchor, let head else { return nil }
        func place(_ caret: Caret) -> Place? {
            guard let row = items.firstIndex(where: { $0.id == caret.row }) else { return nil }
            return Place(row: row, block: caret.block, offset: caret.offset)
        }
        guard let a = place(anchor.start), let b = place(anchor.end), let c = place(head.start), let d = place(head.end) else { return nil }
        return Bounds(start: min(a, c), end: max(b, d))
    }

    // MARK: Drawing and copying

    /// Call after the items changed: a selection whose ends are gone goes with them.
    func itemsChanged() {
        guard hasSelection else { return }
        if bounds(items()) == nil { clear() } else { queueRefresh() }
    }

    private func queueRefresh() {
        guard hasSelection, !refreshQueued else { return }
        refreshQueued = true
        // Rows that are being installed have no place in the table yet.
        DispatchQueue.main.async { [weak self] in
            self?.refreshQueued = false
            self?.refresh()
        }
    }

    private func refresh() {
        let items = items()
        guard let table, let bounds = bounds(items) else { return }
        for (row, views) in Dictionary(grouping: blocks.allObjects.filter { $0.window != nil }, by: { table.row(for: $0) }) {
            guard items.indices.contains(row), bounds.rows.contains(row) else {
                for view in views { view.selection = nil }
                continue
            }
            let views = sorted(views)
            texts[items[row].id] = views.map(\.content)
            for (block, view) in views.enumerated() {
                view.selection = bounds.range(row: row, block: block, length: view.content.length)
            }
        }
    }

    /// The selected text, one line per paragraph, list item and message.
    var text: String? {
        let items = items()
        guard let bounds = bounds(items) else { return nil }
        var lines: [String] = [], markers: [String] = []
        for row in bounds.rows {
            let contents = texts[items[row].id] ?? items[row].message.map(Self.contents) ?? []
            for (block, content) in contents.enumerated() {
                guard let range = bounds.range(row: row, block: block, length: content.length) else { continue }
                lines.append(content.copied(range))
                markers.append(range.lowerBound == 0 ? content.marker : "")
            }
        }
        guard !lines.isEmpty else { return nil }
        // The empty lines above the first text are not selected.
        markers[0] = String(markers[0].drop(while: \.isNewline))
        // A single item is copied as its text. In a list, each one keeps its bullet or number.
        return lines.count == 1 ? lines[0] : zip(markers, lines).map { $0 + $1 }.joined(separator: "\n")
    }

    /// The selected text if any of it belongs to this message.
    func text(touching message: Message) -> String? {
        let items = items()
        guard let bounds = bounds(items), let row = items.firstIndex(where: { $0.id == .message(message.id) }),
              (texts[items[row].id] ?? Self.contents(of: message)).enumerated().contains(where: {
                  bounds.range(row: row, block: $0.offset, length: $0.element.length) != nil
              }) else { return nil }
        return text
    }

    private static func contents(of message: Message) -> [SelectableContent] {
        guard !message.hideContent, message.systemText == nil else { return [] }
        return SelectableContent.contents(of: MessageContentRenderer.blocks(message.content, mentions: MessageContentRenderer.mentionTable(message),
                                                                            emoji: message.customEmoji, accent: .monochrome))
    }
}
