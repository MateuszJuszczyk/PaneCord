import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Controls draw their accent only in the window in use, which an off-screen test window never is.
private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// Draws real controls with the monochrome accent on black in dark mode.
@MainActor @Suite struct MonochromeButtonTests {
    /// Brightness of the brightest pixel: the label's, or the fill's when the label is blank.
    private func brightness(_ view: some View) throws -> CGFloat {
        let size = CGSize(width: 160, height: 60)
        let host = NSHostingView(rootView: view
            .accentTint(.monochrome, palette: nil, scheme: .dark)
            .environment(\.controlActiveState, .key)
            .frame(width: size.width, height: size.height)
            .background(Color.black))
        let window = ActiveWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        var brightest: CGFloat = 0
        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                brightest = max(brightest, (color.redComponent + color.greenComponent + color.blueComponent) / 3)
            }
        }
        return brightest
    }

    @Test func labelsOfEnabledControlsAreReadable() throws {
        #expect(try brightness(Button("Edit") {}) > 0.75)
        #expect(try brightness(Button("Edit") {}.readableBordered()) > 0.75)
        #expect(try brightness(Menu { Text(verbatim: "A") } label: { Image(systemName: "camera") }.menuIndicator(.hidden)) > 0.75)
        #expect(try brightness(Button("Edit") {}.disabled(true)) < 0.5)
    }

    @Test func aMainActionIsFilledOnlyWhileItCanBeUsed() throws {
        let blank = "      "
        let plain = try brightness(Button(blank) {})
        #expect(try brightness(Button(blank) {}.buttonStyle(.mainAction)) > plain + 0.2)
        #expect(try brightness(Button(blank) {}.buttonStyle(.mainAction).disabled(true)) <= plain + 0.02)
    }
}
