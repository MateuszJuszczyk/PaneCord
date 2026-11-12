import AppKit
import SwiftUI

/// One terminal opener: never calls an inherited environment action (which could recurse).
@MainActor
final class ExternalURLRouter {
    static let shared = ExternalURLRouter()
    private var isConfirming = false
    private let confirm: @MainActor (String) -> Bool
    private let launch: @MainActor (URL) -> Void

    init(confirm: @escaping @MainActor (String) -> Bool = ExternalURLRouter.nativeConfirmation,
         launch: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.confirm = confirm
        self.launch = launch
    }

    func open(_ url: URL, labels: [String] = []) {
        guard !isConfirming else { return }
        switch URLOpenPolicy.decide(url, labels: labels) {
        case .reject: return
        case .open(let target): launch(target)
        case .confirm(let target, let destination):
            isConfirming = true
            defer { isConfirming = false }
            if confirm(destination) { launch(target) }
        }
    }

    func action(labels: [URL: [String]] = [:]) -> OpenURLAction {
        OpenURLAction { url in
            self.open(url, labels: labels[url] ?? [])
            // Always consume the event, including rejection/cancellation. No system fallback.
            return .handled
        }
    }

    private static func nativeConfirmation(_ destination: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Open external link?"
        alert.informativeText = "Destination: \(destination)\nThis link opens another application."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open Link")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
