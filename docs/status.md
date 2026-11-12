# Stan implementacji

Aktualizacja: **2026-11-12**, stan po integracji projekcji konta, mediów i półprzezroczystego interfejsu. To wersja rozwojowa. PaneCord **nie jest** kompletnym klientem Discorda i nie dorównuje oficjalnej aplikacji pod względem funkcji.

Dokument opisuje stan kodu. Plan długoterminowy jest w [`plan.md`](plan.md), a opis faktycznej architektury w [`architecture.md`](architecture.md) (EN).

Oznaczenia: **potwierdzone na żywo** to sprawdzone ręcznie przez użytkownika na prawdziwym koncie; **testy** to pokrycie testami automatycznymi na sztucznych transportach, bez prawdziwego konta.

---

## Działa

### Linki zewnętrzne — B5 częściowo
- Wspólna `URLOpenPolicy` i router dla markdownu, embedów, komponentów, załączników i mediów (również osobnego viewera). Walidowane http/https; mailto wymaga natywnego potwierdzenia. File/javascript/data/custom, credentials i niepoprawne hosty są odrzucane bez fallbacku systemowego.
- Etykiety markdownu dostępne w runach oraz etykiety embed/component uruchamiają potwierdzenie rzeczywistego hosta, gdy go ukrywają. Brak etykiety oznacza wyłącznie walidację URL; nie jest to pełny parser Discord markdown ani gwarancja rozpoznania każdego maskowania. Rozbite runy mogą potwierdzać ostrożniej.
- Mock playback i zapis przez lokalny Save panel pozostają osobnymi akcjami. Natywny alert ma Cancel jako domyślną akcję; wspólna blokada zapobiega reentrantnym otwarciom. Testy używają fake potwierdzenia/openera. Bez weryfikacji wizualnej, VoiceOver i żywych aplikacji. M12 (prywatność cache) oraz M15/M17 (spoilery i martwe kontrolki) są wdrożone lokalnie; L04 jest zaimplementowane lokalnie; ręczna weryfikacja UI pozostaje otwarta.

### Logowanie i sesja
- **Logowanie kodem QR** (potwierdzone na żywo). Normalny start pokazuje kod QR, a nie dane demonstracyjne. Kod skanuje się oficjalną aplikacją Discorda na telefonie i **zatwierdza logowanie na telefonie**. Aplikacja nie prosi o hasło ani o wklejenie tokena.
- Rust realizuje remote auth: klucz RSA-2048, OAEP SHA-256, nonce proof, weryfikację fingerprintu przed pokazaniem kodu, oczekiwanie na zatwierdzenie, wymianę biletu i odszyfrowanie tokena (testy). Wygaśnięcie kodu, anulowanie i żądanie CAPTCHA kończą się komunikatem i możliwością ponowienia. CAPTCHA nigdy nie staje się tokenem.
- Po zalogowaniu aplikacja sprawdza konto (`GET /users/@me`) i czeka do 40 s na READY. Dopiero wtedy zapisuje sesję w **pęku kluczy macOS** (na tworzeniu przekazuje `WhenUnlockedThisDeviceOnly`; file-based Keychain macOS nie egzekwuje tego atrybutu, ochronę zapewnia ACL aplikacji).
- **Błąd zapisu w pęku kluczy nie przerywa sesji.** Aplikacja działa dalej i ostrzega, że bezpieczny zapis nie został potwierdzony i przy kolejnym starcie może być wymagane logowanie (testy).
- **B1:** runtime odtwarza stare wpisy bez znacznika `acl-v2`, by zastąpić ACL; zwykły zapis nowego wpisu aktualizuje tylko token. Błąd migracji zachowuje token w pamięci, a błąd zapisu pokazuje istniejący banner. Testy fake backendu nie dotykają Keychaina; ACL/prompt na żywym systemie i podpis certyfikatem pozostają niesprawdzone. Bundle weryfikuje podpis i odrzuca DR z samym identifier.
- **Przywracanie:** kolejny start używa zapisanej sesji bez kodu QR. Przy braku sieci zapisana sesja zostaje, a „Spróbuj ponownie” łączy się nią ponownie (testy).
- **Cofnięcie autoryzacji:** zamknięcie gatewaya kodem 4004 albo odpowiedź REST 401 usuwa zapisaną sesję, anuluje oczekujące żądania i wraca do logowania z wyjaśnieniem (testy).
- **Wylogowanie** (**Konto → Wyloguj się**): anuluje oczekujące żądania, zatrzymuje klienta, w tle *próbuje* wylogować sesję po stronie Discorda (`POST /auth/logout`, limit 5 s, wynik ignorowany) i niezależnie od sieci usuwa sesję z pęku kluczy. Zdalne wylogowanie nie jest gwarantowane, lokalne usunięcie tak, chyba że pęk kluczy zwróci błąd (wtedy aplikacja go pokazuje).
- Ruch sieciowy idzie przez efemeryczne `URLSession` (bez cache, cookies i magazynu poświadczeń).

