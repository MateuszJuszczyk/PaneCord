# Kolejne kroki (plan wykonawczy z 2026-11-12)

Stan wyjściowy: czysty `main` na `c70ecf0`. Po `91b8963` doszły tylko dokumenty, więc lokalizacje w kodzie z `docs/review-2026-11-11.md` (przegląd `ee2e216`) nadal obowiązują. Testy według review: `cargo test --all-features`, 68 testów aplikacji i 5 testów mostka przechodzą lokalnie. CI: `core` zielone, `app` czerwone (`MockShowcase.swift:68`). Repo nie ma `AGENTS.md`. Obowiązują `CONTRIBUTING.md`, `DESIGN.md` i `docs/development.md`.

Ten plik zastępuje plan z 2026-11-11. Hipotezy P01–P24 zweryfikowano w review. Poniżej są partie do wdrożenia w podanej kolejności. Priorytety: najpierw poprawność, bezpieczeństwo i zielone CI, potem pamięć i wydajność, na końcu kompletność funkcji.

## Postęp wdrożenia

- **B0 częściowo:** uproszczone wyrażenie waveform, czysty lokalny build i 68 testów Swift przechodzą (`500796e`). Zdalny wynik CI oraz dodatkowa diagnostyka długich wyrażeń wymagają sprawdzenia.
- **B1 zaimplementowane lokalnie:** domyślny DR i opcjonalna istniejąca tożsamość (`87eb8f4`), strict verify i odrzucenie identifier-only DR; migracja legacy wpisu przez delete/add w runtime, znacznik `acl-v2`, pamięciowy fallback i ostrzeżenie o niepotwierdzonym zapisie, testy fake backendu. Znacznik nie jest audytem ACL; `WhenUnlockedThisDeviceOnly` nie jest gwarancją na file-based macOS Keychain. Pozostaje ręczna weryfikacja żywego Keychaina/promptów i podpisu certyfikatem przez użytkownika; agent jej nie wykonuje.
- **B2 zaimplementowane:** zachowanie dekodera podczas anulowania, obsługa ACK podczas bariery projekcji, pobieranie ustawień poza pętlą eventów z kontrolą epoki i anulowaniem. Regresje oraz pełne lokalne kontrole Rust/Swift przeszły; bez sprawdzenia na żywym koncie.
- **B3 zaimplementowane lokalnie:** bilety epoki/mutacji, ograniczone tombstones, reset cache na READY, rekoncyliacja Swift i ochrona późnych odpowiedzi wysyłki. Weryfikacja syntetyczna; bez konta i kontroli wizualnej.

- **B4 zaimplementowane lokalnie:** ograniczony rejestr bramek/mapowań HTTP, normalizacja message ID i bezpiecznik 100 odpowiedzi w przesuwnych 10 min; 429 shared jest pomijane, logout pozostaje możliwy. Próg 100 jest lokalnym konserwatywnym domyślnym budżetem PaneCord, nie progiem Discorda. Wake/network (obserwatory z własnością sesji, debounce 2 s, heartbeat probe/ACK 5 s i resume) oraz hooki DEBUG+mock są również zaimplementowane. Weryfikacja syntetyczna; bez żywej sieci, konta i Keychaina.

- **B5 częściowo, lokalnie:** H10 i M12 są zintegrowane; M15/M17 są ukończone w kodzie i syntetycznych regresjach (spoilery tekstowe, wszystkie typy załączników/komponenty, redakcja preview, lazy native reveal, stan channel+message+treść i bezpieczne ponowne użycie wiersza; niedostępne kontrolki wyłączone z pomocą). L04 jest zaimplementowane lokalnie (natywne zaznaczenie aktywnego draftu). Pozostają ręczne light/dark, VoiceOver/Full Keyboard Access; testy prezentacji nie są sprawdzeniem rzeczywistego drzewa VoiceOver. Pełny markdown i ogólne akcje klawiaturowe mediów/tabeli pozostają poza tą podpartią (B10/M18).

## Zasady dla każdej partii

- **Jedna partia to jeden temat i jeden PR** (może mieć kilka commitów). Nie przenosić nic z partii późniejszych.
- **Najpierw test regresji, który bez poprawki pada**, potem poprawka. Testy są deterministyczne: bez sieci, bez konta, bez tokena. W Rust używamy istniejących fake'ów (`pc-gateway` `Fake`/`Connector`, `pc-ffi` `Script`/`Http`) i `tokio::time::pause`. W Swift używamy `MockDiscordClient` i service doubles. Zamiast pollingu z prawdziwym czasem używamy barier (`oneshot`, `Notify`, `AsyncStream`).
- **Bramka lokalna** przed oddaniem każdej partii (to samo, co uruchamia CI):
  ```sh
  (cd core && cargo fmt --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test --all-features)
  ./scripts/build-core.sh
  ./scripts/swiftw build --package-path app/PaneCordCore && ./scripts/swiftw test --package-path app/PaneCordCore
  ./scripts/swiftw build --package-path app && ./scripts/swiftw test --package-path app
  git diff --check
  ```
  Jeśli partia zmienia API `pc-ffi`, trzeba ponownie uruchomić `build-core.sh`. Wygenerowanych bindings ani `libpc_ffi.a` nie commitujemy.
