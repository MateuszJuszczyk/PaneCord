import AppKit
import SwiftUI

/// The sign-in surface inherits the app's neutral system appearance.
public struct LoginView: View {
    let qrCode: NSImage?
    let status: String
    let error: String?
    let isBusy: Bool
    let onRetry: () -> Void
    let onUsePassword: () -> Void
    @State private var hasShownQr = false
    public init(qrCode: NSImage?, status: String, error: String?, isBusy: Bool, onRetry: @escaping () -> Void, onUsePassword: @escaping () -> Void) {
        self.qrCode = qrCode; self.status = status; self.error = error; self.isBusy = isBusy
        self.onRetry = onRetry; self.onUsePassword = onUsePassword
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
                RoundedRectangle(cornerRadius: 16).fill(.white)
                if let qrCode {
                    Image(nsImage: qrCode).interpolation(.none).resizable()
                        .scaledToFit().padding(18).accessibilityHidden(true)
                } else if isBusy {
                    ProgressView().controlSize(.large).tint(.black)
                        .accessibilityLabel(LocalizedString.string("login.preparingQR"))
                } else {
                    Image(systemName: "qrcode").font(.system(size: 80)).foregroundStyle(.gray)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 240, height: 240)
            .padding(.bottom, 20)
            Text(status).font(.headline).multilineTextAlignment(.center)
                .accessibilityAddTraits(.updatesFrequently)
                .padding(.bottom, 12)
            Text(LocalizedString.string("login.instructions"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).foregroundStyle(.primary).font(.callout)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                    .frame(maxWidth: 380).padding(.top, 16)
            }
            Button(LocalizedString.string("login.retry"), systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(.glass).controlSize(.large)
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(isBusy && qrCode == nil && error == nil && !hasShownQr)
                .padding(.top, 24)
            Button(LocalizedString.string("signIn.usePassword"), action: onUsePassword)
                .buttonStyle(.link)
                .padding(.top, 14)
            Text(LocalizedString.string("login.keychainNote"))
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 18)
        }
        .onChange(of: qrCode) { if qrCode != nil { hasShownQr = true } }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 580, minHeight: 680)
    }
}
