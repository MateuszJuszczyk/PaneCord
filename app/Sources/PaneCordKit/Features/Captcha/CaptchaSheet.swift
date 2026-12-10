import PaneCordCore
import SwiftUI
import WebKit

/// Builds the one local page that hosts hCaptcha, and decides what the page may navigate to.
/// Pure so the page and the policy are tested without a web view.
enum CaptchaPage {
    /// The host the official client solves challenges on. The page is never fetched from it;
    /// the base URL only gives hCaptcha the origin its sitekey is registered for.
    static let baseURL = URL(string: "https://discord.com/channels/@me")!
    static let handler = "captcha"

    /// Whether a main-frame or child-frame load may proceed after the page is up. Only the
    /// provider's own hosts load; a challenge never navigates the page elsewhere.
    static func allowsSubframe(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.scheme == "about" { return url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc" }
        guard url.scheme == "https", url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host == "hcaptcha.com" || host.hasSuffix(".hcaptcha.com")
    }

    /// A JSON string literal that is safe inside a `<script>` element.
    private static func literal(_ value: String?) -> String {
        guard let value, let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text.replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    static func html(for challenge: CaptchaChallenge, dark: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{margin:0;height:100%;background:transparent;display:flex;align-items:center;justify-content:center;font-family:-apple-system,sans-serif}</style>
        <script src="https://js.hcaptcha.com/1/api.js?render=explicit&onload=paneCordReady" async defer></script>
        </head><body><div id="c"></div><script>
        const post = (event, value) => window.webkit.messageHandlers.\(handler).postMessage({event, value});
        function paneCordReady() {
          try {
            const id = hcaptcha.render("c", {
              sitekey: \(literal(challenge.sitekey)),
              theme: \(dark ? "\"dark\"" : "\"light\""),
              callback: token => post("token", token),
              "expired-callback": () => post("expired"),
              "error-callback": error => post("error", String(error)),
            });
            const rq = \(literal(challenge.rqdata));
            if (rq) hcaptcha.setData(id, {rqdata: rq});
            post("ready");
          } catch (e) { post("error", "render"); }
        }
        </script></body></html>
        """
    }

    enum Message: Equatable {
        case ready, expired, failed, token(String)

        /// Reads one script message; anything that is not exactly one of these is dropped.
        static func parse(_ body: Any) -> Message? {
            guard let body = body as? [String: Any], let event = body["event"] as? String else { return nil }
            switch event {
            case "ready": return .ready
            case "expired": return .expired
            case "error": return .failed
            case "token":
                guard let token = body["value"] as? String, CaptchaCenter.isPlausible(token) else { return nil }
                return .token(token)
            default: return nil
            }
        }
    }
}

/// The hCaptcha widget in a web view with a non-persistent data store: nothing it stores
/// survives the sheet.
private struct CaptchaWebView: NSViewRepresentable {
    let challenge: CaptchaChallenge
    let dark: Bool
    let onMessage: (CaptchaPage.Message) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onMessage: onMessage) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetworkProxy.currentConfigurations
        configuration.websiteDataStore = store
        configuration.userContentController.add(context.coordinator, name: CaptchaPage.handler)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.loadHTMLString(CaptchaPage.html(for: challenge, dark: dark), baseURL: CaptchaPage.baseURL)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onMessage = onMessage
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: CaptchaPage.handler)
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onMessage: (CaptchaPage.Message) -> Void
        private var loadedMainFrame = false
        init(onMessage: @escaping (CaptchaPage.Message) -> Void) { self.onMessage = onMessage }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // The widget's callbacks run in the top page; a message from a child frame is not ours.
            guard message.frameInfo.isMainFrame, let parsed = CaptchaPage.Message.parse(message.body) else { return }
            onMessage(parsed)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.targetFrame?.isMainFrame ?? true {
                // The one load of our own page; the main frame never navigates again.
                guard !loadedMainFrame else { return .cancel }
                loadedMainFrame = true
                return .allow
            }
            return CaptchaPage.allowsSubframe(action.request.url) ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    }
}

/// The verification sheet: the widget, a short explanation and a way out. The page area keeps
/// its final size while it loads so the sheet never resizes.
struct CaptchaSheet: View {
    let request: CaptchaCenter.Request
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ready = false
    @State private var problem: String?
    @State private var expiry: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedString.string("captcha.title")).font(.headline)
            Text(LocalizedString.string("captcha.detail"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ZStack {
                CaptchaWebView(challenge: request.challenge, dark: scheme == .dark, onMessage: handle)
                    .opacity(ready ? 1 : 0)
                if !ready, problem == nil {
                    ProgressView().controlSize(.large)
                        .accessibilityLabel(LocalizedString.string("captcha.loading"))
                        .transition(.opacity)
                }
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                        .padding().transition(.opacity)
                }
            }
            .frame(width: 460, height: 560)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ready)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: problem)
            HStack {
                Text(LocalizedString.string("captcha.officialClientNote"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(LocalizedString.string("common.cancel")) { CaptchaCenter.shared.cancel(request.id) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            // One challenge lives for at most five minutes.
            expiry = Task {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { return }
                CaptchaCenter.shared.cancel(request.id)
            }
        }
        .onDisappear { expiry?.cancel() }
    }

    private func handle(_ message: CaptchaPage.Message) {
        switch message {
        case .ready: ready = true
        case .token(let token): CaptchaCenter.shared.complete(request.id, token: token)
        case .expired: problem = LocalizedString.string("captcha.expired"); ready = false
        case .failed: problem = LocalizedString.string("captcha.failed"); ready = false
        }
    }
}

extension View {
    /// Presents the pending Discord verification, if any, as a sheet over this view.
    public func captchaSheet() -> some View { modifier(CaptchaSheetModifier()) }
}

private struct CaptchaSheetModifier: ViewModifier {
    @State private var center = CaptchaCenter.shared
    @State private var presenter = UUID()

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(
                get: { center.request(for: presenter) },
                // Dismissing the sheet any other way than a result cancels the verification.
                set: { if $0 == nil { center.dismissed(by: presenter) } }
            )) { request in
                CaptchaSheet(request: request)
            }
            .onAppear { center.attach(presenter) }
            .onDisappear { center.detach(presenter) }
    }
}