- **Nie wolno:** wysyłać requestów z prawdziwego konta, odczytywać ani zapisywać Pęku kluczy użytkownika (także `security find-*`, `security add-*`, tworzenia certyfikatów), uruchamiać ani restartować zainstalowanej aplikacji, robić zrzutów prawdziwych czatów. Zmiany UI sprawdzamy na mock bundle w osobnym katalogu (`./scripts/bundle-app.sh debug "$SCRATCH"`, potem `-PaneCordMock YES -PaneCordAppearance light|dark`), w obu wyglądach. Commity i pushe robi root tylko wtedy, gdy użytkownik na to pozwolił.
- **UI:** zostaje neutralne Liquid Glass w trybie jasnym i ciemnym. Bez nowych akcentów kolorystycznych, bez zmiany wartości veil w `Translucency.swift` i bez przebudowy natywnych kontrolek. Rozbieżność `DESIGN.md` (70%/35%) z kodem (28–30%/12–18%) rozstrzyga użytkownik (patrz „Decyzje”). Do tego czasu nie zmieniamy ani kodu, ani dokumentu.
- **Dokumenty:** każda partia aktualizuje `docs/status.md`, a gdy zmienia zachowanie, kontrakt mostka albo podpis, także `docs/architecture.md` lub `docs/development.md`. W PR uczciwie piszemy, co zweryfikowano, a czego nie (bez „działa na koncie”).

## Zastrzeżenia do wcześniejszych założeń

1. **Samo przepisanie podpisu nie naprawi H01.** Istniejący wpis w Pęku kluczy ma ACL, który ufa słabemu wymaganiu `identifier "app.panecord.PaneCord"`. Nowy podpis tego ACL nie zmienia. `SessionKeychain.save` używa `SecItemUpdate`, które zmienia tylko wartość. Potrzebna jest migracja wpisu (usunięcie i ponowne dodanie przez nowo podpisaną aplikację, B1) albo jawne wylogowanie i ponowne zalogowanie. Plan z 2026-11-11 („lokalny certyfikat zamiast wymagania”) tego nie obejmował.
2. **Lokalny certyfikat deweloperski nie może tworzyć agent.** Tworzenie tożsamości podpisu to operacja na Pęku kluczy użytkownika. Root tylko dodaje do skryptu obsługę tożsamości podanej z zewnątrz i opisuje ręczne kroki. Domyślny podpis staje się bezpieczny (ad-hoc z domyślnym DR po cdhash), choć mniej wygodny.
3. **H05/H06 nie wymagają teraz przebudowy „jednego okna w Rust” (L).** Praktyczne szkody (powracające usunięte wiadomości, stara treść po reakcji, ponowne zapełnianie zamkniętego kanału, dziura po READY) usuwa ograniczona zmiana: bilet migawki z epoką, tombstones i zasada „gateway wygrywa” w `MessageCache` (B3). Przeniesienie pełnego okna do Rust odkładamy do czasu SQLite i prefetchu.
4. **H03 to nie tylko `user_settings`.** Gateway czeka na `ProjectionReady` i w tym czasie nie odczytuje ACK ani nie polluje uchwytu heartbeatu. Poprawka musi objąć obie strony.
5. **Reset już istnieje w rdzeniu.** `ChangeHub::reset_epoch` i `Change::Reset` są emitowane. Brakuje obsługi w Swift i czyszczenia cache wiadomości w Rust. Nie trzeba projektować nowego protokołu epok.
6. **Debug API ma użytkowników.** `debugHttpStatus` i `debugGatewayHello` są używane w opcjonalnych testach sieciowych mostka. Nie usuwamy ich, tylko zawężamy (B4).
7. **Pomiar wydajności nie blokuje poprawek poprawności.** Signposty i syntetyczny preset obciążeniowy wchodzą na początek B6, a nie przed B1–B5.
8. **`capabilities`/`client_state` i SQLite** zostają poza tym planem do czasu B7. Dopisanie `capabilities` bez fixture'ów zgodnego modelu danych zmienia format READY i nie jest bezpieczną „szybką optymalizacją”.

## Partie

Zależności: `B0 → B1`. Dalej `B2 → B3 → B4`, `B5` niezależne po B0, `B3 → B6 → B7 → B8 → B9`, `B6 → B10`. B0 i B1 to pierwsza partia roota (B1 może iść równolegle z B0 jako osobny PR).

### B0. Zielone CI (S) — pierwsza partia

- **Zakres:** `app/Sources/PaneCordKit/Services/MockShowcase.swift:68`. Rozbić wyrażenie waveform na funkcję `private static func waveform(count:) -> [UInt8]` z jawnie typowanymi `Double`, osobno faza, amplituda i konwersja `UInt8(clamping:)`. Wynik ma być bit w bit taki sam jak teraz. Do `ci.yml` dodać krok `swift --version` w obu jobach, żeby w logu było widać toolchain. Nie wyłączać mocka ani targetu testów.
- **Akceptacja:**
  - Czysty build bez użycia istniejącego cache: `./scripts/swiftw build --package-path app --scratch-path "$SCRATCH/app-clean"` przechodzi.
  - Wykrycie kolejnych ryzykownych wyrażeń: `./scripts/swiftw build --package-path app --scratch-path "$SCRATCH/app-clean" -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=400` nie zgłasza ostrzeżeń w `PaneCordKit`. Pozostałe wyrażenia powyżej progu poprawić w tej samej partii albo wypisać w PR.
  - Test jednostkowy: waveform ma 64 próbki i jest identyczny z wartościami sprzed zmiany (zapisany wektor albo suma kontrolna).
  - Po pushu (gdy użytkownik pozwoli) oba joby CI są zielone. Do tego czasu bramką jest czysty build lokalny.
