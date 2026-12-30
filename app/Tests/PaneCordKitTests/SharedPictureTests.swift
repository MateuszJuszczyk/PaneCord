import AppKit
import Foundation
import IOSurface
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct SharedPictureTests {
    private func picture(_ space: CFString, alpha: CGFloat = 1, side: Int = 40) throws -> CGImage {
        let space = try #require(CGColorSpace(name: space))
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [0.9, 0.3, 0.1, alpha])))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height * 4))
    }

    @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.genericGrayGamma2_2].map { $0 as String })
    func aSharedPictureKeepsItsPixels(name: String) throws {
        let space = name as CFString
        let image: CGImage
        if space == CGColorSpace.genericGrayGamma2_2 {
            let gray = try #require(CGColorSpace(name: space))
            let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: gray, bitmapInfo: 0))
            context.setFillColor(gray: 0.6, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            image = try #require(context.makeImage())
        } else {
            image = try picture(space, alpha: 0.5)
        }
        let shared = try #require(SharedPicture(image))
        #expect(shared.surface.width == 40 && shared.surface.height == 40)
        #expect(zip(try pixels(image), try pixels(shared.image)).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    /// Core Animation copies an image to show it, and a surface it does not. The cache counted only one of the two.
    @Test func layersGetASurfaceAndTheCostIsWhatItTakes() throws {
        let images = try (0..<3).map { _ in try picture(CGColorSpace.sRGB, side: 64) }
        let decoded = DecodedImage(frames: images, delays: [0.1, 0.1, 0.1])
        #expect(decoded.contents.count == 3 && decoded.contents.allSatisfy { $0 is IOSurface })
        #expect(decoded.cost == 3 * 64 * 64 * 4)
        #expect(decoded.pixelSize == CGSize(width: 64, height: 64))
    }

    /// The cache is emptied after a while in the background, with the window still on screen.
    @MainActor @Test func aPictureOnScreenStaysWhenTheCacheIsEmptied() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let request = MediaRequest(url: MockMedia.url("image", "stays", ["w": "40", "h": "40"]), maxPixel: 64, animated: false)
        #expect(await MediaPipeline.shared.image(request) != nil)
        let host = NSHostingView(rootView: AnyView(RemoteImage(request: request).frame(width: 40, height: 40)))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func layer(_ view: NSView) -> MediaLayerNSView? { view as? MediaLayerNSView ?? view.subviews.lazy.compactMap(layer).first }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<20 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(layer(host)?.image != nil)
        MediaPipeline.shared.trimForBackground()
        // Drawn again for some other reason.
        host.rootView = AnyView(RemoteImage(request: request, cornerRadius: 4).frame(width: 40, height: 40))
        host.layoutSubtreeIfNeeded()
        #expect(layer(host)?.image != nil)
    }

    /// The image is only a view of the surface, and has to keep it alive.
    @Test func theImageOutlivesTheRest() throws {
        let expected = try pixels(picture(CGColorSpace.sRGB))
        let source = try picture(CGColorSpace.sRGB)
        let image = try #require(SharedPicture(source)?.image)
        for _ in 0..<20 { _ = try SharedPicture(picture(CGColorSpace.displayP3)) }
        #expect(try pixels(image) == expected)
    }
}
