import AppKit
import SwiftUI

/// Where the actions of a wheel sit around its middle: evenly, clockwise, the first at the top.
struct WheelGeometry {
    var count: Int
    static let outer: CGFloat = 122
    static let inner: CGFloat = 60
    /// Nearer to the middle than this nothing is chosen, so letting go there changes nothing.
    static let still: CGFloat = 26
    /// And further out than this the pointer has gone to something else.
    static let reach: CGFloat = outer + 48
    /// Room for the shadow and for the chosen action, which is drawn a little larger.
    static let size: CGFloat = 2 * outer + 24

    private var step: Double { 2 * .pi / Double(max(count, 1)) }

    /// The middle of an action's part, as an angle clockwise from the top.
    func angle(_ index: Int) -> Angle { .radians(step * Double(index)) }

    /// From the middle of the wheel, with y going down.
    func position(_ index: Int) -> CGSize {
        let radius = (Self.outer + Self.inner) / 2, angle = angle(index).radians
        return CGSize(width: sin(angle) * radius, height: -cos(angle) * radius)
    }

    /// The action in the direction of the pointer.
    func index(at offset: CGSize) -> Int? {
        guard count > 0, (Self.still...Self.reach).contains(hypot(offset.width, offset.height)) else { return nil }
        let angle = atan2(offset.width, -offset.height)
        return Int(((angle < 0 ? angle + 2 * .pi : angle) / step).rounded()) % count
    }
}

/// One action's part of the wheel, with the rounded corners of the app's other selections.
private struct WheelPart: Shape {
    var middle: Angle
    var width: Angle
    static let corner: CGFloat = 10
    /// To the edge of the wheel, and on each side to the next part.
    static let margin: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Drawn smaller by the corner, then grown by it with round joins.
        let outer = WheelGeometry.outer - Self.margin - Self.corner, inner = WheelGeometry.inner + Self.corner
        func side(_ radius: CGFloat) -> Angle { .radians(max(0.01, width.radians / 2 - Double((Self.corner + Self.margin / 4) / radius))) }
        // SwiftUI measures angles from the right.
        let middle = middle - .degrees(90)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: middle - side(outer), endAngle: middle + side(outer), clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: middle + side(inner), endAngle: middle - side(inner), clockwise: true)
        path.closeSubpath()
        return path.union(path.strokedPath(StrokeStyle(lineWidth: 2 * Self.corner, lineJoin: .round)))
    }
}

@MainActor @Observable
final class MessageWheelModel {
    var actions: [MessageQuickAction]
    var chosen: Int?
    /// False while the ring around the pointer still fills. Nothing can be chosen until then.
    var isOpen: Bool
    init(actions: [MessageQuickAction], isOpen: Bool = true) { self.actions = actions; self.isOpen = isOpen }
}

/// Fills while Shift is held, so the wheel does not jump out at someone who only passes by. A
/// short press shows nothing yet.
private struct WindUpRing: View {
    var accent: AccentChoice
    @State private var progress = 0.0
    @State private var isShown = false

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.14), lineWidth: 3)
            Circle().trim(from: 0, to: progress)
                .stroke(accent.color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 38, height: 38)
        .opacity(isShown ? 1 : 0)
        .onAppear {
            withAnimation(.easeIn(duration: 0.12).delay(0.1)) { isShown = true }
            withAnimation(.linear(duration: MessageActionWheel.windUp / .seconds(1))) { progress = 1 }
        }
    }
}

/// The message actions in a ring around the pointer, with the name of the chosen one inside. It
/// is drawn like the hover bar and the app's lists: one sheet of glass, grey symbols, and the
/// accent's selection fill behind the chosen one.
struct MessageActionWheelView: View {
    var model: MessageWheelModel
    var accent: AccentChoice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.isOpen {
                wheel.transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            } else {
                WindUpRing(accent: accent).transition(reduceMotion ? .opacity : .scale(scale: 1.8).combined(with: .opacity))
            }
        }
        .frame(width: WheelGeometry.size, height: WheelGeometry.size)
        .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.16), value: model.isOpen)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var wheel: some View {
        let geometry = WheelGeometry(count: model.actions.count)
        let chosen = model.chosen.flatMap { model.actions.indices.contains($0) ? $0 : nil }
        ZStack {
            Color.clear
                .frame(width: 2 * WheelGeometry.outer, height: 2 * WheelGeometry.outer)
                .glassEffect(.regular, in: .circle)
                .hairline(cornerRadius: WheelGeometry.outer)
            if let chosen {
                WheelPart(middle: geometry.angle(chosen), width: .degrees(360 / Double(model.actions.count)))
                    .fill(model.actions[chosen].isDestructive ? AnyShapeStyle(.red.opacity(0.2)) : AnyShapeStyle(accent.selectionFill))
            }
            ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, action in
                let isChosen = index == chosen
                Image(systemName: action.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(action.isDestructive ? AnyShapeStyle(.red) : isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .scaleEffect(isChosen ? 1.12 : 1)
                    .offset(geometry.position(index))
            }
            if let chosen {
                Text(model.actions[chosen].title)
                    .font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.opacity)
                    .frame(width: 2 * WheelGeometry.inner - 20, height: 2 * WheelGeometry.inner - 36)
            }
        }
        .frame(width: WheelGeometry.size, height: WheelGeometry.size)
        .animation(reduceMotion ? nil : .paneQuick, value: model.chosen)
    }
}

