import AVFoundation
import AVKit
import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

// MARK: - Layer-backed image

/// A view that plays once when it is seen, and goes on moving while the pointer is over it.
@MainActor private protocol PointerWatching: NSView {}
extension PointerWatching {
    /// Whether at least half of the view, or of what there is room for, can be seen in the list it
    /// is in. A list prepares rows before they are scrolled to, and a GIF must not play its only
    /// round there.
    fileprivate var isInSight: Bool {
        guard window != nil, !bounds.isEmpty else { return false }
        let room = enclosingScrollView?.contentView.bounds.height ?? .infinity
        return visibleRect.height >= min(bounds.height, room) / 2
    }

    /// Calls `action` whenever the list around the view scrolls or its rows move.
    fileprivate func observeScrolling(_ action: @escaping @MainActor () -> Void) -> [NSObjectProtocol] {
        guard let clip = enclosingScrollView?.contentView else { return [] }
        clip.postsBoundsChangedNotifications = true
        var changes: [(Notification.Name, NSView)] = [(NSView.boundsDidChangeNotification, clip)]
        if let document = clip.documentView {
            document.postsFrameChangedNotifications = true
            changes.append((NSView.frameDidChangeNotification, document))
        }
        return changes.map { name, view in
            NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { _ in
                MainActor.assumeIsolated { action() }
            }
        }
    }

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
/// message plays once when it is scrolled to, and again while the pointer is over it. Images that arrive
/// asynchronously cross-fade in; images already cached appear immediately.
final class MediaLayerNSView: NSView, PointerWatching {
    private(set) var image: DecodedImage?
    /// The frames of the image when they are drawn as it plays.
    private var stream: AnimationStream?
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
        stream = new?.stream?.copy()
        if fade, new != nil, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.15
            layer.add(transition, forKey: "fade")
        }
        layer.contents = new?.contents[0]
        if let new, !isPlayedByFrames, new.frames.count > 1, new.duration > 0 {
            let animation = CAKeyframeAnimation(keyPath: "contents")
            animation.values = new.contents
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
        observers += observeScrolling { [weak self] in
            if let self, !hasPlayed, playback == nil { updateFrames() }
        }
        guard playsOnce else { return }
        // Another app in front gets the pointer without this view hearing of it.
        observe(NSWindow.didResignKeyNotification) { $0.isHovered = false }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The view gets its size after its place in the list, which is final once this pass is over.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !hasPlayed, isPlayedByFrames, window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.updateFrames() }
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
            if window == nil || !hasPlayed { playback?.cancel(); playback = nil; stream?.rest() }
            return
        }
        guard playback == nil, isHovered || isInSight else { return }
        let delays = image.stream?.delays ?? image.delays, stream = stream
        playback = Task { [weak self] in
            let clock = ContinuousClock()
            var due = clock.now
            while !Task.isCancelled {
                guard let index = self?.frameIndex else { return }
                let next = (index + 1) % delays.count
                due += .seconds(delays[index])
                // Every round ends on the first frame, which is there already.
                let frame = if let stream, next > 0 { await stream.frame(next) } else { image.frames[next] }
                if next == 0 { stream?.rest() }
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
                // One that never ends goes on when it is scrolled back to.
                if !playsOnce, visibleRect.isEmpty { playback = nil; stream?.rest(); return }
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
    /// Stands in until the image is there.
    var still: NSImage? = nil
    /// An animation plays once, and then while the pointer is over it.
    var playsOnce = false
    @State private var loaded: DecodedImage?
    @State private var loadedKey: String?
    /// What the cache had when the view appeared, as the cache may be emptied while the view is on
    /// screen. Changing it does not draw the view again.
    private final class Held { var image: DecodedImage?; var key: String? }
    @State private var held = Held()

    var body: some View {
        let key = request?.key
        let image = cached ?? request.flatMap { MediaPipeline.shared.cached($0) } ?? (loadedKey == key ? loaded : nil) ?? (held.key == key ? held.image : nil)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(placeholder)
            if image == nil, let still { Image(nsImage: still).resizable() }
            MediaLayer(image: image, fill: fill, cornerRadius: cornerRadius, playsOnce: playsOnce)
        }
        .onDisappear { loaded = nil; loadedKey = nil; held.image = nil; held.key = nil }
        .task(id: key) {
            loaded = nil
            loadedKey = nil
            held.image = nil
            held.key = nil
            guard let request else { return }
            if let hit = MediaPipeline.shared.cached(request) {
                held.image = hit
                held.key = request.key
                // Another view loaded it after this one was drawn without it.
                if image == nil { loaded = hit; loadedKey = request.key }
                return
            }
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
            .handPointer()
            .help(LocalizedString.string("chat.media.revealSpoiler"))
            .accessibilityLabel(LocalizedString.string("chat.media.revealSpoiler"))
        }
    }
}

