import Foundation
import PaneCordCore

/// The email-and-password form and its second-factor step, as pure state: what may be
/// submitted, and what the code field expects. Nothing here touches the network.
public struct SignInForm: Equatable, Sendable {
    /// The longest identifier the core will send. A longer one is refused before transport.
    public static let maximumLoginLength = 256
    /// The longest password the core will send.
    public static let maximumPasswordLength = 1024
    /// A backup code is eight characters; the authenticator app and the phone send six digits.
    public static let totpCodeLength = 6
    public static let backupCodeLength = 8

    public var login = ""
    public var password = ""
    public var code = ""
    public var method: MfaMethod = .totp

    public init() {}

    /// The identifier as it is sent: surrounding whitespace is never part of an address.
    public var trimmedLogin: String {
        login.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var canSubmit: Bool {
        let identifier = trimmedLogin
        return !identifier.isEmpty
            && identifier.count <= Self.maximumLoginLength
            && !password.isEmpty
            && password.count <= Self.maximumPasswordLength
    }

    /// How many characters the code field expects for the chosen method.
    public var codeLength: Int {
        method == .backup ? Self.backupCodeLength : Self.totpCodeLength
    }

    /// The code with everything the method does not accept removed, so a pasted
    /// `123 456` or `ABCD-1234` is usable as typed.
    public var normalizedCode: String {
        switch method {
        case .backup:
            return String(code.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        default:
            return String(code.filter { $0.isASCII && $0.isNumber })
        }
    }

    public var canSubmitCode: Bool {
        normalizedCode.count == codeLength
    }

    /// The methods a prompt actually offers, in the order the picker shows them.
    public static func methods(for prompt: MfaPrompt) -> [MfaMethod] {
        var methods: [MfaMethod] = []
        if prompt.totp { methods.append(.totp) }
        if prompt.sms { methods.append(.sms) }
        if prompt.backup { methods.append(.backup) }
        return methods
    }
}

/// What a failed sign-in lets the person do next, beyond reading the message.
public enum SignInProblem: Equatable, Sendable {
    /// Discord emailed a link that approves this location.
    case newLocation
    /// Discord wants a step only its own page can finish, such as a new password.
    case actionRequired
    /// The account only offers a security key or passkey.
    case unsupportedSecondFactor

    init?(_ failure: LoginFailure) {
        switch failure {
        case .NewLocation: self = .newLocation
        case .PasswordReset, .RequiredAction: self = .actionRequired
        case .UnsupportedMfa: self = .unsupportedSecondFactor
        default: return nil
        }
    }

    /// Whether the hosted web login is the way forward.
    public var offersWebLogin: Bool { self != .newLocation }

    /// The official `discord.com` page to open in the user's browser for this problem.
    public var browserURL: URL? {
        switch self {
        case .newLocation: nil
        case .actionRequired, .unsupportedSecondFactor: ExternalHandoff.loginURL
        }
    }
}

/// Official `discord.com` destinations opened in the system browser through `URLOpenPolicy`.
public enum ExternalHandoff {
    public static let loginURL = URL(string: "https://discord.com/login")!
    public static let appDirectoryURL = URL(string: "https://discord.com/discovery/applications")!
    /// Discord's own page for subscribing to, gifting and boosting with Nitro.
    public static let nitroURL = URL(string: "https://discord.com/nitro")!

    public static let shopURL = URL(string: "https://discord.com/shop")!
    public static let questsURL = URL(string: "https://discord.com/quest-home")!
    public static func questURL(id: Snowflake) -> URL { URL(string: "https://discord.com/quests/\(id)")! }

    /// Official `discord.com` page for an activity invite code, or nil when the code is empty
    /// or contains characters that do not belong in an invite path segment.
    public static func activityURL(code: String) -> URL? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        return URL(string: "https://discord.com/invite/\(trimmed)")
    }
}

/// A session token that came back from Discord's own login page. Only its shape is checked
/// here; the session validates it by connecting.
enum WebLoginToken {
    static func isPlausible(_ value: String) -> Bool {
        (16...2048).contains(value.utf8.count) && !value.contains(where: \.isWhitespace)
    }
}

/// The label a sign-in failure shows. Every case is a fixed sentence: the core never forwards
/// remote text, so nothing here can echo a credential or a server message.
enum SignInFailureMessage {
    static func text(_ failure: LoginFailure) -> String {
        switch failure {
        case .InvalidLogin: return LocalizedString.string("signIn.failure.invalidLogin")
        case .NewLocation: return LocalizedString.string("signIn.failure.newLocation")
        case .PasswordReset: return LocalizedString.string("signIn.failure.passwordReset")
        case .InvalidCode: return LocalizedString.string("signIn.failure.invalidCode")
        case .TicketExpired: return LocalizedString.string("signIn.failure.ticketExpired")
        case .UnsupportedMfa: return LocalizedString.string("signIn.failure.unsupportedMfa")
        case .RequiredAction: return LocalizedString.string("signIn.failure.requiredAction")
        case .CaptchaRequired: return LocalizedString.string("signIn.failure.captchaRequired")
        case .Restricted: return LocalizedString.string("signIn.failure.restricted")
        case .Blocked: return LocalizedString.string("signIn.failure.blocked")
        case .RateLimited(let seconds):
            return LocalizedString.string("signIn.failure.rateLimited", Int64(max(1, seconds)))
        case .Network: return LocalizedString.string("signIn.failure.network")
        case .Rejected(let status):
            return LocalizedString.string("signIn.failure.rejected", Int64(status))
        case .UnexpectedResponse: return LocalizedString.string("signIn.failure.protocol")
        case .Cancelled: return LocalizedString.string("error.cancelled")
        }
    }