- **Regresje:** pełna bramka lokalna i 68+ testów aplikacji.

### B1. Bezpieczny podpis i migracja ACL wpisu sesji (M) — pierwsza partia

**Weryfikacja lokalna 2026-11-12:** Swift build obu pakietów; 80 testów aplikacji i 5 mostka; `cargo fmt --check`, Clippy z `-D warnings`, `cargo test --all-features`; `build-core.sh` przez bundle; ad-hoc bundle w `/tmp/panecord-b1-bundle` przechodzi `codesign --verify --strict` i pokazuje DR z cdhash; `bash -n` oraz syntetyczne fixtures odrzucania identifier-only DR (także prefiks `#`); `git diff --check`. Bez odczytu/zapisu prawdziwego Keychaina, poleceń `security`, certyfikatów, uruchamiania aplikacji i operacji na koncie. Istnieją ostrzeżenia CLT o ścieżkach linkera oraz deprecacji `Text + Text`; nie blokują builda. Poniżej pozostają kryteria i pierwotny zakres B1; semantykę atrybutów macOS doprecyzowano w development/architecture.

- **Zakres:**
  - `scripts/bundle-app.sh`: usunąć `-r="designated => identifier …"`. Jeśli ustawiono `PANECORD_CODESIGN_IDENTITY`, wywołać `codesign --force -s "$PANECORD_CODESIGN_IDENTITY"` bez własnego `-r` (domyślny DR wiąże certyfikat). W przeciwnym razie `codesign --force -s -` (DR po cdhash). Po podpisie wywołać `codesign --verify --strict` i wypisać `codesign -d -r-`. Skrypt kończy się błędem, jeśli DR zawiera wyłącznie `identifier`. Skrypt nie wywołuje żadnej komendy `security`.
  - `SessionKeychain.swift`: wydzielić wąski protokół backendu (`copy`/`add`/`update`/`delete` na słownikach), żeby testy nie dotykały prawdziwego Keychaina. Dodać znacznik wersji ACL w atrybucie wpisu (np. `kSecAttrGeneric = "acl-v2"`). `load()`: gdy wpis istnieje bez znacznika, usunąć go i dodać ponownie (z `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` i znacznikiem), żeby nowy ACL ufał obecnemu podpisowi. Gdy ponowne dodanie się nie powiedzie, zwrócić token z pamięci (sesja działa) i ustawić flagę „wymagane ponowne logowanie przy następnym starcie”, bez tokena w komunikacie. `save()`: jeśli wpis nie ma znacznika, zamiast `SecItemUpdate` wykonać usunięcie i dodanie.
  - `docs/development.md` (sekcja *Signing*): kompromis cdhash (pytanie o hasło po każdym rebuildzie) kontra własna tożsamość. Ręczne kroki dla użytkownika: Keychain Access → Certificate Assistant → certyfikat *Code Signing*, potem `PANECORD_CODESIGN_IDENTITY="…" scripts/bundle-app.sh`. Informacja, że ID dewelopera jest wymagane przed jakimkolwiek wydaniem. Zaktualizować też `docs/architecture.md` (cykl życia sesji).
- **Poza zakresem:** tworzenie certyfikatu, odczyt czy edycja Pęku kluczy, data protection keychain (wymaga entitlements i profilu), uruchamianie aplikacji.
- **Akceptacja (testy Swift z fałszywym backendem):**
  1. wpis bez znacznika → `load` zwraca token, wywołuje dokładnie raz `delete` i `add` ze znacznikiem i `WhenUnlockedThisDeviceOnly`;
  2. drugi `load` nie migruje;
  3. nieudany `add` po `delete` → token zwrócony, flaga ponownego logowania ustawiona, błąd bez tokena;
  4. `save` na starym wpisie → `delete`+`add`, a na nowym → `update`;
  5. `remove` bez zmian.
  - Skrypt: `scripts/bundle-app.sh debug "$SCRATCH"` bez zmiennej → `codesign -d -r- "$SCRATCH/PaneCord.app"` pokazuje `cdhash`, a nie samo `identifier`. Ścieżki z `PANECORD_CODESIGN_IDENTITY` root nie uruchamia (codesign przeszukałby Pęk kluczy). Sprawdza ją tylko przegląd kodu, a uruchamia użytkownik.
- **Regresje:** `SessionTests` (przywracanie sesji, `AuthInvalid` usuwa wpis), pełna bramka.

### B2. Gateway: dekoder odporny na anulowanie, READY bez blokady, heartbeat (M)

