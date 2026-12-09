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
        content.animation(reduceMotion ? nil : .smooth(duration: duration), value: value)
    }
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
