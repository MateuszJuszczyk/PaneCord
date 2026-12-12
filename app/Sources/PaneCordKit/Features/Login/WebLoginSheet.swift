// The hosted credential observer is excluded from distribution builds.
#if DEBUG
import PaneCordCore
import SwiftUI
import WebKit

/// The hosted-login page and what it may do. Pure so the script and the policy are tested
/// without a web view.
enum WebLoginPage {
    static let url = URL(string: "https://discord.com/login")!
    static let handler = "panecordLogin"

    /// Discord's own hosts. Anything else a login page links to opens in the default browser.
    static func isDiscordHost(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host == "discord.com" || host.hasSuffix(".discord.com")
    }

    /// Frames of the login page: Discord itself and the hCaptcha challenge it embeds.
    static func allowsSubframe(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.scheme == "about" { return url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc" }
        return isDiscordHost(url) || CaptchaPage.allowsSubframe(url)
    }

    /// Hands over the `Authorization` header Discord's own page sends to its API after a
    /// successful login, once. Runs in the top Discord frame only, and reports nothing else.
    static let observer = """
    (() => {
      if (window !== window.top || location.origin !== "https://discord.com") return;
      let delivered = false;
      const opened = Date.now();
      const allowed = value => {
        try {
          const url = new URL(value, location.href);
          return url.origin === "https://discord.com" && /^\\/api\\/v\\d+\\//.test(url.pathname);
        } catch { return false; }
      };
      const deliver = value => {
        if (delivered || Date.now() - opened > 600000 || typeof value !== "string"
            || value.length < 16 || value.length > 2048 || /\\s/.test(value)) return;
        delivered = true;
        window.webkit.messageHandlers.\(handler).postMessage(value);
      };
      const destinations = new WeakMap();
      const open = XMLHttpRequest.prototype.open;
      const setHeader = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.open = function(method, url, ...rest) {
        destinations.set(this, allowed(url));
        return open.call(this, method, url, ...rest);
      };
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
        if (destinations.get(this) && String(name).toLowerCase() === "authorization") deliver(value);
        return setHeader.call(this, name, value);
      };
      const originalFetch = window.fetch;
      window.fetch = function(input, init) {
        if (allowed(input instanceof Request ? input.url : input)) {
          const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
          deliver(headers.get("authorization"));
        }
        return originalFetch.apply(this, arguments);
      };
    })();
    """
}

/// Discord's login page in a web view with a non-persistent data store. The token it sends to
/// the API after a login is captured once; everything the page stored is thrown away with
/// the view.
private struct WebLoginView: NSViewRepresentable {
    let onToken: (String) -> Void
    let onLoaded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken, onLoaded: onLoaded) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetworkProxy.currentConfigurations
        configuration.websiteDataStore = store
        let script = WKUserScript(source: WebLoginPage.observer, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        configuration.userContentController.addUserScript(script)
        configuration.userContentController.add(context.coordinator, name: WebLoginPage.handler)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: WebLoginPage.url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onToken = onToken
        context.coordinator.onLoaded = onLoaded
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        let controller = view.configuration.userContentController
        controller.removeScriptMessageHandler(forName: WebLoginPage.handler)
        controller.removeAllUserScripts()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        let store = view.configuration.websiteDataStore
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onToken: (String) -> Void
        var onLoaded: () -> Void
        init(onToken: @escaping (String) -> Void, onLoaded: @escaping () -> Void) {
            self.onToken = onToken; self.onLoaded = onLoaded
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, WebLoginPage.isDiscordHost(message.frameInfo.request.url),
                  let token = message.body as? String, WebLoginToken.isPlausible(token) else { return }
            onToken(token)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if action.targetFrame?.isMainFrame ?? true {
                if WebLoginPage.isDiscordHost(url) || url?.absoluteString == "about:blank" { return .allow }
                // A link out of the login page (terms, help) belongs in the user's browser.
                if let url, url.scheme == "https", action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
                return .cancel
            }
            return WebLoginPage.allowsSubframe(url) ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onLoaded() }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    }
}

/// The hosted login sheet. The page area keeps its final size while it loads.
struct WebLoginSheet: View {
    let onToken: (String) -> Void
    let onCancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("webLogin.title")).font(.headline)
            Text(LocalizedString.string("webLogin.detail"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(LocalizedString.string("webLogin.riskWarning"))
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            ZStack {
                WebLoginView(onToken: onToken, onLoaded: { loaded = true })
                    .opacity(loaded ? 1 : 0)
                if !loaded {
                    ProgressView().controlSize(.large)
                        .accessibilityLabel(LocalizedString.string("webLogin.loading"))
                        .transition(.opacity)
                }
            }
            .frame(width: 520, height: 600)
            .clipShape(.rect(cornerRadius: 10))
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
            .animation(reduceMotion ? nil : .paneStandard, value: loaded)
            HStack {
                Text(LocalizedString.string("webLogin.privacy"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(LocalizedString.string("common.cancel"), action: onCancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

extension AppSession {
    // SwiftUI can write back a dismissal after another sheet has opened.
    func webLoginBinding(for generation: UUID) -> Binding<Bool> {
        Binding(
            get: { self.webLoginPresented && self.navigationAttempt == generation },
            set: { if !$0 && self.navigationAttempt == generation { self.dismissWebLogin() } }
        )
    }
}

extension View {
    /// Presents Discord's hosted login for `session` while it asks for it.
    public func webLoginSheet(_ session: AppSession) -> some View {
        let generation = session.navigationAttempt
        return sheet(isPresented: session.webLoginBinding(for: generation)) {
            WebLoginSheet(onToken: { session.completeWebLogin(token: $0, generation: generation) }, onCancel: {
                if session.navigationAttempt == generation { session.dismissWebLogin() }
            })
            .id(generation)
        }
    }
}
#endif
