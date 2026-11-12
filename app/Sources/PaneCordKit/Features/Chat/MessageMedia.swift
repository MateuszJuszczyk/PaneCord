import AVFoundation
import AVKit
import AppKit
import SwiftUI

// MARK: - Layer-backed image

/// Shows a `DecodedImage` as layer contents. Animated images run as a Core Animation keyframe
/// animation (off the main thread, no per-frame view updates) and pause while the view is
/// not in a window (scrolled away rows are removed from the table). Images that arrive
/// asynchronously cross-fade in; images already cached appear immediately.
final class MediaLayerNSView: NSView {
    private(set) var image: DecodedImage?
    private var paused = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(fill: Bool, cornerRadius: CGFloat) {
        layer?.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
    }

    func set(_ new: DecodedImage?, fade: Bool) {
        guard new !== image, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "frames")
        image = new
        if fade, new != nil, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.15
            layer.add(transition, forKey: "fade")
        }
        layer.contents = new?.first
        if let new, new.isAnimated, new.duration > 0 {
            let animation = CAKeyframeAnimation(keyPath: "contents")
            animation.values = new.frames
            var time = 0.0
            animation.keyTimes = new.delays.map { delay in
                defer { time += delay }
                return NSNumber(value: time / new.duration)
            }
            animation.duration = new.duration
            animation.calculationMode = .discrete
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.add(animation, forKey: "frames")
        }
        CATransaction.commit()
        updatePlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        guard let layer else { return }
        let shouldPause = window == nil
        guard shouldPause != paused else { return }
        paused = shouldPause
        if shouldPause {
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = now
        } else {
            let pausedAt = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
        }
    }
}

struct MediaLayer: NSViewRepresentable {
    var image: DecodedImage?
    var fill = true
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> MediaLayerNSView {
        let view = MediaLayerNSView(frame: .zero)
        view.configure(fill: fill, cornerRadius: cornerRadius)
        view.set(image, fade: false)
        return view
    }
    static func dismantleNSView(_ view: MediaLayerNSView, coordinator: ()) { view.set(nil, fade: false) }
    func updateNSView(_ view: MediaLayerNSView, context: Context) {
        view.configure(fill: fill, cornerRadius: cornerRadius)
        // Fade only when an image arrives into an empty view (async load), never on swaps.
        view.set(image, fade: view.image == nil)
    }
}

/// Remote image with a same-size placeholder. Layout never depends on the image: callers
/// give it a frame computed from payload dimensions, so rows keep their height.
struct RemoteImage: View {
    var request: MediaRequest?
    var fill = true
    var cornerRadius: CGFloat = 0
    var placeholder: Color = Color.primary.opacity(0.06)
    @State private var loaded: DecodedImage?
    @State private var loadedKey: String?

    var body: some View {
        let key = request?.key
        let image = request.flatMap { MediaPipeline.shared.cached($0) } ?? (loadedKey == key ? loaded : nil)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(placeholder)
            MediaLayer(image: image, fill: fill, cornerRadius: cornerRadius)
        }
        .onDisappear { loaded = nil; loadedKey = nil }
        .task(id: key) {
            loaded = nil
            loadedKey = nil
            guard let request, MediaPipeline.shared.cached(request) == nil else { return }
            let result = await MediaPipeline.shared.image(request)
            guard !Task.isCancelled else { return }
            loaded = result
            loadedKey = request.key
        }
    }
}

/// Avatar / icon with initials until (or unless) the image loads.
struct MediaImage: View {
    let url: URL?
    let size: CGFloat
    let initials: String
    @Environment(\.displayScale) private var scale

