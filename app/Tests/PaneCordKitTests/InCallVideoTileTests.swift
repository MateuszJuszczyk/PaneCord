import AppKit
import CoreVideo
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct InCallVideoTileTests {
    private func frame(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        try #require(status == kCVReturnSuccess)
        return try #require(buffer)
    }

    @Test func rapidFrameChangesKeepTheLatestImageAndItsScalingMode() throws {
        let view = VideoTileImageView(frame: NSRect(x: 0, y: 0, width: 152, height: 100))
        let layer = try #require(view.layer)
        let camera = try frame(width: 90, height: 160)
        let desktop = try frame(width: 240, height: 90)
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = true
            for _ in 0..<20 {
                view.show(camera)
                #expect(layer.contents as AnyObject? === camera)
                #expect(layer.contentsGravity == .resizeAspectFill)
                view.show(desktop, fitsContent: true)
                #expect(layer.contents as AnyObject? === desktop)
                #expect(layer.contentsGravity == .resizeAspect)
            }
            #expect(layer.animation(forKey: "contents") == nil)
            #expect(layer.animation(forKey: "contentsGravity") == nil)
        }
    }

    @Test func switchingAndRemovingAShareClearsTheRetiredLayer() throws {
        let first = try frame(width: 160, height: 90)
        let second = try frame(width: 90, height: 160)
        @ViewBuilder func share(_ buffer: CVPixelBuffer?) -> some View {
            if let buffer {
                // Different senders can have identical display names.
                VideoTile(name: String(repeating: "Long name ", count: 20), buffer: buffer, fitsContent: true)
            }
        }

        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 212, height: 110),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: share(first))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let tile = try #require(findTile(in: host))
        let layer = try #require(tile.layer)
        #expect(layer.contents as AnyObject? === first)

        window.setContentSize(NSSize(width: 120, height: 72))
        host.rootView = share(second)
        host.layoutSubtreeIfNeeded()
        #expect(findTile(in: host) === tile)
        #expect(tile.bounds.size == NSSize(width: 120, height: 72))
        #expect(layer.contents as AnyObject? === second)
        #expect(layer.contentsGravity == .resizeAspect)

        // Keep a reference to the layer so deallocation cannot mask a missing cleanup.
        host.rootView = share(nil)
        host.layoutSubtreeIfNeeded()
        #expect(findTile(in: host) == nil)
        #expect(layer.contents == nil)
    }

    private func findTile(in view: NSView) -> VideoTileImageView? {
        if let tile = view as? VideoTileImageView { return tile }
        for child in view.subviews {
            if let tile = findTile(in: child) { return tile }
        }
        return nil
    }
}