/// The same branch used by the view is testable without mounting SwiftUI or media.
enum SpoilerPresentation {
    static func attachmentSummary(_ attachments: [Attachment]) -> String {
        attachments.map { $0.isSpoiler ? LocalizedString.string("chat.media.spoilerAttachment") : $0.filename }.joined(separator: ", ")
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

extension AVPlayerItem {
    /// A video the pipeline put on disk. The name of its file has no extension, and AVFoundation
    /// opens no such file, whatever is in it, unless it is told the kind. Told that it is an MP4, it
    /// looks inside and opens a QuickTime movie as well.
    convenience init(leased file: URL) {
        self.init(asset: AVURLAsset(url: file, options: [
            AVURLAssetOverrideMIMETypeKey: "video/mp4",
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ]))
    }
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
    private var observers: [NSObjectProtocol] = []
    /// Whether the first round waits until the video is scrolled to. Set before the source.
    var waitsForSight = false
    /// The first round was started, so scrolling back does not start another.
    private var hasStarted = false
    var isPlaying: Bool { player != nil }
    var hasFile: Bool { file != nil }
    var onFailure: (() -> Void)?
    /// A round ended and the pointer is not over the video.
    var onFinish: (() -> Void)?
    private lazy var ownership = playerOwnership { [weak self] in
        self?.removePlayer()
        self?.file = nil
        self?.isLoading = false
    }
    private var isLoading = false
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
        hasStarted = false
        updateSight()
    }

    /// Loads the video when it is seen for the first time. Once it is scrolled away again it gives
    /// its file back: only a few can be kept at the same time, and without one a GIF stays still.
    private func updateSight() {
        if !hasStarted {
            if !waitsForSight || isInSight { load() }
        } else if waitsForSight, player == nil, file != nil, visibleRect.isEmpty {
            ownership.stop()
        }
    }

    private func load() {
        guard let source else { return }
        hasStarted = true
        let owner = source.scheme == MediaPipeline.mockScheme ? nil : MediaPipeline.shared.sessionID
        ownership.load(source, owner: owner) { [weak self] url in
            guard let self else { return }
            isLoading = false
            guard let url else { onFailure?(); return }
            // Scrolled past before it was there: it still has its first round to play.
            if waitsForSight, !isInSight, !isHovered { ownership.stop(); hasStarted = false; return }
            file = url
            play()
        }
        isLoading = true
    }

    private func play() {
        guard player == nil, let source else { return }
        guard let file else {
            if !isLoading { load() }
            return
        }
        let player = AVQueuePlayer(); player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(leased: file))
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
                updateSight()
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
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { isHovered = false; ownership.stop(); return }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isHovered = false }
        })
        if waitsForSight { observers += observeScrolling { [weak self] in self?.updateSight() } }
        if file != nil {
            player?.play()
        } else if !isLoading {
            // Its source can be set before it is in a window, and then the video is on its way already.
            hasStarted = false
            updateSight()
        }
    }

    /// The view gets its size after its place in the list, which is final once this pass is over.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard waitsForSight, !hasStarted, window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.updateSight() }
    }
}

