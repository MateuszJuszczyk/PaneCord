# Kolejne kroki (plan z 2026-11-11)

Stan wyjściowy: `main` na `91b8963`, 71 testów Rust, 68 testów aplikacji, 5 testów mostka. Plan powstał po częściowym przeglądzie kodu. Wstępne ustalenia poniżej są **hipotezami do potwierdzenia** w pełnym review (krok 1), nie gotowymi wnioskami.

## Wstępne ustalenia z częściowego przeglądu

Przeczytane: `pc-gateway`, `pc-http`, `pc-transport/socket.rs`, sesja w `pc-ffi/src/lib.rs`, `pc-store/cache.rs`, `AppSession`, `AppModel`, `CoreDiscordClient`, `MessageListView`, `MediaPipeline`, `URLSessionTransport`, `SessionKeychain`, `bundle-app.sh`, CI. Nieprzeczytane: `pc-account`, `pc-model`, `pc-ffi/messages.rs`, `pc-auth` (tylko pobieżnie), widoki czatu i mediów, sidebar, wyszukiwanie, testy.

### Poprawność i stabilność
- **CI jest czerwone na każdym pushu.** Job `app` pada na `MockShowcase.swift:68` („unable to type-check this expression in reasonable time”). Job `core` przechodzi.
- **Pętla sesji blokuje się na HTTP.** Obsługa READY w `pc-ffi/src/lib.rs` (ok. linii 555) czeka inline na `user_settings()`. W tym czasie nie są przetwarzane żadne eventy, kanał 64 się zapycha, a ACK heartbeatu czeka w kolejce. Zawieszony request może dać fałszywy błąd heartbeatu i reconnect.
- **Po ponownym IDENTIFY otwarty kanał ma dziurę.** `AppSession.consume` ignoruje `Reset`, więc wiadomości z czasu rozłączenia nie są dociągane (`refreshLatest` woła tylko wybór kanału).
- **`system_event` nic nie robi.** Po wybudzeniu Maca martwe połączenie wykrywa dopiero heartbeat, czyli nawet po ok. 40 s.
- Wyścig w heartbeacie: op 1 od serwera ustawia `awaiting_ack` tuż przed cyklicznym heartbeatem, co może dać fałszywy `Error::Heartbeat`.
- `route_gates` i `buckets` w `pc-http` rosną bez ograniczeń (klucz zawiera ID kanału i wiadomości).
- `timelines` w `AppModel` i `heights` w `MessageListController` nigdy nie są czyszczone.
- W buildzie produkcyjnym zostały pomoce debugowe (`debug_http_status`, `PaneCordDebug*`, odczyty `UserDefaults` przy każdej aktualizacji listy).

### Wydajność (cel: natychmiastowe ładowanie, 120 Hz)
- **Każda zmiana listy wiadomości to `tableView.reloadData()`.** Nowa wiadomość, reakcja czy dociągnięty embed przebudowują wszystkie widoczne komórki. To prawdopodobne źródło mrugania mediów. Potrzebne są przyrostowe `insertRows`/`reloadData(forRowIndexes:)`.
- **Wysokości wierszy** mierzy synchronicznie `NSHostingController.sizeThatFits` na głównym wątku, a klucz cache haszuje cały `TimelineItem`. Zmiana szerokości (inspektor, resize) czyści cache i mierzy wszystko od nowa.
- **`AccountInvalidated` idzie po każdym `PRESENCE_UPDATE`** i po każdej wiadomości w DM. Swift przebudowuje wtedy całą projekcję konta, listę serwerów, DM-y, autorów we wszystkich osiach czasu i listę członków. Rust przy każdym takim odczycie klonuje cały `AccountSnapshot`.
- **Każdy event gatewaya klonuje swój JSON** (`payload.d.clone()`), a READY jest klonowany i parsowany dwa razy, najpierw do `serde_json::Value`.
- **Pobieranie obrazów bajt po bajcie** (`for try await byte in bytes { data.append(byte) }`) w `MediaPipeline.download`.
- **Brak trwałego cache.** Każdy start to pełny READY z sieci, a każde otwarcie kanału to request REST (zamknięcie kanału czyści cache wiadomości).
- **Kanały serwera idą z REST** (`GET /guilds/{id}/channels`) przy pierwszym otwarciu serwera, choć READY już je zawiera. To opóźnia przełączanie i odbiega od ruchu oficjalnego klienta.
- IDENTIFY nie wysyła `capabilities` ani `client_state`, więc READY jest w pełnej, najcięższej wersji.
- Start robi dodatkowe `GET /users/@me` przed READY.
- Animowane obrazy są dekodowane w całości do pamięci (do 48 MB na obraz, cache 192 MB). To kłóci się z budżetem < 200 MB RAM.

