import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct SheetScrollViewTests {
    private final class Marker: NSView {}
    private struct MarkerView: NSViewRepresentable {
        func makeNSView(context: Context) -> Marker { Marker() }
        func updateNSView(_ view: Marker, context: Context) {}
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    /// The bar lay on the buttons and texts at the end of the rows.
    @Test func theBarIsBesideTheListAndTheListStaysInPlace() throws {
        let host = NSHostingView(rootView: VStack {
            SheetScrollView { MarkerView().frame(maxWidth: .infinity).frame(height: 900) }
                .frame(height: 200)
        }
        .padding(16)
        .frame(width: 460))
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 460, height: 232), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        let list = try #require(find(NSScrollView.self, in: host)), rows = try #require(find(Marker.self, in: host))
        list.scrollerStyle = .overlay
        host.layoutSubtreeIfNeeded()
        let frame = rows.convert(rows.bounds, to: host)
        #expect(frame.minX == 16 && frame.maxX == 444)
        let bar = try #require(list.verticalScroller)
        // The bar is a point wider than the margin, and what it draws is narrower than itself.
        #expect(bar.convert(bar.bounds, to: host).minX >= 443)
        #expect(bar.convert(bar.bounds, to: host).maxX <= 460)
    }
}
