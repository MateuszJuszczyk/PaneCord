import SwiftUI

/// The PaneCord mark (the three glyph layers of `app/Icon/PaneCord.icon`, without the slab or
/// squircle) as one shape, so it can carry real Liquid Glass via `glassEffect(_:in:)`.
struct PaneCordGlyph: Shape {
    /// Glyph bounds in the icon's 1024-point canvas.
    private static let bounds = CGRect(x: 213, y: 250, width: 820 - 213, height: 790 - 250)
    /// Cubic control-point factor for a quarter ellipse.
    private static let k: CGFloat = 0.5523

    func path(in rect: CGRect) -> Path {
        let b = Self.bounds
        let scale = min(rect.width / b.width, rect.height / b.height)
        let dx = rect.midX - b.midX * scale
        let dy = rect.midY - b.midY * scale
        return Self.canvasPath.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy))
    }

    private static let canvasPath: Path = {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        // Front pane (front-pane.svg): a half-ellipse capsule on the right.
        p.move(to: pt(694, 250))
        p.addCurve(to: pt(820, 410), control1: pt(694 + 126 * k, 250), control2: pt(820, 410 - 160 * k))
        p.addLine(to: pt(820, 484))
        p.addCurve(to: pt(694, 644), control1: pt(820, 484 + 160 * k), control2: pt(694 + 126 * k, 644))
        p.addQuadCurve(to: pt(658, 608), control: pt(658, 644))
        p.addLine(to: pt(658, 286))
        p.addQuadCurve(to: pt(694, 250), control: pt(658, 250))
        p.closeSubpath()

        // Mid loop (mid-loop.svg): top bar.
        p.move(to: pt(476, 250))
        p.addLine(to: pt(596, 250))
        p.addQuadCurve(to: pt(636, 290), control: pt(636, 250))
        p.addLine(to: pt(636, 335))
        p.addQuadCurve(to: pt(596, 375), control: pt(636, 375))
        p.addLine(to: pt(390, 375))
        p.addQuadCurve(to: pt(372, 345), control: pt(350, 375))
        p.addLine(to: pt(438, 268))
        p.addQuadCurve(to: pt(476, 250), control: pt(452, 250))
        p.closeSubpath()

        // Mid loop: lower bar and speech tail.
        p.move(to: pt(417, 531))
        p.addLine(to: pt(596, 531))
        p.addQuadCurve(to: pt(636, 571), control: pt(636, 531))
        p.addLine(to: pt(636, 604))
        p.addQuadCurve(to: pt(596, 644), control: pt(636, 644))
        p.addLine(to: pt(478, 644))
        p.addQuadCurve(to: pt(451, 654), control: pt(463, 644))
        p.addLine(to: pt(286, 776))
        p.addCurve(to: pt(244, 756), control1: pt(258, 798), control2: pt(236, 784))
        p.addLine(to: pt(255, 724))
        p.addCurve(to: pt(286, 663), control1: pt(260, 702), control2: pt(270, 683))
        p.addLine(to: pt(374, 552))
        p.addQuadCurve(to: pt(417, 531), control: pt(391, 531))
        p.closeSubpath()

        // Rear return (rear-return.svg): the left stroke.
        p.move(to: pt(394, 250))
        p.addLine(to: pt(520, 250))
        p.addQuadCurve(to: pt(532, 270), control: pt(545, 250))
        p.addLine(to: pt(476, 358))
        p.addQuadCurve(to: pt(446, 375), control: pt(466, 375))
        p.addLine(to: pt(412, 375))
        p.addCurve(to: pt(362, 419), control1: pt(383, 375), control2: pt(366, 390))
        p.addLine(to: pt(338, 601))
        p.addLine(to: pt(282, 735))
        p.addQuadCurve(to: pt(247, 758), control: pt(262, 782))
        p.addQuadCurve(to: pt(240, 728), control: pt(241, 748))
        p.addLine(to: pt(213, 462))
        p.addCurve(to: pt(394, 250), control1: pt(199, 329), control2: pt(264, 250))
        p.closeSubpath()
        return p
    }()
}
