import Foundation
import PaneCordCore

enum ServiceErrorMessage {
    static func text(_ error: Error) -> String {
        text(error, fallback: LocalizedString.string("error.generic"))
    }

    static func text(_ error: Error, fallback: @autoclosure () -> String) -> String {
        switch error {
        case CoreError.AuthInvalid: return LocalizedString.string("error.authInvalid")
        case is CaptchaCancelled: return LocalizedString.string("captcha.cancelled")
        case CoreError.CaptchaRequired: return LocalizedString.string("error.captchaRequired")
        case CoreError.Http(let status, _, _) where status == 403:
            return LocalizedString.string("error.forbidden")
        case CoreError.RateLimited(let milliseconds, _):
            return LocalizedString.string("error.rateLimited", Int64(max(1, milliseconds / 1000)))
        case CoreError.Cancelled: return LocalizedString.string("error.cancelled")
        case CoreError.Network: return LocalizedString.string("error.network")
        case CoreError.NotMessageable: return LocalizedString.string("error.notMessageable")
        case CoreError.OpeningDmsTooFast(let milliseconds):
            let minutes = Int64(max(1, milliseconds / 60_000))
            return LocalizedString.string("error.openingDmsTooFast", minutes)
        default: return fallback()
        }
    }
}