    var body: some View {
        let request = url.map { MediaRequest(url: $0, maxPixel: min(512, max(16, Int(size * scale))), animated: false) }
        let cached = request.flatMap { MediaPipeline.shared.cached($0) }
        ZStack {
            Color.gray.opacity(0.7)
            if cached == nil {
                Text(initials).font(.system(size: size * 0.36, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            if request != nil { RemoteImage(request: request, placeholder: .clear) }
        }
        .frame(width: size, height: size)
        .clipped()
    }
}

/// Screen scale used to size media-proxy requests (2× on Retina).
@MainActor var mediaScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

// MARK: - Layouts

/// Aspect-fits `natural` into `maxSize` and the proposed width. Size comes from the payload,
/// never from the loaded image, so the row height is final before anything loads.
struct AspectFitLayout: Layout {
    var natural: CGSize
    var maxSize: CGSize
    var minSide: CGFloat = 48

    static func fit(_ natural: CGSize, in box: CGSize, minSide: CGFloat = 48) -> CGSize {
        let w = max(1, natural.width), h = max(1, natural.height)
        let scale = min(1, box.width / w, box.height / h)
        var size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        if size.width < minSide && size.height < minSide {
            let up = minSide / max(size.width, size.height)
            size = CGSize(width: (size.width * up).rounded(), height: (size.height * up).rounded())
        }
        return size
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(maxSize.width, proposal.width.map { max(1, $0) } ?? maxSize.width)
        return Self.fit(natural, in: CGSize(width: width, height: maxSize.height), minSide: minSide)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Square-tile grid for 2+ media items (2 and 4 → two columns, otherwise three).
struct MediaGridLayout: Layout {
    var maxWidth: CGFloat = 550
    var spacing: CGFloat = 4

    private func columns(_ count: Int) -> Int { count == 2 || count == 4 ? 2 : 3 }
    private func tile(_ width: CGFloat, _ count: Int) -> CGFloat {
        let cols = CGFloat(columns(count))
        return ((width - spacing * (cols - 1)) / cols).rounded(.down)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(maxWidth, proposal.width ?? maxWidth)
        let count = subviews.count
        guard count > 0 else { return .zero }
        let side = tile(width, count)
        let cols = columns(count)
        let rows = (count + cols - 1) / cols
        return CGSize(width: side * CGFloat(min(cols, count)) + spacing * CGFloat(min(cols, count) - 1),
                      height: side * CGFloat(rows) + spacing * CGFloat(rows - 1))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let side = tile(bounds.width + 0.5, subviews.count)
        let cols = columns(subviews.count)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index % cols) * (side + spacing)
            let y = bounds.minY + CGFloat(index / cols) * (side + spacing)
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: side, height: side))
        }
    }
}

/// Wrapping row (reactions, jumbo emoji).
struct WrapLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var lines: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { lines.append([]); x = 0 }
            lines[lines.count - 1].append((index, size))
            x += size.width + spacing
        }
        return lines
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let lines = lines(width, subviews)
        var height: CGFloat = 0
        var used: CGFloat = 0
        for line in lines {
            var lineWidth: CGFloat = 0
            var lineHeight: CGFloat = 0
            for (_, size) in line {
                lineWidth += size.width
                lineHeight = max(lineHeight, size.height)
            }
            lineWidth += spacing * CGFloat(max(0, line.count - 1))
            used = max(used, lineWidth)
            height += lineHeight
        }
        height += lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: min(width, used), height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            let height = line.map(\.1.height).max() ?? 0
            for (index, size) in line {
                subviews[index].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += height + lineSpacing
        }
    }
}

// MARK: - Spoilers

/// Shared lazy gate: hidden content is absent from layout, accessibility and media tasks.
/// Callers key this view by content identity within a channel/message-keyed row.
struct SpoilerCover<Content: View>: View {
    var isSpoiler: Bool
    var cornerRadius: CGFloat
    var identity: AnyHashable
    @ViewBuilder var content: () -> Content
    @Environment(\.spoilerContext) private var context
    @State private var localRevealed = false

    private var revealed: Bool {
        context.map { $0.state.revealed.contains($0.key(identity)) } ?? localRevealed
    }

    var body: some View {
        if let visible = SpoilerPresentation.content(isSpoiler: isSpoiler, revealed: revealed, build: content) {
            visible
        } else {
            Button {
                if let context { context.state.reveal(context.key(identity)) }
                else { localRevealed = true }
            } label: {
                Label("Reveal spoiler", systemImage: "eye")
                    .font(.system(size: 12, weight: .medium))
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            }
            .buttonStyle(.plain)
            .help("Reveal spoiler")
            .accessibilityLabel("Reveal spoiler")
        }
    }
}

/// The same branch used by the view is testable without mounting SwiftUI or media.
enum SpoilerPresentation {
    static func attachmentSummary(_ attachments: [Attachment]) -> String {
        attachments.map { $0.isSpoiler ? "Spoiler attachment" : $0.filename }.joined(separator: ", ")
    }

    static func content<T>(isSpoiler: Bool, revealed: Bool, build: () -> T) -> T? {
        guard !isSpoiler || revealed else { return nil }
        return build()
    }
}

// MARK: - Video

/// AVPlayerLayer host. `loop` = gifv behaviour (muted, autoplay, endless); plays only while
/// in a window, so offscreen rows cost nothing.
final class PlayerLayerNSView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private(set) var source: URL?
    private var loadTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        playerLayer.opacity = 0
        layer?.addSublayer(playerLayer)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func configure(source new: URL?, cornerRadius: CGFloat) {
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        guard new != source else { return }
        source = new
        loadTask?.cancel()
        player?.pause()
        player = nil; looper = nil
        playerLayer.player = nil
        playerLayer.opacity = 0
        guard let new else { return }
        loadTask = Task { @MainActor [weak self] in
            guard let url = await MediaPipeline.shared.playableURL(for: new), !Task.isCancelled, let self, self.source == new else { return }
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            self.looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player
            self.playerLayer.player = player
            self.observeReady()
            self.updatePlayback()
        }
    }

    private var readyObservation: NSKeyValueObservation?
    private func observeReady() {
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.15
                self.playerLayer.add(fade, forKey: "fade")
                self.playerLayer.opacity = 1
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }
    private func updatePlayback() {
        if window != nil { player?.play() } else { player?.pause() }
    }
}