struct LoopingVideo: NSViewRepresentable {
    var url: URL?
    var cornerRadius: CGFloat = 0
    var waitsForSight = false
    var onFailure: () -> Void = {}
    var onFinish: () -> Void = {}
    func makeNSView(context: Context) -> PlayerLayerNSView { PlayerLayerNSView(frame: .zero) }
    func updateNSView(_ view: PlayerLayerNSView, context: Context) {
        view.onFailure = onFailure; view.onFinish = onFinish; view.waitsForSight = waitsForSight
        view.configure(source: url, cornerRadius: cornerRadius)
    }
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
            let item = AVPlayerItem(leased: local)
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
                if playing, status == false {
                    PlaybackFailure(video: video) { status = nil }
                } else if playing, let video {
                    InlinePlayer(url: video) { result in status = result }
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    if status == nil { ProgressView().controlSize(.small) }
                } else if openExternally != nil || canPlay {
                    Button {
                        if let openExternally { ExternalURLRouter.shared.open(openExternally) }
                        else { status = nil; playing = true }
                    } label: { PlayBadge() }
                    .buttonStyle(.plain)
                    .handPointer()
                    .accessibilityLabel(LocalizedString.string(openExternally != nil ? "chat.media.openVideo" : "chat.media.playVideo"))
                }
                else { Text(LocalizedString.string("chat.media.inlineUnavailable")).font(.caption.weight(.medium)).padding(8).background(.regularMaterial, in: Capsule()) }
            }
        }
        .onChange(of: video) { _, _ in playing = false; status = nil }
    }
}

/// What a video shows that could not be played. Trying again does not help with a format
/// AVFoundation does not know, like WebM, but a browser plays it.
struct PlaybackFailure: View {
    var video: URL?
    var retry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(spacing: 8) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        button("chat.media.playbackFailed", action: retry)
        if let video, video.scheme == "https" {
            button("chat.media.openInBrowser") { ExternalURLRouter.shared.open(video) }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(LocalizedString.string(title))
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(.regularMaterial, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .handPointer()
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

    /// The image with all the pixels it has, for looking at it closely.
    var detail: MediaRequest? {
        let pixels = min(MediaPipeline.maxImagePixels, Int(max(natural.width, natural.height)))
        guard pixels > request.maxPixel, !request.animated else { return nil }
        let scale = CGFloat(pixels) / max(natural.width, natural.height)
        return MediaRequest(url: MediaPipeline.resized(request.url, width: Int(natural.width * scale), height: Int(natural.height * scale)),
                            maxPixel: pixels, animated: false)
    }
}

/// The images one viewer window steps through: those of the message the opened image came from.
@MainActor @Observable
final class ViewerGallery {
    let items: [ViewerItem]
    private(set) var index: Int
    /// Which way the last step went.
    private(set) var direction = 1
    /// Zooms the image on screen.
    @ObservationIgnored weak var zoom: ZoomView?
    var isZoomed = false

    init(_ items: [ViewerItem], index: Int = 0) {
        self.items = items
        self.index = items.indices.contains(index) ? index : 0
    }

    var current: ViewerItem? { items.indices.contains(index) ? items[index] : nil }
    var hasSeveral: Bool { items.count > 1 }

    /// Moves to the next or previous image, going round at either end.
    func step(_ offset: Int) {
        guard hasSeveral else { return }
        direction = offset < 0 ? -1 : 1
        isZoomed = false
        index = ((index + offset) % items.count + items.count) % items.count
    }
}

/// Steps through the gallery with the arrow keys and closes with Escape, wherever the focus is in
/// the window. SwiftUI hears of Escape only while one of its views has the focus.
final class ViewerWindow: NSWindow {
    var gallery: ViewerGallery?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty, event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        guard modifiers.isEmpty, let gallery, gallery.hasSeveral else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: gallery.step(-1)
        case .rightArrow: gallery.step(1)
        default: super.keyDown(with: event)
        }
    }

    /// Escape leaves a zoomed image first.
    override func cancelOperation(_ sender: Any?) {
        if gallery?.isZoomed == true { gallery?.zoom?.reset() } else { close() }
    }

