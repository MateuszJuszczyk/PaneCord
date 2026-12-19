import Foundation
import Observation
import PaneCordCore

/// What Discord asked the person to solve before it will accept a write.
public struct CaptchaChallenge: Equatable, Sendable {
    public let sitekey: String
    public let rqdata: String?
    public let rqtoken: String?
    public let sessionID: String?

    public init(sitekey: String, rqdata: String? = nil, rqtoken: String? = nil, sessionID: String? = nil) {
        self.sitekey = sitekey; self.rqdata = rqdata; self.rqtoken = rqtoken; self.sessionID = sessionID
    }

    /// The solution for this challenge: the passcode plus the request token and session id the
    /// retried request must carry.
    func solution(token: String) -> CaptchaSolution {
        CaptchaSolution(key: token, rqtoken: rqtoken, sessionId: sessionID)
    }

    /// A challenge the core reported, or nil for any other error.
    static func from(_ error: Error) -> CaptchaChallenge? {
        switch error {
        case CoreError.CaptchaRequired(let sitekey, let rqdata, let rqtoken, let sessionId):
            return CaptchaChallenge(sitekey: sitekey, rqdata: rqdata, rqtoken: rqtoken, sessionID: sessionId)
        case LoginFailure.CaptchaRequired(let sitekey, let rqdata, let rqtoken, let sessionId):
            return CaptchaChallenge(sitekey: sitekey, rqdata: rqdata, rqtoken: rqtoken, sessionID: sessionId)
        default:
            return nil
        }
    }

    /// Bounds the page enforces before it hands any field to hCaptcha.
    var isWellFormed: Bool {
        sitekey.utf8.count <= 128 && !sitekey.isEmpty && (rqdata?.utf8.count ?? 0) <= 4096
    }
}

/// The person closed the verification without finishing it.
public struct CaptchaCancelled: Error, LocalizedError {
    public init() {}
    public var errorDescription: String? { LocalizedString.string("captcha.cancelled") }
}

/// Runs a request, and when Discord answers with a captcha asks the person to solve it and
/// replays the same request once with the solution. A second challenge on the replay is
/// returned as the error: nothing loops and nothing is solved automatically.
enum CaptchaRetry {
    typealias Solver = @Sendable (CaptchaChallenge) async -> CaptchaSolution?

    static let center: Solver = { challenge in await CaptchaCenter.shared.solve(challenge) }

    static func run<T: Sendable>(solver: Solver = center, _ operation: @Sendable (CaptchaSolution?) async throws -> T) async throws -> T {
        do {
            return try await operation(nil)
        } catch let error where CaptchaChallenge.from(error) != nil {
            guard let challenge = CaptchaChallenge.from(error) else { throw error }
            guard let solution = await solver(challenge) else { throw CaptchaCancelled() }
            return try await operation(solution)
        }
    }
}

/// The verification currently waiting for the person, shown as one sheet by `captchaSheet()`.
/// A window or sheet that can be challenged applies that modifier, and the one opened last
/// shows the verification, so it is never hidden behind the screen that asked for it.
@MainActor @Observable
public final class CaptchaCenter {
    public static let shared = CaptchaCenter()

    public struct Request: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let challenge: CaptchaChallenge
    }

    public private(set) var pending: Request?
    @ObservationIgnored private var continuation: CheckedContinuation<CaptchaSolution?, Never>?
    /// Where the sheet can appear, newest last.
    private(set) var presenters: [UUID] = []

    public init() {}

    /// Asks the person to solve `challenge`. Returns nil when they cancel, when it expires, or
    /// when the awaiting task is cancelled. A newer challenge replaces an older one.
    public func solve(_ challenge: CaptchaChallenge) async -> CaptchaSolution? {
        guard challenge.isWellFormed else { return nil }
        guard !Task.isCancelled else { return nil }
        let request = Request(challenge: challenge)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                finish(nil)
                self.continuation = continuation
                pending = request
            }
        } onCancel: {
            Task { @MainActor in self.cancel(request.id) }
        }
    }

    func attach(_ presenter: UUID) {
        presenters.removeAll { $0 == presenter }
        presenters.append(presenter)
    }

    /// With nowhere left to show it, a waiting verification is cancelled.
    func detach(_ presenter: UUID) {
        presenters.removeAll { $0 == presenter }
        if presenters.isEmpty { finish(nil) }
    }

    func request(for presenter: UUID) -> Request? { presenters.last == presenter ? pending : nil }

    /// The sheet was closed by the person. A presenter that only lost its turn cancels nothing.
    func dismissed(by presenter: UUID) {
        guard presenters.last == presenter, let id = pending?.id else { return }
        cancel(id)
    }

    /// The page produced a passcode for the request that is showing.
    public func complete(_ id: Request.ID, token: String) {
        guard let pending, pending.id == id, Self.isPlausible(token) else { return }
        finish(pending.challenge.solution(token: token))
    }

    /// Drops whatever verification is showing, for a session that ended under it.
    public func cancelAll() { finish(nil) }

    public func cancel(_ id: Request.ID) {
        guard pending?.id == id else { return }
        finish(nil)
    }

    private func finish(_ solution: CaptchaSolution?) {
        pending = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: solution)
    }

    /// hCaptcha passcodes are a few KiB of URL-safe text. Anything else is not forwarded.
    nonisolated static func isPlausible(_ token: String) -> Bool {
        (1...8192).contains(token.utf8.count) && !token.contains(where: { $0.isWhitespace || $0.isNewline })
    }
}
