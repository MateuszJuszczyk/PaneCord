import AVFoundation
import AVKit
import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

// MARK: - Layer-backed image

/// A view that goes on moving while the pointer is over it.
@MainActor private protocol PointerWatching: NSView {}
extension PointerWatching {
    /// Where the pointer is now. AppKit reports only that it came or went, and neither when the
    /// view arrived under it. Nil while the window is not the one in use.
    fileprivate var pointerIsOver: Bool? {
        guard let window, window.isKeyWindow else { return nil }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}

/// Shows a `DecodedImage` as layer contents. Short animations run as a Core Animation keyframe
/// animation (off the main thread, no per-frame view updates), longer ones are decoded frame by
/// frame as they play. Both pause while the view is not in a window (scrolled away rows are
/// removed from the table), and the decoded ones also while the window is hidden. A GIF of a
/// message plays once, and again while the pointer is over it. Images that arrive
/// asynchronously cross-fade in; images already cached appear immediately.
final class MediaLayerNSView: NSView, PointerWatching {
    private(set) var image: DecodedImage?
    private var paused = false
    private var playback: Task<Void, Never>?
    /// The frame on screen, so a pause goes on where it stopped.
    private(set) var frameIndex = 0
    /// Set before the image.
    var playsOnce = false
    private var hasPlayed = false
    private var isHovered = false
    var isPlaying: Bool { playback != nil }
    private var observers: [NSObjectProtocol] = []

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
        playback?.cancel(); playback = nil
        frameIndex = 0
        hasPlayed = false
        image = new
        if fade, new != nil, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.15
            layer.add(transition, forKey: "fade")
        }
        layer.contents = new?.first
        if let new, !isPlayedByFrames, new.frames.count > 1, new.duration > 0 {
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
        observeWindow()
        updatePlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow()
        updatePlayback()
    }

    /// Whether the frames are shown one by one from here, instead of by Core Animation.
    private var isPlayedByFrames: Bool { image.map { $0.stream != nil || (playsOnce && $0.isAnimated) } ?? false }

