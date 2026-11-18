# Stan implementacji

Aktualizacja: **2026-11-18**. Dokument obejmuje bieżącą partię integracji po bazie `56947a8`. PaneCord **nie jest** kompletnym klientem Discorda. Starsze sekcje opisują wcześniejsze etapy; poniższy skrót i dedykowane kontrakty określają najnowszy zakres.

## Bieżąca partia integracji

- **Ankiety:** tworzenie, głosowanie i zmiana wyboru, wycofanie głosu oraz kończenie przez autora przechodzą przez HTTP, FFI, Core/Mock i natywne UI. Zdarzenia gateway unieważniają wyniki i uruchamiają ograniczony worker odświeżania; snapshoty sprzed zmiany nie przywracają starych liczników. Błędy odświeżania pozostawiają jawnie nieznane wyniki; przepełnienie kolejki wymaga kolejnego snapshotu. Mutacje są jednokrotne. Zgodność na koncie pozostaje niesprawdzona. [Kontrakt](polls.md).
- **Wątki:** join/leave, rename, archive/unarchive oraz tworzenie z załadowanej wiadomości są podłączone przez HTTP, FFI, Core/Mock i UI. Mutacje nie ponawiają się automatycznie po 429. Samodzielne publiczne/prywatne wątki w kanale tekstowym oraz jawne Lock/Unlock są podłączone przez osobny bridge i Core/Mock do listy wątków. [Kontrakt administracji](thread-administration.md). [Kontrakt](thread-actions.md).
- **Voice:** nowy tor aplikacji używa lokalnej poprawki Songbird 0.6.1 (DAVE przez davey, wymuszone w negocjacji i obu ścieżkach mediów), zamiast składać własne prymitywy transportowe. Dołączanie do znanego kanału guild voice przechodzi przez main gateway, koordynator FFI, sterownik, ograniczone kolejki PCM i natywny AVAudioEngine. UI ma Join/Leave, mute/deafen i stan/błędy; reset konta zatrzymuje lokalne audio. Obsługa Stage, rozmów DM, video i screenshare, panel uczestników oraz recovery urządzeń nadal pozostają do wykonania. [Wymuszenie DAVE](songbird-dave-policy.md). Zgodność rozmowy z oficjalnym klientem Discorda i rzeczywiste urządzenia nie zostały zweryfikowane. [Aktualny kontrakt](voice-oss-integration.md).
- **Forum:** sidebar otwiera listę aktywnych i archiwalnych postów; formularz tworzy tekstowy post z pierwszą wiadomością i do 5 niemoderatorskich tagów. HTTP/FFI ponownie sprawdza metadane i wymagany tag. Zwrócony post otwiera się w istniejącym czacie. Brak jeszcze m.in. załączników w pierwszym poście, filtrowania po tagach, edycji tagów i tagów moderatorskich. [Zakres](forum-integration.md).
- **Mostek:** `build-core.sh` respektuje `CARGO_TARGET_DIR`, używając tej samej biblioteki do generowania bindings i kopiowania do pakietu Swift.
- **Podstawowe akcje (2026-11-17):** wpisywanie, pin/unpin, przekazywanie wiadomości, pełny profil użytkownika, cykl życia grup DM (utwórz/zmień/dodaj/usuń/opuść), dołączanie przez zaproszenie i opuszczanie serwera, wyszukiwanie członków oraz edycja/tworzenie/usuwanie kanałów i prymitywy moderacji przechodzą przez HTTP i FFI. UI podłącza wpisywanie, pin/unpin, forward, profil, grupowe DM, Add Server/Leave Server, wyszukiwanie członków, zmianę nicku/kick/ban/timeout, listę banów z odbanowaniem, dziennik audytu serwera, slowmode kanału z odliczaniem w kompozytorze, usuwanie cudzych wiadomości przy `MANAGE_MESSAGES` oraz edycję/tworzenie/usuwanie kanałów. Presence/status (op 3), znane liczniki wzmianek i trwałe szkice są podłączone; typing ma globalny backoff po błędzie. Powiadomienia macOS dla DM-ów i wzmianek mają routing po kliknięciu i przełącznik w Ustawieniach. Pełna synchronizacja członków gildii przez op 8 i `GUILD_MEMBERS_CHUNK` jest podłączona do inspektora z limitem 10 000 członków. Bounded SQLite cache (`pc-cache`) przywraca konto, nawigację i ostatnie wiadomości przed READY; token jest reprezentowany wyłącznie przez SHA-256. Picker emoji i naklejek serwera wstawia `<:nazwa:id>` w miejscu kursora i wysyła naklejki przez `sticker_ids`; niedostępne emoji są widoczne, ale wyłączone. Autouzupełnianie `@`, `#` i `:` podpowiada członków, role, kanały i emoji serwera, zachowuje podświetlenie przy zawężaniu i przejmuje Return/Tab, gdy lista jest widoczna. Inbox wzmianek w pasku narzędzi zbiera najnowsze wzmianki ze wszystkich kanałów, oznacza je jako przeczytane przy otwarciu kanału i uzupełnia historię z wczytanych osi czasu jako przeczytaną. Autouzupełnianie `:` obejmuje też kuratorowaną tabelę skrótów unicode, wstawiając znak zamiast tokenu. [Kontrakt](basic-actions.md), [cache](offline-cache.md), [emoji i naklejki](emoji-stickers.md), [autouzupełnianie](composer-autocomplete.md), [inbox](mention-inbox.md).
- **Role, emoji i moderacja głosu (2026-11-17):** zarządzanie rolami gildii (tworzenie, zmiana nazwy i koloru, hoist, mentionable, usuwanie i zmiana kolejności) przechodzi przez HTTP, FFI, Core/Mock i arkusz **Roles…** w menu serwera; lista jest uporządkowana od najwyższej pozycji z `@everyone` na końcu, role zarządzane są tylko do odczytu, a `@everyone` można przefarbować. Projekcja READY niesie flagi hoist/mentionable/managed, więc odznaki i blokada ról zarządzanych są widoczne od pierwszego wczytania listy. Zarządzanie emoji gildii (tworzenie, zmiana, usuwanie) przechodzi przez HTTP, FFI, Core/Mock i arkusz **Emoji…** w menu serwera; wgrywanie przyjmuje PNG, JPEG albo GIF do 256 KB i wysyła obraz jako base64 data URI, a zbyt duży lub nieobsługiwany plik jest odrzucany przed wywołaniem. Menu członka ma podmenu **Voice** z Server Mute, Server Deafen, Remove Server Mute i Remove Server Deafen; Server Mute i Server Deafen wymagają potwierdzenia, a całe podmenu jest wyłączone dla siebie; `MemberView` i `Member` niosą mute/deaf, więc menu pokazuje aktualny stan i wyłącza akcję, która już obowiązuje. Ustawienia powiadomień kanału oferują okna wyciszenia (15 minut, 1 godzina, 8 godzin, 24 godziny, do ręcznego wyłączenia) oraz przełączniki `@everyone` i wzmianek ról, wyłączone przy niewyciszonym kanale; stan widoku przeniesiono do `@Observable ChannelNotificationsModel`. Separator nieprzeczytanych jest zasilany przez `AppModel.lastReadID(for:)` i flagę kanału w `ChatView`. Wszystko ma testy offline; wyglądu nowych widoków nie sprawdzono wizualnie.
- **Uczestnicy głosu, przypisywanie ról i naklejki (2026-11-17):** `pc-account` trzyma `VoiceState` i mapę `voice_states` kluczowaną po ID użytkownika, wypełnianą z READY i z `VOICE_STATE_UPDATE`; payload z `channel_id: null` usuwa wpis. `pc-ffi` udostępnia `VoiceStateView` i `voice_states(guild, channel)`, a `MemberView` niesie `mute` i `deaf`. `DiscordClientService` ma `VoiceParticipant` i `voiceParticipants(guild:channel:)`, `VoiceController` odświeża listę przy dołączeniu, przy wyjściu i na żądanie (nieudane odświeżenie zachowuje poprzednią listę i nie ustawia błędu połączenia), a `VoiceConnectionPanel` rysuje wiersz na uczestnika z ikonami wyciszenia i ogłuszenia serwera, własnego oraz wyciszenia przez serwer. Menu członka ma podmenu **Roles** z rolami do przypisania jako przełącznikami; `AppModel.assignableRoles(guild:)` pomija `@everyone` i role zarządzane, a `AppModel.setMemberRoles` wysyła cały zbiór ról, bo usługa go zastępuje. Naklejki gildii mają rdzeń, mostek i UI: `create_guild_sticker`, `modify_guild_sticker` i `delete_guild_sticker` w `pc-http`/`pc-ffi` oraz arkusz **Stickers…** w menu serwera, który wgrywa PNG, APNG albo GIF do 512 KB jako base64 data URI i edytuje nazwę, opis i tagi. Stan wyciszenia i ogłuszenia serwera jest widoczny w wierszu członka, a podmenu **Voice** wyłącza akcję, która już obowiązuje; wywołanie tylko z ogłuszeniem nie czyści już istniejącego wyciszenia w mocku, co odpowiada rdzeniowi wysyłającemu wyłącznie przekazane flagi. Wszystko ma testy offline; wyglądu nowych widoków nie sprawdzono wizualnie.
- **Ustawienia konta, urządzenia audio i Markdown (2026-11-17):** edycja profilu i preferencji konta przechodzi przez rdzeń. `modify_current_user` wysyła `PATCH /users/@me` z nazwą użytkownika, nazwą wyświetlaną, avatarem jako data URI albo jawnym usunięciem avatara; `modify_user_settings` wysyła `PATCH /users/@me/settings` ze statusem, własnym statusem, motywem, językiem, kompaktowymi wiadomościami, mediami załączników w treści, embedami, autoodtwarzaniem GIF-ów i animowanymi emoji. Oba wywołania walidują pola lokalnie (nazwa użytkownika 2–32 znaki `a-z`, cyfry, `.` i `_`; nazwa wyświetlana 1–32 znaki; avatar `data:image/…;base64,`; własny status do 128 znaków; motyw `dark`/`light`; język do 35 znaków; puste wywołanie jest odrzucane), składają wynik do projekcji konta i emitują `AccountInvalidated`, a nieudane trafienie w projekcję nie przerywa zapisu. `pc-account` składa `USER_SETTINGS_UPDATE` według jednego zestawu reguł: brakujący klucz zostawia zapisaną wartość, `custom_status: null` czyści status, a wartość o złym kształcie jest ignorowana; emoji własnego statusu jest przenoszone w polu `name` aktywności rodzaju 4. Panele **My Account** (zmiana i usunięcie avatara, nazwa użytkownika i wyświetlana z walidacją po stronie klienta, wybór statusu, tekst i emoji własnego statusu, linia błędu) oraz **Voice & Video** (wejście i wyjście wybierane po UID urządzenia CoreAudio, głośność wejścia i wyjścia, tryb wejścia i opis klawisza push-to-talk) są podłączone do Ustawień. Wybór urządzeń jest zapisywany w `UserDefaults` i stosowany do węzłów `AVAudioEngine` przy starcie i przy zmianie; nieudane przełączenie zachowuje poprzednie urządzenie i zgłasza błąd istniejącą ścieżką błędów głosu. Push-to-talk jest tylko zapisany i nie bramkuje przechwytywania. Motyw, język, kompaktowe wiadomości, embedy, autoodtwarzanie GIF-ów i animowane emoji są przyjmowane przez rdzeń i mostek, ale nie mają jeszcze kontrolki w UI. `StickerView` niesie teraz `description` i `tags`, więc arkusz **Stickers…** pokazuje je i zapisuje na ścieżce rdzenia; naklejki w wiadomościach (`StickerItem`) nadal zgłaszają pusty opis i tagi, bo typ przewodowy ich nie ma. `pin_message` i `unpin_message` są w FFI obok `set_message_pin`, którego nadal używa klient Swift; menu kontekstowe wiadomości ma teraz Pin/Unpin według stanu z cache, a arkusz przypiętych wiadomości odpina wiersz na miejscu. Renderer wiadomości obsługuje span kodu w linii (run backticków domyka run tej samej długości, treść jest monospace i wyłącza pozostałe reguły inline, niezamknięty span zostaje dosłowny) oraz backslash przed interpunkcją ASCII (znak dosłowny bez backslasha); obie reguły nie działają w spanie kodu ani w bloku ogrodzonym. Wszystko ma testy offline.

