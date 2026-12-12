import AppKit
import PaneCordCore
import SwiftUI

/// Shown before the first session restore, including launches from a deep link.
public struct SignInNotice: View {
    private let onContinue: () -> Void

    public init(onContinue: @escaping () -> Void) {
        self.onContinue = onContinue
    }

    /// Exercise bundled resources and the same UniFFI parser used by onOpenURL.
    @MainActor public static func bundlePreview() -> Data? {
        guard AppIcon.image() != nil, Twemoji.image(for: "😀") != nil,
              clientIdentity().profileVersion > 0,
              LocalizedString.string("login.accountRisk") != "login.accountRisk" else { return nil }
        for prefix in ["panecord://", "discord://-/"] {
            guard let url = URL(string: prefix + "channels/1/2/3"),
                  DeepLink.parse(url) == .channel(guild: 1, channel: 2, message: 3) else { return nil }
        }
        let view = NSHostingView(rootView: SignInNotice(onContinue: {}).frame(width: 640, height: 640))
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    public var body: some View {
        VStack(spacing: 20) {
            if let icon = AppIcon.image() {
                Image(nsImage: icon)
                    .resizable().frame(width: 92, height: 92)
                    .accessibilityHidden(true)
            }
            Text("PaneCord")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text(LocalizedString.string("login.accountRisk"))
                .font(.title3)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedString.string("login.sessionStorage"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(LocalizedString.string("menubar.quit")) { NSApp.terminate(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("login.continueToSignIn"), action: onContinue)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 430)
        .padding(40)
        .frame(minWidth: 580, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