    /// Only for the few images that need it: most are avatars and pictures.
    private func observeWindow() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        trackingAreas.forEach(removeTrackingArea)
        guard let window, isPlayedByFrames else { isHovered = false; return }
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (MediaLayerNSView) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(NSWindow.didChangeOcclusionStateNotification) { $0.updatePlayback() }
        guard playsOnce else { return }
        // Another app in front gets the pointer without this view hearing of it.
        observe(NSWindow.didResignKeyNotification) { $0.isHovered = false }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }

    /// The pointer came over the image or left it. A round that has started is played to its end.
    func hover(_ inside: Bool) {
        isHovered = inside
        updatePlayback()
    }

    /// Whether a decoded animation is worth its work now. Tests, whose windows are never on
    /// screen, turn the check off.
    var playsOnlyWhileVisible = true

    private func updateFrames() {
        guard let image, isPlayedByFrames, let window, !hasPlayed || isHovered,
              !playsOnlyWhileVisible || window.occlusionState.contains(.visible) else {
            // A round that is on its way ends by itself.
            if window == nil || !hasPlayed { playback?.cancel(); playback = nil }
            return
        }
        guard playback == nil else { return }
        let delays = image.stream?.delays ?? image.delays
        playback = Task { [weak self] in
            let clock = ContinuousClock()
            var due = clock.now
            while !Task.isCancelled {
                guard let index = self?.frameIndex else { return }
                let next = (index + 1) % delays.count
                due += .seconds(delays[index])
                let frame = if let stream = image.stream { await stream.frame(next) } else { image.frames[next] }
                // A late frame is shown at once, and the ones after it keep their own pace.
                if due < clock.now { due = clock.now } else { try? await clock.sleep(until: due, tolerance: .milliseconds(5)) }
                guard !Task.isCancelled, let self else { return }
                if let frame {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer?.contents = frame
                    CATransaction.commit()
                }
                frameIndex = next
                if next == 0, playsOnce {
                    hasPlayed = true
                    isHovered = pointerIsOver ?? isHovered
                    if !isHovered { playback = nil; return }
                }
            }
        }
    }

    private func updatePlayback() {
        updateFrames()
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
    var playsOnce = false

    func makeNSView(context: Context) -> MediaLayerNSView {
        let view = MediaLayerNSView(frame: .zero)
        view.playsOnce = playsOnce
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
    /// A memory-cache hit the caller already looked up, so it is not looked up twice.
    var cached: DecodedImage? = nil
    /// An animation plays once, and then while the pointer is over it.
    var playsOnce = false
    @State private var loaded: DecodedImage?
    @State private var loadedKey: String?

    var body: some View {
        let key = request?.key
        let image = cached ?? request.flatMap { MediaPipeline.shared.cached($0) } ?? (loadedKey == key ? loaded : nil)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(placeholder)
            MediaLayer(image: image, fill: fill, cornerRadius: cornerRadius, playsOnce: playsOnce)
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
            if request != nil { RemoteImage(request: request, placeholder: .clear, cached: cached) }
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
                Label(LocalizedString.string("chat.media.revealSpoiler"), systemImage: "eye")
                    .font(.system(size: 12, weight: .medium))
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            }
            .buttonStyle(.plain)
            .help(LocalizedString.string("chat.media.revealSpoiler"))
            .accessibilityLabel(LocalizedString.string("chat.media.revealSpoiler"))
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

/// Owns asynchronous loading and releases the file only after the player is detached.
@MainActor final class PlayerOwnership {
    typealias Loader = @MainActor (URL, UUID?) async -> MediaFileLease?
    private let loader: Loader
    private let current: @MainActor (UUID?) -> Bool
    private let teardown: @MainActor () -> Void
    private var task: Task<Void, Never>?
    private var lease: MediaFileLease?
    private var revision = UUID()

    init(loader: @escaping Loader, current: @escaping @MainActor (UUID?) -> Bool,
         teardown: @escaping @MainActor () -> Void) {
        self.loader = loader; self.current = current; self.teardown = teardown
    }
    func load(_ source: URL, owner: UUID?, install: @escaping @MainActor (URL?) -> Void) {
        stop()
        let token = revision
        task = Task { [weak self] in
            guard let self else { return }
            let lease = await loader(source, owner)
            guard !Task.isCancelled, revision == token, current(owner) else { return }
            guard let lease, lease.url.isFileURL else { install(nil); return }
            self.lease = lease
            install(lease.url)
        }
    }
    func stop() {
        revision = UUID(); task?.cancel(); task = nil
        teardown()
        lease = nil
    }
}

@MainActor func playerOwnership(mockPlayable: @escaping @MainActor (URL) async -> URL? = { await MediaPipeline.shared.playableURL(for: $0) }, teardown: @escaping @MainActor () -> Void) -> PlayerOwnership {
    PlayerOwnership(loader: { url, owner in
        if url.scheme == MediaPipeline.mockScheme {
            guard let local = await mockPlayable(url), local.isFileURL else { return nil }
            return MediaFileLease(url: local, cleanup: {})
        }
        guard let owner else { return nil }
        return await MediaPipeline.shared.playbackLease(for: url, owner: owner)
    }, current: { owner in owner == nil || MediaPipeline.shared.isCurrent(owner) }, teardown: teardown)
}

/// Plays the short silent video of a GIF once, and again while the pointer is over it. Between
/// the rounds there is no player, which takes far more memory than the picture behind this view.
final class PlayerLayerNSView: NSView, PointerWatching {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var readyObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var loopObservation: NSKeyValueObservation?
    private(set) var source: URL?
    /// The video on disk, which stays there while the view shows it.
    private var file: URL?
    private var isHovered = false
    private var resignation: NSObjectProtocol?
    var isPlaying: Bool { player != nil }
    var onFailure: (() -> Void)?
    /// A round ended and the pointer is not over the video.
    var onFinish: (() -> Void)?
    private lazy var ownership = playerOwnership { [weak self] in
        self?.removePlayer()
        self?.file = nil
    }
    private func removePlayer() {
        readyObservation = nil; itemObservation = nil; loopObservation = nil
        player?.pause(); looper?.disableLooping(); looper = nil
        playerLayer.player = nil; player = nil; playerLayer.opacity = 0
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        playerLayer.opacity = 0; layer?.addSublayer(playerLayer)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds; CATransaction.commit()
    }
    func configure(source new: URL?, cornerRadius: CGFloat) {
        layer?.cornerRadius = cornerRadius; layer?.cornerCurve = .continuous
        guard new != source else { return }
        source = new; ownership.stop()
        guard let new else { return }
        let owner = new.scheme == MediaPipeline.mockScheme ? nil : MediaPipeline.shared.sessionID
        ownership.load(new, owner: owner) { [weak self] url in
            guard let self else { return }
            guard let url else { onFailure?(); return }
            file = url
            play()
        }
    }

    private func play() {
        guard player == nil, let file, let source else { return }
        let player = AVQueuePlayer(); player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        self.looper = looper
        itemObservation = looper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
            guard looper.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.source == source else { return }
                ownership.stop()
                onFailure?()
            }
        }
        // The next round shows the first picture again, as the one behind this view does.
        loopObservation = looper.observe(\.loopCount) { [weak self] looper, _ in
            Task { @MainActor [weak self] in
                guard let self, self.looper === looper else { return }
                isHovered = pointerIsOver ?? isHovered
                guard !isHovered else { return }
                removePlayer()
                onFinish?()
            }
        }
        self.player = player; playerLayer.player = player
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, playerLayer.isReadyForDisplay else { return }
                playerLayer.opacity = 1
            }
        }
        if window != nil { player.play() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }

    /// The pointer came over the video or left it. A round that has started is played to its end.
    func hover(_ inside: Bool) {
        isHovered = inside
        if inside { play() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignation { NotificationCenter.default.removeObserver(resignation) }
        resignation = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isHovered = false }
            }
        }
        if window != nil {
            if file == nil, let source { self.source = nil; configure(source: source, cornerRadius: layer?.cornerRadius ?? 0) }
            else { player?.play() }
        } else { isHovered = false; ownership.stop() }
    }
}