    /// AppSession also receives older QR strings and unexpected framework errors. Only known
    /// messages and validated numeric codes can be displayed or copied by the sign-in views.
    static func safeText(_ message: String) -> String {
        switch message {
        case "Kod QR wygasł. Wygeneruj nowy kod.": return LocalizedString.string("login.failure.qrExpired")
        case "Logowanie zostało anulowane.": return text(.Cancelled)
        case "Discord wymaga dodatkowej weryfikacji. Otwórz oficjalną aplikację, a potem spróbuj ponownie.":
            return LocalizedString.string("login.failure.qrVerification")
        case "Nie udało się połączyć z Discordem. Spróbuj ponownie.": return text(.Network)
        default: break
        }

        let failures: [LoginFailure] = [
            .InvalidLogin, .NewLocation, .PasswordReset, .InvalidCode, .TicketExpired, .UnsupportedMfa,
            .RequiredAction, .CaptchaRequired(sitekey: "", rqdata: nil, rqtoken: nil, sessionId: nil), .Restricted, .Blocked, .Network, .UnexpectedResponse, .Cancelled,
        ]
        if let known = failures.lazy.map(text).first(where: { $0 == message }) { return known }

        let sessionKeys = ["session.previousLogin", "session.unlockKeychain", "captcha.cancelled", "session.status.qrFailed", "session.load.gateway", "session.connection.rateLimited", "session.load.authInvalid", "session.load.generic"]
        if let known = sessionKeys.lazy.map({ LocalizedString.string($0) }).first(where: { $0 == message }) { return known }

        for key in ["signIn.failure.rateLimited", "session.load.rateLimited"] {
            if let seconds = number(in: message, matching: LocalizedString.string(key), range: 1...Int64(UInt32.max)) {
                return LocalizedString.string(key, seconds)
            }
        }
        if let status = number(in: message, matching: LocalizedString.string("signIn.failure.rejected"), range: 100...599) {
            return text(.Rejected(status: UInt16(status)))
        }
        if let status = number(in: message, matching: "Nie udało się uzyskać dostępu do pęku kluczy (%lld).",
                               range: Int64(Int32.min)...Int64(Int32.max)) {
            return LocalizedString.string("login.failure.keychain", status)
        }
        return LocalizedString.string("login.failure.generic")
    }

    private static func number(in message: String, matching template: String, range: ClosedRange<Int64>) -> Int64? {
        let parts = template.components(separatedBy: "%lld")
        guard parts.count == 2, message.hasPrefix(parts[0]), message.hasSuffix(parts[1]),
              let value = Int64(message.dropFirst(parts[0].count).dropLast(parts[1].count)),
              range.contains(value), message == parts[0] + String(value) + parts[1] else { return nil }
        return value
    }
}