    /// Command with plus, minus and zero, as in Preview.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]) == .command, let zoom = gallery?.zoom {
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom.step(1); return true
            case "-": zoom.step(-1); return true
            case "0": zoom.reset(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Shows an image fitted into the view and zooms into it: by pinching, with the wheel of a mouse,
/// with a click, or from the keyboard. A zoomed image is moved by scrolling or dragging.
final class ZoomView: NSScrollView {
    static let most: CGFloat = 8
    static let click: CGFloat = 2.5
    let layerView = MediaLayerNSView(frame: .zero)
    /// Whether the image is larger than fitted, whenever that changes.
    var onZoom: (Bool) -> Void = { _ in }
    private(set) var isZoomed = false
    private var press: NSPoint?
    private var isDragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        automaticallyAdjustsContentInsets = false
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = Self.most
        layerView.configure(fill: false, cornerRadius: 0)
        documentView = layerView
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(zoomed), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    /// The image fills the view at the lowest zoom, whatever the size of the window.
    override func layout() {
        super.layout()
        guard layerView.frame.size != bounds.size else { return }
        magnification = 1
        layerView.frame = CGRect(origin: .zero, size: bounds.size)
        zoomed()
    }

    @objc private func zoomed() {
        let now = magnification > 1.01
        guard now != isZoomed else { return }
        isZoomed = now
        window?.invalidateCursorRects(for: self)
        onZoom(now)
    }

    func zoom(to scale: CGFloat, at point: NSPoint, animated: Bool = true) {
        let scale = min(maxMagnification, max(minMagnification, scale))
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animator().setMagnification(scale, centeredAt: point)
        } else {
            setMagnification(scale, centeredAt: point)
        }
    }

    private var middle: NSPoint { NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY) }
    func step(_ direction: Int) { zoom(to: magnification * (direction > 0 ? 1.5 : 1 / 1.5), at: middle) }
    func reset() { zoom(to: 1, at: middle) }
    /// In at a point of the image, or out again.
    func toggle(at point: NSPoint, animated: Bool = true) { zoom(to: isZoomed ? 1 : Self.click, at: point, animated: animated) }

    /// A trackpad moves the image. The wheel of a mouse has no pinch beside it, so it zooms.
    override func scrollWheel(with event: NSEvent) {
        guard !event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }
        guard event.scrollingDeltaY != 0 else { return }
        zoom(to: magnification * (event.scrollingDeltaY > 0 ? 1.2 : 1 / 1.2), at: layerView.convert(event.locationInWindow, from: nil), animated: false)
    }

    override func mouseDown(with event: NSEvent) { press = event.locationInWindow; isDragging = false }
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        if !isDragging, hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) < 3 { return }
        isDragging = true
        guard isZoomed else { return }
        NSCursor.closedHand.set()
        move(by: CGSize(width: event.deltaX, height: event.deltaY))
    }
    override func mouseUp(with event: NSEvent) {
        defer { press = nil; isDragging = false; window?.invalidateCursorRects(for: self) }
        if press != nil, !isDragging { toggle(at: layerView.convert(event.locationInWindow, from: nil)) }
    }

    /// Moves the image with the pointer, by points of the screen with y going down.
    func move(by delta: CGSize) {
        var origin = contentView.bounds.origin
        origin.x -= delta.width / magnification
        origin.y += (contentView.isFlipped ? -1 : 1) * delta.height / magnification
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: isZoomed ? .zoomOut : .zoomIn) }
}

private struct ZoomableLayer: NSViewRepresentable {
    var image: DecodedImage?
    var gallery: ViewerGallery

    func makeNSView(context: Context) -> ZoomView {
        let view = ZoomView(frame: .zero)
        view.onZoom = { [weak gallery, weak view] zoomed in if gallery?.zoom === view { gallery?.isZoomed = zoomed } }
        gallery.zoom = view
        return view
    }
    func updateNSView(_ view: ZoomView, context: Context) { view.layerView.set(image, fade: view.layerView.image == nil) }
    static func dismantleNSView(_ view: ZoomView, coordinator: ()) { view.layerView.set(nil, fade: false) }
}

/// The image of the viewer. Its other pixels are fetched only once someone zooms in, and let go
/// with the image.
private struct ViewerImage: View {
    var item: ViewerItem
    var gallery: ViewerGallery
    @State private var loaded: DecodedImage?
    @State private var detail: DecodedImage?

