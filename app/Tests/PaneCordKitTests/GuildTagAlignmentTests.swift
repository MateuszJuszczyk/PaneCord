import AppKit
import SwiftUI
import Testing

@testable import PaneCordKit

/// A message header keeps the author's server tag on the name's line, centred on it as in
/// Discord, and the timestamp on the name's baseline: with or without the tag's badge, and
/// whatever font the name's style picks.
@MainActor @Suite struct GuildTagAlignmentTests {
    private final class Geometry: @unchecked Sendable {
        var name: CGRect = .zero
        var chip: CGRect = .zero
        var timestamp: CGRect = .zero
        var nameBaseline: CGFloat = 0
        var timestampBaseline: CGFloat = 0
    }

    private func layOut(badge: URL?, design: Font.Design?, nameSize: CGFloat, bot: Bool) -> Geometry {
        let geometry = Geometry()
        let tag = GuildTag(guildID: 1, tag: "A$Y", badgeURL: badge)
        let line = MessageHeaderLine {
            Text("ɑɑsɗ_").fontDesign(design)
                .font(.system(size: nameSize, weight: .semibold))
                .alignmentGuide(.firstTextBaseline) { d in geometry.nameBaseline = d[.firstTextBaseline]; return d[.firstTextBaseline] }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("line")) } action: { geometry.name = $0 }
        } marks: {
            if bot { Text("BOT").font(.system(size: 9.5, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1) }
            GuildTagChip(tag: tag, interactive: false)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("line")) } action: { geometry.chip = $0 }
        } timestamp: {
            Text("Yesterday at 11:00").font(.system(size: 11.5)).fixedSize()
                .alignmentGuide(.firstTextBaseline) { d in geometry.timestampBaseline = d[.firstTextBaseline]; return d[.firstTextBaseline] }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("line")) } action: { geometry.timestamp = $0 }
        }
        .coordinateSpace(.named("line"))
        let host = NSHostingView(rootView: line)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return geometry
    }

    @Test(arguments: [nil, URL(string: "https://cdn.discordapp.com/guild-tag-badges/1/a.png")])
    func theTagIsCentredOnTheNameLine(badge: URL?) {
        for design: Font.Design? in [nil, .serif, .rounded, .monospaced] {
            for nameSize: CGFloat in [14.5, 22] {
                for bot in [false, true] {
                    let g = layOut(badge: badge, design: design, nameSize: nameSize, bot: bot)
                    let label = "design \(String(describing: design)), size \(nameSize), bot \(bot): chip \(g.chip), name \(g.name)"
                    #expect(g.chip.height > 0, "\(label)")
                    #expect(g.chip.minX > g.name.maxX && g.chip.maxX < g.timestamp.minX, "\(label)")
                    #expect(abs(g.chip.midY - g.name.midY) <= 1, "\(label)")
                    #expect(abs((g.name.minY + g.nameBaseline) - (g.timestamp.minY + g.timestampBaseline)) <= 0.5,
                            "\(label), timestamp \(g.timestamp)")
                }
            }
        }
    }
}
