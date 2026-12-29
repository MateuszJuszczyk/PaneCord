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

    /// Opens `url`. A Discord link the app can follow goes to `inApp` (when given) instead of
    /// leaving for the browser; everything else takes the confirmed external path.
    func open(_ url: URL, labels: [String] = [], inApp: (@MainActor (DeepLink) -> Void)?) {
        if let inApp, let link = DeepLink.parse(url) {
            inApp(link)
            return
        }
        open(url, labels: labels)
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

    func action(labels: [URL: [String]] = [:], inApp: (@MainActor (DeepLink) -> Void)? = nil) -> OpenURLAction {
        OpenURLAction { url in
            self.open(url, labels: labels[url] ?? [], inApp: inApp)
            // Always consume the event, including rejection/cancellation. No system fallback.
            return .handled
        }
    }

    private static func nativeConfirmation(_ destination: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = LocalizedString.string("link.external.title")
        alert.informativeText = LocalizedString.string("link.external.detail", destination)
        alert.addButton(withTitle: LocalizedString.string("common.cancel"))
        alert.addButton(withTitle: LocalizedString.string("link.external.open"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