### Konto i czat tekstowy
- **Wczytywanie prawdziwych danych** (potwierdzone na żywo): serwery z READY, kanały pobierane przy otwarciu serwera, lista DM-ów i stronicowana historia wiadomości tekstowych (po 50).
- **Nowe wiadomości na żywo:** `MESSAGE_CREATE` z gatewaya trafia do aktualnie otwartego kanału. Wiadomość, która przyjdzie w trakcie pobierania historii, nie znika po odpowiedzi REST. Powrót do kanału odświeża najnowsze okno (testy).
- **Wysyłanie tekstu** z nonce i `enforce_nonce`: wiadomość optymistyczna, dopasowanie po nonce, oznaczenie błędu i ponowienie (testy na sztucznym serwerze; osobnego potwierdzenia na żywo nie odnotowano).
- Gateway: zstd-stream, heartbeat z jitterem, resume z walidacją adresu, reconnect z backoffem, obsługa kodów zamknięcia 4004/4007/4009/4010–4014 (testy).
- REST: rate limiting per trasa, bucket i globalny, zwracanie `RateLimited` zamiast długiego czekania, brak ponawiania nieudanych POST-ów na poziomie transportu (testy).

### Interfejs
- Natywny układ SwiftUI (`NavigationSplitView`: szyna serwerów, kanały, czat, inspektor listy członków), wygląd jasny/ciemny/systemowy, gęstość wiadomości, szybki przełącznik ⌘K po wczytanych kanałach.
- Lista wiadomości na `NSTableView` z wierszami SwiftUI (`NSHostingView`), cache wysokości i zachowaniem pozycji przy doładowywaniu historii. Grupowanie po autorze i czasie, separatory dni.
- Nagłówek sidebara w pasku tytułu: nazwa serwera (lub „Direct Messages”) obok przycisków okna i szklane menu „⋯” (Mark as Read, Copy Server ID; zaproszenia, powiadomienia i opuszczanie serwera są wyłączone do czasu obsługi w rdzeniu). Pod nim pole „Find or start a conversation”, które otwiera szybki przełącznik (⌘K).
- Etykieta nazwy serwera/folderu przy najechaniu na szynę serwerów (jedna szklana etykieta przesuwana między ikonami).
- **Tryb demonstracyjny:** `PaneCord -PaneCordMock YES` (albo `PANECORD_MOCK=1`) uruchamia interfejs na `MockDiscordClient`, bez pęku kluczy i sieci. Służy do zrzutów ekranu i sprawdzania UI.

---

## Zintegrowane w bieżącym buildzie; czeka na sprawdzenie na prawdziwym koncie

Te elementy są podłączone do `pc-ffi`, `CoreDiscordClient` i aktualizacji UI. Testy sprawdzają projekcję i renderowanie modeli; porównanie z pełnym kontem użytkownika wymaga uruchomienia nowego buildu.