- **Zakres:** `core/crates/pc-gateway/src/lib.rs`, gałąź READY w `core/crates/pc-ffi/src/lib.rs` (ok. 535–571).
  - H02: zastąpić `receive(&mut socket, &mut decoder)` strukturą `Inbound { socket, decoder: Option<Decoder>, in_flight: Option<JoinHandle<(Decoder, Result<GatewayPayload, Error>)>> }` z metodą `next()`, która jest odporna na anulowanie. Jeśli istnieje `in_flight`, metoda czeka na ten sam uchwyt (`&mut JoinHandle`). Jeśli nie, pobiera ramkę (`socket.recv` opiera się na mpsc, więc jest odporne) i uruchamia dekodowanie. Dekoder i ramka nigdy nie giną po wygranej gałęzi `selection.changed()`. Udokumentować to w komentarzu.
  - H03: FFI potwierdza `ProjectionReady` od razu po `apply_ready` (konto + nawigacja). `user_settings()` przenieść do zadania uruchomionego z `rt().spawn`, które zostaje przerwane razem z sesją (`AbortOnDrop` lub `select!` na `stop`) i stosuje wynik tylko wtedy, gdy epoka huba się nie zmieniła. Po zastosowaniu emituje `AccountInvalidated`. W gateway czekanie na `ProjectionReady` ma być w `select!` razem z `heartbeat.0` i stopem.
  - M01: odpowiedź na op 1 od serwera wysyła heartbeat **bez** ustawiania `awaiting_ack`. Tylko cykliczny tick ustawia i sprawdza tę flagę, a op 11 ją czyści.
- **Akceptacja (nowe testy):**
  1. `pc-gateway`: testowy hook dekodowania z barierą (`#[cfg(test)]`, np. `Decoder` z `std::sync::Barrier`). Zmiana selekcji w trakcie dekodowania → dispatch tej ramki dociera dokładnie raz, kolejna ramka zstd dekoduje się poprawnie i nie ma `Error::Protocol` ani reconnectu.
  2. `pc-ffi`: READY z gildiami bez folderów i fałszywy HTTP, który dla `user_settings` nigdy nie odpowiada → przychodzi `Connected` i `GuildListInvalidated`, następny `MESSAGE_CREATE` jest przetwarzany. Przy `tokio::time::pause` i przesunięciu czasu o ponad 2 interwały z ACK skryptu sesja nie kończy się `Heartbeat`.
  3. op 1, potem tick przed ACK → brak `Error::Heartbeat`. Prawdziwy brak ACK przez pełny interwał nadal daje błąd (istniejący `heartbeat_requires_ack_and_carries_latest_sequence` zostaje zielony).
  4. `shutdown` w trakcie zawieszonego `user_settings` → zadanie zakończone, brak późnego `AccountInvalidated`.
- **Regresje:** `identify_ready_resume_and_auth_failure`, `member_subscription_tracks_selection_and_replays_after_resume`, `cancellation_ends_blocked_receive_and_closes_socket`.

### B3. Epoki, tombstones i spójność REST/gateway (M)

- **Zakres:**
  - `pc-store/src/cache.rs`: per kanał `mutated: HashMap<u64 /*msg*/, u64 /*mark*/>`, licznik `mark` i ograniczone `tombstones` (np. ostatnie 1024 ID na kanał). Dodać `epoch`.
    - `begin_snapshot(channel) -> SnapshotTicket { epoch, channel, mark }`.
    - `merge_snapshot(ticket, page, is_open) -> Vec<Message>`: pomija ID z tombstones; dla ID zmienionych przez gateway po `ticket.mark` zwraca wersję z cache; wstawia do cache tylko wtedy, gdy `ticket.epoch == epoch && is_open`.
    - `reset()` czyści wszystko i zwiększa epokę.
  - `pc-ffi`: `channel_messages` (ok. 875–902) korzysta z biletu i projektuje wynik scalenia, a nie surową stronę REST. Gałąź READY (tylko READY, nie RESUMED) wywołuje `messages.reset()` w tym samym miejscu, w którym `navigation.apply_ready` publikuje nową epokę.
  - Swift `AppSession.consume`: obsłużyć `.reset` oraz zmianę `batch.epoch` jako reset, wywołując `AppModel.handleSessionReset()`. Metoda usuwa timeline'y niewybranych kanałów, a dla wybranego wywołuje `ChannelTimeline.resync()`. `resync()` zwiększa generację (wyniki `loadOlder`/`refreshLatest` sprzed resetu są odrzucane) i pobiera najnowszą stronę. Jeśli najstarsze ID strony jest większe niż najnowsze znane, zastępuje zawartość stroną (dziura), a w przeciwnym razie scala. Kotwica przewijania zostaje bez zmian, chyba że użytkownik był na dole.
  - M13 (`ChannelTimeline.swift:206–218`): po echu z gatewaya pending jest zakończone. Późny błąd REST nie oznacza wiadomości jako failed, a późny sukces nie nadpisuje wiersza, który już ma to ID.
- **Poza zakresem:** pełne okno w Rust, SQLite, prefetch. Utrata częściowych aktualizacji dla wierszy starszych niż limit 1500 zostaje jako znane ograniczenie (rozwiązuje je limit okna w B6). Wpisać to do `status.md`.
- **Akceptacja:**
  - Testy `cache.rs`:
    1. bilet → `MESSAGE_DELETE` → scalenie strony z tym ID → ID nieobecne w wyniku i w cache;
    2. bilet → edycja → scalenie starej strony → zwrócona edytowana treść, a późniejsza reakcja daje upsert z edytowaną treścią;
    3. zamknięty kanał przy scalaniu → cache pusty;
    4. `reset()` → cache pusty, stary bilet nie wstawia.
  - Test `pc-ffi` z HTTP blokowanym `oneshot`: `open_channel` → `channel_messages` w toku → skrypt WS `MESSAGE_DELETE` → zwolnienie HTTP → wynik bez usuniętego ID.
  - Testy Swift (`SessionTests`/`MessageMutationRaceTests`):
    1. Reset z dziurą → timeline równy najnowszej stronie;
    2. `loadOlder` w toku przed resetem → wynik odrzucony;
    3. echo → edycja → sukces REST zachowuje edycję;
    4. echo → błąd REST → brak stanu failed.
