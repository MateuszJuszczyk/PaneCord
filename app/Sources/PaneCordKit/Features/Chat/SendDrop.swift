import Foundation

/// Frame-by-frame motion of the composer's send button as a water drop.
///
/// Both glass shapes sit in one `GlassEffectContainer`, which bridges shapes closer than
/// `mergeDistance`. Showing, the drop buds from the capsule's end and the capsule pulls
/// away: the bridge stretches and thins, snaps once the gap passes `mergeDistance`, and
/// the freed drop wobbles. Hiding, the two attract with growing speed and coalesce fast,
/// the way touching drops do.
struct SendDrop: Equatable {
    static let diameter = 48.0
    static let restGap = 14.0
    static let mergeDistance = 12.0
    static let travel = 0.6, wobble = 0.3, merge = 0.34

    var from = 0.0, to = 0.0
    var start: Date?

    struct Shape: Equatable {
        /// Width taken from the field: the drop plus its gap.
        var slot: Double
        var width: Double, height: Double
        /// 0…1 visibility of the arrow.
        var content: Double
        var diameter: Double { max(width, height) }
    }

    var duration: Double { to > from ? Self.travel + Self.wobble : Self.merge }

    init(shown: Bool = false) { from = shown ? 1 : 0; to = from }

    mutating func retarget(shown: Bool, at now: Date) {
        let current = progress(at: now)
        from = current
        to = shown ? 1 : 0
        start = now
    }

    mutating func settle() { from = to; start = nil }

    /// 0 merged into the field, 1 at rest beside it.
    func progress(at now: Date) -> Double {
        guard let start else { return to }
        let t = max(0, now.timeIntervalSince(start))
        if to > from {
            let u = min(1, t / Self.travel)
            // Ease in-out: slow while the bridge thins, so the snap reads.
            let e = u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
            return from + (to - from) * e
        }
        let u = min(1, t / Self.merge)
        return from + (to - from) * u * u // Accelerating attraction.
    }

    func shape(at now: Date) -> Shape {
        let p = min(1, max(0, progress(at: now)))
        let grow = min(1, p / 0.5)
        let d = Self.diameter * (1 - (1 - grow) * (1 - grow))
        var sx = 1.0, sy = 1.0
        if let start, to > from, from < 0.5 {
            // After the snap the freed drop is stretched toward the field, then rings out.
            let t = now.timeIntervalSince(start) - (Self.travel * 0.8)
            if t > 0, t < Self.wobble {
                let q = t / Self.wobble
                let amp = 0.14 * (1 - q) * (1 - q)
                let swing = cos(q * 2.5 * .pi)
                sx = 1 + amp * swing
                sy = 1 - amp * 0.8 * swing
            }
        }
        return Shape(slot: (Self.diameter + Self.restGap) * p, width: d * sx, height: d * sy,
                     content: min(1, max(0, (p - 0.35) / 0.45)))
    }
}