- **AutoModeration (2026-11-18):** `pc-model` niesie `AutoModRule` z metadanymi wyzwalacza i listą akcji, a `pc-http` udostępnia `automod_rules`, `modify_automod_rule` (włącz/wyłącz i zmiana nazwy) oraz `delete_automod_rule` na trasach `/guilds/{guild}/auto-moderation/rules`. `pc-ffi` eksponuje te trzy wywołania z rekordami widoków. Zero ID jest odrzucane, nazwa pusta, dłuższa niż 100 znaków albo ze znakami kontrolnymi jest odrzucana, a wywołanie bez żadnego pola jest odrzucane przed transportem. Menu serwera ma przycisk **AutoMod…**, który otwiera arkusz tylko do odczytu: jeden wiersz na regułę z odznaką wyzwalacza, linią podsumowania, przełącznikiem włączenia oraz zmianą nazwy i usunięciem za potwierdzeniem. `AppModel` cache'uje reguły per gildia i zgłasza błędy przez `autoModError`. Nie ma trasy tworzenia reguły ani UI tworzenia; pokrycie jest wyłącznie offline i mockowe.
- **Zaplanowane wydarzenia gildii (2026-11-18):** `pc-model` niesie `ScheduledEvent` i `ScheduledEventMetadata`, a `pc-http` udostępnia listę, tworzenie, zmianę, usunięcie i listę zainteresowanych na trasach `/guilds/{guild}/scheduled-events`. `pc-ffi` eksponuje wszystkie pięć wywołań z rekordem `ScheduledEventView`. Walidacja przed transportem obejmuje ID, długość nazwy i opisu oraz znaki kontrolne, typ encji 1..=3, status 1..=4, kształt czasu ISO-8601, koniec nie wcześniejszy niż początek, kanał wymagany dla Stage i głosu oraz zabroniony dla wydarzeń zewnętrznych, a także puste wywołanie zmiany. `DiscordClientService` nie ma tych metod, więc nie ma UI; pokrycie jest wyłącznie offline.
- **Przypięcia w UI (2026-11-18):** menu kontekstowe wiadomości oferuje Pin/Unpin, gdy bieżący użytkownik ma `MANAGE_MESSAGES` w kanale, a etykieta idzie za stanem z cache; arkusz przypiętych wiadomości odpina wiersz na miejscu i usuwa go dopiero po potwierdzeniu przez usługę. `AppModel` trzyma `pinnedMessageIDs` per kanał i `pinError`, który czyści najbliższy sukces. Pokrycie jest offline i mockowe.

