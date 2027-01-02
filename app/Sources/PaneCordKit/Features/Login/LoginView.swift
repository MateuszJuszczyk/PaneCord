import Accessibility
import AppKit
import SwiftUI

/// The sign-in surface inherits the app's neutral system appearance.
public struct LoginView: View {
    let qrCode: NSImage?
    let status: String
    let error: String?
    let isBusy: Bool
    let approvalUsername: String?
    let onRetry: () -> Void
    let onUsePassword: () -> Void
    let onWebLogin: (() -> Void)?
    /// Set while a saved login waits for the person's permission.
    let onUseSavedLogin: (() -> Void)?
    /// The dialog in which macOS asks for it is open.
    let isAwaitingPermission: Bool
    @State private var hasShownQr = false
    public init(qrCode: NSImage?, status: String, error: String?, isBusy: Bool, approvalUsername: String? = nil,
                onRetry: @escaping () -> Void, onUsePassword: @escaping () -> Void, onWebLogin: (() -> Void)? = nil,
                onUseSavedLogin: (() -> Void)? = nil, isAwaitingPermission: Bool = false) {
        self.qrCode = qrCode; self.status = status; self.error = error; self.isBusy = isBusy
        self.approvalUsername = approvalUsername
        self.onRetry = onRetry; self.onUsePassword = onUsePassword; self.onWebLogin = onWebLogin
        self.onUseSavedLogin = onUseSavedLogin; self.isAwaitingPermission = isAwaitingPermission
    }
    private var explainsSavedLogin: Bool {
        onUseSavedLogin != nil && qrCode == nil && approvalUsername == nil && (!isBusy || isAwaitingPermission)
    }
    public var body: some View {
        VStack(spacing: 0) {
            Text("PaneCord")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .padding(.bottom, 10)
            Text(LocalizedString.string("login.subtitle"))
                .font(.title3).foregroundStyle(.secondary)
                .padding(.bottom, 28)
            ZStack {
                if explainsSavedLogin {
                    ZStack {
                        Circle().fill(.quaternary).frame(width: 108, height: 108)
                        if isAwaitingPermission { ProgressView().controlSize(.large) }
                        else { Image(systemName: "key.fill").font(.system(size: 40)) }
                    }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                } else if let approvalUsername {
                    ZStack {
                        Circle().fill(.quaternary).frame(width: 108, height: 108)
                        if let initial = approvalUsername.first {
                            Text(String(initial).uppercased())
                                .font(.system(size: 44, weight: .semibold))
                        } else {
                            Image(systemName: "person.fill").font(.system(size: 40))
                        }
                    }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                } else {
                    RoundedRectangle(cornerRadius: 16).fill(.white)
                    if let qrCode {
                        Image(nsImage: qrCode).interpolation(.none).resizable()
                            .scaledToFit().padding(18).accessibilityHidden(true)
                            .transition(.opacity)
                    } else if isBusy {
                        ProgressView().controlSize(.large).tint(.black)
                            .accessibilityLabel(LocalizedString.string("login.preparingQR"))
                            .transition(.opacity)
                    } else {
                        Image(systemName: "qrcode").font(.system(size: 80)).foregroundStyle(.gray)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
            }
            .frame(width: 240, height: explainsSavedLogin ? 120 : 240)
            .paneMotion(value: explainsSavedLogin ? "saved" : approvalUsername != nil ? "approval" : qrCode != nil ? "qr" : isBusy ? "busy" : "empty", duration: 0.2)
            .padding(.bottom, 20)
            if let error {
                LoginFailureBanner(error: error).transition(.opacity)
            } else if explainsSavedLogin {
                Text(LocalizedString.string("login.saved.title")).font(.headline).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                Text(LocalizedString.string("login.saved.detail"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else {
                Text(status).font(.headline).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.updatesFrequently)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                Text(LocalizedString.string(approvalUsername == nil ? "login.instructions" : "login.approvalInstructions"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if let onUseSavedLogin, approvalUsername == nil {
                Button(LocalizedString.string("login.saved.use"), systemImage: "key.fill", action: onUseSavedLogin)
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(isBusy && qrCode == nil)
                    .padding(.top, 24)
            }
            if explainsSavedLogin {
                Button(LocalizedString.string("signIn.useQr"), action: onRetry)
                    .buttonStyle(.link)
                    .padding(.top, 20)
            } else {
                Button(LocalizedString.string(approvalUsername == nil ? "login.retry" : "login.restartApproval"), systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(.glass).handPointer().controlSize(.large)
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(isBusy && qrCode == nil && approvalUsername == nil && error == nil && !hasShownQr)
                    .padding(.top, onUseSavedLogin == nil ? 24 : 12)
            }
            Button(LocalizedString.string("signIn.usePassword"), action: onUsePassword)
                .buttonStyle(.link)
                .padding(.top, 14)
            if let onWebLogin {
                Button(LocalizedString.string("signIn.useWeb"), action: onWebLogin)
                    .buttonStyle(.link)
                    .padding(.top, 6)
            }
            Text(LocalizedString.string("login.keychainNote"))
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 18)
        }
        .onChange(of: qrCode) { if qrCode != nil { hasShownQr = true } }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .paneMotion(value: error != nil, duration: 0.2)
        .frame(minWidth: 580, minHeight: 680)
    }
}

struct LoginFailureBanner: View {
    let error: String
    @State private var copied = false

    var body: some View {
        let details = SignInFailureMessage.safeText(error)
        let copiedLabel = LocalizedString.string("login.failureDetailsCopied")
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedString.string("session.status.failed"))
                    .font(.callout.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(details)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button(copied ? copiedLabel : LocalizedString.string("login.copyFailureDetails"),
                       systemImage: copied ? "checkmark" : "document.on.document") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    if pasteboard.setString(details, forType: .string) {
                        copied = true
                        AccessibilityNotification.Announcement(copiedLabel).post()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .frame(maxWidth: 380)
        .accessibilityElement(children: .contain)
        .onChange(of: error, initial: true) {
            copied = false
            AccessibilityNotification.Announcement(details).post()
        }
    }
}
