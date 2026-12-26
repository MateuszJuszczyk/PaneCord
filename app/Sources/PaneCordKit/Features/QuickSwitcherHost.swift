import AppKit
import SwiftUI

/// Presents the quick switcher inside the window. A SwiftUI sheet builds a second window and
/// blocks the main thread for its slide, which is several frames too late for ⌘K.
struct QuickSwitcherHost: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationShortcuts.self) private var shortcuts: NavigationShortcuts?
    /// Lives as long as the window, so the list is there on the first frame.
    @State private var index = QuickSwitcherIndex()
    @State private var focus = FocusReturn()
    /// The closed panel joins the window once its list is ready, after launch has settled.
    @State private var isWarm = false

    var body: some View {
        let isPresented = model.isQuickSwitcherPresented
        ZStack {
            WindowKeyHandler { event in
                if event.keyCode == 53, model.isQuickSwitcherPresented,
                   (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                    close()
                    return true
                }
                guard event.modifierFlags.contains(.command), let chord = NavigationChord(event: event) else { return false }
                if chord == (shortcuts?[.quickSwitcher] ?? NavigationCommand.quickSwitcher.defaultChord) {
                    model.isQuickSwitcherPresented.toggle()
                    return true
                }
                if chord == NavigationChord(",", modifiers: .command) {
                    return SettingsWindow.shared.show()
                }
                return false
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            if isPresented || isWarm {
                Group {
                    Color.black.opacity(0.5)
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .accessibilityHidden(true)
                        .ignoresSafeArea()
                    QuickSwitcher(index: index, isPresented: isPresented, onClose: close)
                        .background(.background.opacity(0.35))
                        .clipShape(.rect(cornerRadius: 20))
                        .glassEffect(.regular, in: .rect(cornerRadius: 20))
                        .hairline(cornerRadius: 20)
                        .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
                        .accessibilityAddTraits(isPresented ? .isModal : [])
                }
                .opacity(isPresented ? 1 : 0)
                .allowsHitTesting(isPresented)
                .accessibilityHidden(!isPresented)
            }
        }
        .onChange(of: isPresented) { _, presented in
            if presented { focus.remember() } else { focus.restore() }
        }
        .task(id: model.isBootstrapping) {
            // A local projection read; warmed once the window has settled.
            guard !model.isBootstrapping else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            defer { isWarm = true }
            guard !model.isQuickSwitcherPresented else { return }
            await index.build(service: model.service, guilds: model.allGuilds, cached: model.channelsByGuild,
                              privateChannels: model.privateChannels)
        }
    }

    private func close() { model.isQuickSwitcherPresented = false }
}

/// Gives keyboard focus back to whatever had it (usually the composer) when an overlay closes.
@MainActor private final class FocusReturn {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?

    func remember() {
        window = NSApp.keyWindow
        responder = window?.firstResponder
    }

    func restore() {
        defer { window = nil; responder = nil }
        guard let window, let view = responder as? NSView, view.window === window else { return }
        window.makeFirstResponder(view)
    }
}

/// Handles key equivalents for its own window before the main menu does. Going through the
/// menu costs two forced redraws for the menu title's highlight.
struct WindowKeyHandler: NSViewRepresentable {
    var handle: @MainActor (NSEvent) -> Bool

    func makeNSView(context: Context) -> HandlerView { HandlerView() }
    func updateNSView(_ view: HandlerView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: HandlerView, coordinator: ()) { view.stop() }

    @MainActor final class HandlerView: NSView {
        var handle: (@MainActor (NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, window.isKeyWindow, window.attachedSheet == nil else { return false }
                    // A held key must not flicker the panel.
                    return !event.isARepeat && self.handle?(event) == true
                }
                return handled ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
