import SwiftUI

/// Shared motion for state changes across the app: a short native-feeling settle scoped to
/// the one value that changed, so unrelated churn (typing, scrolling, a speaking flag)
/// never animates layout. Reduce Motion turns it into an instant change.
extension View {
    func paneMotion<Value: Equatable>(value: Value, duration: Double = 0.2) -> some View {
        modifier(PaneMotion(value: value, duration: duration))
    }
}

struct PaneMotion<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let duration: Double

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .spring(duration: duration, bounce: 0.08), value: value)
    }
}

/// Named spring tokens for the app's recurring motion jobs, so the same job feels the
/// same everywhere: `paneQuick` for hover-adjacent state, `paneStandard` for ordinary
/// state changes (the old ad-hoc easeOut/snappy/smooth 0.18–0.2 calls), and
/// `paneEmphasized` for entrances that should announce themselves. Every call site
/// still gates on Reduce Motion (`reduceMotion ? nil : .paneStandard`).
extension Animation {
    static var paneQuick: Animation { .spring(duration: 0.18, bounce: 0.08) }
    static var paneStandard: Animation { .spring(duration: 0.24, bounce: 0.06) }
    static var paneEmphasized: Animation { .spring(duration: 0.36, bounce: 0.14) }
}

extension AnyTransition {
    /// A banner sliding in from the top edge it pushes content away from.
    static var paneBanner: AnyTransition {
        .move(edge: .top).combined(with: .opacity)
    }

    /// A badge popping in place instead of appearing at full size.
    static var paneBadge: AnyTransition {
        .scale(scale: 0.6).combined(with: .opacity)
    }
}
