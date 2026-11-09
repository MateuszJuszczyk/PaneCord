# Stan implementacji

Zweryfikowano 2026-11-09 po wznowieniu prac w Codex.

## Działa

- Szkielet SwiftUI/AppKit na deterministycznych mockach: serwery, kanały, DM-y, lista wiadomości, historia, lokalne wysyłanie i retry, szybki przełącznik oraz wygląd jasny/ciemny/systemowy.
- Rust: tolerancyjne modele, transport WebSocket z ograniczonymi kolejkami, globalny runtime i scalanie zmian przez `next_changes`.
- Most UniFFI: generowanie bindingów i test Swift → Rust → Swift.
- Natywny transport HTTP/WebSocket przez URLSession w pakiecie PaneCordCore. HTTP przekazuje statusy bez ponawiania; WebSocket ustawia limit rozmiaru i udostępnia pull receive.
- Pakowanie `scripts/bundle-app.sh [debug|release]` do `build/PaneCord.app` z lokalnym podpisem ad hoc.

## Nadal do implementacji

- `PaneClient.start` jest szkieletem; nie uruchamia sesji gateway. `login` i `connect` zwracają NotImplemented.
- `pc-gateway`, `pc-http` i `pc-markdown` pozostają szkieletami. Nie ma jeszcze stanu konta ani cache SQLite.
- Aplikacja nie importuje jeszcze PaneCordCore i korzysta z MockDiscordClient. Wysyłanie na mockach nie wysyła wiadomości do Discorda.
- `system_event` tylko loguje. Logi plikowe wymagają wywołania init_logging.
- WindowReplaced nie zawiera jeszcze snapshotu; brakuje też zmian MemberList i kompletnej obsługi epoch.
- Test HELLO przez natywny transport Rust istniał wcześniej. Nowy transport Swift wymaga osobnego testu integracyjnego WebSocket.

## Następny etap

Najpierw test integracyjny URLSession WebSocket → UniFFI → Rust i domknięcie kontraktu zmian, następnie sesja gateway (HELLO, heartbeat, READY, reconnect), store i adapter aplikacji. Logowanie oraz Keychain wymagają oddzielnej implementacji.