- **`pc-account`** (Rust): projekcja konta z READY, READY_SUPPLEMENTAL i eventów: foldery serwerów (stare ustawienia i pole 14 ustawień proto), kolejność DM-ów, obecność i aktywności, ikony serwerów, częściowe aktualizacje użytkownika. Ma testy i eksport przez UniFFI (`account_projection`, `projected_user(s)`) oraz aktualizacje `AccountInvalidated`.
- **`MediaPipeline`** (Swift): avatary i ikony z CDN Discorda, tylko w pamięci, z allowlistą hostów, limitem rozmiaru, downsamplingiem i limitem współbieżności. Prawdziwa sesja otrzymuje adresy CDN z Rusta; inicjały pozostają fallbackiem przy braku lub błędzie obrazu. Pobieranie ma limit rozmiaru sprawdzany podczas odbioru, a przekierowania są ograniczone do CDN.
- **Półprzezroczysty interfejs Liquid Glass** (`Translucency.swift` i zmiany widoków), zintegrowany z głównym widokiem (sidebar bardziej przezroczysty niż czat).

Użytkownik potwierdził, że brak avatarów, ikon, folderów, kolejności DM i obecności to obecny priorytet. Ta lista to dokładnie zakres powyższych prac.

---

## Elementy interfejsu bez działania w prawdziwej sesji

Interfejs powstał najpierw na danych mock. Część kontrolek nadal nic nie robi albo działa tylko na danych demonstracyjnych (`MockDiscordClient`, używany w testach). **Ich obecność nie oznacza obsługi funkcji.**

- **Puste przyciski:** w kompozytorze „Upload a file”, „Send a gift” i „Emoji”.
- **Niedostępne kontrolki:** mikrofon/deafen, upload/gift/emoji, Add Server i voice play są wyłączone z podpowiedzią. Nie ma obsługi voice.
- **Tylko mock:** interakcje reakcji, wskaźnik „pisze…” (symulowany wyłącznie dla mocka), liczniki nieprzeczytanych i wzmianek. Znaczniki nieprzeczytanych nie są jeszcze wyliczane. Lista członków jest podłączona jako częściowe okno pierwszych 100 pozycji; nie oznacza pełnej synchronizacji całej gildii.
- **Wyszukiwanie wiadomości:** prawdziwy klient jest podłączony do HTTP i FFI. Wyniki zawierają wyłącznie trafienia, paginacja liczy grupy odpowiedzi serwera, a oczekiwanie na indeksowanie jest ograniczone i anulowalne. Filtry przyjmują ID; nazwy użytkowników są rozwiązywane tylko z bieżącego użytkownika i odbiorców DM. Niejednoznaczna lub nieznana nazwa powoduje komunikat. Kliknięcie wyniku otwiera kanał, ale nie ładuje jeszcze okna wokół znalezionej wiadomości. Endpointy nie zostały zweryfikowane na żywym koncie. Lupa rozwija pole; utrata fokusu je zwija, zachowując zapytanie i wyniki. Układ po prawej i zwijanie po utracie fokusu kompilują się, ale wymagają jeszcze sprawdzenia wizualnego.

- **Markdown:** minimalny renderer w Swifcie (tekst i bloki kodu). Crate `pc-markdown` jest pusty.

---

## Brakujące funkcje i niedokończone operacje API

