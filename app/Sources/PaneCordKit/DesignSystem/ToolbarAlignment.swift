import AppKit
import SwiftUI

/// SwiftUI's split toolbar leaves primary actions beside the title on macOS.
/// Locate our hosting item by view ancestry, never by a visible/localized label.
struct ToolbarAlignment: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.scheduleAlignment() }

    final class Probe: NSView {
        private var scheduled = false
        // Marks only our spacer, so recreated probes can reuse it after relayout.
        private static let spacerTag = 0x50434F52
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(toolbarChanged), name: NSWindow.didResizeNotification, object: window)
            for name in [NSToolbar.didRemoveItemNotification, NSToolbar.willAddItemNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(toolbarChanged), name: name, object: window.toolbar)
            }
            scheduleAlignment()
        }
        @objc private func toolbarChanged(_ notification: Notification) { scheduleAlignment() }
        override func layout() { super.layout(); scheduleAlignment() }
        func scheduleAlignment() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard let toolbar = self.window?.toolbar,
                      let item = toolbar.items.first(where: { item in
                          guard let view = item.view else { return false }
                          return self.isDescendant(of: view)
                      }),
                      let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == item.itemIdentifier }),
                      index > 0 else { return }
                let owned = toolbar.items.indices.filter {
                    toolbar.items[$0].itemIdentifier == .flexibleSpace && toolbar.items[$0].tag == Self.spacerTag
                }
                if owned == [index - 1] { return }
                for position in owned.reversed() { toolbar.removeItem(at: position) }
                guard let target = toolbar.items.firstIndex(where: { $0 === item }), target > 0 else { return }
                // Reuse a native spacer SwiftUI already supplied at this position.
                if toolbar.items[target - 1].itemIdentifier == .flexibleSpace { return }
                toolbar.insertItem(withItemIdentifier: .flexibleSpace, at: target)
                toolbar.items[target].tag = Self.spacerTag
            }
        }
    }
}
