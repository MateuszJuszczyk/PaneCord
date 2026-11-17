import Foundation
import PaneCordCore

enum ServiceErrorMessage {
    static func text(_ error: Error) -> String {
        switch error {
        case CoreError.AuthInvalid: return "Sesja wygasła. Zaloguj się ponownie."
        case CoreError.CaptchaRequired:
            return "Discord wymaga rozwiązania CAPTCHA. Dokończ logowanie w oficjalnej aplikacji i spróbuj ponownie."
        case CoreError.Http(let status, _, _) where status == 403:
            return "Nie masz dostępu do tego kanału lub uprawnień do tej czynności."
        case CoreError.RateLimited(let milliseconds, _):
            return "Discord ograniczył żądania. Spróbuj ponownie za \(max(1, milliseconds / 1000)) s."
        case CoreError.Cancelled: return "Operacja została anulowana."
        case CoreError.Network: return "Nie udało się połączyć z Discordem. Sprawdź połączenie i spróbuj ponownie."
        default: return "Nie udało się wczytać danych. Spróbuj ponownie."
        }
    }
}