- **Regresje:** istniejące testy tombstones i wyścigów edycji w Swift, `NavigationRaceTests`.

### B4. Higiena sesji i ochrona konta (M)

**Weryfikacja lokalna części HTTP (2026-11-12):** `cargo test -p pc-http` (24 testy), `cargo fmt --check`, `cargo clippy --all-targets --all-features -- -D warnings`, `cargo test --all-features`, `build-core.sh`, build/test obu pakietów Swift oraz `git diff --check` przeszły. Testy sieciowe pozostały pominięte; bez konta, Keychaina i uruchamiania aplikacji. Bez zmian API mostka. Istnieją ostrzeżenia CLT o ścieżkach linkera i deprecacji `Text + Text`. Pozostały zakres B4 poniżej został zaimplementowany lokalnie; własność obserwatorów i debounce mają injectable seam, a probe/ACK/reconnect/shutdown test z zatrzymanym czasem. Nie przeprowadzono ręcznego sleep/wake ani testów żywej sieci. Pełna bramka lokalna przeszła: 86 testów Rust (+1 network ignored), 85 aplikacji i 5 mostka (2 opt-in pominięte), fmt/strict Clippy, build-core, oba buildy Swift i diff check.

- **Zakres:**
  - M02: `AppSession` poprzez `SessionLifecycle` rejestruje `NSWorkspace.didWakeNotification` i `NWPathMonitor`, z debounce 2 s, i przekazuje je do `core.system_event`. W Rust `system_event` wysyła do gatewaya sygnał „probe” (`watch`). Gateway natychmiast wysyła heartbeat. Bez ACK w ciągu 5 s następuje `Error::Reconnect` (resume). Z ACK nic się nie dzieje.
  - M06: w kluczu trasy `pc-http` zastąpić ID niebędące major (np. message ID) placeholderem. Usuwać nieaktywne `route_gates`/`buckets` (brak oczekujących i ostatnie użycie > 10 min albo limit liczby wpisów).
  - Bezpiecznik błędnych żądań (część M04): w `pc-http` przesuwne okno 10 min liczące 401, 403 i 429 bez `scope=shared`. Po osiągnięciu lokalnego konserwatywnego progu 100 żądania inne niż logout zwracają `CoreError::RateLimited` z czasem odblokowania, a UI pokazuje to w istniejącym stanie błędu. Reset następuje po upływie czasu.
  - L03: hooki `-PaneCordDebug*` (`RootView.swift:157`, `MessageListView.swift:124,284,295`) działają tylko w trybie mock i w `#if DEBUG`. `debug_http_status` przyjmuje tylko `https` (bez nagłówków, bez tokena), co jest zgodne z opcjonalnym testem mostka.
- **Akceptacja:**
  - Testy z zatrzymanym czasem: probe → heartbeat wysłany; brak ACK przez 5 s → resume (op 6), a z ACK → brak reconnectu.
  - `pc-http`: 1000 różnych message ID → liczba gate'ów ograniczona. 100 odpowiedzi 403 → kolejne żądanie odrzucone lokalnie bez wywołania transportu. 429 `shared` nie jest liczone. Po upływie okna ruch jest wznowiony.
  - Swift: pozostałe testy przechodzą, a wybudzenie w testach jest symulowane przez fałszywy service.
- **Regresje:** istniejące testy limitera, cancel HTTP i mostka.

### B5. Bezpieczne linki, spoilery i uczciwość UI (M)

**B5 częściowo — linki zaimplementowane lokalnie (2026-11-12):** Swift build obu pakietów, 89 testów aplikacji i 5 mostka oraz `git diff --check` przechodzą. czysta `URLOpenPolicy`, wspólny terminalny router i root `OpenURLAction`, także osobne korzenie AppKit (wiersze i viewer). Walidowane http/https, mailto z natywnym potwierdzeniem; file/custom/javascript/data, credentials i niepoprawne hosty są odrzucane bez systemowego fallbacku. Markdown przekazuje dostępne etykiety z runów; embed/component przekazuje etykietę. Ukryty host wymaga potwierdzenia z rzeczywistym hostem. Rozbite runy mogą powodować ostrożne dodatkowe potwierdzenie; URL bez metadanych etykiety przechodzi tylko walidację, więc nie deklarujemy pełnego wykrywania maskowania. Mock playback i lokalny Save pozostają odrębnymi akcjami. Spoilery, cache/logout, martwe kontrolki i edycja Shift/Option-Return pozostają poza tą implementacją. Bez uruchamiania aplikacji, przeglądarki, sieci, konta, Keychaina i screenshotów; light/dark/VoiceOver wymagają ręcznej kontroli.

Zależy tylko od B0. Może iść równolegle z B2–B4, jeśli root ma przepustowość.