- **Logowanie:** brak logowania hasłem i MFA (`PaneClient.login` zwraca `NotImplemented`), brak CAPTCHA w aplikacji. QR wymaga zalogowanej aplikacji mobilnej.
- **Wiadomości:** brak dodawania reakcji z UI, uploadu załączników, ankiet, forów, ack i read states. Własne wiadomości można edytować i usuwać z menu; operacje mają testy deterministyczne, ale nie sprawdzono ich na żywym koncie. Odpowiedź z menu wiadomości ma podgląd, anulowanie i przekazuje `reply_to`; nie sprawdzono jej na żywym koncie. Obrazy, embedy, naklejki i reakcje są renderowane; aktualizacje i usunięcia z gatewaya są przekazywane do osi czasu. Aktywne wątki można otwierać, archiwalne nie są obsługiwane.
- **Strumień zmian:** typy `Badges`, `Typing`, `TokenRefreshed`, `ChannelListInvalidated` oraz operacje `Pending*`/`WindowReplaced` istnieją w API, ale nic ich jeszcze nie emituje. `Remove` jest emitowane po usunięciach gatewaya. Lista serwerów i prezentacja konta aktualizują się po eventach; lista kanałów gildii wymaga jeszcze pełnej synchronizacji.
- **Stan i cache:** brak trwałego cache SQLite, uprawnień i widoczności kanałów (kanały są filtrowane tylko po typie), pełnej listy członków i subskrypcji wszystkich zakresów dużych gildii, pełnej synchronizacji kanałów po READY. Okno wiadomości trzyma Swift, a nie rdzeń, jak zakłada kontrakt v2.
- **Cykl życia:** rzeczywista sesja posiada obserwator wybudzenia NSWorkspace i NWPathMonitor. Wybudzenie lub przejście offline → online po debounce 2 s trafia do `system_event`; heartbeat probe ma limit 5 s na ACK, potem reconnect/resume. Pierwszy snapshot sieci i zmiany interfejsu przy zachowanym połączeniu nie uruchamiają probe. Stop usuwa obserwatory i anuluje oczekujące zadania. Aplikacja nie wywołuje `init_logging`, więc nie ma pliku logów.
- **Poza zakresem obecnej wersji:** voice, video, screen share, powiadomienia macOS, znajomi i relacje, moderacja, multi-account, ustawienia konta.
- **Dystrybucja:** aplikacja jest podpisana lokalnie ad hoc. Nie ma podpisu Developer ID, notaryzacji, DMG ani auto-update.

---

## Tożsamość klienta i bezpieczeństwo konta

- Rdzeń **nie udaje Safari**. IDENTIFY wysyła jawne właściwości (`browser: "PaneCord"`), REST używa `User-Agent` PaneCord, bez `X-Super-Properties`. IDENTIFY nie wysyła capabilities, `client_state` ani presence.
- Zgodności fingerprintu TLS `URLSession` z Safari **nie zmierzono**. Decyzja D4 w planie pozostaje hipotezą.
- Lokalny bezpiecznik REST zatrzymuje kolejne zwykłe żądania po 100 odpowiedziach 401/403/429 w przesuwnym oknie 10 min (429 `scope=shared` jest pomijane). To konserwatywny próg PaneCord, a nie próg serwera Discorda. Istniejące UI `RateLimited` otrzymuje czas do zwolnienia budżetu; best-effort logout pozostaje dostępny. Testy syntetyczne, bez konta.
- Klienty firm trzecich naruszają warunki Discorda. Nic w kodzie nie gwarantuje, że konto nie zostanie oznaczone; używasz na własne ryzyko.

---

## Historia weryfikacji

- Prawdziwe połączenia bez autoryzacji Swift `URLSession` → UniFFI → Rust → Discord: skompresowane HELLO i uzyskanie kodu QR. Testy opt-in: `PANECORD_NETWORK_TESTS=1 ./scripts/swiftw test --package-path app/PaneCordCore`.
- Test protokołu QR z szyfrowanym wyzwaniem, biletem i tokenem; odrzucenie błędnego fingerprintu; CAPTCHA nie staje się tokenem; anulowanie.
- Test sesji Swift z kontrolowanym serwerem: przywrócenie sesji → konto → serwer → kanał → historia → lokalne wylogowanie; błąd zapisu w pęku kluczy; cofnięcie autoryzacji; przywracanie bez sieci.
- Projekcja konta: foldery z protobuf/legacy, kolejność DM, częściowe obecności, avatar/icon URL przez FFI. Publiczny obraz CDN pobrano, zdekodowano i sprawdzono cache w teście sieciowym.
- Testy regresji: powrót do kanału, równoległa nawigacja, wiadomość z gatewaya podczas pobierania historii, anulowanie oczekujących POST-ów i limitów po wylogowaniu.
- Wstępny błąd nonce proof (odsyłanie skrótu zamiast surowych odszyfrowanych bajtów w base64URL) odtworzono na serwerze Discorda, zablokowano testem i naprawiono. Po poprawce prawdziwy handshake QR przechodzi.
- Ekran logowania uruchomiono i obejrzano w natywnym oknie macOS.
- Council: Sol wskazał cztery błędy w nawigacji, historii i anulowaniu; poprawiono je i dodano testy. Opus nie znalazł błędów w kryptografii QR. Zgłoszone problemy z pękiem kluczy, cofnięciem tokena, ponawianiem i błędami UI poprawiono.
- Użytkownik potwierdził na prawdziwym koncie udane logowanie QR i wczytanie wiadomości.

