import Foundation
import Observation
import PaneCordCore
import Security

/// Why a two-factor secret could not be made.
enum TOTPSetupError: Error {
    case randomSourceFailed
}

/// A new authenticator secret and the link an authenticator app reads from the QR code.
struct TOTPSetup: Equatable {
    let secret: String

    /// RFC 4648 base32 without padding, which is what authenticator apps expect.
    static func base32(_ bytes: [UInt8]) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output = ""
        var buffer = 0, bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[(buffer >> bits) & 31])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { output.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return output
    }

    /// Ten random bytes, a 16-character secret.
    /// A fresh setup from the system random source. Throws when the source fails,
    /// so the caller can surface the failure instead of crashing the app.
    static func new() throws -> TOTPSetup {
        var bytes = [UInt8](repeating: 0, count: 10)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw TOTPSetupError.randomSourceFailed }
        return TOTPSetup(secret: base32(bytes))
    }

    /// Grouped in fours, for typing into an app by hand.
    var grouped: String {
        stride(from: 0, to: secret.count, by: 4).map { offset in
            let start = secret.index(secret.startIndex, offsetBy: offset)
            let end = secret.index(start, offsetBy: 4, limitedBy: secret.endIndex) ?? secret.endIndex
            return String(secret[start..<end])
        }.joined(separator: " ")
    }

    func uri(account: String) -> String {
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        components.path = "/Discord:\(account)"
        components.queryItems = [URLQueryItem(name: "secret", value: secret), URLQueryItem(name: "issuer", value: "Discord")]
        return components.string ?? "otpauth://totp/Discord?secret=\(secret)&issuer=Discord"
    }
}

/// Which security task a sheet is running.
enum SecurityTask: String, Identifiable, CaseIterable {
    case email, password, username, enableTOTP, disableTOTP, backupCodes, disableAccount, deleteAccount
    var id: String { rawValue }
}

/// The fields of one security sheet, as pure state: what may be submitted.
struct SecurityForm: Equatable {
    var password = ""
    var newPassword = ""
    var repeatPassword = ""
    var email = ""
    var username = ""
    var code = ""
    /// The account's own username, typed to confirm deleting it.
    var confirmation = ""

    var normalizedCode: String { String(code.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }) }
    var codeIsUsable: Bool { normalizedCode.count == 6 || normalizedCode.count == 8 }

    /// `mfa` is whether the account asks for a code on sensitive writes.
    func canSubmit(_ task: SecurityTask, mfa: Bool, accountName: String) -> Bool {
        let needsCode = mfa && task != .backupCodes
        let codeOK = !needsCode || codeIsUsable
        switch task {
        case .email: return !password.isEmpty && email.contains("@") && email.contains(".") && codeOK
        case .password:
            return !password.isEmpty && newPassword.count >= 8 && newPassword == repeatPassword
                && newPassword != password && codeOK
        case .username: return !password.isEmpty && AccountProfileValidation.usernameError(username) == nil && codeOK
        case .enableTOTP: return !password.isEmpty && normalizedCode.count == 6 && normalizedCode.allSatisfy(\.isNumber)
        case .disableTOTP: return codeIsUsable
        case .backupCodes: return !password.isEmpty
        case .disableAccount: return !password.isEmpty && codeOK
        case .deleteAccount:
            return !password.isEmpty && codeOK && !accountName.isEmpty && confirmation == accountName
        }
    }
}

/// Loads the account's security state and runs the writes of the sheets.
@MainActor @Observable
final class AccountSecurityModel {
    enum Load: Equatable { case loading, loaded(AccountSecurityStatus), failed(String) }

    private(set) var load: Load = .loading
    private(set) var isSubmitting = false
    private(set) var error: String?
    private(set) var backupCodes: [AccountBackupCode] = []
    private(set) var totp: TOTPSetup?

    @ObservationIgnored private let service: (any AccountSecurityService)?
    /// Receives the token a write rotated, before anything else happens with it.
    @ObservationIgnored var tokenRotated: (String) -> Void = { _ in }
    /// Called after the account was disabled or deleted.
    @ObservationIgnored var finished: () -> Void = {}
    @ObservationIgnored var accountRemoved: () -> Void = {}

    init(service: (any AccountSecurityService)?) {
        self.service = service
    }

    var status: AccountSecurityStatus? { if case .loaded(let status) = load { status } else { nil } }
    var mfaEnabled: Bool { status?.mfaEnabled ?? false }

    func refresh() async {
        guard let service else { load = .failed(LocalizedString.string("security.unavailable")); return }
        if status == nil { load = .loading }
        do { load = .loaded(try await service.accountSecurityStatus()) }
        catch { load = .failed(Self.message(error)) }
    }

    /// Starts a sheet: nothing from a previous one stays.
    func begin(_ task: SecurityTask) {
        error = nil
        backupCodes = []
        if task == .enableTOTP {
            do {
                totp = try TOTPSetup.new()
            } catch {
                totp = nil
                self.error = LocalizedString.string("security.error.randomSource")
            }
        } else {
            totp = nil
        }
    }

    /// Runs the write behind `task`. True when the sheet can close; false keeps it open, for
    /// an error or for backup codes the person still has to read.
    func submit(_ task: SecurityTask, form: SecurityForm) async -> Bool {
        guard let service, !isSubmitting else { return false }
        isSubmitting = true
        error = nil
        defer { isSubmitting = false }
        let confirmation = AccountConfirmation(password: form.password,
                                               code: mfaEnabled ? form.normalizedCode : nil)
        do {
            switch task {
            case .email: apply(try await service.changeEmail(confirmation, to: form.email.trimmingCharacters(in: .whitespaces)))
            case .password: apply(try await service.changePassword(confirmation, to: form.newPassword))
            case .username: apply(try await service.changeUsername(confirmation, to: form.username))
            case .enableTOTP:
                guard let totp else { return false }
                let change = try await service.enableTOTP(password: form.password, secret: totp.secret, code: form.normalizedCode)
                apply(change)
                backupCodes = change.backupCodes
                await refresh()
                // Backup codes are shown once here, so the sheet stays until they are read.
                return backupCodes.isEmpty
            case .disableTOTP: apply(try await service.disableTOTP(code: form.normalizedCode))
            case .backupCodes:
                backupCodes = try await service.backupCodes(password: form.password, regenerate: false)
                return false
            case .disableAccount, .deleteAccount:
                try await service.removeAccount(confirmation, delete: task == .deleteAccount)
                accountRemoved()
                return true
            }
            await refresh()
            return true
        } catch {
            self.error = Self.message(error)
            return false
        }
    }

    /// Replaces every backup code with a new set.
    func regenerateCodes(password: String) async {
        guard let service, !isSubmitting, !password.isEmpty else { return }
        isSubmitting = true
        error = nil
        defer { isSubmitting = false }
        do { backupCodes = try await service.backupCodes(password: password, regenerate: true) }
        catch { self.error = Self.message(error) }
    }

    private func apply(_ change: AccountSecurityChange) {
        if let token = change.token { tokenRotated(token) }
    }

    /// Discord's own error codes decide the sentence; the response text is never shown.
    static func message(_ error: Error) -> String {
        if case CoreError.Http(_, let code, _) = error {
            switch code {
            case 60008: return LocalizedString.string("security.error.code")
            case 60003: return LocalizedString.string("security.error.codeRequired")
            case 50035: return LocalizedString.string("security.error.rejected")
            default: break
            }
        }
        return ServiceErrorMessage.text(error)
    }
}