**Stan lokalny 2026-11-12:** H10/M12 oraz podpartia M15/M17 ukończone w implementacji. L04 jest zaimplementowane lokalnie z testami mutacji aktywnego bufora i polityki Return. Kryteria ręczne light/dark i technologii asystujących nie zostały wykonane. Konserwatywne zachowania: spoiler wewnątrz etykiety ukrywa cały link; auto-embedy przy źródle ze spoilerami wymagają osobnego reveal; potencjalnie ucięty excerpt ukrywa niezamknięty spoiler. Szczegóły i ograniczenia: architecture/status.

- **Zakres:**
  - H10: jedna `URLOpenPolicy` (czysta funkcja i testy) zainstalowana jako `.environment(\.openURL, …)` w `RootView`. Wszystkie bezpośrednie `NSWorkspace.shared.open(` (`MessageContent.swift:121`, `MessageAttachments.swift:348,562`, `MessageMedia.swift:425,490`) przechodzą przez nią. Dozwolone `http`/`https`. `mailto` wymaga potwierdzenia. `file`, `javascript`, `data` i schematy własne są odrzucane. Dla zamaskowanych linków, gdy tekst różni się od hosta, pokazujemy natywny alert z prawdziwym hostem.
  - M15: parsowanie `||spoiler||` w tekście, okładka spoilera dla załączników niebędących obrazami, a treść przed odsłonięciem jest `accessibilityHidden` (nie jest montowana).
  - M12: cache mediów z przestrzenią nazw konta. Wylogowanie usuwa katalog dyskowy i pamięć, zamyka podgląd. Wygaśnięcie sprawdzamy przed odczytem z dysku.
  - M17: martwe kontrolki (upload, gift, emoji, Add Server, mic i deafen) są wyłączone z podpowiedzią „Not available yet”. Styl szkła bez zmian.
  - L04: Shift/Option-Return w edycji zmienia `editState.draft` w pozycji kursora.
- **Akceptacja:**
  - Testy `URLOpenPolicy`: tabela schematów i hostów oraz zamaskowany link.
  - Test, że root `OpenURLAction` przekierowuje do polityki.
  - Testy parsera spoilerów (zagnieżdżenie z kodem i linkiem, niezamknięte `||`).
  - Test wylogowania: katalog cache dla konta pusty, pamięć wyczyszczona (fałszywy katalog w temp testu).
  - Test edycji z Shift-Return.
  - Mock bundle w trybie jasnym i ciemnym: wyłączone kontrolki są czytelne i mają podpowiedź.
- **Regresje:** `MediaRenderingTests`, `ReplyComposerTests`.

### B6. Granice pamięci i przyrostowa lista (M/L, dzielić na B6a i B6b)

**Przygotowanie zintegrowane:** signposty bez danych użytkownika, DEBUG+mock stress oraz opt-in harness. Wyniki i ograniczenia w [performance.md](performance.md). Scenariusz 10k wiadomości/300 reakcji daje 301 commitów timeline, 4 pełne reloady i 500 pomiarów wysokości; 17,21 s fazy zmian kontra 0,74 s aktualizacji tabeli w Debug. To pomiar procesu testowego bez okna, nie dowód 120 Hz ani RAM aplikacji. Pierwszy eksperyment zaimplementowany: jeden commit na paczkę uporządkowanych operacji wiadomości. Identyczny scenariusz daje 4 commity zamiast 301 i fazę reakcji 0,31 s zamiast 17,21 s (Debug, osobne przebiegi procesu testowego; szczegóły w performance.md). Przyrostowa tabela i wersjonowany cache wysokości są zaimplementowane (scenariusz: 1 pełny reload zamiast 4, pomiary wysokości nadal 500). LRU/limit okna oraz budżety mediów zintegrowano osobno; szczegóły w timeline-retention.md i media-budget.md. Pozostają ręczna weryfikacja przewijania/resize, EmojiStore, porcjowanie pobrań i analiza synchronicznego I/O dysku.

- **Przygotowanie (pierwszy commit):** `os_signpost` w `AppSession.consume`, w commicie timeline'u, w aktualizacji tabeli i w `sizeThatFits`. Mock preset `-PaneCordMockStress YES` (kanał z 10k syntetycznych wiadomości, paczki 100 reakcji). Wyniki przed i po w PR, mierzone na mocku, bez konta.
- **B6a (Swift, lista):**
  - H08: LRU timeline'ów w `AppModel` (np. 8; wybrany zawsze zostaje). Okno timeline'u ograniczone do limitu `MessageCache` (1500), przy przewijaniu w górę ponad limit zwalniamy najnowsze strony i doczytujemy je przy powrocie. Jeśli to za dużo jak na jeden PR, przynajmniej zatrzymać `loadOlder` na limicie z czytelnym stanem.
  - M07: diff po ID i rewizji, z `insertRows`, `removeRows` i `reloadData(forRowIndexes:)`, plus sąsiedzi przy zmianie grupowania.
  - M08 i P10: klucz wysokości `(id, revision, width, layoutVersion)`, gdzie `revision` to licznik zmian treści w timeline. Cache przycinany do żywych wierszy.
  - M19: `EmojiStore` na `NSCache`, `loading` czyszczone w `defer`.
- **B6b (media):**
  - H09: `NSCache` np. 64 MiB i wspólny budżet żywych klatek animacji.
  - M11: licznik konsumentów, anulowanie po odejściu ostatniego, globalny limit pobrań w toku.
  - P13: pobieranie porcjami (`bytes(for:)` z buforem 64 KiB albo `data(for:)` z limitem rozmiaru).
  - Reakcja na memory pressure (`DispatchSource.makeMemoryPressureSource`).