Polecenia testów opisuje [`development.md`](development.md#tests-and-checks). Liczby testów celowo nie są tu podawane, bo szybko się dezaktualizują.

---

## Jak aktualizować ten dokument

Po integracji `pc-account`, `MediaPipeline` albo nowego interfejsu przenieś odpowiednie punkty z „W toku” do „Działa”, usuń je z listy „bez działania” i zaktualizuj datę oraz commit na górze. To samo zrób w sekcji „Account and media integration” w [`architecture.md`](architecture.md#account-and-media-integration). Pisz „potwierdzone na żywo” tylko wtedy, gdy ktoś faktycznie sprawdził to na prawdziwym koncie.


Media wiadomości obejmują obrazy, animacje, załączniki i podglądy embedów. Zdalne odtwarzanie wideo w aplikacji jest obecnie wyłączone; niektóre linki wideo można otworzyć zewnętrznie. Mock zawiera lokalne demonstracyjne wideo. Pobieranie mediów ma ograniczenia rozmiaru i listę dozwolonych hostów Discord; nie zweryfikowano odtwarzania ani wydajności na żywym koncie.

Active guild threads can be opened from the channel toolbar. The list is scoped to the current parent channel and loads on demand; archived threads and pagination remain future work.

- **Ustawienia kanału:** przycisk powiadomień odczytuje i zmienia poziom oraz wyciszenie dla kanałów serwera; DM nie są obsługiwane. Nie oznacza to obsługi systemowych powiadomień macOS.

## Najnowsza partia lokalna

Odpowiedzi i wyszukiwanie mają testy deterministyczne. Projekcja listy członków w `pc-account` obsługuje sparse SYNC/INSERT/UPDATE/DELETE, nicki, avatary i role. Swift odczytuje pasujący do kanału snapshot przez FFI i odświeża go po unieważnieniu danych konta. Panel oznacza ładowanie i częściowe dane; nieznana obecność nie jest klasyfikowana jako online. Subskrypcja opcode 37 obejmuje pierwsze 100 pozycji wybranego kanału. Nie sprawdzono jej na żywym koncie; protokół użytkownika jest niestabilny, a spóźnione pierwsze zdarzenie poprzedniego kanału w tej samej gildii nie ma jednoznacznego identyfikatora korelacji.

### Toolbar i wyszukiwanie
Przyciski kanału i lupa są przy prawej krawędzi okna. Pole po rozwinięciu przejmuje fokus; utrata fokusu zwija je, chyba że zawiera zapytanie z otwartymi wynikami. Escape lub wyczyszczenie zapytania zamyka wyniki i zwija pole. Sprawdzone wizualnie w osobnym bundle mock (jasny/ciemny wygląd, sidebar, inspektor, zmiana rozmiaru); bez testowania na prawdziwym koncie.

### B2 — gateway lifecycle (local verification)

The gateway retains an in-flight zstd decode across selection changes. READY account/navigation projection stays ordered with dispatches; fallback settings HTTP runs separately, is cancelled and joined with the session, and applies only in its originating navigation epoch. The projection acknowledgement gates member subscription replay while socket control frames and heartbeat supervision continue. Server-requested heartbeats do not start the periodic ACK deadline. Synthetic regression tests cover decoder cancellation, pending settings/shutdown and heartbeat timing; no live-account verification was performed. B1 credential migration remains pending.

### B3 — spójność historii i resetu (testy syntetyczne)

- Historia REST używa biletu epoki, generacji cache kanału i znacznika mutacji. Zmiany gatewaya po rozpoczęciu żądania wygrywają; ostatnie 1024 usunięte ID na kanał są tombstones. Zamknięcie, ewikcja kanału i świeże READY unieważniają stare bilety. READY czyści cache wiadomości; RESUMED go zachowuje.
- Swift obsługuje Reset/zmianę epoki: usuwa nieaktywne timeline'y, unieważnia starszą paginację i ponownie pobiera najnowszą stronę wybranego kanału. Rozłączone okno historii zastępuje nową stroną; nakładające się okna scala. Aktualizacja zachowuje kotwicę przewijania, jeśli widok nie był na dole.
- Echo wysłanej wiadomości kończy pending: późny sukces/błąd REST nie usuwa nowszej edycji ani nie oznacza potwierdzonej wiadomości jako failed.
- Ograniczenia: częściowe aktualizacje dla wiadomości poza limitem 1500 wierszy cache mogą zostać utracone; tombstones są ograniczone do 1024 ID na kanał. Brak SQLite/pełnego okna w Rust. Bez weryfikacji na żywym koncie i bez wizualnej kontroli przewijania w tej partii.

### B4 — limiter HTTP i higiena cyklu życia (lokalnie)

- Klucze tras normalizują numeryczne ID wiadomości, zachowując metodę, pozostałą ścieżkę i major channel/guild ID. Rejestr zachowuje najwyżej 1024 bramki/mapowania tras i 1024 aktywne deadline'y. Nieaktywne wpisy bez cooldownu wygasają po 10 min (sprzątanie przy ruchu, do raz na minutę), a przy pełnym budżecie mogą zostać usunięte wcześniej. Aktywne/oczekujące żądania zachowują tę samą bramkę przez wszystkie retry.
- Pełny rejestr chronionych tras odrzuca nowe trasy lokalnym `RateLimited` (konserwatywne 10 min). Nadmiar różnych aktywnych bucket cooldownów przechodzi w konserwatywny cooldown globalny. Cooldowny nie są skracane przez ewikcję.
- Bezpiecznik przechowuje najwyżej 100 timestampów. Odpowiedzi już wysłanych żądań mogą przedłużyć pauzę; nie są anulowane przez samo przekroczenie progu. Anulowanie sesji nadal przerywa transport, kolejkę i oczekiwanie na cooldown.
- Pozostała część B4: lifecycle wake/network i ograniczenie hooków debug zaimplementowane lokalnie. Hooki `-PaneCordDebug*` wymagają DEBUG i jawnego mock mode. Bezpieczne opt-in probe mostka pozostają; HTTP akceptuje tylko HTTPS bez credentials i wysyła bez nagłówków/tokena. Permission projection i rezerwacja współbieżności według wspólnego bucketu (M05) pozostają poza tą partią.

Weryfikacja pozostałej części B4 (2026-11-12): Rust workspace fmt, strict Clippy i wszystkie testy (86 passed, 1 network ignored); `build-core.sh`; build/test `app/PaneCordCore` (5 testów, 2 opt-in pominięte) i `app` (85 testów); `git diff --check`. Nowe regresje: paused-time probe/ACK/timeout/resume/shutdown, ownership/deinit i spóźnione callbacki obserwatora, debounce z kontrolowaną bramką, brak początkowego network storm oraz DEBUG/mock guard. Bez konta, Keychaina, uruchamiania aplikacji, screenshotów i testów zewnętrznej sieci. Nadal występują ostrzeżenia CLT o ścieżkach linkera oraz istniejąca deprecacja `Text + Text`.

### M12 / B5 media cache privacy (local implementation, 2026-11-12)

Validated sessions use fresh opaque media namespaces with no cross-account or cross-login reuse. Session teardown cancels pending media work, rejects late results, clears memory/signatures and removes its owned disk directory, and closes/releases the viewer. Expiry precedes cache reads. Legacy unscoped cache is retired without reading/importing/deleting it; crash leftovers are also never reused (retention details in architecture.md). Tests use temporary directories and injected synthetic downloads; no live account, network, Keychain, app launch or screenshots. B5 spoilers and unfinished controls are now implemented locally (see below); player-owned remote playback and broader media performance remain later work.

Validation for M12: Swift build/test for `app/PaneCordCore` (5 tests, including 2 opt-in skips) and `app` (94 tests), plus `git diff --check`. Five media privacy regressions cover memory clearing/session ownership, expired disk access, switching accounts during an uncooperative download, logout before a pending disk write, and caller cancellation. Session fixtures inject disk-disabled pipelines. Viewer dismissal and player teardown were reviewed and compiled; native window/playback behavior was not exercised. Existing CLT linker-path and `Text + Text` deprecation warnings remain.


### M15/M17 / B5 spoilery i niedostępne kontrolki (lokalnie, 2026-11-12)

- Tekst `||spoiler||` ma osobną, zredagowaną prezentację: ukryty tekst, emoji i docelowe URL nie trafiają do Text, zaznaczania/kopiowania ani etykiet linków. Odsłonięcie inline używa natywnego linku tekstowego, a bloki i wszystkie rodzaje załączników — natywnego Button. Kod, escaped/unclosed delimiters i granice linków mają regresje. Spoiler w etykiecie ukrywa cały link. Renderer pozostaje minimalny; pełny markdown/AST i formatowanie przecinające granice spanów nie są ukończone.
- Lazy gate nie montuje ukrytych obrazów, plików, audio/voice, wideo, załączników forward i komponentów ani ich nazw/alt text, odtwarzaczy i akcji pobierania. Automatyczne embedy przy źródle zawierającym spoiler są konserwatywnie odsłaniane osobno. Reply/search mają redakcję spoilerów, a search ukrywa nazwy spoilerowych załączników. Potencjalnie ucięty reply excerpt ukrywa także niezamknięty spoiler.
- Ujawnienie jest chwilowe i rozdzielone po channel+message+treści. Widoczny wiersz i pomiar wysokości dzielą stan; reveal odświeża wysokości z kotwiczeniem scrolla. Edycja załącznika/tekstu/poddrzewa komponentu nie dziedziczy starego reveal. Zniknięcie wiadomości z bieżącego okna usuwa jej stan; po powrocie może być ponownie ukryta.
- Upload/gift/emoji, Add Server, mic/deafen i voice play są wyłączone z pomocą. Działające Settings, nawigacja i operacje wiadomości pozostają aktywne. Bez zmiany neutralnych materiałów/veil i bez redesignu.
- B5 L04 zaimplementowane lokalnie: Shift/Option-Return zastępuje zaznaczenie lub wstawia newline przy kursorze aktywnego bufora compose/edit. Poza tą podpartią pozostają ogólna nawigacja klawiaturą w mediach/tabeli (M18/B10) oraz ręczne testy VoiceOver, Full Keyboard Access i light/dark. Nie uruchamiano aplikacji, konta, sieci, Keychaina ani screenshotów.

Weryfikacja podpartii M15/M17: Swift build/test obu pakietów; aplikacja 101 testów, mostek raportuje 5 (2 opt-in pominięte); `git diff --check`. Regresje obejmują parser, brak ukrytych danych/linków/emoji w prezentacji, lazy branch wszystkich rodzajów załączników i bloków, publiczne linki, częściowe odsłanianie, scope/stare treści/pruning i callback odświeżenia wysokości. Istnieją ostrzeżenia CLT o ścieżkach linkera i deprecacji `Text + Text`. Rust nie zmieniano i nie powtarzano jego bramki; nie przebudowywano bindings. Pasywne wiersze pinned bez handlerów mają nieaktywne akcje z pomocą zamiast pustego działania. Nie wykonywano testów wizualnych ani rzeczywistego VoiceOver/klawiatury.

### B5 L04 — composer newline (local implementation, 2026-11-12)

The existing SwiftUI multiline TextField binds native `TextSelection`. Shift/Option-Return replaces the active compose/edit selection and restores a collapsed caret immediately after the newline without changing focus. The production mutation path is covered for start/middle/end, selected text, extended grapheme clusters, repeated insertion and compose/edit isolation. Selection is scoped to the exact text, channel and edit generation; native text writes and lifecycle changes invalidate it. Missing/stale selection falls back to the end. Plain Return retains send/save policy; marked-text Return is passed to the native field using a read-only check of the current NSTextView responder (no custom AppKit editor). Escape and reply/edit completion remain unchanged.

Native UI runtime, IME interaction, focus/caret delivery, light/dark, VoiceOver and Full Keyboard Access have not been manually verified. No app/browser launch, account, network or Keychain testing was performed.

### B6 preparation (local, synthetic only)

Privacy-safe static signpost intervals cover session consume, timeline commit, table updates/reloads and actual row sizing. DEBUG + explicit mock stress opt-in provides 10,000 fixed synthetic messages and three batches of 100 reaction changes. `scripts/performance-baseline.sh` runs an isolated test-process baseline without app launch, credentials or network; counts, elapsed time and test-process peak RSS and limitations are recorded in [performance.md](performance.md). No B6a/B6b optimization or memory-budget change is included.

### B6 — ograniczenie zachowanej historii

Domyślnie Swift zachowuje do 1500 wysłanych wiadomości na kanał plus niewysłane/nieudane wiersze. Po osiągnięciu limitu zatrzymuje starszą paginację i pokazuje informację. Cache kanałów używa LRU z celem ośmiu wpisów; wybrany kanał, niewysłane wiadomości i trwające operacje są chronione, więc liczba może tymczasowo przekroczyć osiem. Szczegóły i testy: [timeline-retention.md](timeline-retention.md). Nie jest to limit całego RAM procesu.

### B6b — budżety mediów

Docelowy cache dekodowanych obrazów wynosi 64 MiB; osobny współdzielony budżet 64 MiB klatek animacji jest zwalniany dopiero po ostatnim właścicielu dekodowanego obrazu. Przy braku miejsca animacja przechodzi do pojedynczej klatki. Do czterech pobrań działa równolegle; anulowanie jednego konsumenta nie przerywa pracy dla pozostałych. Szczegóły i ograniczenia: [media-budget.md](media-budget.md). Nie jest to limit całego RSS aplikacji.

### B6a — przyrostowe aktualizacje tabeli

Zwykłe dodania, usunięcia i zmiany treści aktualizują konkretne wiersze NSTableView. Pełne reloady pozostają dla resetu/kanału, niejednoznacznych ID, zmiany kolejności istniejących wierszy i gęstości. Cache wysokości nie zatrzymuje całych obiektów wiadomości i usuwa stare rewizje. Syntetyczny scenariusz daje jeden pełny reload zamiast czterech; liczba pomiarów wysokości pozostaje 500. Nie jest to pomiar płynności przewijania na ekranie.

### B6 — cache emoji

Inline emoji używają LRU do 256 obrazów / 8 MiB kosztu pikseli i do 32 zarejestrowanych pobrań; placeholdery mają osobny limit 16 rozmiarów. Wylogowanie czyści cache i anuluje zadania, a zmiana generacji odrzuca stare wyniki. To nie ogranicza obrazów zatrzymanych przez widoczne widoki ani całego RSS. Szczegóły: [emoji-cache.md](emoji-cache.md).

### B6b — dysk bez blokowania cyklu życia

Operacje cache dyskowego wykonuje kolejka szeregowa poza blokadą sesji. Wylogowanie natychmiast unieważnia właściciela i dostęp do danych; fizyczny purge jest asynchroniczny, best effort, po wcześniej zgłoszonym I/O. Testy czekają na jawną barierę kolejki. Szczegóły: [media-disk-io.md](media-disk-io.md).