struct LoopingVideo: NSViewRepresentable {
    var url: URL?
    var cornerRadius: CGFloat = 0
    var onFailure: () -> Void = {}
    var onFinish: () -> Void = {}
    func makeNSView(context: Context) -> PlayerLayerNSView { PlayerLayerNSView(frame: .zero) }
    func updateNSView(_ view: PlayerLayerNSView, context: Context) { view.onFailure = onFailure; view.onFinish = onFinish; view.configure(source: url, cornerRadius: cornerRadius) }
    static func dismantleNSView(_ view: PlayerLayerNSView, coordinator: ()) { view.configure(source: nil, cornerRadius: 0) }
}

struct InlinePlayer: NSViewRepresentable {
    @MainActor final class Coordinator {
        weak var view: AVPlayerView?
        var observation: NSKeyValueObservation?
        lazy var ownership = playerOwnership { [weak self] in
            self?.observation = nil
            self?.view?.player?.pause(); self?.view?.player = nil
        }
        var source: URL?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    var url: URL
    var status: (Bool?) -> Void
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(); view.controlsStyle = .inline; view.showsFullScreenToggleButton = true
        context.coordinator.view = view
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.source != url else { return }
        coordinator.source = url
        let owner = url.scheme == MediaPipeline.mockScheme ? nil : MediaPipeline.shared.sessionID
        coordinator.ownership.load(url, owner: owner) { [weak view] local in
            guard let local, let view else { status(false); return }
            let item = AVPlayerItem(url: local)
            coordinator.observation = item.observe(\.status, options: [.initial, .new]) { item, _ in
                let state = item.status
                Task { @MainActor in
                    guard coordinator.source == url, view.player?.currentItem === item else { return }
                    if state == .failed { status(false) }
                    else if state == .readyToPlay { status(true) }
                }
            }
            let player = AVPlayer(playerItem: item); view.player = player; player.play()
        }
    }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) { coordinator.ownership.stop(); coordinator.source = nil }
}

