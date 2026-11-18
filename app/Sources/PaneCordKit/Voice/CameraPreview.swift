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
}

/// Hosts an `AVCaptureVideoPreviewLayer` as the view's backing layer, so the video fills the
/// view's bounds and is clipped to the same continuous corner the rest of the app uses.
final class CameraPreviewView: NSView {
    private let preview = AVCaptureVideoPreviewLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        preview.videoGravity = .resizeAspectFill
        preview.masksToBounds = true
        preview.cornerCurve = .continuous
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { preview }

    func show(_ session: AVCaptureSession, cornerRadius: CGFloat) {
        if preview.session !== session { preview.session = session }
        preview.cornerRadius = cornerRadius
    }
}