/// Opens the wheel around the pointer while Shift is held over a message, after a ring around the
/// pointer has filled. Letting go of Shift, or a click, does what the pointer has chosen; from the
/// middle, from far outside, or with Escape, nothing happens.
@MainActor
final class MessageActionWheel {
    weak var view: NSView?
    var accent = AccentChoice.monochrome
    /// The actions of the message at a point of the window.
    var actions: (NSPoint) -> [MessageQuickAction] = { _ in [] }
    var willOpen: () -> Void = {}
    /// Whether Shift means something else now, such as talking.
    var isSuspended: () -> Bool = { false }

    /// How long Shift is held until the wheel is there.
    static let windUp = Duration.milliseconds(400)
    /// Someone who typed this recently uses Shift for that.
    static let typingPause: TimeInterval = 2
    /// Where the pointer is on the screen.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    var isMouseDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private var monitor: Any?
    private var pending: Task<Void, Never>?
    private var tracking: Timer?
    private var panel: NSPanel?
    private(set) var model: MessageWheelModel?
    private var center = NSPoint.zero
    private var lastKey = -TimeInterval.infinity
    var isWindingUp: Bool { model?.isOpen == false }
    var isOpen: Bool { model?.isOpen == true }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let swallowed = MainActor.assumeIsolated { self?.handle(event) == true }
            return swallowed ? nil : event
        }
    }

    func uninstall() {
        close()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Returns whether the event is used up.
    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown { return key(isEscape: event.keyCode == 53) }
        guard let window = view?.window, event.window === window || (model != nil && event.type != .rightMouseDown) else { return false }
        let shiftAlone = Self.isShiftAlone(event.modifierFlags)
        switch event.type {
        case .flagsChanged:
            if event.modifierFlags.contains(.shift), !shiftAlone { close() } else { shift(shiftAlone, at: event.locationInWindow) }
            return false
        case .leftMouseDown:
            if isOpen { return click() }
            // A click with Shift held asks for it at once.
            guard shiftAlone, event.window === window, !isSuspended() else { close(); return false }
            return open(at: event.locationInWindow)
        default:
            close()
            return false
        }
    }

    static func isShiftAlone(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.shift, .control, .option, .command, .function]) == .shift
    }

    /// Shift went down alone, or up.
    func shift(_ held: Bool, at point: NSPoint) {
        guard held else {
            finish()
            return
        }
        guard model == nil, !isMouseDown(), now() - lastKey > Self.typingPause, !isSuspended(),
              let window = view?.window, !actions(point).isEmpty else { return }
        show(MessageWheelModel(actions: [], isOpen: false), over: window, at: point)
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.windUp)
            guard !Task.isCancelled, let self, let window = view?.window else { return }
            // Around the pointer, and for the message under it, as they are by now.
            if !window.isKeyWindow || !open(at: window.convertPoint(fromScreen: pointer())) { close() }
        }
    }

    func key(isEscape: Bool) -> Bool {
        lastKey = now()
        guard model != nil else { return false }
        close()
        return isEscape
    }

    /// Returns false for a click beside the wheel, which only closes it and goes on to what is there.
    func click() -> Bool {
        let location = pointer()
        if hypot(location.x - center.x, location.y - center.y) > WheelGeometry.outer {
            close()
            return false
        }
        finish()
        return true
    }

    @discardableResult func open(at point: NSPoint) -> Bool {
        guard !isOpen, let window = view?.window else { return false }
        let actions = actions(point)
        guard !actions.isEmpty else { return false }
        pending?.cancel(); pending = nil
        willOpen()
        if let model {
            place(at: window.convertPoint(toScreen: point))
            model.actions = actions
            model.isOpen = true
        } else {
            show(MessageWheelModel(actions: actions), over: window, at: point)
        }
        return true
    }

    /// In a window of its own, so the middle can be exactly at the pointer near any edge.
    private func show(_ model: MessageWheelModel, over window: NSWindow, at point: NSPoint) {
        self.model = model
        let size = NSSize(width: WheelGeometry.size, height: WheelGeometry.size)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.appearance = window.effectiveAppearance
        panel.contentView = NSHostingView(rootView: MessageActionWheelView(model: model, accent: accent))
        self.panel = panel
        place(at: window.convertPoint(toScreen: point))
        window.addChildWindow(panel, ordered: .above)
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tracking = timer
    }

    private func place(at center: NSPoint) {
        self.center = center
        panel?.setFrameOrigin(NSPoint(x: center.x - WheelGeometry.size / 2, y: center.y - WheelGeometry.size / 2))
    }

    private func tick() {
        guard view?.window?.isKeyWindow == true else { return close() }
        if isOpen { track() } else if pointer() != center { place(at: pointer()) }
    }

    /// Chooses the action in the direction of the pointer.
    func track() {
        guard let model, model.isOpen else { return }
        let location = pointer()
        let chosen = WheelGeometry(count: model.actions.count)
            .index(at: CGSize(width: location.x - center.x, height: center.y - location.y))
        if chosen != model.chosen { model.chosen = chosen }
    }

    /// Closes the wheel and does what is chosen, if anything is.
    func finish() {
        // The pointer may have moved since the last tick.
        track()
        let action = model.flatMap { model in model.chosen.map { model.actions[$0] } }
        close()
        action?.perform()
    }

    func close() {
        pending?.cancel(); pending = nil
        tracking?.invalidate(); tracking = nil
        model = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
    }
}