struct VideoBox: View {
    var poster: MediaRequest?
    var video: URL?
    var natural: CGSize
    var maxSize: CGSize
    var cornerRadius: CGFloat = 8
    var openExternally: URL?
    @State private var playing = false
    @State private var status: Bool? = nil
    private var canPlay: Bool { video.map { MediaPipeline.allowed($0) || ($0.scheme == MediaPipeline.mockScheme && MediaPipeline.mockSchemeEnabled) } ?? false }
    var body: some View {
        AspectFitLayout(natural: natural, maxSize: maxSize) {
            ZStack {
                RemoteImage(request: poster, cornerRadius: cornerRadius)
                if playing, let video {
                    InlinePlayer(url: video) { result in status = result }
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    if status == nil { ProgressView().controlSize(.small) }
                    if status == false {
                        Button(LocalizedString.string("chat.media.playbackFailed")) { playing = false; status = nil; DispatchQueue.main.async { playing = true } }
                            .padding(8).background(.regularMaterial, in: Capsule())
                    }
                } else if openExternally != nil || canPlay {
                    Button {
                        if let openExternally { ExternalURLRouter.shared.open(openExternally) }
                        else { status = nil; playing = true }
                    } label: { PlayBadge() }
                    .buttonStyle(.plain)
                    .accessibilityLabel(openExternally != nil ? "Open video in browser" : "Play video")
                }
                else { Text(LocalizedString.string("chat.media.inlineUnavailable")).font(.caption.weight(.medium)).padding(8).background(.regularMaterial, in: Capsule()) }
            }
        }
        .onChange(of: video) { _, _ in playing = false; status = nil }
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

/// The images one viewer window steps through: those of the message the opened image came from.
@MainActor @Observable
final class ViewerGallery {
    let items: [ViewerItem]
    private(set) var index: Int

    init(_ items: [ViewerItem], index: Int = 0) {
        self.items = items
        self.index = items.indices.contains(index) ? index : 0
    }

    var current: ViewerItem? { items.indices.contains(index) ? items[index] : nil }
    var hasSeveral: Bool { items.count > 1 }

    /// Moves to the next or previous image, going round at either end.
    func step(_ offset: Int) {
        guard hasSeveral else { return }
        index = ((index + offset) % items.count + items.count) % items.count
    }
}

/// Steps through the gallery with the arrow keys, wherever the focus is in the window.
final class ViewerWindow: NSWindow {
    var gallery: ViewerGallery?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty, let gallery, gallery.hasSeveral else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: gallery.step(-1)
        case .rightArrow: gallery.step(1)
        default: super.keyDown(with: event)
        }
    }
}

/// Quick Look–style window for full-size images, with Open in Browser and Save.
@MainActor
final class MediaViewer: NSObject, NSWindowDelegate {
    static let shared = MediaViewer()
    private(set) var window: NSWindow?

    func dismiss() {
        window?.close()
        window?.contentView = nil
        window = nil
    }

    /// Closing by any route drops the hosting view, so the full-size (possibly animated)
    /// image and its frame-budget lease are released now rather than at the next `show`.
    /// Makes `window` the viewer's window and observes its closing.
    func attach(_ window: NSWindow) {
        window.delegate = self
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.contentView = nil
        closing.delegate = nil
        (closing as? ViewerWindow)?.gallery = nil
        window = nil
    }

    func show(_ item: ViewerItem) { show(ViewerGallery([item])) }

    func show(_ gallery: ViewerGallery) {
        guard let item = gallery.current,
              item.request.url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.sessionID != nil else { return }
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = Self.windowSize(for: gallery.items, screen: screen)
        let window = (self.window as? ViewerWindow) ?? {
            let w = ViewerWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.backgroundColor = .black
            return w
        }()
        attach(window)
        window.gallery = gallery
        let root = ViewerContent(
            gallery: gallery,
            owner: MediaPipeline.shared.sessionID,
            window: { [weak window] in window },
            close: { [weak window] in window?.close() }
        )
        window.title = item.title
        window.contentView = NSHostingView(rootView: root)
        window.contentMinSize = Self.minimumSize
        window.setContentSize(size)
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    /// Black frame beside and below the image. Above it is the bar with the window's buttons, its
    /// title and the toolbar, which must never lie on the image.
    static let margin: CGFloat = 12
    static let barHeight: CGFloat = 52
    /// Room for everything in the bar.
    static let minimumSize = CGSize(width: 420, height: 240)

    /// Large enough for every image, so the window and its arrows stay put while stepping.
    static func windowSize(for items: [ViewerItem], screen: CGSize) -> CGSize {
        let frame = CGSize(width: margin * 2, height: barHeight + margin)
        let limit = CGSize(width: screen.width * 0.8 - frame.width, height: screen.height * 0.8 - frame.height)
        return items.reduce(minimumSize) { size, item in
            let fitted = AspectFitLayout.fit(item.natural, in: limit, minSide: 200)
            return CGSize(width: max(size.width, fitted.width + frame.width), height: max(size.height, fitted.height + frame.height))
        }
    }
}

private struct ViewerContent: View {
    var gallery: ViewerGallery
    var owner: UUID?
    var window: () -> NSWindow?
    var close: () -> Void
    var body: some View {
        let item = gallery.current
        RemoteImage(request: item?.request, fill: false, placeholder: .black)
            .id(gallery.index)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(item?.title ?? "")
            .padding([.horizontal, .bottom], MediaViewer.margin)
            .overlay(alignment: .leading) {
                if gallery.hasSeveral { arrow("chevron.left", "chat.media.previousImage", -1) }
            }
            .overlay(alignment: .trailing) {
                if gallery.hasSeveral { arrow("chevron.right", "chat.media.nextImage", 1) }
            }
            .overlay(alignment: .bottom) {
                if gallery.hasSeveral {
                    Text(verbatim: "\(gallery.index + 1) / \(gallery.items.count)")
                        .font(.callout.weight(.medium)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, MediaViewer.margin + 10)
                }
            }
            // Only the background runs under the bar.
            .background { Color.black.ignoresSafeArea() }
            .toolbar {
                if let item, let original = item.original {
                    ToolbarItemGroup {
                        Button { ExternalURLRouter.shared.open(original) } label: { Label(LocalizedString.string("chat.media.openInBrowser"), systemImage: "safari") }
                        Button { AttachmentActions.copy(original, owner: owner) } label: { Label(LocalizedString.string("chat.media.copyImage"), systemImage: "doc.on.doc") }
                        Button { AttachmentActions.save(original, filename: item.title, owner: owner) } label: { Label(LocalizedString.string("downloads.saveAttachment"), systemImage: "square.and.arrow.down") }
                        Button { AttachmentActions.saveAs(original, filename: item.title, owner: owner, window: window()) } label: { Label(LocalizedString.string("downloads.saveAs"), systemImage: "folder") }
                    }
                }
            }
            .environment(\.openURL, ExternalURLRouter.shared.action())
            .onChange(of: gallery.index) { window()?.title = gallery.current?.title ?? "" }
            .onExitCommand(perform: close)
    }