Zestaw testów: 331 testów Rust workspace, 4 testy wymuszenia DAVE w lokalnej poprawce Songbird i 461 testów aplikacji Swift w 74 zestawach. Ścisły Clippy wszystkich targetów/funkcji, `cargo fmt --check` i `git diff --check` przechodzą. Testy są offline; nie uruchamiano aplikacji na koncie, urządzeń audio ani nie dotykano Pęku kluczy. Nie zweryfikowano wizualnie nowych paneli, a zrzuty ekranu są w tym środowisku zablokowane.

Dokument opisuje stan kodu. Plan długoterminowy jest w [`plan.md`](plan.md), a opis faktycznej architektury w [`architecture.md`](architecture.md) (EN).

Oznaczenia: **potwierdzone na żywo** to sprawdzone ręcznie przez użytkownika na prawdziwym koncie; **testy** to pokrycie testami automatycznymi na sztucznych transportach, bez prawdziwego konta.

---

## Działa

### Linki zewnętrzne — B5 zaimplementowane, ręczna weryfikacja otwarta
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
- **`MediaPipeline`** (Swift): avatary i ikony z CDN Discorda, z cache pamięciowym i dyskowym w osobnej losowej przestrzeni każdej zweryfikowanej sesji, z allowlistą hostów, limitem rozmiaru, downsamplingiem i limitem współbieżności. Prawdziwa sesja otrzymuje adresy CDN z Rusta; inicjały pozostają fallbackiem przy braku lub błędzie obrazu. Pobieranie ma limit rozmiaru sprawdzany podczas odbioru, a przekierowania są ograniczone do CDN.
- **Półprzezroczysty interfejs Liquid Glass** (`Translucency.swift` i zmiany widoków), zintegrowany z głównym widokiem (sidebar bardziej przezroczysty niż czat).

