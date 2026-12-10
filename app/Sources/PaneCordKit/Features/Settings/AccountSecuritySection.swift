import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings → My Account: email, password, username, two-factor and account removal.
struct AccountSecuritySection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accountSession) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var security: AccountSecurityModel?
    @State private var task: SecurityTask?
    @State private var emailRevealed = false

    var body: some View {
        Section(LocalizedString.string("security.section")) {
            if let security {
                rows(security)
            }
        }
        .task(id: model.currentUser?.id) {
            let service = model.service as? any AccountSecurityService
            let state = AccountSecurityModel(service: service)
            let session = session
            state.tokenRotated = { session?.storeRotatedToken($0) }
            state.accountRemoved = { session?.signOut() }
            security = state
            await state.refresh()
        }
        .sheet(item: $task, onDismiss: { session?.adoptRotatedToken() }) { current in
            if let security {
                SecuritySheet(task: current, security: security, accountName: model.currentUser?.username ?? "")
                    .captchaSheet()
            }
        }
    }

    @ViewBuilder private func rows(_ security: AccountSecurityModel) -> some View {
        let status = security.status
        Group {
            LabeledContent(LocalizedString.string("security.email")) {
                HStack {
                    Text(status.map { emailRevealed ? $0.email ?? "—" : Self.mask($0.email) } ?? "name@example.com")
                        .redacted(reason: status == nil ? .placeholder : [])
                        .textSelection(.enabled)
                    Button(LocalizedString.string(emailRevealed ? "security.hide" : "security.reveal")) { emailRevealed.toggle() }
                        .buttonStyle(.link)
                    Button(LocalizedString.string("security.change")) { open(.email, security) }
                }
            }
            LabeledContent(LocalizedString.string("security.username")) {
                HStack {
                    Text(model.currentUser?.username ?? "")
                    Button(LocalizedString.string("security.change")) { open(.username, security) }
                }
            }
            LabeledContent(LocalizedString.string("security.password")) {
                Button(LocalizedString.string("security.change")) { open(.password, security) }
            }
            LabeledContent(LocalizedString.string("security.twoFactor")) {
                HStack {
                    Text(LocalizedString.string(status?.mfaEnabled == true ? "security.on" : "security.off"))
                        .redacted(reason: status == nil ? .placeholder : [])
                        .foregroundStyle(.secondary)
                    if status?.mfaEnabled == true {
                        Button(LocalizedString.string("security.backupCodes")) { open(.backupCodes, security) }
                        Button(LocalizedString.string("security.disable2FA")) { open(.disableTOTP, security) }
                    } else {
                        Button(LocalizedString.string("security.enable2FA")) { open(.enableTOTP, security) }
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: status?.mfaEnabled)
            }
            LabeledContent(LocalizedString.string("security.removal")) {
                HStack {
                    Button(LocalizedString.string("security.disableAccount"), role: .destructive) { open(.disableAccount, security) }
                    Button(LocalizedString.string("security.deleteAccount"), role: .destructive) { open(.deleteAccount, security) }
                }
            }
        }
        .disabled(status == nil)
        if case .failed(let message) = security.load {
            HStack {
                Text(message).font(.caption).foregroundStyle(.red)
                Spacer()
                Button(LocalizedString.string("common.retry")) { Task { await security.refresh() } }
            }
        }
    }

    private func open(_ next: SecurityTask, _ security: AccountSecurityModel) {
        security.begin(next)
        task = next
    }

    /// `j•••@example.com`: enough to recognise, not enough to read over a shoulder.
    static func mask(_ email: String?) -> String {
        guard let email, let at = email.firstIndex(of: "@"), at != email.startIndex else { return "—" }
        return String(email.prefix(1)) + "•••" + String(email[at...])
    }
}

struct SecuritySheet: View {
    let task: SecurityTask
    let security: AccountSecurityModel
    let accountName: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var form = SecurityForm()

