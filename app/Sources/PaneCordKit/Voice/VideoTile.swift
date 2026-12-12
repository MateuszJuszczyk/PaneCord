import AppKit
import CoreVideo
import SwiftUI

/// One participant's latest decoded frame, as the panel draws it.
struct VideoTileFrame: Identifiable {
    let user: Snowflake
    let buffer: CVPixelBuffer

    var id: Snowflake { user }
}

/// One participant's video, clipped to the app's corner treatment with their name overlaid. The
/// view never starts or stops anything: it draws the buffer it is given.
struct VideoTile: View {
    let name: String
    let buffer: CVPixelBuffer
    var fitsContent = false

    var body: some View {
        VideoTileImage(buffer: buffer, fitsContent: fitsContent)
            .overlay(alignment: .bottomLeading) { label }
            .accessibilityElement()
            .accessibilityLabel(name)
    }

    private var label: some View {
        Text(name)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.black.opacity(0.55), in: Capsule())
            .padding(4)
    }
}

/// Draws one decoded pixel buffer. VideoToolbox hands back an IOSurface-backed buffer, so the
/// layer's contents can be the buffer itself with no conversion.
private struct VideoTileImage: NSViewRepresentable {
    let buffer: CVPixelBuffer
    let fitsContent: Bool

    func makeNSView(context: Context) -> VideoTileImageView {
        VideoTileImageView(frame: .zero)
    }

    func updateNSView(_ view: VideoTileImageView, context: Context) {
        view.show(buffer, fitsContent: fitsContent)
    }

    static func dismantleNSView(_ view: VideoTileImageView, coordinator: ()) {
        // The retiring layer can outlive the share and retain its last IOSurface.
        view.layer?.contents = nil
    }
}

/// Hosts the layer that draws the frame, clipped to the same continuous corner the rest of the
/// app uses.
final class VideoTileImageView: NSView {
    private let canvas = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        canvas.contentsGravity = .resizeAspectFill
        canvas.masksToBounds = true
        canvas.cornerCurve = .continuous
        canvas.cornerRadius = MediaMetrics.radius
        canvas.backgroundColor = NSColor.black.cgColor
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { canvas }

    func show(_ buffer: CVPixelBuffer, fitsContent: Bool = false) {
        canvas.contentsGravity = fitsContent ? .resizeAspect : .resizeAspectFill
        canvas.contents = buffer
    }
}
