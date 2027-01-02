import AppKit
import SwiftUI

/// The settings window, built ahead of time so it opens on the next frame. SwiftUI's own
/// `Settings` scene rebuilds its window every time it opens.
@MainActor
public final class SettingsWindow: NSObject, NSWindowDelegate {
    public static let shared = SettingsWindow()

    /// Whether the window is on screen. A prepared window must not load account data.
    @Observable final class Visibility { var isVisible = false }

    private var content: (() -> AnyView)?
    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private var visibility = Visibility()
    private var refresh: Task<Void, Never>?
    private var warmup: Task<Void, Never>?

    public func configure<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        self.content = { AnyView(content()) }
    }

    /// Builds the window without showing it.
    public func prepare() {
        guard window == nil, let content else { return }
        let host = NSHostingController(rootView: makeRoot(content))
        // The sidebar material runs under the window's buttons. The style has to come before the
        // content: changed later, it leaves the content lying over the buttons.
        let window = PanelWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        window.contentViewController = host
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.identifier = NSUserInterfaceItemIdentifier("PaneCord.settings")
        window.delegate = self
        nameWindow(window)
        self.host = host
        self.window = window
        center(window)
        drawOffScreen(window)
    }

    /// The language is changed in this very window, so its title follows while it is open.
    private func nameWindow(_ window: NSWindow) {
        withObservationTracking {
            _ = LocalizationStore.shared.language
            window.title = LocalizedString.string("sidebar.panel.settings")
        } onChange: { [weak self, weak window] in
            Task { @MainActor in if let self, let window { self.nameWindow(window) } }
        }
    }

    /// Draws the window once, fully transparent and behind everything, so opening it only has
    /// to put a finished picture on screen.
    private func drawOffScreen(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.orderBack(nil)
        window.displayIfNeeded()
        warmup = Task { [weak self, weak window] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, let window, !Task.isCancelled, !visibility.isVisible else { return }
            window.orderOut(nil)
        }
    }

    /// Returns false when there is nothing to show yet.
    @discardableResult public func show() -> Bool {
        if refresh != nil, let content {
            // Reopened before the fresh content was in place.
            refresh?.cancel()
            refresh = nil
            rebuild(content)
        }
        prepare()
        guard let window else { return false }
        warmup?.cancel()
        if !visibility.isVisible, !window.isMiniaturized { center(window) }
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.isExcludedFromWindowsMenu = false
        // On screen first; the focus change redraws both windows and can follow a frame later.
        // A plain `orderFront` can leave it behind the main window while the app is inactive.
        window.orderFrontRegardless()
        CATransaction.flush()
        window.makeKey()
        if window.isMiniaturized { window.deminiaturize(nil) }
        visibility.isVisible = true
        return true
    }

    /// Invisible first. Handing focus back redraws the main window, and clearing the content
    /// takes several frames; neither may hold up the closing frame.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.alphaValue = 0
        CATransaction.flush()
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        visibility.isVisible = false
        // Fresh content for the next time. This also tears the open pane down, which stops a
        // running camera preview or microphone test.
        if let content { host?.rootView = AnyView(EmptyView()); scheduleRefresh(content) }
    }

    private func scheduleRefresh(_ content: @escaping () -> AnyView) {
        refresh = Task { [weak self] in
            // Let the closing frame and the main window's focus change go first.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            refresh = nil
            rebuild(content)
        }
    }

    private func rebuild(_ content: () -> AnyView) {
        visibility = Visibility()
        host?.rootView = makeRoot(content)
        if let window { drawOffScreen(window) }
    }

    private func makeRoot(_ content: () -> AnyView) -> AnyView {
        AnyView(content().environment(visibility))
    }

    /// Over the window the person is working in, so it follows them between displays.
    private func center(_ window: NSWindow) {
        let anchors = [NSApp.keyWindow, NSApp.mainWindow] + NSApp.orderedWindows
        guard let anchor = anchors.compactMap(\.self).first(where: { $0 !== window && $0.isVisible && $0.canBecomeMain }) else {
            return window.center()
        }
        let size = window.frame.size
        var origin = NSPoint(x: anchor.frame.midX - size.width / 2, y: anchor.frame.midY - size.height / 2)
        if let visible = anchor.screen?.visibleFrame {
            origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
            origin.y = max(visible.minY, min(origin.y, visible.maxY - size.height))
        }
        window.setFrameOrigin(origin)
    }
}

/// Handles ⌘W itself. Through the menu, the closing frame waits for the menu title's highlight.
private final class PanelWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if NavigationChord(event: event) == NavigationChord("w", modifiers: .command),
           attachedSheet == nil, delegate?.windowShouldClose?(self) != false {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
