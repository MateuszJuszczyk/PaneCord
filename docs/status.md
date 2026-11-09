# Stan implementacji

Zweryfikowano 2026-11-09, prace prowadzone w Codex.

## Działa

- Szkielet SwiftUI/AppKit na deterministycznych mockach: serwery, kanały, DM-y, lista wiadomości, historia, lokalne wysyłanie i retry, szybki przełącznik oraz wygląd jasny/ciemny/systemowy.
- Natywny transport HTTP/WebSocket przez URLSession w pakiecie PaneCordCore. HTTP przekazuje statusy bez ponawiania; WebSocket ustawia limit rozmiaru i udostępnia pull receive.
- `pc-gateway`: HELLO, IDENTIFY, zstd-stream z limitem zdekompresowanego payloadu, osobny heartbeat z jitterem i kontrolą ACK, sekwencje, READY/RESUMED, reconnect z backoffem, RESUME, INVALID_SESSION oraz terminalne błędy uwierzytelnienia/konfiguracji. Resume używa adresu z READY po sprawdzeniu domeny i wss.
- Parsowanie i dekompresja pracują w spawn_blocking; heartbeat ma osobne zadanie. Kolejki transportu i dostarczania zdarzeń mają limity.
- `PaneClient.start`/`connect` uruchamiają sesję. `shutdown` zatrzymuje ją i zamyka strumień zmian. Kolejny start wymaga nowego klienta.
- READY atomowo zastępuje migawkę użytkownika, serwerów i kanałów; `navigation_snapshot` udostępnia ją Swiftowi. Publikacja Reset oraz epoch/seq jest skoordynowana ze strumieniem zmian.
- Most UniFFI i test Swift → URLSession → Rust → prawdziwe skompresowane HELLO Discorda (bez autoryzacji). Test sieciowy jest opt-in przez PANECORD_NETWORK_TESTS=1.
- Pakowanie `scripts/bundle-app.sh [debug|release]` do `build/PaneCord.app` z lokalnym podpisem ad hoc. Rdzeń i zależności C mają docelowy deployment target macOS 26.

## Nadal do implementacji

- Logowanie użytkownika, captcha, MFA, QR i Keychain. Start sesji wymaga już pozyskanego tokena; nie dodano interfejsu do jego wklejania.
- Autoryzowana sesja nie była testowana na koncie. IDENTIFY ma minimalne właściwości klienta PaneCord; zgodność user API, capabilities, QoS, client_state i READY_SUPPLEMENTAL wymaga dalszej pracy. Zamiast wpisywać fikcyjne właściwości Safari, zachowano jawną nazwę klienta.
- `pc-http` i `pc-markdown` pozostają szkieletami. Brakuje trwałego cache SQLite, uprawnień i aktualizacji nawigacji po READY.
- Aplikacja nie importuje jeszcze PaneCordCore i korzysta z MockDiscordClient. Wysyłanie na mockach nie wysyła wiadomości do Discorda.
- `system_event` tylko loguje. `shutdown(logout)` zatrzymuje połączenie, ale nie realizuje jeszcze wylogowania konta ani usuwania tokena. Logi plikowe wymagają wywołania init_logging.
- WindowReplaced nie zawiera jeszcze snapshotu; brakuje też zmian MemberList, okien wiadomości i ich projekcji.

## Sprawdzenia

- Cargo test workspace/all-features, Clippy z -D warnings, cargo fmt.
- Testy deterministyczne: IDENTIFY → READY → RECONNECT → RESUME, brak ACK, anulowanie, odrzucenie obcego adresu resume, dekompresja, atomowość READY i publikacja stanu przez PaneClient.
- Testy Swift transportu: 429 pozostaje odpowiedzią, timeout pozostaje błędem typu Timeout, publiczne HELLO przez URLSession i Rust.

## Następny etap

Klient HTTP z rate limitingiem i obsługą uwierzytelnienia, Keychain, pełniejszy model konta, następnie adapter aplikacji oraz wiadomości. Pełny plan pozostaje w plan.md.
