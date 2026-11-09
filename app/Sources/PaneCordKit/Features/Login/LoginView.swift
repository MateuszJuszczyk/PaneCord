import AppKit
import SwiftUI

/// The sign-in surface inherits the app's neutral system appearance.
public struct LoginView: View {
    let qrCode: NSImage?
    let status: String
    let error: String?
    let isBusy: Bool
    let onRetry: () -> Void
    @State private var hasShownQr = false
    public init(qrCode: NSImage?, status: String, error: String?, isBusy: Bool, onRetry: @escaping () -> Void) {
        self.qrCode = qrCode; self.status = status; self.error = error; self.isBusy = isBusy; self.onRetry = onRetry
    }
    public var body: some View {
        VStack(spacing: 0) {
            Text("PaneCord")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .padding(.bottom, 10)
            Text("Zaloguj się przez Discorda")
                .font(.title3).foregroundStyle(.secondary)
                .padding(.bottom, 28)
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.white)
                if let qrCode {
                    Image(nsImage: qrCode).interpolation(.none).resizable()
                        .scaledToFit().padding(18).accessibilityHidden(true)
                } else if isBusy {
                    ProgressView().controlSize(.large).tint(.black)
                        .accessibilityLabel("Przygotowywanie kodu QR")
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
            Text("Otwórz Discorda na telefonie. W ustawieniach wybierz „Zeskanuj kod QR”, a następnie zatwierdź logowanie.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).foregroundStyle(.primary).font(.callout)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                    .frame(maxWidth: 380).padding(.top, 16)
            }
            Button("Spróbuj ponownie", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(.glass).controlSize(.large)
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(isBusy && qrCode == nil && error == nil && !hasShownQr)
                .padding(.top, 24)
            Text("Sesja jest zapisywana w pęku kluczy tego Maca.")
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 18)
        }
        .onChange(of: qrCode) { if qrCode != nil { hasShownQr = true } }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 580, minHeight: 680)
    }
}
