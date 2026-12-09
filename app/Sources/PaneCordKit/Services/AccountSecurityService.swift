import Foundation
import PaneCordCore

/// Private facts about the signed-in account that the security pane shows.
public struct AccountSecurityStatus: Equatable, Sendable {
    public var email: String?
    public var mfaEnabled: Bool
    public var verified: Bool
    public var phone: String?

    public init(email: String?, mfaEnabled: Bool, verified: Bool = true, phone: String? = nil) {
        self.email = email; self.mfaEnabled = mfaEnabled; self.verified = verified; self.phone = phone
    }
}

public struct AccountBackupCode: Equatable, Hashable, Sendable {
    public var code: String
    public var consumed: Bool
    public init(code: String, consumed: Bool) { self.code = code; self.consumed = consumed }
}

/// What a security write returned. A `token` means Discord retired the old one.
public struct AccountSecurityChange: Equatable, Sendable {
    public var token: String?
    public var backupCodes: [AccountBackupCode]
    public init(token: String? = nil, backupCodes: [AccountBackupCode] = []) {
        self.token = token; self.backupCodes = backupCodes
    }
}

/// The password, and a code when the account has two-factor authentication on.
public struct AccountConfirmation: Equatable, Sendable {
    public var password: String
    public var code: String?
    public init(password: String, code: String? = nil) { self.password = password; self.code = code }
}

public protocol AccountSecurityService: Sendable {
    func accountSecurityStatus() async throws -> AccountSecurityStatus
    func changeEmail(_ confirmation: AccountConfirmation, to email: String) async throws -> AccountSecurityChange
    func changePassword(_ confirmation: AccountConfirmation, to password: String) async throws -> AccountSecurityChange
    func changeUsername(_ confirmation: AccountConfirmation, to username: String) async throws -> AccountSecurityChange
    func enableTOTP(password: String, secret: String, code: String) async throws -> AccountSecurityChange
    func disableTOTP(code: String) async throws -> AccountSecurityChange
    func backupCodes(password: String, regenerate: Bool) async throws -> [AccountBackupCode]
    func removeAccount(_ confirmation: AccountConfirmation, delete: Bool) async throws
}

extension AccountConfirmation {
    var bridged: SecurityConfirmation { SecurityConfirmation(password: password, code: code) }
}

extension CoreDiscordClient: AccountSecurityService {
    public func accountSecurityStatus() async throws -> AccountSecurityStatus {
        let value = try await client.accountSecurityStatus()
        return AccountSecurityStatus(email: value.email, mfaEnabled: value.mfaEnabled, verified: value.verified, phone: value.phone)
    }

    private static func change(_ value: SecurityChangeView) -> AccountSecurityChange {
        AccountSecurityChange(token: value.token, backupCodes: value.backupCodes.map { AccountBackupCode(code: $0.code, consumed: $0.consumed) })
    }

    public func changeEmail(_ confirmation: AccountConfirmation, to email: String) async throws -> AccountSecurityChange {
        let client = client, confirm = confirmation.bridged
        return Self.change(try await CaptchaRetry.run { try await client.changeAccountEmail(confirm: confirm, email: email, captcha: $0) })
    }

    public func changePassword(_ confirmation: AccountConfirmation, to password: String) async throws -> AccountSecurityChange {
        let client = client, confirm = confirmation.bridged
        return Self.change(try await CaptchaRetry.run { try await client.changeAccountPassword(confirm: confirm, newPassword: password, captcha: $0) })
    }

    public func changeUsername(_ confirmation: AccountConfirmation, to username: String) async throws -> AccountSecurityChange {
        let client = client, confirm = confirmation.bridged
        return Self.change(try await CaptchaRetry.run { try await client.changeAccountUsername(confirm: confirm, username: username, captcha: $0) })
    }

    public func enableTOTP(password: String, secret: String, code: String) async throws -> AccountSecurityChange {
        let client = client
        return Self.change(try await CaptchaRetry.run { try await client.enableTotp(password: password, secret: secret, code: code, captcha: $0) })
    }

    public func disableTOTP(code: String) async throws -> AccountSecurityChange {
        let client = client
        return Self.change(try await CaptchaRetry.run { try await client.disableTotp(code: code, captcha: $0) })
    }

    public func backupCodes(password: String, regenerate: Bool) async throws -> [AccountBackupCode] {
        let client = client
        let codes = try await CaptchaRetry.run { try await client.accountBackupCodes(password: password, regenerate: regenerate, captcha: $0) }
        return codes.map { AccountBackupCode(code: $0.code, consumed: $0.consumed) }
    }

    public func removeAccount(_ confirmation: AccountConfirmation, delete: Bool) async throws {
        let client = client, confirm = confirmation.bridged
        try await CaptchaRetry.run { try await client.removeAccount(confirm: confirm, delete: delete, captcha: $0) }
    }
}

/// Demo-session state behind the mock's security calls. The demo password is `password`.
struct MockAccountSecurity {
    var status = AccountSecurityStatus(email: "demo@example.com", mfaEnabled: false)
    static let password = "password"
    var codes = (1...10).map { AccountBackupCode(code: String(format: "demo%04d", $0), consumed: $0 == 1) }
}

extension MockDiscordClient: AccountSecurityService {
    private func check(_ password: String) throws {
        guard password == MockAccountSecurity.password else {
            throw CoreError.Http(status: 400, code: 50035, message: "Invalid Form Body")
        }
    }

    public func accountSecurityStatus() async throws -> AccountSecurityStatus { accountSecurity.status }

    public func changeEmail(_ confirmation: AccountConfirmation, to email: String) async throws -> AccountSecurityChange {
        try check(confirmation.password)
        accountSecurity.status.email = email
        return AccountSecurityChange()
    }

    public func changePassword(_ confirmation: AccountConfirmation, to password: String) async throws -> AccountSecurityChange {
        try check(confirmation.password)
        return AccountSecurityChange(token: "mock-rotated-session-token")
    }

    public func changeUsername(_ confirmation: AccountConfirmation, to username: String) async throws -> AccountSecurityChange {
        try check(confirmation.password)
        return AccountSecurityChange()
    }

    public func enableTOTP(password: String, secret: String, code: String) async throws -> AccountSecurityChange {
        try check(password)
        accountSecurity.status.mfaEnabled = true
        return AccountSecurityChange(token: "mock-rotated-session-token", backupCodes: accountSecurity.codes)
    }

    public func disableTOTP(code: String) async throws -> AccountSecurityChange {
        accountSecurity.status.mfaEnabled = false
        return AccountSecurityChange(token: "mock-rotated-session-token")
    }

    public func backupCodes(password: String, regenerate: Bool) async throws -> [AccountBackupCode] {
        try check(password)
        if regenerate { accountSecurity.codes = accountSecurity.codes.map { AccountBackupCode(code: "new" + $0.code.suffix(4), consumed: false) } }
        return accountSecurity.codes
    }

    public func removeAccount(_ confirmation: AccountConfirmation, delete: Bool) async throws {
        try check(confirmation.password)
    }
}