struct LoopingVideo: NSViewRepresentable {
    var url: URL?
    var cornerRadius: CGFloat = 0
    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView(frame: .zero)
        view.configure(source: url, cornerRadius: cornerRadius)
        return view
    }
    func updateNSView(_ view: PlayerLayerNSView, context: Context) { view.configure(source: url, cornerRadius: cornerRadius) }
    static func dismantleNSView(_ view: PlayerLayerNSView, coordinator: ()) { view.configure(source: nil, cornerRadius: 0) }
}

/// Inline AVKit player with system controls, created only after the user presses play.
struct InlinePlayer: NSViewRepresentable {
    @MainActor final class Coordinator { var task: Task<Void, Never>? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    var url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        context.coordinator.task = Task { @MainActor in
            guard let playable = await MediaPipeline.shared.playableURL(for: url), !Task.isCancelled else { return }
            let player = AVPlayer(url: playable)
            view.player = player
            player.play()
        }
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        coordinator.task = nil
        view.player?.pause()
        view.player = nil
    }
}

/// Video attachment: poster frame with a play button, then inline playback.
struct VideoBox: View {
    var poster: MediaRequest?
    var video: URL?
    var natural: CGSize
    var maxSize: CGSize
    var cornerRadius: CGFloat = 8
    var openExternally: URL?
    @State private var playing = false

    var body: some View {
        AspectFitLayout(natural: natural, maxSize: maxSize) {
            ZStack {
                if playing, let video {
                    InlinePlayer(url: video)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                } else {
                    RemoteImage(request: poster, cornerRadius: cornerRadius)
                    if openExternally != nil || video?.scheme == MediaPipeline.mockScheme {
                        PlayBadge()
                    } else {
                        Text("Inline playback unavailable")
                            .font(.caption.weight(.medium))
                            .padding(8)
                            .background(.regularMaterial, in: Capsule())
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let openExternally { ExternalURLRouter.shared.open(openExternally) } else if video?.scheme == MediaPipeline.mockScheme { playing = true }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(openExternally != nil ? "Video, click to open" : (video?.scheme == MediaPipeline.mockScheme ? "Video, click to play" : "Inline video playback unavailable"))
        .accessibilityAddTraits(.isButton)
    }
}

struct PlayBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 52, height: 52)
            .background(Circle().fill(.black.opacity(0.55)))
            .accessibilityHidden(true)
    }
}

// MARK: - Viewer

struct ViewerItem: Sendable {
    var request: MediaRequest
    var original: URL?
    var natural: CGSize
    var title: String
}

/// Quick Look–style window for full-size images, with Open in Browser and Save.
@MainActor
final class MediaViewer {
    static let shared = MediaViewer()
    private var window: NSWindow?

    func dismiss() {
        window?.close()
        window?.contentView = nil
        window = nil
    }

    func show(_ item: ViewerItem) {
        guard item.request.url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.sessionID != nil else { return }
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let fitted = AspectFitLayout.fit(item.natural, in: CGSize(width: screen.width * 0.8, height: screen.height * 0.8), minSide: 200)
        let root = ViewerContent(item: item, owner: MediaPipeline.shared.sessionID) { [weak self] in self?.window?.close() }
        let window = self.window ?? {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: fitted), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.backgroundColor = .black
            return w
        }()
        window.title = item.title
        window.contentView = NSHostingView(rootView: root)
        window.setContentSize(fitted)
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

private struct ViewerContent: View {
    var item: ViewerItem
    var owner: UUID?
    var close: () -> Void
    var body: some View {
        RemoteImage(request: item.request, fill: false, placeholder: .black)
            .background(.black)
            .ignoresSafeArea()
            .toolbar {
                if let original = item.original {
                    ToolbarItemGroup {
                        Button { ExternalURLRouter.shared.open(original) } label: { Label("Open in Browser", systemImage: "safari") }
                        Button { save(original) } label: { Label("Save…", systemImage: "square.and.arrow.down") }
                    }
                }
            }
            .environment(\.openURL, ExternalURLRouter.shared.action())
            .onExitCommand(perform: close)
    }
    private func save(_ url: URL) {
        guard url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.isCurrent(owner) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.title
        guard panel.runModal() == .OK, let target = panel.url else { return }
        Task {
            guard url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.isCurrent(owner) else { return }
            guard let data = await MediaPipeline.shared.originalData(for: url),
                  url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.isCurrent(owner) else { return }
            try? data.write(to: target)
        }
    }
}
