import SwiftUI

/// What the call UI animates on. One value per change worth a transition, so a speaking flag
/// flipping or a PCM frame arriving never animates layout.
struct VoiceLayoutState: Equatable {
    var isShown: Bool
    var participants: [UInt64]
    var hasVideoTiles: Bool
    var hasScreenTile: Bool
    var watching: UInt64?
    var hasMessages: Bool
}

extension View {
    /// Settles a voice-UI change scoped to `value` with a short native spring. Reduce Motion
    /// turns it into an instant change.
    func voiceMotion<Value: Equatable>(value: Value, duration: Double = 0.25) -> some View {
        modifier(VoiceMotion(value: value, duration: duration))
    }
}

private struct VoiceMotion<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let duration: Double

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .smooth(duration: duration), value: value)
    }
}

extension AnyTransition {
    /// A section of the call panel arriving or leaving: a fade with a small drop, so the
    /// content below slides rather than jumps.
    static var voiceSection: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }
}
