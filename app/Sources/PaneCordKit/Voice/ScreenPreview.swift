import AppKit
import CoreVideo
import SwiftUI

/// Carries the newest frame from the stream's output queue to the preview layer. A frame that
/// arrives while one is already waiting replaces it, so a slow main thread cannot build a backlog
/// and the preview always shows the latest picture rather than a queue of old ones.
final class ScreenFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private weak var layer: CALayer?
    private var pending: CVPixelBuffer?
    private var scheduled = false

    /// Points the sink at the layer that draws the frames. The layer is held weakly, so the
    /// preview view owns its own lifetime.
    func attach(_ layer: CALayer) {
        lock.lock()
        self.layer = layer
        lock.unlock()
    }

    /// Stops drawing into the given layer. A layer that is no longer the sink's target is left
    /// alone, so a preview rebuilt before the old one is dismantled keeps its frames.
    func detach(_ layer: CALayer) {
        lock.lock()
        if self.layer === layer {
            self.layer = nil
            pending = nil
        }
        lock.unlock()
    }

    /// Hands over one frame. Called from the stream's sample handler queue.
    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock()
        guard layer != nil else {
            lock.unlock()
            return
        }
        pending = buffer
        guard !scheduled else {
            lock.unlock()
            return
        }
        scheduled = true
        lock.unlock()
        DispatchQueue.main.async { self.flush() }
    }

    private func flush() {
        lock.lock()
        let buffer = pending
        let layer = self.layer
        pending = nil
        scheduled = false
        lock.unlock()
        guard let buffer, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = buffer
        CATransaction.commit()
    }
}

/// Renders the frames a `ScreenCapture` produces. The view never starts or stops the stream: it
/// shows whatever frames it is handed, so capture lifetime stays with `ScreenCapture`.
///
/// The frames are drawn by setting a `CALayer`'s contents from the sample buffer rather than
/// through `AVSampleBufferDisplayLayer`. ScreenCaptureKit already hands back a display-ready
/// IOSurface-backed buffer, so assigning it to `contents` needs no format description, no
/// display-immediately attachment and no timing bookkeeping, which is where a display layer
/// usually ends up showing black. The cost is that the layer shows the newest frame with no
/// pacing, which is what a local preview wants.
struct ScreenPreview: NSViewRepresentable {
    var frames: ScreenFrameSink
    var cornerRadius: CGFloat = MediaMetrics.radius

    func makeNSView(context: Context) -> ScreenPreviewView {
        let view = ScreenPreviewView(frame: .zero)
        view.show(frames, cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ view: ScreenPreviewView, context: Context) {
        view.show(frames, cornerRadius: cornerRadius)
    }

    static func dismantleNSView(_ view: ScreenPreviewView, coordinator: ()) {
        view.detach()
    }
}

/// Hosts the layer that draws the frames, clipped to the same continuous corner the rest of the
/// app uses.
final class ScreenPreviewView: NSView {
    private let canvas = CALayer()
    private var sink: ScreenFrameSink?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        canvas.contentsGravity = .resizeAspect
        canvas.masksToBounds = true
        canvas.cornerCurve = .continuous
        canvas.backgroundColor = NSColor.black.cgColor
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { canvas }

    override func layout() {
        super.layout()
        canvas.contentsScale = window?.backingScaleFactor ?? 2
    }

    func show(_ frames: ScreenFrameSink, cornerRadius: CGFloat) {
        canvas.cornerRadius = cornerRadius
        sink = frames
        frames.attach(canvas)
    }

    func detach() {
        sink?.detach(canvas)
        sink = nil
        canvas.contents = nil
    }
}
