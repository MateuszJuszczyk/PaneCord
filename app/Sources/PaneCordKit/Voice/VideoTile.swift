import AppKit
import CoreVideo
import SwiftUI

/// One participant's latest decoded frame, as the panel draws it.
struct VideoTileFrame: Identifiable {
    let user: Snowflake
    let buffer: CVPixelBuffer

    var id: Snowflake { user }
}

/// Per-stream overlay actions shown on watched Go Live tiles.
struct ScreenStreamControls {
    let isPinned: Bool
    let isMuted: Bool
    let volume: Double
    let onTogglePin: () -> Void
    let onToggleMute: () -> Void
    let onVolumeChange: (Double) -> Void
    let onClose: () -> Void
}

/// One participant's video, clipped to the app's corner treatment with their name overlaid. The
/// view never starts or stops anything: it draws the buffer it is given.
struct VideoTile: View {
    let name: String
    let buffer: CVPixelBuffer
    var fitsContent = false
    var screenControls: ScreenStreamControls? = nil
    var showsScreenControls = true

    var body: some View {
        VideoTileImage(buffer: buffer, fitsContent: fitsContent)
            .overlay(alignment: .bottomLeading) { label }
            .overlay(alignment: .topTrailing) {
                if let screenControls, showsScreenControls {
                    ScreenStreamControlsView(name: name, controls: screenControls)
                }
            }
            .accessibilityElement(children: (screenControls == nil || !showsScreenControls) ? .ignore : .contain)
            .accessibilityLabel(name)
    }

    private var label: some View {
        HStack(spacing: 3) {
            if screenControls?.isPinned == true {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            }
            Text(name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            if screenControls?.isMuted == true {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(Color.black.opacity(0.55), in: Capsule())
        .padding(4)
    }
}

/// Interactive pin, mute, volume, and close capsule for a watched Go Live tile. Kept separate so
/// callers that wrap the tile in an enlarge button can place these controls as siblings for
/// independent hit-testing and VoiceOver access.
struct ScreenStreamControlsView: View {
    let name: String
    let controls: ScreenStreamControls
    @State private var showsVolume = false

    var body: some View {
        HStack(spacing: 2) {
            let pinLabel = LocalizedString.string(controls.isPinned ? "voice.screen.unpin" : "voice.screen.pin")
            Button(action: controls.onTogglePin) {
                Image(systemName: controls.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(controls.isPinned ? Color.yellow : Color.white)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plainHand)
            .help(pinLabel)
            .accessibilityLabel(pinLabel)

            let muteLabel = LocalizedString.string(controls.isMuted ? "voice.screen.audio.unmute" : "voice.screen.audio.mute")
            Button(action: controls.onToggleMute) {
                Image(systemName: controls.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(controls.isMuted ? Color.red : Color.white)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plainHand)
            .help(muteLabel)
            .accessibilityLabel(muteLabel)

            let volumeLabel = LocalizedString.string("voice.screen.audio.volume", name)
            Button { showsVolume.toggle() } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plainHand)
            .help(volumeLabel)
            .accessibilityLabel(volumeLabel)
            .popover(isPresented: $showsVolume, arrowEdge: .bottom) {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { controls.volume },
                            set: { controls.onVolumeChange($0) }
                        ),
                        in: 0...VoiceUserAudioSettings.maximumVolume
                    )
                    .frame(width: 120)
                    .accessibilityLabel(volumeLabel)
                    Text(controls.volume, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(10)
            }

            let closeLabel = LocalizedString.string("voice.screen.stopOne", name)
            Button(action: controls.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plainHand)
            .help(closeLabel)
            .accessibilityLabel(closeLabel)
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 1)
        .background(Color.black.opacity(0.62), in: Capsule())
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