- **Akceptacja:**
  - Testy diffu: nowa wiadomość na dole → tylko wstawienie, reakcja → przeładowanie jednego wiersza, zmiana autora sąsiedniej → 2 wiersze, usunięcie → usunięcie wiersza.
  - Test LRU: dziewiąty kanał usuwa najstarszy niewybrany.
  - Cache wysokości po 1000 rewizjach tej samej wiadomości ma 1 wpis.
  - `URLProtocol` stub: anulowanie ostatniego konsumenta przerywa żądanie, pobieranie porcjami daje identyczne bajty, przekroczenie limitu rozmiaru daje błąd.
  - Budżet klatek nie jest przekraczany dla syntetycznego dużego GIF.
  - Signposty pokazują spadek liczby `sizeThatFits` na paczkę reakcji (liczby w PR).
- **Regresje:** kotwiczenie przy prepend i resize (istniejące testy), `MediaRenderingTests`, wizualnie mock w obu wyglądach (brak mrugania mediów przy reakcji).

### B7. Wąskie delty konta i kanały z READY (L, w dwóch PR)

- **Zakres:**
  - M03 i P15: magazyn kanałów w Rust zasilany przez READY i `CHANNEL_CREATE`/`UPDATE`/`DELETE` oraz `GUILD_CREATE`/`DELETE`. Nowa zmiana `ChannelsChanged { guild }`. Usunąć `GET /guilds/{id}/channels` ze ścieżki przełączania (`CoreDiscordClient.swift:49`) i z resolvera `in:` w wyszukiwaniu (`:207`). Aktywna selekcja usuniętego kanału przechodzi do stanu pustego.
  - M09: `PresenceChanged { user_ids }`, `PrivateChannelsChanged`, `MemberListChanged { guild, channel, generation }`, `ProfileChanged` zamiast `AccountInvalidated` dla tych eventów. Sortowanie DM tylko przy zmianie kolejności. Odczyty FFI wąskie, bez klonowania całego `AccountSnapshot`. W Swift łączenie zmian w jedną aktualizację na batch.
  - M14: obsłużyć `INVALIDATE`, generacja subskrypcji listy członków, spóźniona lista starego kanału jest odrzucana.
  - L01: usunąć `GET /users/@me` na starcie, jeśli READY daje ten sam rekord. Wcześniej sprawdzić to fixture'em.
- **Akceptacja:**
  - Rust: `PRESENCE_UPDATE` nie emituje `AccountInvalidated`, a `CHANNEL_DELETE` emituje `ChannelsChanged` i kanał znika z projekcji. Spóźnione `GUILD_MEMBER_LIST_UPDATE` ze starym `list_id` jest ignorowane. `INVALIDATE` czyści zakres.
  - Swift ze spy service: presence → 0 odczytów pełnej projekcji konta, usunięty wybrany kanał → stan pusty, przełączenie gildii → 0 wywołań REST kanałów.
- **Regresje:** `MemberProjectionTests`, `AccountPresentationTests`, `NavigationRaceTests`, `ThreadsTests`.

### B8. Uprawnienia, pełne ⌘K i nawigacja wyszukiwania (M)

- **Zależy od B7** (magazyn kanałów).
- **Zakres:**
  - P23 i M04: `permission_overwrites` w `pc-model`, role z READY i standardowy algorytm `VIEW_CHANNEL` (owner, admin, @everyone, role, member) w rdzeniu. Sidebar, ⌘K i wyszukiwanie widzą tylko widoczne kanały. Wątki dziedziczą widoczność rodzica.
  - P24: indeks ⌘K ze wszystkich gildii z READY, bez odwiedzania.
  - Nawigacja z wyszukiwania: `ChannelTimeline.loadAround(messageID)` (`GET messages?around=`, przez limiter, jedno żądanie na kliknięcie), przewinięcie i podświetlenie trafienia. Wyniki z wątków otwierają wątek. Resolver `from:` korzysta z tego samego indeksu użytkowników co podpowiedzi.
- **Akceptacja:**
  - Tabela testów uprawnień w Rust (minimum 8 przypadków, w tym deny @everyone i allow dla roli, deny dla membera nad allow roli, admin, owner).
  - Swift: ⌘K znajduje kanał nieodwiedzonej gildii, kliknięcie wyniku wyszukiwania → `loadAround` i zaznaczony wiersz, wynik w wątku otwiera wątek, sugestia `from:` członka gildii daje poprawne zapytanie.
- **Regresje:** `MessageSearchTests`, `ThreadsTests`.

### B9. Unread, wzmianki i ack (M/L)

- **Zależy od B7 i B8.**
- **Zakres:** read states z READY, liczenie unread i wzmianek w rdzeniu także dla zamkniętych kanałów (eventy `MESSAGE_CREATE` aktualizują licznik bez cache wiadomości), zmiana `Badges`. Ack: `POST …/ack` przez limiter, z debounce (np. 1 s), tylko gdy okno jest kluczowe, kanał widoczny i użytkownik jest na dole. Bez acków hurtowych. `AppModel.swift:289,347` zastąpić stanem z rdzenia.
- **Akceptacja:**
  - Rust: wiadomość w zamkniętym kanale zwiększa unread, wzmianka zwiększa licznik wzmianek, własna wiadomość nie zwiększa, `MESSAGE_ACK` czyści licznik, kanał niewidoczny według uprawnień nie jest liczony.
  - Swift: wybór kanału przy niekluczowym oknie nie wysyła ack, 10 szybkich wiadomości daje 1 ack.