    private func arrow(_ symbol: String, _ label: String, _ offset: Int) -> some View {
        Button { gallery.step(offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.55), in: Circle())
                .padding(MediaViewer.margin + 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(LocalizedString.string(label))
        .accessibilityLabel(LocalizedString.string(label))
    }
}

@MainActor
enum AttachmentActions {
    private static func canAccess(_ url: URL, owner: UUID?) -> Bool {
        MediaPipeline.allowed(url) && (url.scheme == MediaPipeline.mockScheme || MediaPipeline.shared.isCurrent(owner))
    }

    /// Saves into the Downloads folder; the Downloads window shows its progress.
    static func save(_ url: URL, filename: String, owner: UUID?) {
        guard canAccess(url, owner: owner) else { return }
        DownloadCenter.shared.save(url, filename: filename)
    }

    static func saveAs(_ url: URL, filename: String, owner: UUID?, window: NSWindow? = nil) {
        guard canAccess(url, owner: owner) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (filename as NSString).lastPathComponent
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let target = panel.url, canAccess(url, owner: owner) else { return }
            DownloadCenter.shared.save(url, to: target)
        }
        if let parent = window ?? NSApp.keyWindow {
            panel.beginSheetModal(for: parent, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    static func copy(_ url: URL, owner: UUID?) {
        guard canAccess(url, owner: owner) else { return }
        let pasteboard = NSPasteboard.general
        let revision = pasteboard.changeCount
        Task {
            let bytes = await MediaPipeline.shared.originalData(for: url)
            guard canAccess(url, owner: owner), pasteboard.changeCount == revision else { return }
            guard let bytes else { report("chat.media.copyFailed"); return }
            if let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
               let id = CGImageSourceGetType(source),
               let type = UTType(id as String), [UTType.png, .jpeg, .gif, .tiff].contains(type) {
                let item = NSPasteboardItem()
                guard item.setData(bytes, forType: NSPasteboard.PasteboardType(type.identifier)) else {
                    report("chat.media.copyFailed")
                    return
                }
                pasteboard.clearContents()
                if !pasteboard.writeObjects([item]) { report("chat.media.copyFailed") }
                return
            }
            guard let decoded = await MediaPipeline.shared.decode(bytes, maxPixel: 4096, animated: false) else {
                if canAccess(url, owner: owner) { report("chat.media.copyFailed") }
                return
            }
            guard canAccess(url, owner: owner), pasteboard.changeCount == revision else { return }
            let image = NSImage(cgImage: decoded.first, size: .zero)
            pasteboard.clearContents()
            if !pasteboard.writeObjects([image]) { report("chat.media.copyFailed") }
        }
    }

    private static func report(_ key: String) {
        let alert = NSAlert()
        alert.messageText = LocalizedString.string(key)
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
