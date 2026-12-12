import AVFoundation
import AppKit
import SwiftUI

/// Renders a capture session's video. The view never starts or stops the session: it shows
/// whatever session it is given, so capture lifetime stays with `CameraCapture`.
struct CameraPreview: NSViewRepresentable {
    var session: AVCaptureSession
    var cornerRadius: CGFloat = MediaMetrics.radius

    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView(frame: .zero)
        view.show(session, cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ view: CameraPreviewView, context: Context) {
        view.show(session, cornerRadius: cornerRadius)
    }

    static func dismantleNSView(_ view: CameraPreviewView, coordinator: ()) {
        view.detach()
    }
}

/// The sidebar and expanded call show the same framing even at different aspect ratios.
final class CameraPreviewView: NSView {
    private static let attached = NSHashTable<CameraPreviewView>.weakObjects()
    private var preview: AVCaptureVideoPreviewLayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ session: AVCaptureSession, cornerRadius: CGFloat) {
        layer?.cornerRadius = cornerRadius
        if preview?.session !== session { attach(session) }
    }

    func attach(_ session: AVCaptureSession) {
        detach()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspect
        preview.frame = bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(preview)
        self.preview = preview
        Self.attached.add(self)
    }

    func detach() {
        guard let preview else { return }
        Self.attached.remove(self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.removeFromSuperlayer()
        preview.session = nil
        preview.contents = nil
        CATransaction.commit()
        self.preview = nil
    }

    /// SwiftUI can retain both previews during the removal animation. Clear immediately,
    /// even if AVFoundation has already removed the disconnected input's connections.
    @discardableResult
    static func detachAll(from session: AVCaptureSession) -> [CameraPreviewView] {
        let matches = attached.allObjects.filter { $0.preview?.session === session }
        for view in matches { view.detach() }
        return matches
    }
}