- **Regresje:** `ChannelNotificationTests`.

### B10. Media: wideo, gifv i ruch (M)

- **Zależy od B6b.**
- **Zakres:**
  - L02: `playableURL` dla zdalnego wideo i gifv. Plik należący do odtwarzacza w cache konta, z limitem rozmiaru i tą samą polityką HTTPS i hostów oraz przekierowań. Gdy wideo jest za duże lub niedostępne, czytelny stan „niedostępne” i link zewnętrzny przez `URLOpenPolicy`.
  - M16: przy Reduce Motion GIF-y i gifv pokazują pierwszą klatkę z jawnym przyciskiem play, a przejścia nie są animowane. Reakcja na zmianę ustawienia w trakcie sesji.
  - M18: przyciski i `accessibilityAction` zamiast `onTapGesture` dla odsłaniania, podglądu i wideo.
- **Akceptacja:**
  - Stub `URLProtocol`: przekierowanie poza allowlistę jest odrzucane, za duży plik daje stan niedostępny, a wylogowanie usuwa pliki wideo.
  - Test polityki ruchu: Reduce Motion daje statyczną klatkę.
  - Mock bundle w trybie jasnym i ciemnym: wideo z mocka odtwarza się, a Full Keyboard Access otwiera podgląd (ręcznie, na mocku).
- **Regresje:** `MediaRenderingTests`.

### Później (poza tym planem, osobne decyzje)

Trwały cache konta (SQLite) i `client_state`/`capabilities` w IDENTIFY, prefetch, pełne okno wiadomości w Rust, M05 (rezerwacja według bucketu), M10 (podwójne parsowanie odpowiedzi), M20 (anulowanie pojedynczych odczytów), lokalizacja (L05), drugi review po B3/B4, a docelowo po B7.

## Decyzje użytkownika (root nie rozstrzyga sam)

1. **Wygoda podpisu kontra bezpieczeństwo:** czy po B1 akceptujesz pytanie o hasło po każdym rebuildzie przy podpisie ad-hoc, czy tworzysz lokalny certyfikat *Code Signing* (ręcznie, instrukcja w `development.md`)? Opcja z identifier-only DR nie wraca.
2. **Migracja istniejącego wpisu:** pierwsze uruchomienie po B1 poprosi o dostęp do starego wpisu (stary ACL), a potem odtworzy go z nowym ACL. Alternatywa to wylogowanie i ponowne zalogowanie QR. Testujesz to sam. Agent nie uruchamia aplikacji.
3. **Veil:** czy obowiązuje `DESIGN.md` (70%/35%) czy obecny kod (28–30%/12–18%)? Do decyzji nie zmieniamy ani jednego, ani drugiego.
4. **Próg bezpiecznika błędnych żądań** (domyślnie 100 na 10 min) i to, czy pokazywać go w UI jako osobny stan.
5. **ID dewelopera i notaryzacja** przed pierwszym publicznym buildem.

## Pierwsza partia roota

**B0 (zielone CI) i B1 (podpis + migracja ACL) jako dwa osobne PR.** Oba są małe, nie wymagają zmian w API mostka i nie dotykają konta. Kolejność wewnątrz: B0 najpierw, bo daje działającą bramkę CI dla B1 i kolejnych partii. Następnie B2, potem B3. B5 można wpiąć równolegle po B0.

### M12 / B5 media cache privacy (local implementation, 2026-11-12)

Validated sessions use fresh opaque media namespaces with no cross-account or cross-login reuse. Session teardown cancels pending media work, rejects late results, clears memory/signatures and removes its owned disk directory, and closes/releases the viewer. Expiry precedes cache reads. Legacy unscoped cache is retired without reading/importing/deleting it; crash leftovers are also never reused (retention details in architecture.md). Tests use temporary directories and injected synthetic downloads; no live account, network, Keychain, app launch or screenshots. B5 spoilers and unfinished controls, player-owned remote playback and broader media performance remain later work.

### B5 L04 — composer newline (local implementation, 2026-11-12)

The existing SwiftUI multiline TextField binds native `TextSelection`. Shift/Option-Return replaces the active compose/edit selection and restores a collapsed caret immediately after the newline without changing focus. The production mutation path is covered for start/middle/end, selected text, extended grapheme clusters, repeated insertion and compose/edit isolation. Selection is scoped to the exact text, channel and edit generation; native text writes and lifecycle changes invalidate it. Missing/stale selection falls back to the end. Plain Return retains send/save policy; marked-text Return is passed to the native field using a read-only check of the current NSTextView responder (no custom AppKit editor). Escape and reply/edit completion remain unchanged.

Native UI runtime, IME interaction, focus/caret delivery, light/dark, VoiceOver and Full Keyboard Access have not been manually verified. No app/browser launch, account, network or Keychain testing was performed.

L04 validation: both Swift packages build; app 105 tests and PaneCordCore 5 tests pass; `git diff --check` passes. Restoring the original compose-only append mutation makes the new cursor regression fail. Existing CLT linker search-path and `Text + Text` deprecation warnings remain. Rust checks were not rerun for this Swift-only change.
