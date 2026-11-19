import PaneCordCore
import SwiftUI

/// The email-and-password form, and the second-factor step that follows it. Both steps share
/// one surface so the code field replaces the password field instead of opening a second sheet.
public struct PasswordSignInView: View {
    let prompt: MfaPrompt?
    let status: String
    let error: String?
    let isBusy: Bool
    let smsRequested: Bool
    let onSubmit: (SignInForm) -> Void
    let onSubmitCode: (SignInForm) -> Void
    let onRequestSms: () -> Void
    let onUseQr: () -> Void
    @State private var form = SignInForm()
    @FocusState private var focus: Field?

    private enum Field: Hashable { case login, password, code }

    public init(
        prompt: MfaPrompt?,
        status: String,
        error: String?,
        isBusy: Bool,
        smsRequested: Bool,
        onSubmit: @escaping (SignInForm) -> Void,
        onSubmitCode: @escaping (SignInForm) -> Void,
        onRequestSms: @escaping () -> Void,
        onUseQr: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.status = status
        self.error = error
        self.isBusy = isBusy
        self.smsRequested = smsRequested
        self.onSubmit = onSubmit
        self.onSubmitCode = onSubmitCode
        self.onRequestSms = onRequestSms
        self.onUseQr = onUseQr
    }

    public var body: some View {
        VStack(spacing: 0) {
            Text("PaneCord")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .padding(.bottom, 10)
            Text(LocalizedString.string(prompt == nil ? "signIn.subtitle" : "signIn.codeSubtitle"))
                .font(.title3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 28)
            if let prompt {
                codeStep(prompt)
            } else {
                passwordStep
            }
            Text(status).font(.headline).multilineTextAlignment(.center)
                .accessibilityAddTraits(.updatesFrequently)
                .padding(.top, 20)
            if let error {
                Text(error).foregroundStyle(.primary).font(.callout)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                    .frame(maxWidth: 380).padding(.top, 12)
            }
            Button(LocalizedString.string("signIn.useQr"), action: onUseQr)
                .buttonStyle(.link)
                .padding(.top, 22)
            Text(LocalizedString.string("login.keychainNote"))
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 14)
        }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 580, minHeight: 680)
        .onAppear { focus = prompt == nil ? .login : .code }
        .onChange(of: prompt) { focus = prompt == nil ? .login : .code }
    }

    private var passwordStep: some View {
        VStack(spacing: 14) {
            TextField(LocalizedString.string("signIn.loginLabel"), text: $form.login)
                .textContentType(.username)
                .focused($focus, equals: .login)
                .onSubmit { submit() }
                .frame(maxWidth: 320)
            SecureField(LocalizedString.string("signIn.passwordLabel"), text: $form.password)
                .textContentType(.password)
                .focused($focus, equals: .password)
                .onSubmit { submit() }
                .frame(maxWidth: 320)
            Button(LocalizedString.string("signIn.submit"), action: submit)
                .buttonStyle(.glass).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.canSubmit || isBusy)
                .padding(.top, 6)
        }
        .textFieldStyle(.roundedBorder)
    }

    private func codeStep(_ prompt: MfaPrompt) -> some View {
        VStack(spacing: 14) {
            let methods = SignInForm.methods(for: prompt)
            if methods.count > 1 {
                Picker(LocalizedString.string("signIn.methodLabel"), selection: $form.method) {
                    ForEach(methods, id: \.self) { method in
                        Text(Self.title(method)).tag(method)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                .onChange(of: form.method) { form.code = "" }
            }
            TextField(Self.codeLabel(form.method), text: $form.code)
                .focused($focus, equals: .code)
                .onSubmit { submitCode() }
                .frame(maxWidth: 320)
                .accessibilityLabel(Self.codeLabel(form.method))
            Button(LocalizedString.string("signIn.codeSubmit"), action: submitCode)
                .buttonStyle(.glass).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.canSubmitCode || isBusy)
            if prompt.sms {
                Button(LocalizedString.string("signIn.sendSms"), action: onRequestSms)
                    .buttonStyle(.link)
                    .disabled(isBusy)
                if smsRequested {
                    Text(LocalizedString.string("signIn.smsSent"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func submit() {
        guard form.canSubmit, !isBusy else { return }
        onSubmit(form)
    }

    private func submitCode() {
        guard form.canSubmitCode, !isBusy else { return }
        onSubmitCode(form)
    }

    static func title(_ method: MfaMethod) -> String {
        switch method {
        case .totp: return LocalizedString.string("signIn.method.totp")
        case .sms: return LocalizedString.string("signIn.method.sms")
        case .backup: return LocalizedString.string("signIn.method.backup")
        }
    }

    static func codeLabel(_ method: MfaMethod) -> String {
        method == .backup
            ? LocalizedString.string("signIn.backupCodeLabel")
            : LocalizedString.string("signIn.codeLabel")
    }
}