Użytkownik potwierdził, że brak avatarów, ikon, folderów, kolejności DM i obecności to obecny priorytet. Ta lista to dokładnie zakres powyższych prac.

---

## Elementy interfejsu bez działania w prawdziwej sesji

Interfejs powstał najpierw na danych mock. Niedostępne kontrolki są wyłączone z pomocą; część prezentacji działa tylko na danych demonstracyjnych (`MockDiscordClient`, używany w testach). **Ich obecność nie oznacza obsługi funkcji.**

- **Niedostępne kontrolki:** gift w kompozytorze jest wyłączony z podpowiedzią. Mikrofon i deafen są aktywne tylko w trwającym połączeniu, a Add Server otwiera okno dołączania przez zaproszenie. Voice play pozostaje wyłączony.
- **Tylko mock:** wskaźnik „pisze…” (symulowany wyłącznie dla mocka), liczniki wzmianek. Wskaźniki nieprzeczytanych dla prawdziwych kont używają tylko znanych ID najnowszej wiadomości i potwierdzenia; brak danych pozostaje nieznany. Lista członków jest podłączona jako częściowe okno pierwszych 100 pozycji; nie oznacza pełnej synchronizacji całej gildii. Spóźnione pierwsze zdarzenie poprzedniego kanału w tej samej gildii nie ma jednoznacznego identyfikatora korelacji.
- **Wyszukiwanie wiadomości:** prawdziwy klient jest podłączony do HTTP i FFI. Wyniki zawierają wyłącznie trafienia, paginacja liczy grupy odpowiedzi serwera, a oczekiwanie na indeksowanie jest ograniczone i anulowalne. Filtry przyjmują ID; nazwy użytkowników są rozwiązywane tylko z bieżącego użytkownika i odbiorców DM. Niejednoznaczna lub nieznana nazwa powoduje komunikat. Kliknięcie wyniku lub przypiętej wiadomości ładuje ograniczone okno kontekstu dla znanego kanału, DM lub zapisanego wątku; nieznany cel albo brak wiadomości daje błąd. Kontekst jest tylko do odczytu, bez paginacji naprzód; powrót do najnowszych wymaga udanego odświeżenia. [Szczegóły](message-jump.md). Endpointy nie zostały zweryfikowane na żywym koncie. Lupa rozwija pole; utrata fokusu je zwija, zachowując zapytanie i wyniki. Historyczna kontrola mock light/dark układu toolbara obejmowała sidebar, inspektor i zmianę rozmiaru; nie potwierdza późniejszych zmian B5/B6 ani działania na koncie.

- **Markdown:** renderer w Swifcie obsługuje tekst, bloki kodu, span kodu w linii i backslash przed interpunkcją ASCII. Crate `pc-markdown` ma ograniczony AST Discorda i `plain_text()`, ale zasila tylko podglądy powiadomień; renderer wiadomości nadal jest osobny.
- **Media:** obrazy, animacje, załączniki i podglądy embedów są renderowane. Odtwarzacze inline wideo/gifv z CDN są podłączone do dzierżaw lokalnych plików (100 MiB/plik, 8 plików, 256 MiB łącznie). Mock używa lokalnego źródła. Nie zweryfikowano odtwarzania ani wydajności na żywym koncie.
- **Ustawienia kanału:** przycisk powiadomień odczytuje i zmienia poziom, wyciszenie, okno wyciszenia oraz wyciszanie `@everyone` i wzmianek ról dla kanałów serwera, bez DM i powiadomień macOS.

---

## Brakujące funkcje i niedokończone operacje API

- **Logowanie:** brak logowania hasłem i MFA (`PaneClient.login` zwraca `NotImplemented`), brak CAPTCHA w aplikacji. QR wymaga zalogowanej aplikacji mobilnej.
- **Wiadomości:** Dodawanie/usuwanie własnych zwykłych reakcji jest podłączone do chipów i menu, z oczekiwaniem na dane serwera ([kontrakt](reactions.md)). Upload załączników jest podłączony do pickera, szkicu, retry, FFI i HTTP, z lokalnymi limitami; nie był sprawdzony na żywym koncie ([kontrakt](attachment-integration.md)). Projekcja read state zasila konserwatywne wskaźniki nieprzeczytanych; automatyczny ack ma bramki aktywności i widoczności ([kontrakt](auto-read.md)); pełna aktualizacja wzmianek pozostaje niewdrożona ([projekcja](read-state-projection.md), [HTTP](read-ack-http.md)). Własne wiadomości można edytować i usuwać z menu; operacje mają testy deterministyczne, ale nie sprawdzono ich na żywym koncie. Odpowiedź z menu wiadomości ma podgląd, anulowanie i przekazuje `reply_to`; nie sprawdzono jej na żywym koncie. Obrazy, embedy, naklejki i reakcje są renderowane; aktualizacje i usunięcia z gatewaya są przekazywane do osi czasu. Aktywne wątki bieżącego kanału można otwierać z toolbara; archiwalne i paginacja listy nie są obsługiwane.
- **Strumień zmian:** typy `Badges`, `Typing`, `TokenRefreshed`, `ChannelListInvalidated` oraz operacje `Pending*`/`WindowReplaced` istnieją w API, ale nic ich jeszcze nie emituje. `Remove` jest emitowane po usunięciach gatewaya. Lista serwerów i prezentacja konta aktualizują się po eventach; rdzeń/FFI emituje `ChannelsChanged`, a adapter Swift korzysta z projekcji kanałów z REST fallbackiem ([kontrakt](channel-ffi.md)). Wąskie delty użytkowników, obecności i znanych kanałów prywatnych są konsumowane przez Swift; pozostałe zdarzenia zachowują szerokie unieważnienie ([szczegóły](account-deltas-consumption.md)).
- **Stan i cache:** brak pełnego pokrycia uprawnień (brakujące dane dają Unknown; filtrowane jest wyłącznie pewne Denied), pełnej listy członków i subskrypcji wszystkich zakresów dużych gildii, pełnej synchronizacji kanałów po READY. Okno wiadomości trzyma Swift, a nie rdzeń, jak zakłada kontrakt v2.
- **Cykl życia:** rzeczywista sesja posiada obserwator wybudzenia NSWorkspace i NWPathMonitor. Wybudzenie lub przejście offline → online po debounce 2 s trafia do `system_event`; heartbeat probe ma limit 5 s na ACK, potem reconnect/resume. Pierwszy snapshot sieci i zmiany interfejsu przy zachowanym połączeniu nie uruchamiają probe. Stop usuwa obserwatory i anuluje oczekujące zadania. Aplikacja nie wywołuje `init_logging`, więc nie ma pliku logów.
- **Poza zakresem obecnej wersji:** rozmowy DM, Stage, wideo i screen share, multi-account oraz serwerowe uprawnienia premium. Ustawienia konta są podłączone tylko częściowo: profil i status mają panel, a motyw, język, kompaktowe wiadomości, embedy, autoodtwarzanie GIF-ów i animowane emoji pozostają bez UI.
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