    var body: some View {
        ZoomableLayer(image: detail ?? loaded ?? MediaPipeline.shared.cached(item.request), gallery: gallery)
            .task { loaded = await MediaPipeline.shared.image(item.request) }
            .task(id: gallery.isZoomed) {
                guard gallery.isZoomed, detail == nil, let request = item.detail else { return }
                let image = await MediaPipeline.shared.image(request)
                if !Task.isCancelled { detail = image }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let item = gallery.current
        ZStack {
            if let item {
                ViewerImage(item: item, gallery: gallery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement()
                .accessibilityLabel(item.title)
                .id(gallery.index)
                // The next image comes in from the side it was asked for.
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: reduceMotion ? 0 : CGFloat(gallery.direction) * 36)),
                                        removal: .opacity))
            }
        }
            .animation(.paneQuick, value: gallery.index)
            .padding([.horizontal, .bottom], MediaViewer.margin)
            // A zoomed image is dragged up to its edges, so the arrows make room.
            .overlay { if gallery.hasSeveral, !gallery.isZoomed { ViewerArrows(gallery: gallery) } }
            .overlay(alignment: .bottom) {
                if gallery.hasSeveral {
                    Text(verbatim: "\(gallery.index + 1) / \(gallery.items.count)")
                        .font(.callout.weight(.medium)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, MediaViewer.margin + 10)
                        .allowsHitTesting(false)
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
}

/// The strips along the left and right side of the viewer that step through the images.
enum ViewerEdge {
    /// Wide enough to hit without aiming, and never more than half of a narrow window.
    static func width(in total: CGFloat) -> CGFloat { min(max(total * 0.22, 84), 220, total / 2) }
}

/// The arrows of the viewer. They stay off the image until the pointer comes near their side, and
/// go again while it rests, but never from under it. The strip they stand in takes a click either
/// way. Both show for a moment at first, and one that is stepped with from the keyboard answers.
private struct ViewerArrows: View {
    var gallery: ViewerGallery
    @State private var shown: Set<Int> = [-1, 1]
    @State private var hovered: Int?
    @State private var rest: Task<Void, Never>?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            // Between the strips the pointer belongs to the image.
            HStack(spacing: 0) {
                edge(-1, "chevron.left", "chat.media.previousImage").frame(width: ViewerEdge.width(in: total))
                Spacer(minLength: 0)
                edge(1, "chevron.right", "chat.media.nextImage").frame(width: ViewerEdge.width(in: total))
            }
        }
        .onAppear { reveal([-1, 1]) }
        .onDisappear { rest?.cancel() }
        .onChange(of: gallery.index) { reveal([gallery.direction]) }
    }

    private func reveal(_ sides: Set<Int>) {
        if shown != sides { shown = sides }
        rest?.cancel()
        guard !sides.isEmpty else { return }
        rest = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled, hovered == nil { shown = [] }
        }
    }

    private func edge(_ side: Int, _ symbol: String, _ label: String) -> some View {
        Button { gallery.step(side) } label: { Image(systemName: symbol) }
            .buttonStyle(ViewerArrowStyle(side: side, isShown: voiceOver || shown.contains(side), isHovered: hovered == side) { inside in
                if inside { hovered = side } else if hovered == side { hovered = nil }
            })
            .onContinuousHover { phase in
                if case .active = phase { reveal([side]) } else if shown == [side] { reveal([]) }
            }
            .help(LocalizedString.string(label))
            .accessibilityLabel(LocalizedString.string(label))
    }
}

private struct ViewerArrowStyle: ButtonStyle {
    var side: Int
    var isShown: Bool
    var isHovered: Bool
    var onHover: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let away = reduceMotion ? 0 : CGFloat(side)
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white.opacity(isHovered ? 1 : 0.85))
            .frame(width: 44, height: 44)
            .background(.black.opacity(isHovered ? 0.72 : 0.5), in: Circle())
            .overlay { Circle().strokeBorder(.white.opacity(isHovered ? 0.35 : 0.14), lineWidth: 1) }
            .contentShape(Circle())
            .onHover(perform: onHover)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.94 : isHovered ? 1.14 : 1)
            // Slides in from its side, and leans that way while it is pressed.
            .offset(x: configuration.isPressed ? away * 5 : isShown ? 0 : away * 14)
            .opacity(isShown ? 1 : 0)
            .padding(.horizontal, MediaViewer.margin + 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side < 0 ? .leading : .trailing)
            .contentShape(Rectangle())
            .animation(.paneQuick, value: configuration.isPressed)
            .animation(.paneQuick, value: isHovered)
            .animation(.paneStandard, value: isShown)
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
