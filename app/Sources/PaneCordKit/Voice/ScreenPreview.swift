import AppKit
import CoreVideo
import SwiftUI

/// Carries the newest frame from the stream's output queue to the preview layer. A frame that
/// arrives while one is already waiting replaces it, so a slow main thread cannot build a backlog
/// and the preview always shows the latest picture rather than a queue of old ones.
final class ScreenFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    // The sidebar and the expanded call can display the same local stream.
    private let layers = NSHashTable<CALayer>.weakObjects()
    private var pending: CVPixelBuffer?
    private var scheduled = false

    /// Only frames produced after attachment may reach a new preview.
    @MainActor func attach(_ layer: CALayer) {
        lock.lock()
        if !layers.contains(layer) {
            pending = nil
            layers.add(layer)
        }
        lock.unlock()
    }

    /// The producer is already invalidated. Discard both the displayed frame
    /// and one that may still be waiting for its main-queue callback.
    @MainActor func clear() {
        lock.lock()
        pending = nil
        let targets = layers.allObjects
        lock.unlock()
        for target in targets { target.contents = nil }
    }

    @MainActor func detach(_ layer: CALayer) {
        lock.lock()
        layers.remove(layer)
        if layers.count == 0 { pending = nil }
        lock.unlock()
        layer.contents = nil
    }

    /// Hands over one frame. Called from the stream's sample handler queue.
    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock()
        guard layers.count > 0 else {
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

    @MainActor private func flush() {
        lock.lock()
        let buffer = pending
        let targets = layers.allObjects
        pending = nil
        scheduled = false
        lock.unlock()
        guard let buffer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for target in targets { target.contents = buffer }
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
        if sink !== frames { detach() }
        sink = frames
        frames.attach(canvas)
    }

    func detach() {
        sink?.detach(canvas)
        sink = nil
        canvas.contents = nil
    }
}