Polecenia testów opisuje [`development.md`](development.md#tests-and-checks). Historyczne kontrole nie potwierdzają późniejszych zmian ani aktualnego wyniku całego zestawu.

---

## Jak aktualizować ten dokument

Po integracji nowej partii zaktualizuj odpowiednie opisy implementacji, ograniczenia oraz datę i commit na górze; usuń sprzeczne starsze twierdzenia. To samo zrób w sekcji „Account and media integration” w [`architecture.md`](architecture.md#account-and-media-integration). Pisz „potwierdzone na żywo” tylko wtedy, gdy ktoś faktycznie sprawdził to na prawdziwym koncie.


## Retencja i wydajność — częściowo zaimplementowane, testy syntetyczne

- Paczka uporządkowanych operacji publikuje jeden commit. Tabela stosuje przyrostowe insert/remove/reload oraz ograniczony cache aktualnych wysokości; reset, zmiana kanału i niejednoznaczne/reordered ID mają pełny reload. Ręczne przewijanie, resize i migotanie mediów pozostają niesprawdzone.
- Timeline zachowuje do 1500 wysłanych wierszy plus pending/failed. Starsza paginacja zatrzymuje się na limicie z informacją. LRU celuje w osiem kanałów; selekcja, delivery i operacje w toku są chronione, więc limit może być przekroczony. [Retencja i regresje](timeline-retention.md).
- Cache dekodowanych obrazów ma target 64 MiB, osobny budżet klatek animacji 64 MiB i limit czterech pobrań. Ostatni konsument anuluje współdzielone pobranie; właściciele obrazu utrzymują lease animacji. [Budżety i ograniczenia](media-budget.md).
- Dysk ma target 256 MiB na losową przestrzeń zweryfikowanej sesji. Szeregowa kolejka wykonuje I/O poza blokadą lifecycle; wylogowanie logicznie unieważnia dane od razu, fizyczny purge jest asynchroniczny i best effort. Stare/legacy katalogi nie są skanowane ani ponownie używane. [Kontrakt dysku](media-disk-io.md).
- EmojiStore: LRU 256 obrazów / 8 MiB pikseli, 16 rozmiarów placeholderów i 32 zarejestrowane pobrania; teardown czyści i anuluje, generacja odrzuca stare wyniki. Anulowanie per znikający wiersz pozostaje otwarte. [Cache emoji](emoji-cache.md).
- Signposty są statyczne i bez payloadów. Osobne obserwacje Debug procesu testowego dla 10k syntetycznych wiadomości / 300 zmian dały 301 → 4 commity i 4 → 1 pełne reloady; pomiary wysokości pozostały 500. Harness omija AppSession (`consume=0`) i jawnie zwiększa limit timeline. To nie jest RAM aplikacji, pomiar scrolla ani dowód 120 Hz. [Wyniki i komenda](performance.md).

Pozostają porcjowanie buforowania transportu, szersze zarządzanie zasobami URLSession oraz ręczne pomiary okna i pamięci. Żaden z powyższych budżetów nie ogranicza całego RSS procesu.

## B7/B8 — granica integracji

B7 ma committed fundament rdzenia/FFI: lokalna projekcja gildii i `ChannelsChanged`; `list_received` nie gwarantuje kompletności ani widoczności według uprawnień. Adapter Swift kanałów jest zintegrowany: używa znanej listy z gatewaya, zachowuje REST fallback i obsługuje scoped invalidation/reset (140 testów aplikacji; bez weryfikacji na koncie). Rust ma zintegrowany konserwatywny silnik VIEW_CHANNEL (Allowed/Denied/Unknown); widoczność jest wyeksportowana przez FFI i podłączona do Swift: tylko jawne Denied jest ukrywane, Unknown zachowuje wcześniejsze zachowanie. Bez weryfikacji na koncie. ⌘K obejmuje otrzymane kanały nieodwiedzonych gildii ([kontrakt](quick-switcher.md)). Pozostały zakres B8 to odkrywanie nieotrzymanych kanałów i wątków i uzupełnianie brakujących danych uprawnień. Pełny stan partii: [next-steps.md](next-steps.md).

### Skok do wiadomości

Wyniki wyszukiwania i przypięcia otwierają kontekst znanej wiadomości, przewijają do wiersza i chwilowo go zaznaczają. Kontekst nie dopisuje nowego końca rozmowy przez lukę; powrót do najnowszych wiadomości wznawia pisanie. Brak celu lub metadanych kanału daje błąd i możliwość ponowienia. Szczegóły: [message-jump.md](message-jump.md). Natywne przewijanie pozostaje niezweryfikowane ręcznie.

### Narzędzia emoji

Menu emoji pozwala jawnie zamienić wpisane emoji niestandardowe na zwykłe linki CDN w szkicu. Nie jest to picker ani przyznanie uprawnień Nitro. Kod, spoilery i linki Markdown blokują konwersję; szczegóły i zakres testów są w [emoji-links.md](emoji-links.md).

### Wskaźniki nieprzeczytanych

Swift odczytuje stan odczytu w paczkach do 256 kanałów. Wskaźnik wymaga znanego ID potwierdzenia i znanego najnowszego ID; brak wskaźnika nie dowodzi odczytania. Dla prawdziwego konta wybór kanału nie zeruje lokalnie znaczników. Liczniki wzmianek i oznaczanie całego zakresu są wyłączone do pełnej integracji. Automatyczny ack działa tylko dla znanego najnowszego wiersza widocznego na dole aktywnego kluczowego okna ([kontrakt](auto-read.md)). [Kontrakt](unread-integration.md).

Jawne „Mark Channel as Read” jest dostępne dla wybranego kanału/DM przy znanych ID. Zwraca informację o akceptacji i odświeża wersjonowaną projekcję; nie zeruje optymistycznie znaczników. [Kontrakt](channel-read-action.md).

## Wskaźniki pisania i profile

Rzeczywiste zdarzenia pisania są konsumowane przez `TypingState`: monotoniczne wygaszanie, ograniczenie liczby użytkowników i ochrona przed spóźnionymi wynikami po zmianie kanału. Nowa wiadomość kończy wskaźnik autora; edycja go nie usuwa. Wysyłanie własnego statusu pisania pozostaje niewdrożone. [Kontrakt i ograniczenia](typing.md).

Avatary autorów i członków otwierają natywny profil ze znanymi danymi, statusem, aktywnością i dostępnymi rolami. To lokalna prezentacja projekcji, bez pobierania pełnego profilu. [Zakres](user-profile.md). Pełny zestaw aplikacji: 226 testów przeszło; wygląd i natywne interakcje pozostają niezweryfikowane w runtime.

## Archiwalne wątki

Lista wątków ma zakładki Active, Public archive i Joined private. Archiwa pobierają po jednej stronie na żądanie, z przyciskiem Load more, zachowaniem kolejności serwera i limitem 500 zachowanych wierszy. Błąd kolejnej strony nie usuwa dotychczasowych wyników; niepostępujący kursor zatrzymuje paginację. Otwarcie wątku korzysta z istniejącej nawigacji, bez automatycznego przywracania z archiwum. Implementacja i testy syntetyczne nie potwierdzają działania na rzeczywistym koncie ani wyglądu okna. [Kontrakt](archived-threads-http.md).

## Fundamenty znajomych i rozmów głosowych

Rdzeń przechowuje typowane relacje znajomych, blokad i oczekujących zaproszeń oraz łączy je ze znanymi użytkownikami i obecnością. Limit wynosi 10 000 relacji. Home ma już listę Friends z filtrami i znanymi profilami; przyciski zmieniające relacje są podłączone; wymagają weryfikacji na koncie. [Kontrakt](relationships-projection.md).

Nowy `pc-voice` to niezależny, testowany offline koordynator sesji: kolejność zdarzeń dołączenia, timeout, heartbeat, wznowienie i bramka gotowości DAVE. Nie jest podłączony do aplikacji, nie implementuje DAVE, szyfrowania, UDP ani audio i nie umożliwia połączeń głosowych. Ograniczenia korelacji i przyszłego sterownika są w [kontrakcie](voice-state-machine.md).

## Operacje HTTP dla relacji i DM

`pc-http` udostępnia pojedyncze jawne operacje: wyślij/zaakceptuj zaproszenie, usuń relację/anuluj/odblokuj, zablokuj i otwórz DM. Prymitywy są podłączone do FFI, Core/Mock i widoku Friends. Akceptacja wymaga aktualnej relacji incoming, sprawdzanej w modelu i mostku; sukces HTTP nie tworzy lokalnego stanu relacji. Błąd transportu ma niejednoznaczny wynik i nie jest automatycznie ponawiany. [Kontrakt i ograniczenia](relationship-http.md).

Koordynator głosu rozróżnia epoki połączeń przy wznowieniu i epoki gotowości DAVE. Spóźnione sygnały nie mogą przywrócić gotowości po jej utracie; timeout/błąd zamyka sesję. Dziewięć testów offline pokrywa te przejścia, nadal bez rzeczywistego transportu i audio.

Kodek `pc_voice::wire` ogranicza rozmiar tekstu i pól, dekoduje komunikaty v8 i koduje Identify/Resume/Heartbeat/Select Protocol. Klucze mają typ dokładnie 32-bajtowy, a Debug ich nie ujawnia. Kod nie obsługuje jeszcze ramek binarnych DAVE ani rzeczywistego połączenia. [Kontrakt](voice-wire.md).

Widok Friends jest zintegrowany przez FFI i Core/Mock: Friends, Incoming, Outgoing, Blocked i Other, brakujące profile zachowane jako ID, kopiowanie ID i znane profile. Reset oraz wylogowanie czyszczą listę i odrzucają stare odczyty. Pełny zestaw aplikacji po integracji: 234 testy przeszły; wygląd i działanie na koncie pozostają niezweryfikowane. [Kontrakt](friends-list.md).

`pc_voice::packet` implementuje offline format discovery UDP i nagłówki RTP: walidację długości, SSRC, adresu/portu, rozszerzeń i paddingu. Osobno wyznacza jawny nagłówek dla RTP-size AEAD i parsuje uwierzytelniony plaintext. Nie wysyła pakietów i nie szyfruje danych. [Kontrakt](voice-packets.md).

`pc_voice::aead` implementuje transport RTP-size dla AES-256-GCM i XChaCha20-Poly1305 przez RustCrypto. Licznik nadajnika nie zawija się, odbiornik uwierzytelnia dane przed interpretacją RTP i ma ograniczone okno antyreplay. Osiemnaście testów offline obejmuje wektory i przypadki brzegowe. Kolejność bajtów licznika jest jawnym parametrem, ponieważ sprawdzone klienty upstream używają różnych konwencji. Założenia konstrukcji nonce są jawne; zgodność na żywym połączeniu nadal nie została potwierdzona. [Kontrakt](voice-aead.md).

Samodzielny `native/PaneCordDave` buduje przypięty oficjalny libdave i testuje rzeczywisty cykl życia sesji oraz kopiowanie bufora key package. Dwa testy z biblioteką przeszły. Pakiet nie jest jeszcze częścią aplikacji; nie negocjuje grupy ani nie szyfruje mediów. [Kontrakt](libdave-native.md).

Friends obsługuje jawne akcje Add Friend po ID, Accept, Reject/Cancel, Remove, Block/Unblock oraz Message. Potwierdzenia destrukcyjnych akcji sprawdzają aktualny typ relacji, a reset unieważnia wyniki. Sukces HTTP nie zmienia samodzielnie typu relacji. Nowy DM jest zachowywany w projekcji konta z ochroną epoki. [Kontrakt](friends-actions.md).

Po integracji akcji Friends i poprawce projekcji DM pełny zestaw aplikacji przeszedł 239 testów. Testy offline całego workspace’u Rust, ścisły Clippy i formatowanie również przeszły. Nie wykonano rzeczywistych operacji relacji/DM ani połączenia głosowego.

Transportowe prymitywy głosu walidują adres WSS, ograniczają discovery do 10 sekund i 16 obcych datagramów oraz nie ujawniają kopert DAVE w Debug. Zestaw `pc-voice` ma 22 przechodzące testy offline. Pełny asynchroniczny właściciel sesji nadal jest do napisania. [Zakres](voice-driver.md).

Samodzielny pakiet audio korzysta z aktualnego stabilnego libopus 1.6.1 (zweryfikowany SHA-256) i przeszedł 3 testy rzeczywistego kodowania/dekodowania syntetycznego PCM. Adapter DAVE przeszedł 3 testy cyklu życia i błędnych sygnałów; negocjacja dwóch uczestników i media pozostają niewdrożone, a media i podłączenie biblioteki do aplikacji pozostają do zrobienia. [Opus](opus-native.md), [DAVE](dave-negotiation.md).

`SocketSession` jest rzeczywistym właścicielem transportu WSS z niezależnym odczytem i zapisem, kolejkami po 32 ramki i kontrolą epoki. Pięć testów transportu obejmuje m.in. zablokowaną wysyłkę i przepełnienia; cały `pc-voice` ma 27 testów offline. Nie jest to jeszcze pełny sterownik koordynatora ani działające audio. [Kontrakt](voice-session.md).

Koordynator i transport WebSocket są teraz spięte przez `Control`: dokładne terminy heartbeat, anulowane łączenie, wznowienie, zachowanie numerów sekwencji i bramka DAVE. Sześć nowych scenariuszy ze skryptowanym transportem oraz regresja zmiany intencji dają 34 przechodzące testy `pc-voice`. Adapter DAVE w tych testach jest jawnie syntetyczny. Main gateway, realne media i interfejs połączenia pozostają do podłączenia. [Kontrakt](voice-control.md).

Pakiet DAVE został przełączony na build z OpenSSL 3.5.9 LTS. Na tym archiwum przeszło 9 upstreamowych testów C (w tym negocjacja dwóch uczestników i encrypt/decrypt Opus) oraz 3 testy wrappera Swift. Test C nie zastępuje brakujących wrapperów mediów Swift ani testu z Discordem. [Weryfikacja](dave-two-peer.md).

Gateway ma jawną, jednopozycyjną kolejkę/coalescing join/leave opcode 4: brak domyślnego leave/join i brak automatycznego odtwarzania wysłanej komendy po reconnect. Limit oczekiwania na writer to 5 sekund; błąd niejednoznaczny nie odtwarza komendy. 13 testów crate’u przeszło. FFI/UI nadal nie steruje tym wejściem. [Kontrakt](gateway-voice-commands.md).

Samodzielny pakiet DAVE przeszedł 5 testów Swift, w tym rzeczywistą negocjację dwóch uczestników i roundtrip syntetycznego Opus przed i po rekey, odrzucanie zmodyfikowanego ciphertextu oraz unieważnianie mediów przy zmianie epoki i resecie. Nadawca wymaga lokalnej tożsamości; każdy uchwyt mediów zachowuje własny ratchet. API mediów pozostaje wewnętrzne. Rzeczywiste usunięcie członka MLS, integracja voice i zgodność z Discordem pozostają niezweryfikowane. [Kontrakt](dave-negotiation.md).

## Bramka integracji 2026-11-14

Przeszło 188 testów Rust workspace oraz ścisły Clippy wszystkich targetów/funkcji, 241 testów aplikacji Swift, 5 testów PaneCordCore (3 opt-in sieciowe pominięte) i 5 testów Swift DAVE. `build-core.sh` z osobnym targetem, formatowanie Rust i `git diff --check` przeszły. Pozostały ostrzeżenia CLT/Testing i istniejące ostrzeżenia deprecacji Swift. Nie wykonano kontroli wizualnej, testów urządzeń ani działań na koncie. Pełna lista pozostałych obszarów: [roadmapa zgodności](feature-parity-roadmap.md).


Voice — kolejna partia: `TransportOwner` konsumuje zdarzenia Control, zarządza discovery i sesją UDP oraz bramkuje media przez gotowość natywnego DAVE i fazę Ready. Resume zachowuje licznik/replay state, a zawieszenie odrzuca wcześniej zakolejkowane ramki. 45 testów `pc-voice` i ścisły Clippy crate przeszły. Nadal brakuje zewnętrznego taska łączącego ownera z rzeczywistym adapterem DAVE/Opus, gatewayem, urządzeniami i aplikacją. [Zakres](voice-integration-progress.md).


Kolejna partia: Join/Leave wątków przechodzi przez FFI, Core/Mock i menu listy wątków. Model zachowuje rzeczywisty rodzaj wątku, sprawdza kontekst, blokuje duplikaty i odrzuca spóźnione odpowiedzi po zmianie sesji/selekcji. Po akceptacji odświeża listę z serwera bez optymistycznego ogłaszania członkostwa. Suite aplikacji przeszedł 245 testów. [Kontrakt](thread-actions.md).

Natywny adapter ma publiczny pipeline PCM → Opus → DAVE i odwrotnie, z pojedynczym właścicielem nadawcy na generację. Pięć testów DAVE obejmuje rzeczywistą dwustronną wymianę syntetycznego PCM, manipulację, ograniczenia wejścia i nieważność starych uchwytów. Urządzenia, transport/FFI i aplikacja nie są jeszcze połączone. [Zakres](native-voice-pipeline.md).

Bramka po integracji Join/Leave i pipeline'u natywnego: 193 testy Rust workspace, ścisły Clippy wszystkich targetów/funkcji, 245 testów aplikacji Swift i ponowne 4 testy członkostwa po ostatnich warunkach UI, 5 testów natywnego DAVE. Regeneracja mostka, formatowanie i whitespace checks przeszły. Mechaniczny detector UI nie zgłosił uwag; nie zastępuje to kontroli wizualnej. Zdalne CI nadal nie startuje z powodu rozliczenia/limitu GitHub Actions.


Zmiana nazwy i Archive/Unarchive wątków są podłączone przez HTTP/FFI/Core/Mock do listy wątków. Nazwa jest edytowana inline, archiwizacja wymaga znanego stanu i odświeża listę z serwera po akceptacji. Brak danych nie staje się `false`. Tworzenie i lock pozostają HTTP-only. [Zakres i testy](thread-actions.md).

Bramka rename/archive: 194 testy Rust workspace, ścisły Clippy wszystkich targetów/funkcji, 247 testów aplikacji oraz ponownie 6 testów akcji wątków po końcowych bramkach UI — wszystko przeszło. Mostek został zregenerowany. Kontrola wizualna i działania na koncie nie były wykonywane.

Voice jitter/PLC: samodzielny bufor pojedynczego uwierzytelnionego strumienia ma limity pakietów/bajtów, okno reorder, wrap numeru sekwencji, jawny tick i reset epoki. Początkowa kolejność nie może przesuwać całego bufora poza okno. `VoiceReceiver.concealLoss()` oraz dekodowanie walidują generację i zmieniają stan Opus pod blokadą sesji DAVE. Przeszło 8 testów PaneCordAudio i 5 PaneCordDave; jitter scheduler, transport, urządzenia i aplikacja nadal wymagają połączenia. [Kontrakt](voice-jitter-buffer.md).

Tworzenie wątku z wiadomości jest podłączone przez FFI i Core/Mock do menu wiadomości oraz formularza nazwy. Wymaga aktualnego, wczytanego źródła w wybranym kanale tekstowym/ogłoszeniowym; nie dołącza i nie nawiguje automatycznie. Wyniki są chronione przed duplikatami, resetem, zmianą selekcji, anulowaniem i usunięciem źródła. Tworzenie bez wiadomości i lock pozostają do podłączenia. [Kontrakt](thread-create-ffi.md).

`VoiceStreamAdapter` łączy bufor kolejności z odbiornikiem DAVE/Opus i PLC dla jednego SSRC/epoki. Weryfikuje natywną generację także przy insert i wait, propaguje błąd DAVE bez ukrytego PLC. Test dwóch uczestników obejmuje reorder, rzeczywiście pominięty zakodowany pakiet, PLC, limity i reset/rekey. Nadal brakuje transportowego scheduler/device/FFI połączenia z aplikacją. [Kontrakt](voice-jitter-buffer.md).

Bramka adaptera stream/create-thread: 195 testów Rust workspace, ścisły Clippy wszystkich targetów/funkcji, 251 testów aplikacji Swift i 5 testów PaneCordDave przeszło. Mostek został zregenerowany, formatowanie i whitespace checks przeszły. Kontrola wizualna, urządzenia i konto nie były używane.
