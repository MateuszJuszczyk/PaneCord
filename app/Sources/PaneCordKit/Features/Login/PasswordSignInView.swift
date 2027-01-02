import AppKit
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
    let problem: SignInProblem?
    let onWebLogin: (() -> Void)?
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
        onUseQr: @escaping () -> Void,
        problem: SignInProblem? = nil,
        onWebLogin: (() -> Void)? = nil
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
        self.problem = problem
        self.onWebLogin = onWebLogin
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
                .contentTransition(.opacity)
                .paneMotion(value: prompt != nil, duration: 0.18)
            if let error {
                LoginFailureBanner(error: error)
                    .padding(.bottom, problem == nil ? 16 : 8)
                    .transition(.opacity)
                if let problem {
                    SignInProblemActions(problem: problem, isBusy: isBusy, canResubmit: form.canSubmit,
                                         onResubmit: submit, onUseQr: onUseQr, onWebLogin: onWebLogin)
                        .padding(.bottom, 16)
                        .transition(.opacity)
                }
            }
            if let prompt {
                codeStep(prompt).transition(.opacity)
            } else {
                passwordStep.transition(.opacity)
            }
            if error == nil {
                Text(status).font(.headline).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.updatesFrequently)
                    .padding(.top, 20)
                    .transition(.opacity)
            }
            if error == nil || problem != .unsupportedSecondFactor {
                Button(LocalizedString.string("signIn.useQr"), action: onUseQr)
                    .buttonStyle(.link)
                    .padding(.top, 22)
            }
            if let onWebLogin {
                Button(LocalizedString.string("signIn.useWeb"), action: onWebLogin)
                    .buttonStyle(.link)
                    .padding(.top, 6)
            }
            Text(LocalizedString.string("login.keychainNote"))
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 14)
        }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .paneMotion(value: prompt != nil, duration: 0.2)
        .paneMotion(value: error != nil, duration: 0.2)
        .frame(minWidth: 580, minHeight: 680)
        .onAppear { focus = prompt == nil ? .login : .code }
        .onDisappear { form.password = ""; form.code = "" }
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
                .buttonStyle(.glass).handPointer().controlSize(.large)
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
                .buttonStyle(.glass).handPointer().controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.canSubmitCode || isBusy)
            if prompt.sms {
                Button(LocalizedString.string("signIn.sendSms"), action: onRequestSms)
                    .buttonStyle(.link)
                    .disabled(isBusy)
                if smsRequested {
                    Text(LocalizedString.string("signIn.smsSent"))
                        .font(.footnote).foregroundStyle(.secondary)
                        .transition(.opacity)
                        .paneMotion(value: smsRequested, duration: 0.15)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func submit() {
        guard form.canSubmit, !isBusy else { return }
        onSubmit(form)
        form.password = ""
    }

    private func submitCode() {
        guard form.canSubmitCode, !isBusy else { return }
        onSubmitCode(form)
        form.code = ""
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

/// The next step a failed sign-in offers: open the mailbox and try again, or finish on
/// Discord's own page.
struct SignInProblemActions: View {
    let problem: SignInProblem
    let isBusy: Bool
    let canResubmit: Bool
    let onResubmit: () -> Void
    let onUseQr: () -> Void
    let onWebLogin: (() -> Void)?
    var onOpenBrowser: (URL) -> Void = { ExternalURLRouter.shared.open($0) }

    var body: some View {
        VStack(spacing: 8) {
            Text(LocalizedString.string(detailKey))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                switch problem {
                case .newLocation:
                    Button(LocalizedString.string("signIn.openMail"), systemImage: "envelope", action: Self.openMail)
                    Button(LocalizedString.string("signIn.resendEmail"), systemImage: "arrow.clockwise", action: onResubmit)
                        .disabled(isBusy || !canResubmit)
                case .actionRequired:
                    if let onWebLogin {
                        Button(LocalizedString.string("signIn.continueOnDiscord"), systemImage: "safari", action: onWebLogin)
                            .disabled(isBusy)
                    } else if let url = problem.browserURL {
                        Button(LocalizedString.string("signIn.continueOnDiscord"), systemImage: "safari") {
                            onOpenBrowser(url)
                        }
                        .disabled(isBusy)
                    }
                case .unsupportedSecondFactor:
                    if let url = problem.browserURL {
                        Button(LocalizedString.string("signIn.continueOnDiscord"), systemImage: "safari") {
                            onOpenBrowser(url)
                        }
                        .disabled(isBusy)
                    }
                    Button(LocalizedString.string("signIn.useQr"), systemImage: "qrcode", action: onUseQr)
                }
            }
            .controlSize(.regular)
        }
    }

    private var detailKey: String {
        switch problem {
        case .newLocation: "signIn.problem.newLocation"
        case .actionRequired: "signIn.problem.actionRequired"
        case .unsupportedSecondFactor: "signIn.problem.unsupportedSecondFactor"
        }
    }

    /// Opens the default mail app. It does not need to know the address: Discord's email is in
    /// the person's own inbox.
    private static func openMail() {
        guard let probe = URL(string: "mailto:"), let app = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