    private var showsCodes: Bool { !security.backupCodes.isEmpty }
    private var needsCodeField: Bool {
        switch task {
        case .enableTOTP, .disableTOTP: true
        case .backupCodes: false
        default: security.mfaEnabled
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if showsCodes {
                BackupCodeList(codes: security.backupCodes)
                    .transition(.opacity)
                if task == .backupCodes {
                    Button(LocalizedString.string("security.regenerate")) {
                        Task { await security.regenerateCodes(password: form.password) }
                    }
                    .disabled(security.isSubmitting)
                }
            } else {
                fields.transition(.opacity)
            }
            if let error = security.error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            HStack {
                if security.isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button(LocalizedString.string(showsCodes ? "common.done" : "common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !showsCodes {
                    Button(submitTitle, role: task == .deleteAccount || task == .disableAccount ? .destructive : nil) { submit() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(security.isSubmitting || !form.canSubmit(task, mfa: security.mfaEnabled, accountName: accountName))
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsCodes)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: security.error)
    }

    @ViewBuilder private var fields: some View {
        if task == .enableTOTP, let totp = security.totp {
            HStack(alignment: .top, spacing: 12) {
                if let image = Self.qr(totp.uri(account: security.status?.email ?? accountName)) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 132, height: 132)
                        .padding(6).background(.white, in: .rect(cornerRadius: 8))
                        .accessibilityLabel(LocalizedString.string("security.totpQR"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedString.string("security.totpManual")).font(.caption).foregroundStyle(.secondary)
                    Text(totp.grouped).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        VStack(spacing: 8) {
            if task == .email { TextField(LocalizedString.string("security.newEmail"), text: $form.email).textContentType(.emailAddress) }
            if task == .username { TextField(LocalizedString.string("security.newUsername"), text: $form.username) }
            if task == .password {
                SecureField(LocalizedString.string("security.currentPassword"), text: $form.password).textContentType(.password)
                SecureField(LocalizedString.string("security.newPassword"), text: $form.newPassword).textContentType(.newPassword)
                SecureField(LocalizedString.string("security.repeatPassword"), text: $form.repeatPassword).textContentType(.newPassword)
            } else if task != .disableTOTP {
                SecureField(LocalizedString.string("security.currentPassword"), text: $form.password).textContentType(.password)
            }
            if needsCodeField {
                TextField(LocalizedString.string("security.code"), text: $form.code).textContentType(.oneTimeCode)
            }
            if task == .deleteAccount {
                TextField(LocalizedString.string("security.typeUsername", accountName), text: $form.confirmation)
            }
        }
        .textFieldStyle(.roundedBorder)
        .onSubmit { submit() }
    }

    private func submit() {
        guard form.canSubmit(task, mfa: security.mfaEnabled, accountName: accountName) else { return }
        Task {
            if await security.submit(task, form: form) { dismiss() }
        }
    }

    private var title: String { LocalizedString.string("security.title.\(task.rawValue)") }
    private var detail: String? {
        switch task {
        case .enableTOTP: LocalizedString.string(showsCodes ? "security.codesDetail" : "security.detail.enableTOTP")
        case .backupCodes: showsCodes ? LocalizedString.string("security.codesDetail") : nil
        case .disableAccount: LocalizedString.string("security.detail.disableAccount")
        case .deleteAccount: LocalizedString.string("security.detail.deleteAccount")
        case .password: LocalizedString.string("security.detail.password")
        default: nil
        }
    }
    private var submitTitle: String {
        LocalizedString.string("security.submit.\(task.rawValue)")
    }

    static func qr(_ value: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

private struct BackupCodeList: View {
    let codes: [AccountBackupCode]
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                ForEach(codes, id: \.self) { code in
                    Text(code.code)
                        .font(.system(.body, design: .monospaced))
                        .strikethrough(code.consumed)
                        .foregroundStyle(code.consumed ? .secondary : .primary)
                        .textSelection(.enabled)
                }
            }
            Button(LocalizedString.string(copied ? "security.copied" : "security.copyCodes"),
                   systemImage: copied ? "checkmark" : "doc.on.doc") {
                let text = codes.filter { !$0.consumed }.map(\.code).joined(separator: "\n")
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .onChange(of: codes) { copied = false }
    }
}