### Bezpieczeństwo
- **Podpis ad-hoc z wymaganiem `identifier "app.panecord.PaneCord"`** oznacza, że po „Always Allow” token z Pęku kluczy odczyta każdy lokalny proces podpisany ad-hoc tym identyfikatorem. To wygoda deweloperska, której nie wolno wydać użytkownikom.
- Logowanie QR weryfikuje fingerprint klucza, media mają allowlistę hostów i kontrolę przekierowań, token jest redagowany z komunikatów błędów. Tu nie znalazłem problemów.

### Braki funkcjonalne widoczne dla użytkownika
- Zdalne wideo i gifv (GIF-y z Tenora) nie są odtwarzane: `MediaPipeline.playableURL` zwraca `nil` dla wszystkiego poza mockiem.
- Brak unread, wzmianek i ack. Wiadomości z nieotwartych kanałów są odrzucane.
- Lista kanałów nie uwzględnia uprawnień, więc pokazuje kanały, do których konto nie ma dostępu.
- Szybki przełącznik (⌘K) zna tylko kanały serwerów, które już otwarto.

## Plan

1. **Pełne review (GPT-6.1 Sol, tylko odczyt).** Potwierdza albo obala powyższe hipotezy, czyta nieprzeczytane części, daje listę z priorytetami i ocenę. Wynik: `docs/review-2026-11-11.md`.
2. **Zielone CI.** Rozbicie wyrażenia w `MockShowcase.swift`. CI ma być bramką dla kolejnych kroków.
3. **Pomiar przed optymalizacją.** W buildzie debug: czas klatek i zgubione klatki, czas do pierwszego okna, READY → lista, klik w kanał → wiadomości, RAM i CPU w spoczynku. Każda zmiana z kroków 5–7 ma wynik przed i po.
4. **Poprawki stabilności sesji:** `user_settings()` poza pętlą eventów, dociąganie po `Reset`, `system_event` (wybudzenie i zmiana sieci wymuszają heartbeat lub reconnect), wyścig heartbeatu, ograniczenie map w `pc-http`.
5. **Lista wiadomości:** przyrostowe aktualizacje zamiast `reloadData()`, tani klucz wysokości (ID + rewizja treści), czyszczenie cache wysokości, stabilna tożsamość komórek z mediami.
6. **Strumień zmian konta:** osobne, wąskie zmiany dla obecności, DM-ów, listy członków i serwerów zamiast jednego `AccountInvalidated`, bez klonowania całego snapshotu i bez przebudowy całego sidebara.
7. **Natychmiastowe ładowanie (Rust):**
   - kanały z READY zamiast REST,
   - `capabilities` i `client_state` w IDENTIFY,
   - cache SQLite: start z ostatniego stanu, wersje zapisywane w tej samej transakcji co dane,
   - okna wiadomości kilku ostatnich kanałów utrzymywane w rdzeniu razem z eventami, prefetch przy najechaniu na kanał,
   - typowane parsowanie eventów bez pośredniego `Value` i bez klonów,
   - pobieranie mediów całymi porcjami, równoległe odczyty cache dyskowego.
8. **Media:** odtwarzanie zdalnego wideo i gifv, limit pamięci dla animacji.
9. **Unread i wzmianki:** read states z READY, liczenie w rdzeniu, ack, emisja `Badges`.
10. **Uprawnienia kanałów** liczone w rdzeniu i pełna lista kanałów dla ⌘K.
11. **Przegląd animacji pod 120 Hz** na pomiarach z kroku 3.
12. **Podpisywanie:** lokalny certyfikat deweloperski zamiast wymagania po samym identyfikatorze; decyzja o Developer ID przed publicznym wydaniem.
13. **Druga runda review** po krokach 4–7.

Kolejność 4 → 7 wynika z zależności: najpierw stabilna sesja, potem lista i strumień zmian, na końcu cache, który opiera się na obu.
