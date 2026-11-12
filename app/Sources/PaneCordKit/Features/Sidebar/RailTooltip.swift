import SwiftUI

/// One shared hover label for the guild rail. A single glass pill is reused: moving between
/// icons glides it to the new icon (no teardown, no flash); it only fades in after a short
/// delay when nothing was hovered, and stays "warm" briefly after hiding so a quick re-entry
/// shows it immediately.
@MainActor @Observable
final class RailTooltipModel {
    nonisolated static let coordinateSpace = "PaneCord.sidebar"

    private(set) var text = ""
    /// Hovered icon frame in `coordinateSpace`.
    private(set) var anchor: CGRect = .zero
    private(set) var isVisible = false
    var reduceMotion = false

    @ObservationIgnored private var hoveredID: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hiddenAt: ContinuousClock.Instant?

    private var glide: Animation? { reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.12) }
    private var appear: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.18) }

    func enter(id: String, text: String, anchor: CGRect) {
        hoveredID = id
        pending?.cancel()
        if isVisible {
            withAnimation(glide) {
                self.text = text
                self.anchor = anchor
            }
            return
        }
        // Reposition while invisible, without animation, so it never glides in from a stale spot.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            self.text = text
            self.anchor = anchor
        }
        let warm = hiddenAt.map { ContinuousClock.now - $0 < .milliseconds(450) } ?? false
        pending = Task { [weak self] in
            if !warm { try? await Task.sleep(for: .milliseconds(140)) }
            guard let self, !Task.isCancelled, self.hoveredID == id else { return }
            withAnimation(self.appear) { self.isVisible = true }
        }
    }

    func exit(id: String) {
        guard hoveredID == id else { return }
        hoveredID = nil
        pending?.cancel()
        // Grace period: crossing the gap between two icons keeps the pill alive and glides it.
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled, self.hoveredID == nil else { return }
            withAnimation(.easeOut(duration: 0.12)) { self.isVisible = false }
            self.hiddenAt = .now
        }
    }

    /// Follows the hovered icon when the rail scrolls or a folder expands.
    func move(id: String, anchor: CGRect) {
        guard hoveredID == id, anchor != self.anchor else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { self.anchor = anchor }
    }
}

/// Drawn over the whole sidebar (outside the rail's scroll view, so it is never clipped by it).
struct RailTooltipOverlay: View {
    var tooltip: RailTooltipModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = tooltip.isVisible
        HStack(spacing: 0) {
            Text(tooltip.text)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassEffect(.regular, in: .capsule)
                .scaleEffect(visible || reduceMotion ? 1 : 0.88, anchor: .leading)
                .opacity(visible ? 1 : 0)
            Spacer(minLength: 0)
        }
        .frame(height: max(tooltip.anchor.height, 30))
        .padding(.leading, tooltip.anchor.maxX + 8)
        .padding(.trailing, 10)
        // Vertical placement is a transform, so gliding between icons never re-lays out the sidebar.
        .offset(y: tooltip.anchor.midY - max(tooltip.anchor.height, 30) / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { tooltip.reduceMotion = reduceMotion }
        .onChange(of: reduceMotion) { tooltip.reduceMotion = reduceMotion }
    }
}

/// Reports hover and the icon's frame to the shared tooltip. The frame is kept in a plain box
/// (not view state) so scrolling the rail does not re-render every item.
struct RailTooltipSource: ViewModifier {
    var id: String
    var text: String
    @Environment(RailTooltipModel.self) private var tooltip
    @State private var box = FrameBox()
    @State private var hovering = false

    final class FrameBox { var frame: CGRect = .zero }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailTooltipModel.coordinateSpace)) } action: { frame in
                box.frame = frame
                if hovering { tooltip.move(id: id, anchor: frame) }
            }
            .onHover { inside in
                hovering = inside
                if inside { tooltip.enter(id: id, text: text, anchor: box.frame) } else { tooltip.exit(id: id) }
            }
            .onDisappear { if hovering { hovering = false; tooltip.exit(id: id) } }
            .task {
                // Screenshot hook: `-PaneCordDebugTooltip <id prefix>` (e.g. `home`, `folder`) shows this label.
                guard MockDebugHooks.enabled, let wanted = UserDefaults.standard.string(forKey: "PaneCordDebugTooltip"), id.hasPrefix(wanted) else { return }
                try? await Task.sleep(for: .seconds(1))
                hovering = true
                tooltip.enter(id: id, text: text, anchor: box.frame)
            }
    }
}

extension View {
    func railTooltip(id: String, _ text: String) -> some View { modifier(RailTooltipSource(id: id, text: text)) }
}
