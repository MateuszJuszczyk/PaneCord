# PaneCord — plan naprawy aplikacji macOS i backendu

Stan przeglądu 11.12.2026 · rewizja `1fb47fff` · macOS / Swift → UniFFI → Rust

**Rekomendacja na teraz** — wstrzymać testy z prawdziwym kontem. Przed powrotem do prób sprzętowych zweryfikować mikrofon po uśpieniu, aktywne urządzenia i zmiany trasy sieciowej w odizolowanym środowisku. Diagnostykę ograniczenia prowadzić równolegle na zapisanych, zanonimizowanych zdarzeniach. Żaden z poniższych błędów nie dowodzi przyczyny decyzji Discorda.

**130 zadań w 25 obszarach.** A–G obejmują pierwotny przegląd. H–Q dodają 25 ustaleń z kodu, 26 scenariuszy do sprawdzenia i 7 pomiarów. R–Y dodają 36 zadań z przeglądu Q4. Liczba zadań obejmuje też weryfikację, nie jest liczbą wykrytych awarii.

### Stan po przeglądzie integracyjnym

**83 ze 130 kryteriów odhaczone, 47 pozostaje otwartych lub częściowych.** Przebieg przed przygotowaniem kandydata do wydania `CARGO_NET_OFFLINE=true PANECORD_NETWORK_TESTS=0 ./scripts/ci-local.sh` zakończył się wynikiem **PASS w 264 s**. Rust zaliczył 1332 testy, jeden został pominięty. Songbird zaliczył 17 testów. Swift Testing zgłosił powodzenie 8 przypadków PaneCordCore i 2461 przypadków aplikacji w 293 zestawach, w tych liczbach pominięto odpowiednio 2 i 1 test sieciowy. Przeszły też formatowanie, Clippy, rozwiązywanie wersji, generowanie UniFFI i budowanie aplikacji. Sprawdzony osobno pakiet debug 102 powstał przed ostatnią poprawką edytora. Nie jest artefaktem końcowego CI ani wydaniem do dystrybucji.

Opisy ustaleń odnoszą się do rewizji bazowej. Zaznaczenie oznacza sprawdzenie danego kryterium w opisanym środowisku. Puste pole może oznaczać także wdrożoną zmianę bez pełnego testu. Pomiary debug są lokalne i nie stanowią budżetu wydajności dla innych komputerów.

| Obszar | Co działa w lokalnym kodzie | Pozostały zakres |
|---|---|---|
| A, E, F, J, R, S, Y | Bramka PCM przed wysyłką, ograniczenie kolejki, lokalny stop, ponowny start po zdalnym DELETE, zmiana grupy DAVE, H.264 i HEVC, kontrola jakości po przygotowaniu źródła | Fizyczna kamera, mikrofon, uśpienie, zmiany zgód, analiza wątków i uchwytów w pełnej rozmowie |
| B, C, D, G | Generacja właściciela SQLite również przy A → B → A. READY otwiera wysyłkę po potwierdzeniu projekcji. Trzy odrzucenia sesji lub błędy protokołu zatrzymują kolejne próby. 4008 zatrzymuje od razu | Macierz utraty sieci i wybudzeń, integracja z rzeczywistym magazynem poświadczeń, sprawdzenie wersji dystrybucyjnej na drugim Macu |
| H, I, K, L | Zapis z ponownym wyborem celu, rotacja poświadczeń, wspólne usługi okien, zamykanie RPC z klientem | Drugi wolumin, uprawnienia systemowe, akcje rzeczywistych banerów po przełączeniu |
| M, N, T, U, V | Szkice wielu okien, konwersja TIFF poza MainActor, walidacja przed kolejną operacją moderacji, komunikat o limicie wyszukiwania | Język podczas pracy w dwóch oknach, VoiceOver i obsługa klawiaturą w rzeczywistym UI |
| O, P, Q, W, X | Start JS poza MainActor, limit kolejki, ograniczenia odpowiedzi HTTP, rotacja konfiguracji proxy, oddzielny katalog pakietu i weryfikacja przed podmianą | Pełna macierz transportów i PAC, pomiary całego procesu z mediami i JS, podpis dystrybucyjny i notaryzacja |

### Dopuszczenie do dystrybucji

[Procedura wydania](releasing.md) oddziela lokalną kompilację od paczki dla użytkowników. Przed pierwszym przywróceniem sesji aplikacja pokazuje informację o ryzyku ograniczenia konta, tożsamości klienta oraz danych na dysku. Dopiero akceptacja pozwala rozpocząć logowanie. Identyfikacja klienta pozostała bez zmian. Brak potwierdzenia dopuszczalności tej integracji przez Discord pozostaje ryzykiem wydania.

Wydanie wymaga zgodności wersji i czystej rewizji, właściwego zespołu Developer ID, znacznika czasu, hardened runtime, właściwych uprawnień, notaryzacji, testu Gatekeepera oraz sprawdzenia archiwum po rozpakowaniu. Dołączyć źródła tej samej rewizji i sprawdzić licencje. Przed udostępnieniem trzeba także zebrać wyniki prób sprzętowych. Zaliczone testy offline nie potwierdzają działania na rzeczywistym koncie.

### Dwanaście ustaleń z niezależnego przeglądu

Poniższe poprawki uzupełniają pierwotne zadania. Nie zwiększają liczby 130.

| Nr | Miejsce i zachowanie po zmianie | Sposób sprawdzenia |
|---|---|---|
| 1 | Przy zapominaniu sprawdzić trwały token, nawet gdy po odmowie zapisu B w pamięci jest już B, a na dysku A | AccountSwitchTests i ponowne otwarcie testowego SessionKeychain |
| 2, 12 | Globalna historia wzmianek bez właściciela pozostaje nieprzypisana. Okna jednej sesji współdzielą skrzynkę | MentionInboxTests, WindowModelRegistryTests |
| 3 | Pula multimediów porównuje pełny NetworkProxy, także zmianę samych poświadczeń | MediaProxyRouteTests potwierdziły CONNECT IPv4 i SOCKS5 IPv6, zmianę hasła oraz anulowanie. Osobno potrzebny PAC, WebView i osiągalny cel w izolowanej sieci |
| 4, 11 | Odpowiedzi operacji bezpieczeństwa są związane z kontem i próbą. Spóźniony SMS nie zmienia kolejnego formularza | Przełączenie przy otwartym formularzu oraz zatrzymanie odpowiedzi SMS 204 i 400 |
| 5 | Przed TTS działa filtr spoilerów, także urwanych | SpokenMessageTests |
| 6 | Spotify czeka na wynik kontroli zgody, błąd nie zezwala na publikację | Lokalny utwór podczas wstrzymanego odczytu połączeń |
| 7 | Każde okno zachowuje wybór, ostatnie zwolnienie zamyka kanał w Rust | WindowSubscriptionTests z lokalnym Gateway i rzeczywistym adapterem |
| 8, 9 | Intencja zachowuje serwer. Odpowiedź otwiera cel, potwierdzenie odczytu nie zmienia widoku. Wszystkie banery przechodzą wspólną kontrolę właściciela | NotificationActionTests, ręcznie potwierdzić opóźnione dostarczenie przez macOS |
| 10 | Rozłączenie po 4008 nie kasuje komunikatu o ograniczeniu | Jedna partia i osobna późniejsza partia zmian |

**Regresja edytora.** Test AppKit odtworzył przypadek, w którym kliknięcie sugestii zmieniało widoczne pole, a po ponownym otwarciu kanału w szkicu zostawał sam ukośnik. Podpowiedzi, emoji, wzmianki i nowa linia zapisują teraz wynik edycji do tego samego magazynu co wpisywanie z klawiatury. Samo odtworzenie szkicu nadal nie jest edycją. Test kliknięcia podpowiedzi oddzielono od współdzielonych ustawień.

**Diagnostyka i wylogowanie.** W pamięci pozostaje do 200 rekordów. Podgląd Swift filtruje kategorie przed kopiowaniem. Numer próby, status i długość kolejki są dostępne tam, gdzie przekazuje je źródło. To nie jest pełny zapis komunikacji sieciowej. Testy lokalne obejmują pojedyncze wywołanie logout przy 204, 401, 429 i przekroczeniu czasu. Błąd usuwania danych lokalnych oraz brak potwierdzenia serwera są raportowane osobno.

**Pomiary multimediów.** Zatrzymana kolejka mikrofonu przyjęła 8 ze 100 buforów. Koder zachował 3 ostatnie klatki ze 120, zatrzymanie trwało 91,1 ms. Przy 1, 4 i 8 kamerach z ekranem p95 dekodowania syntetycznych klatek kluczowych wyniosło 6,42 / 14,95 / 29,49 ms. Ostatni wynik przekracza czas klatki przy 60 Hz. Przed przeniesieniem dekodowania porównać w release nagranie ze zwykłymi klatkami różnicowymi, zmierzyć opóźnienia przewijania i odrzucanie spóźnionych klatek. Konwersja obrazu 4K ze schowka poza głównym wątkiem zajęła 82,8 ms.

**Songbird.** [Rozszerzony przebieg offline](../scripts/test-songbird-offline.sh) generuje materiały lokalnie i uruchamia testy w katalogu tymczasowym. Przeszły 44 testy, odfiltrowano 16. Nie potwierdza to integracji z zewnętrznymi usługami. Obowiązkowy zestaw CI obejmuje 17 testów mediów i DAVE.

**Pakiet X1, X2 i X4.** Dwa lokalne pakiety debug `0.1.0-beta.1` z numerami 101 i 102 powstały poza drzewem projektu bez rejestracji w macOS. Wersja 102 usunęła testowy stary zasób. [Kontrola](../scripts/verify-bundle.sh) sprawdziła podpis ad hoc, pliki informacji o zależnościach, języki, identyfikatory, zasoby i ścieżki bibliotek. Zmiana podpisanego zasobu w kopii została wykryta. Wymuszono przerwanie etapu podpisywania wersji 103 przed instalacją. Plik Info.plist wersji 102 zachował identyczny skrót, a cały pakiet ponownie przeszedł weryfikację. Nie uruchamiano aplikacji ani nie podpisywano jej do dystrybucji.

**Wcześniejsze przebiegi przed ostatnią integracją**

**Próby integracji.** Dwa filtrowane przebiegi Swift po zmianach w oknach, formularzach i wiadomościach zaliczyły odpowiednio 145 i 85 testów. Zakresy mogą się pokrywać. Po odbudowaniu biblioteki Rust i ponownym linkowaniu pełny przebieg aplikacji z wyłączonymi testami sieciowymi zaliczył 2423 testy w 292 zestawach. Obejmował odrzucenie starego bufora przy ponownym otwarciu PTT, zdarzenia osi czasu, migrację testowego magazynu poświadczeń i błąd usuwania starszego hasła proxy. Dwa nowe testy kont początkowo czytały dane za wcześnie. Po uwzględnieniu czasu projekcji konta oba przeszły w pełnym przebiegu. Na sprzęcie sprawdzić również szybkie puszczenie i ponowne przytrzymanie klawisza, gdy bufor starej wypowiedzi czeka jeszcze w kolejce.

**Konta I5, Q2 i Q3.** Trzy przypadki w [OfflineAccountLifecycleTests](../app/Tests/PaneCordKitTests/OfflineAccountLifecycleTests.swift) zaliczyły także 10 oddzielnych powtórzeń. Testy używają procesów potomnych, tymczasowych domen ustawień i pamięciowego magazynu tokenów. Sprawdzają A → B, odrzucenie B z powrotem do A, dwa modele okien, spóźniony transfer, zachowanie pliku i czyszczenie indeksu mediów. W 30 cyklach po zakończeniu odbioru zmian zwolniono obserwowane modele, obserwatorów, kontroler głosu i klienta. Do uzupełnienia pozostaje ten sam scenariusz z aktywnym PTT, próbkami audio i oczekującym wynikiem JS. Nie mierzono wszystkich deskryptorów procesu.

**Zakres usuwania nieaktywnego konta.** Znika lokalny token, zapis wyboru kanału oraz historia pobrań. Pozostają szkice, wzmianki, ulubione kanały i same pobrane pliki. Sprawdzono zachowanie danych drugiego konta. Przed rozszerzeniem zakresu usuwania uzgodnić treść potwierdzenia w interfejsie i zasady zachowania szkiców. Pliki zapisane przez użytkownika pozostawić na dysku.

**AppKit N4–N5.** Po zmianie demontażu tabeli przeszło 27 testów z filtrem MessageList, w tym 7 nowych. Kontroler przy zamykaniu zapisuje wysokości jeden raz, anuluje pracę związaną z rozmiarem i fokusem, odrzuca spóźnione raporty widoczności. Dopasowanie spoilera w kompilacji debug trwało około 0,71 ms dla 1002 wierszy oraz 7,04 ms dla 10 008 wierszy. Pomiar obejmuje samo wyszukiwanie, bez przewijania i wyznaczania wysokości. Przed decyzją o indeksie zmierzyć w release p95 czasu klatki i przesunięcie kotwicy podczas interakcji. Sprawdzić oznaczenie przeczytania w rzeczywistym aktywnym oknie.

**Wtyczki O3–O5.** Przeszły 33 testy z filtrem Plugin. Uruchomienie skryptu jest serializowane poza MainActor. Zmiana konta unieważnia stary start. Limit dwóch żywych silników na identyfikator pozostaje po ponownym skanowaniu. Zablokowany silnik zajmuje miejsce aż do zwolnienia, limit nie zatrzymuje trwale zawieszonego kodu. W próbie 2000 żądań po 512 bajtów kolejka osiągnęła 64 wpisy, czyli 32 KiB samej treści, i opróżniła się w 38 ms. Pominięte wiersze mogą ponowić próbę przy kolejnym rysowaniu. Wzrost pamięci procesu o 21,5 MiB obejmował równoległe testy i wymaga pomiaru w izolacji.

**Pakiet lokalny.** Pierwszy pakiet debug zbudowany do katalogu tymczasowego bez rejestracji przeszedł kontrolę podpisu ad hoc przez `codesign --verify --strict`. Sprawdzono numer kompilacji, rewizję, znacznik lokalnych zmian i zgodność pliku informacji o transporcie z repozytorium. Próba poprzedza dalsze zmiany Swift. Nie stanowi potwierdzenia gotowości do dystrybucji.

**Weryfikacja częściowa.** Po powiązaniu zadań startowych z cyklem życia klienta powtórzono kontrolę formatowania, Clippy z odrzucaniem ostrzeżeń i pełny zestaw Rust. W przebiegu `cargo test --offline --all-features` w katalogu `core` przeszło 1317 testów. Test sieciowy `gateway_hello` pozostał pominięty. Po zmianie obsługi DAVE ponowiono 522 testy bibliotek pc-voice i pc-ffi z wynikiem pozytywnym. Te przebiegi nakładają się. Kolejne zmiany wymagają ponowienia testów przed wydaniem.

**Dwa osobne zestawy testów DAVE.** Produkcyjny klient korzysta ze sterownika Songbird przez pc-voice. [Osobny krok lokalnego CI](../scripts/test-songbird.sh) wykonał 17 testów z funkcjami Cargo klienta. Sprawdza też nazwy czterech obowiązkowych przypadków, w tym brak wysyłki podczas zmiany grupy. Samodzielny pakiet Swift PaneCordDave wymaga w skrypcie SDK macOS 26.5 i arm64. W świeżym katalogu zbudowano przypięte libdave, uruchomiono testy upstream, próbę uruchomienia i 5 testów Swift, w tym negocjację dwóch lokalnych uczestników z Opus. vcpkg ostrzegł o katalogach debug/include i debug/share w porcie mlspp. Żaden z tych przebiegów nie wymagał konta Discord.

**Multimedia.** Zaktualizowano [PANECORD.patch](../core/vendor/songbird/PANECORD.patch) i zastosowano do tymczasowej kopii Songbird 0.6.1 z lokalnego rejestru Cargo. Porównanie 24 plików tekstowych z wersją projektu było zgodne. Poza filtrem CI pełny zestaw biblioteki Songbird miał 43 sukcesy i 14 niepowodzeń w obszarach input i tracks. Brakuje programu `yt-dlp`, ale nie potwierdzono indywidualnie przyczyny każdego błędu. Samodzielny PaneCordAudio zaliczył 8 testów. W aplikacji sprawdzono zmianę rozmiaru H.264, limit sześciu dekoderów i odrzucenie jakości niedostępnej przy starcie transmisji. Pozostają próby odłączania fizycznej kamery i VoiceOver w aktywnej rozmowie.

**Testy na macOS.** W PaneCordCore zaliczono pięć przypadków lokalnych, w tym 204, 429 i timeout. Dwa testy sieciowe pozostały wyłączone. Zmianę starego wpisu Keychain sprawdzamy na podstawionym magazynie. Kod dla systemowego pęku kluczy korzysta z przestarzałej funkcji SecAccessCreate do aktualizacji ACL w istniejącym magazynie plikowym. Testy z atrapą nie dowodzą, że macOS zaakceptuje nową listę dostępu na istniejącym wpisie. Do sprawdzenia na izolowanym pęku z syntetycznym wpisem przed wydaniem.

**Od czego zacząć** — [mikrofon](#a) · [izolacja kont](#b) · [pliki](#h) · [utracone zwolnienie PTT](#j) · [wyniki weryfikacji](#wyniki)

| Obszar | Nawigacja |
|---|---|
| Połączenie | [Gotowość](#c) · [Ponowienia](#d) · [Go Live](#e) · [Kamera](#f) · [Logowanie](#g) |
| macOS | [Keychain](#i) · [Powiadomienia i okna](#k) · [IPC i Spotify](#l) · [Wiadomości](#m) · [AppKit](#n) |
| Utrzymanie | [Wtyczki](#o) · [Transport i pakowanie](#p) · [Testy i luki](#q) |
| Multimedia i administracja | [DAVE](#r) · [Kodeki](#s) · [Moderacja](#t) · [Wyszukiwanie](#u) |
| Dostępność i wydanie | [VoiceOver](#v) · [Sieć](#w) · [Pakiet](#x) · [Premium](#y) |

| Kolejność | Priorytet | Usterka lub ryzyko | Warunek zamknięcia |
|---|---|---|---|
| A | P0 | Pełna kolejka może zablokować lokalne mute i deafen | Po wyciszeniu żaden nowy bufor mikrofonu nie trafia do wysyłki |
| B | P0 | Dwie sesje mogą pisać do tej samej bazy i usuwać sobie dane | Stary klient nie może zmienić ani odczytać danych nowej sesji |
| C | P1 | Gateway zgłasza gotowość mimo błędu przetwarzania READY | Dopiero spójny stan konta otwiera kolejki poleceń |
| D | P1 | Powtarzające się odrzucenia sesji bez końca | Skończona liczba prób i widoczny powód zatrzymania |
| E | P1 | Go Live może nie ruszyć po zakończeniu przez serwer | Ponowny start wysyła dokładnie jedno nowe żądanie |
| F | P1 | Kamera i zakończenie rozmowy przy przeciążeniu | Natychmiastowy stop lokalny, ograniczone oczekiwanie na sygnalizację |
| G | P1 | Logowanie, odwołanie sesji i dane na dysku | Jawne granice zaufania i rozróżnienie wyniku lokalnego od zdalnego |

P0 oznacza blokadę wydania ze względu na prywatność. P1 oznacza naprawę przed powrotem do testów integracyjnych objętej funkcji. Kolejność jest rekomendacją. Każdy punkt zacząć od testu regresji, potem wprowadzić minimalną zmianę i powtórzyć test. Nie łączyć zmian w transporcie z naprawą maszyny stanów.

## 0. Co wiadomo o ograniczeniu konta

[Serein opisuje profil Electron](https://github.com/ViceVerse-cz/Serein/blob/HEAD/docs/authentication.md), a [README projektu](https://github.com/ViceVerse-cz/Serein#readme) wprost ostrzega o ryzyku utraty konta. Brakuje danych o liczbie kont, czasie obserwacji i decyzjach Discorda. Nie można z tego wyprowadzić zerowego ryzyka. [Polityka Discorda](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023) zabrania m.in. automatyzacji zwykłych kont i modyfikowania klienta. Nie wiemy, jak Discord sklasyfikował tę sesję.

W PaneCordzie [opis tożsamości](../core/crates/pc-identity/src/lib.rs#L18) rozróżnia profil i rzeczywisty transport. [Fabryka Swift](../app/Sources/PaneCordKit/Stores/AppSession.swift#L954) zwykle wybiera [transport Chromium](../core/crates/pc-ffi/src/lib.rs#L17476), z możliwością powrotu do URLSession. Sam komentarz o TLS nie wystarcza do ustalenia użytej ścieżki. Nie zmieniać parametrów profilu na podstawie pojedynczego incydentu.

### Odniesienie do Serein i granice logowania

Porównanie z [opisem logowania Serein](https://github.com/ViceVerse-cz/Serein/blob/main/docs/authentication.md) dotyczy zachowania po błędzie. Nie ma porównywalnych danych o ograniczeniach kont. Ocena dotyczy tylko wymienionego zachowania, bez wnioskowania o decyzjach Discorda.

- **Mniej automatycznych prób** przy wygaśnięciu QR. W obu projektach sprawdzić liczbę nowych połączeń po pozostawieniu formularza bez interakcji. Kryterium PaneCord to zero dodatkowych połączeń po wygaśnięciu do chwili kliknięcia.
- **Taki sam cel** dla 429, jednej aktywnej metody, wyzwań oraz gotowości. Sprawdzać przez lokalne odpowiedzi 429 z ułamkowym czasem, różnymi nagłówkami i niepoprawnym JSON. Gdy serwer podaje kilka czasów, przyjąć najdłuższy i zaokrąglić w górę. Sprawdzić również odrzuconą odpowiedź starego arkusza po otwarciu nowego.
- **Luka względem Serein** przy czyszczeniu haseł i kodów. Pola formularza są czyszczone po przekazaniu wartości i przy opuszczeniu widoku. Brakuje potwierdzenia wyzerowania kopii Swift, UniFFI i buforów transportowych. Zmierzyć czas życia danych syntetycznych w kompilacji testowej, sprawdzić cofanie edycji oraz ukrycie kodu w systemie dostępności.
- **Brak porównania wydajności i stabilności.** Do porównania ponowień, utraty dźwięku i pauz interfejsu użyć identycznych lokalnych śladów czasowych, wersji obu klientów zapisanych w raporcie i osobnych wyników p50/p95. Wymaga to dwóch uruchamialnych zestawów testów i porównywalnego środowiska. Nie testować odporności na ograniczenia przez wywoływanie ich na kontach.

| Zdarzenie | Serein według dokumentacji | PaneCord |
|---|---|---|
| HTTP 429 podczas logowania | Formularz i QR czekają na upływ wskazanego czasu | Jeden termin oparty na zegarze monotonicznym dla hasła, MFA, SMS, otwarcia WebView i QR w obrębie AppSession. Zmiana metody nie zeruje terminu. Restart procesu go nie zachowuje |
| Ponowna weryfikacja | Jedna próba po rozwiązaniu przez człowieka | Jedno powtórzenie formularza przez CaptchaRetry, brak kolejnych automatycznych prób |
| Wygaśnięcie QR | Do czterech odnowień przy określonych przyczynach | Brak automatycznego odnowienia, kolejny kod na żądanie |
| Zapis poświadczeń | Po gotowości, sygnalizacja awarii magazynu | Przy starcie bez cache wymagana zgodność REST, potwierdzonego Gateway i wybranego konta. Odpowiedź REST dla bota jest odrzucana. Offline obowiązuje właściciel zweryfikowanego snapshotu |
| Wylogowanie | Lokalny wynik nie potwierdza zdalnego odwołania | Osobno wynik SQLite, Keychain i odpowiedź HTTP. Brak potwierdzenia nie powoduje ponawiania |

Hasło i kody MFA przechodzą przez formularz Swift i bibliotekę Rust. Nie zakładać wyzerowania wszystkich kopii w pamięci. QR używa tymczasowego klucza procesu, zamknięcie lub anulowanie kończy próbę. WebView korzysta z nietrwałej sesji, ale aplikacja uzyskuje dostęp do poświadczenia strony. Ten ekran i obserwator poświadczeń kompilują się wyłącznie w debug. Wersja release pozwala użyć QR lub formularza natywnego. Magazyn cookies urządzenia transportu Chromium ma osobny czas życia i może przetrwać zmianę konta. Nie utożsamiać go z tokenem użytkownika ani nie obiecywać usunięcia przy zapomnieniu konta.

### Zakres oficjalnej autoryzacji

Na podstawie [listy zakresów OAuth2 Discorda](https://docs.discord.com/developers/topics/oauth2). Przed zmianą produktu potwierdzić dostęp przyznany konkretnej aplikacji.

| Potrzeba | Dostęp i ograniczenia |
|---|---|
| Identyfikacja i lista serwerów | `identify` i `guilds` udostępniają podstawowy profil i listę serwerów |
| Prywatne kanały i treść rozmów | `dm_channels.read` dotyczy metadanych i wymaga zgody Discorda. `messages.read` dotyczy lokalnego RPC. Nie daje uniwersalnego odczytu REST ani wysyłania jako użytkownik |
| Kontakty | `relationships.read` jest powiązany z Social SDK. Sprawdzić warunki dostępu przed projektowaniem zastępstwa |
| Rozmowa głosowa | `voice` wymaga zgody. `rpc.voice.read` oraz `rpc.voice.write` dotyczą lokalnego RPC i wymagają zatwierdzenia |
| Kamera, Go Live i pełna sesja Gateway | Lista nie podaje samodzielnego zakresu zapewniającego wszystkie te funkcje. OAuth2 nie jest potwierdzonym zamiennikiem całego klienta |

- [ ] Zanotować dokładny komunikat, godzinę ze strefą, wersję aplikacji, ostatnią czynność oraz czas od logowania. Jeżeli to [Limited Access](https://support.discord.com/hc/en-us/articles/6461420677527-Limited-Access-FAQ), skorzystać z oficjalnej opcji odzyskania dostępu. Nie powtarzać incydentu na drugim koncie.
- [ ] Oddzielić HTTP 429, błąd uwierzytelnienia 4004 na głównym Gateway, op 9, nieudany handshake głosowy oraz ograniczenie widoczne w oficjalnej aplikacji. Żadne z pierwszych czterech samo nie potwierdza ostatniego. [Obsługa ograniczeń DM](account-restrictions.md) dotyczy konkretnych operacji.
- [x] Dodać lokalny, ograniczony bufor zdarzeń w pamięci, np. 200 wpisów. Zapisywać czas względny, fazę, numer próby, rodzaj transportu, kod odpowiedzi, powód zamknięcia jako enum, długość kolejki i wynik operacji. Oddzielić Gateway, voice i Go Live. Eksport wyłącznie na żądanie po podglądzie.
- [x] Test redakcji na sztucznych danych. W eksporcie nie mogą wystąpić identyfikatory kont, kanałów i sesji, pełne adresy URL, surowe błędy serwera, nagłówki, tokeny, cookies, QR, SDP, wiadomości ani treść mediów. Przejrzeć też publiczny log błędu w [VoiceController](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L595).

<a id="a"></a>

## A. Wyciszenie musi działać lokalnie przy awarii Gateway

**Potwierdzona kolejność operacji.** [Swift](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L602) aktualizuje kontrolki po sukcesie FFI. [set_voice_controls](../core/crates/pc-ffi/src/voice.rs#L738) najpierw używa try_send na kolejce o pojemności 16 partii. Błąd kończy funkcję przed zmianą flag i wywołaniem runtime.mute. [submit_voice_pcm](../core/crates/pc-ffi/src/voice.rs#L1000) nadal widzi stare flagi. UI zgłasza błąd, lecz aktywny mikrofon może dalej nadawać. To scenariusz warunkowy, bez dowodu jego wystąpienia u użytkownika.

- [x] Przy włączeniu mute lub deafen najpierw zamknąć lokalną bramkę PCM pod blokadą stanu, wywołać istniejące [runtime.mute](../core/crates/pc-voice/src/runtime.rs#L417) i opróżnić zaległe próbki. Przy deafen zatrzymać także lokalny odsłuch i dźwięk oglądanego ekranu. Nie utożsamiać wyciszenia mikrofonu z zatrzymaniem osobnego audio Go Live.
- [x] Oddzielić stan lokalny od oczekującej synchronizacji. Utrzymać najwyżej jeden najnowszy stan kontrolek na generację. Nie scalać join, leave ani start/stop transmisji. Po odzyskaniu miejsca wysłać aktualny komplet flag, bez przywracania poprzedniej kamery.
- [x] W Swift pokazać faktyczne wyciszenie i osobno problem synchronizacji. Opóźniona odpowiedź lub odczyt stanu nie może odblokować mikrofonu. Wznowienie wymaga aktualnego, jawnego żądania użytkownika. Zweryfikować skrót klawiszowy i push-to-talk.
- [x] Test pełnej i zamkniętej kolejki z aktywnym odbiornikiem PCM. Po lokalnym mute kolejne 10 ramek odrzucone, brak odtworzenia zaległych po unmute. Powtórzyć z deafen, szybkim mute → unmute → mute i zmianą kanału podczas oczekiwania. Sprawdzić wynik w Swift oraz liczbę ramek na wyjściu Rust.

<a id="b"></a>

## B. Izolacja kont i uporządkowane zamykanie

**Potwierdzony wyścig w kodzie, możliwy skutek wymaga testu.** [signOut](../app/Sources/PaneCordKit/Stores/AppSession.swift#L342) może od razu wybrać następne konto. [resetAttempt](../app/Sources/PaneCordKit/Stores/AppSession.swift#L569) uruchamia shutdown w osobnym zadaniu. Oba klienty otwierają Core-v1. [shutdown](../core/crates/pc-ffi/src/lib.rs#L5715) przed czyszczeniem czeka na zakończenie sesji i [zdalne wylogowanie](../core/crates/pc-http/src/lib.rs#L3251) do 5 s. Każdy klient ma własny [DiskWriter](../core/crates/pc-ffi/src/disk.rs#L31). Porządek jednej kolejki nie obejmuje drugiej.

Scenariusz do odtworzenia offline: A rozpoczyna logout → B otwiera bazę i zapisuje READY → A wykonuje Clear → B traci cache. Przy zwykłym przełączeniu spóźniony zapis A może też trafić do bazy używanej przez B. Nie potwierdzono wyświetlenia cudzych wiadomości. [has_cached_startup](../core/crates/pc-ffi/src/lib.rs#L5806) sprawdza obecność użytkownika w obu projekcjach, ale nie porównuje ich identyfikatorów.

- [x] Najpierw wprowadzić w AppSession oczekiwanie na zakończenie poprzedniego zapisu i zamknięcie cache przed otwarciem tej samej bazy. Objąć prewarm, anulowany login, zmianę konta, powrót po błędzie, rotację tokenu i automatyczny wybór po logout. Nie blokować głównego wątku. Ustalić jeden właścicielski proces zamykania, również przy dwukrotnym shutdown.
- [x] W [CacheStore](../core/crates/pc-cache/src/lib.rs#L251) scalić usunięcie danych i zmianę właściciela w transakcję. [start](../core/crates/pc-ffi/src/lib.rs#L1538) ignoruje dziś oba błędy. Przy błędzie wyłączyć odczyty i zapisy cache tej sesji oraz wystartować z pustą pamięcią. Sam reset RAM nie zabezpiecza [odczytu historii](../core/crates/pc-ffi/src/lib.rs#L5314).
- [x] Zapisywać account i navigation z jednego READY w jednej transakcji. Przy odczycie wymagać zgodnego właściciela i tego samego ID użytkownika w obu projekcjach. Nie udostępniać danych prewarm przed sprawdzeniem właściciela. Odrzucić częściowy snapshot, także po przekroczeniu limitu rozmiaru.
- [x] Zamknąć przyjmowanie nowych zapisów przed końcową barierą. Zwrócić wynik czyszczenia zamiast potwierdzać sam odbiór polecenia. Rozdzielić lokalne usuwanie danych od czekania na sieć. Test zatrzymuje logout A na barierze, uruchamia B, zwalnia A i sprawdza bazę po ponownym otwarciu.
- [x] Dodatkowe testy na tymczasowym SQLite: A → B → A, awaria transakcji w połowie, zamknięty writer, zapis po zamknięciu, niespójne ID, rotacja tokenu oraz przerwanie między zapisami. Sprawdzić treść historii i właściciela, nie tylko liczbę rekordów.
- [ ] Dopiero jeśli wymagane jest zachowanie osobnego cache offline dla wielu kont, zaplanować osobne katalogi z migracją. Minimalna poprawka może zachować jedną bazę z wyłącznym właścicielem. Nie kasować szkiców ani wpisów Keychain w ramach migracji cache.

<a id="c"></a>

## C. Jednoznaczna gotowość Gateway

[Gateway](../core/crates/pc-gateway/src/lib.rs#L856) emituje Ready przed przekazaniem READY do FFI. [FFI](../core/crates/pc-ffi/src/lib.rs#L1671) publikuje Connected, a po udanym przetworzeniu publikuje je ponownie. Przy błędzie wysyła SessionInvalid, ale potwierdzenie ProjectionReady nadal ma wartość (). [Odbiorca](../core/crates/pc-gateway/src/lib.rs#L741) otwiera wysyłkę subskrypcji, statusu i zapytań o członków, mimo że flaga gateway_ready w FFI może być fałszywa.

- [x] Potwierdzenie powinno przenosić wynik projekcji. Otwierać wysyłkę dopiero po sukcesie, publikować Connected raz. Zachować obsługę heartbeat w czasie przetwarzania.
- [x] Zweryfikować obie projekcje przed publikacją. Jeżeli druga zawiedzie, nie pozostawiać nowego konta ze starą nawigacją. Wymagać poprawnego stanu wyjściowego dla RESUMED. Błąd dekodowania nie może usuwać poprawnego tokenu.
- [x] Testy z uszkodzonym READY, poprawnym READY, RESUMED, anulowaniem w trakcie projekcji oraz pełną kolejką. Po błędzie zero komend zależnych od gotowości i zero Connected. Po sukcesie dokładnie jedno Connected. Sprawdzić zimny start i [start z cache](../app/Sources/PaneCordKit/Stores/AppSession.swift#L607).

<a id="d"></a>

## D. Skończone ponowienia i czytelne błędy

[Op 9](../core/crates/pc-gateway/src/lib.rs#L880) przechodzi do [pętli](../core/crates/pc-gateway/src/lib.rs#L568) ze stałym losowym odstępem 1–5 s. Limit prób wznowienia usuwa stan resume, ale nie kończy całej pętli. Kod 4004 już ją zatrzymuje. Nie ma dowodu, że op 9 wystąpił w badanym incydencie.

- [x] Zaproponowany bezpiecznik aplikacji to maksymalnie trzy kolejne odrzucenia op 9, potem zatrzymanie i jawna akcja użytkownika. To lokalna propozycja, nie limit Discorda. Liczyć łącznie próby wznowienia i nowej sesji. Zerować po 60 s stabilnej gotowości, nie po samym otwarciu socketu.
- [x] Oddzielić utratę sieci, odrzucenie sesji, błąd konfiguracji, nieważne dane logowania oraz ograniczenie częstotliwości. Zachować opóźnienie po awarii sieci, obsłużyć osobno kod 4008, respektować przekazany czas oczekiwania HTTP. Nie ponawiać automatycznie operacji wymagających interakcji. [Kody Gateway](https://docs.discord.com/developers/topics/opcodes-and-status-codes#gateway-gateway-close-event-codes) · [limity HTTP](https://docs.discord.com/developers/topics/rate-limits).
- [x] Przenieść powód zatrzymania przez FFI do AppSession dla obu ścieżek startu. Po zatrzymaniu wyłączyć także inicjowane w tle ponowienia tej sesji. Nie usuwać danych logowania na podstawie samego op 9.
- [ ] Z kontrolowanym zegarem sprawdzić serię op 9 true/false, 4004, 4008, brak sieci, wybudzenie i anulowanie. Po zatrzymaniu przez 10 minut czasu testowego licznik otwarć pozostaje stały. Sprawdzić, że ręczne wznowienie nie tworzy dwóch pętli.

<a id="e"></a>

## E. Go Live po zakończeniu przez serwer

[VoicePacer](../core/crates/pc-gateway/src/lib.rs#L235) zapamiętuje klucz po Start i usuwa go po lokalnym Stop lub pełnym resecie. [STREAM_DELETE w FFI](../core/crates/pc-ffi/src/voice/screen.rs#L490) usuwa lokalną sesję. Gateway nie usuwa wtedy odpowiadającego wpisu. Przy nadal aktywnej rozmowie kolejny Start dla tego samego klucza może zostać odfiltrowany, choć FFI już czeka na odpowiedź.

- [x] Dodać obsługę usunięcia konkretnego klucza w VoicePacer przed przekazaniem zdarzenia dalej. Uporządkować active_streams, watched_streams i last_watch. Nie resetować innych transmisji, mute ani stanu kanału.
- [x] Testować przez rzeczywistą kolejkę Gateway i kontrolowany transport w pamięci. Start K → zdalny DELETE K bez lokalnego Stop → Start K musi dać dwa wysłane starty łącznie. Dwa lokalne Start K bez DELETE nadal dają jeden. Sprawdzić też obcy klucz, powtórzony DELETE, ponowne oglądanie, spóźnione zdarzenie po zmianie rozmowy i zachowanie timeoutu.
- [ ] Rozróżnić w diagnostyce przyjęcie do kolejki, odfiltrowanie, zapis do socketu i uzyskanie gotowości mediów. Istniejący test voice_pacer_drops_repeats_and_stream_flaps_only obejmuje lokalny Stop, więc nie zamyka tej regresji.

<a id="f"></a>

## F. Kamera, opuszczenie rozmowy i przeciążenie

[Wyłączenie kamery](../core/crates/pc-ffi/src/voice.rs#L1015) może zwrócić sukces mimo braku miejsca na self_video=false. To błąd sygnalizacji. Nie stwierdzono dalszej transmisji obrazu. [Stop ekranu](../core/crates/pc-ffi/src/voice/screen.rs#L408) czeka na miejsce bez własnego terminu w SendingStop. [Leave](../core/crates/pc-ffi/src/voice.rs#L696) również czeka na reserve, a [kolejny join](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L493) czeka na poprzedni leave.

- [x] Najpierw zatrzymać lokalne źródła i odrzucać spóźnione klatki. Dla kamery wykorzystać oczekujący stan z A, aktualizować go wyłącznie dla tej samej generacji. Oddzielić powodzenie lokalnego stop od wyniku sygnalizacji.
- [x] Ograniczyć oczekiwanie na miejsce w kolejce dla stop/leave. Po przekroczeniu terminu anulować oczekujące zadanie i zakończyć lokalną generację. Jeżeli stan serwera pozostaje nieznany, zgłosić to przed następnym join. Nie wysyłać starego leave do nowej rozmowy. Zachować kontrolę numeru próby transmisji.
- [x] [Warstwa Swift](../app/Sources/PaneCordKit/Voice/VoiceClientService.swift#L200) obecnie ignoruje błąd stopVoiceScreen. Przekazać użytkownikowi wynik końcowy, a do diagnostyki wyłącznie kategorię błędu.
- [ ] Testy pełnej, zamkniętej i odblokowanej kolejki. Kamera on → off → on, ekran z dźwiękiem → leave → nowy kanał, odmowa dostępu do urządzenia i utrata Gateway. Po stop zero nowych klatek starego źródła, brak zaległego zadania, brak komendy starej generacji w nowej rozmowie.

<a id="g"></a>

## G. Logowanie i granice przechowywania danych

- [x] Udokumentować osobno [hasło i MFA](../core/crates/pc-auth/src/login.rs#L589), [QR](../core/crates/pc-auth/src/lib.rs#L129) oraz [WebView](../app/Sources/PaneCordKit/Features/Login/WebLoginSheet.swift#L24). WebView odczytuje nagłówek Authorization strony. Priorytetem jest usunięcie zależności od przechwytywania poświadczeń. Ścieżka pozostaje wyłącznie w debug. Skrypt testujący pakiet release wykrywa obecność obserwatora w binarium.
- [x] Sporządzić macierz wymaganych funkcji i oficjalnie dostępnych uprawnień według [OAuth2 Discorda](https://docs.discord.com/developers/topics/oauth2). Nie zakładać, że OAuth2 zastąpi pełną sesję użytkownika. Oznaczyć funkcje bez wspieranego dostępu i przed usunięciem funkcji uzgodnić zakres produktu.
- [x] Zdalny logout obecnie ignoruje status HTTP i timeout. Zwrócić wynik potwierdzony, odrzucony lub nieznany. Zawsze wykonać lokalne wylogowanie i zgłosić błąd czyszczenia niezależnie od sieci. Testy 204, 401, 429, timeout i błąd Keychain. Nie twierdzić, że sesja została zdalnie odwołana bez potwierdzenia.
- [x] [DiskWriter](../core/crates/pc-ffi/src/disk.rs#L85) utrwala okrojony READY przez usuwanie wybranych pól. Zastąpić to jawnym zestawem danych potrzebnych do startu offline. Test doda nowe, nieznane pole wrażliwe również wewnątrz obiektu i potwierdzi jego brak po odczycie z SQLite. Oddzielnie przejrzeć cykl życia cookies urządzenia. Nie traktować ich automatycznie jak tokenu konta.
- [ ] Ujednolicić opis transportu w pc-identity i pc-transport z faktyczną fabryką. Testować wybór obsługiwanej ścieżki i zachowanie ustawień proxy bez ingerowania w mechanizmy wykrywania Discorda.

## Weryfikacja i warunek wydania

Przed wdrażaniem poprawek uruchomiono istniejące testy bibliotek pc-cache i pc-gateway offline. Wynik 9 + 24 zaliczone. Wyniki późniejszych etapów podano w sekcjach H–Q oraz R–Y. Nowe scenariusze A–G nie zostały uruchomione. Nie wykonano testów na żywym koncie ani audytu kryptografii DAVE, kodeków i zależności natywnych.

```bash
# Z katalogu głównego repozytorium
(cd core && cargo test --offline -p pc-cache -p pc-gateway --lib)
(cd core && cargo test --offline -p pc-auth -p pc-http -p pc-voice -p pc-ffi --lib)
./scripts/build-core.sh
./scripts/swiftw test --package-path app --filter VoiceControllerTests
./scripts/swiftw test --package-path app --filter ScreenShareSendTests
./scripts/ci-local.sh
```

- [ ] Dołożyć testy AppSession z dwiema lokalnymi sesjami, chwilową bazą i kontrolowaną odpowiedzią logout. Uruchomić przez pełny zestaw Swift. Bez fizycznej myszy, klawiatury, kamery i konta Discord. Nie generować mouse-down na AppKit.
- [ ] Przy zmianach eksportowanego interfejsu przebudować wiązania UniFFI i sprawdzić ścieżkę Swift → Rust. W scenariuszach współbieżności sterować kolejnością barierami, nie przypadkowymi opóźnieniami.
- [ ] Przed każdym push uruchomić lokalne CI i odnotować wynik oraz całkowity czas w opisie PR. Wynik zielony wymaga także testów nowych przypadków A–G. Samo przejście dotychczasowych testów nie oznacza rozwiązania incydentu.

## Rozszerzenie audytu — Swift, AppKit i integracja z Rust

Poniższe zadania uzupełniają A–G. **Kod** oznacza ustalenie wynikające ze wskazanej ścieżki wykonania. **Test** oznacza hipotezę lub zabezpieczenie regresji. W takiej pozycji najpierw sprawdzić zachowanie i zamknąć zadanie bez zmiany produkcyjnej, jeśli test już przechodzi. **Pomiar** wymaga profilu lub licznika przed optymalizacją. P2 obejmuje odporność i wydajność. Priorytet testu wynika z potencjalnego skutku, nie potwierdza incydentu.

| Etap | Zakres | Kryterium przejścia |
|---|---|---|
| 1. Ochrona użytkownika | A, B, H1, I1, J1–J2, K1 | Brak cichego nadpisania pliku, brak transmisji po utracie kontroli nad PTT, jawne błędy usuwania danych |
| 2. Sesja i okna | C, D, G, I, K, L | Zmiana konta i zamknięcie okna nie zostawiają aktywnych właścicieli starej sesji |
| 3. Wiadomości i pliki | H, M, N | Powtórzenie zachowuje intencję, wadliwe dane nie kończą procesu |
| 4. Multimedia i wtyczki | E, F, J, O | Kontrolowane zatrzymanie i odrzucanie spóźnionych wyników |
| 5. Odporność | P, Q | Powtarzalne pomiary i raport luk przed wydaniem |

<a id="h"></a>

### H. Pobieranie i ochrona istniejących plików

[DownloadCenter](../app/Sources/PaneCordKit/Stores/DownloadCenter.swift#L75) wybiera wolną nazwę na początku. [Publikacja](../app/Sources/PaneCordKit/Stores/DownloadCenter.swift#L217) zastępuje każdy plik zastany na końcu. Ten sam kod obsługuje zwykły zapis i świadome „Zapisz jako”. Obecny test [savingNeverOverwritesAndIsRemembered](../app/Tests/PaneCordKitTests/DownloadTests.swift#L39) nie zamyka okna czasowego między wyborem nazwy a publikacją.

- [x] **H1 · P0 · Kod — nadpisanie bez zgody.** Wstrzymać transfer po wyborze ścieżki, utworzyć pod nią odrębny plik w katalogu testowym, dokończyć transfer. Wymagać zachowania jego bajtów. Wprowadzić jawny tryb zapisu. Dla automatycznej nazwy użyć operacji odmawiającej zastąpienia i przy kolizji ponowić wybór nazwy. Zwrócić faktyczne miejsce zapisu do historii i Findera.
- [x] **H2 · P1 · Kod — ponowienie zapisu.** [retry](../app/Sources/PaneCordKit/Stores/DownloadCenter.swift#L96) przekazuje dawną ścieżkę bez ponownej oceny. Przenieść tryb z H1 przez cały cykl. Test anuluj → dodaj plik o tej nazwie → ponów. Dla zmienionego celu wskazanego ręcznie ponownie uzyskać decyzję przed zastąpieniem.
- [x] **H3 · P1 · Kod — historia między kontami.** Wspólny singleton i klucz PaneCordDownloadHistory przechowują nazwy oraz ścieżki. resetAttempt wywołuje cancelAll, pozostawiając wiersze i źródła w pamięci. Rozdzielić historię per konto, po zmianie odrzucić źródła i możliwość ponowienia z A w B. Starszej historii bez właściciela nie przypisywać automatycznie. Nigdy nie kasować pobranych plików w ramach logout.
- [x] **H4 · P2 · Kod — długa nazwa.** [safeName](../app/Sources/PaneCordKit/Stores/DownloadCenter.swift#L203) skraca wyłącznie trzon. Przy długim rozszerzeniu trzon znika i wynik zaczyna się kropką. Ograniczyć łączny rozmiar UTF-8 z kropką i sufiksem kolizji. Testować emoji, pusty trzon i rozszerzenie dłuższe niż budżet.
- [ ] **H5 · P2 · Pomiar — zapis na MainActor.** Operacja publish jest synchroniczna w zadaniu dziedziczącym aktora. Zmierzyć zapis dużego pliku na innym woluminie i anulowanie. Gdy blokuje UI, przenieść I/O poza aktora, zachowując kwarantannę, obsługę braku miejsca i jedno zakończenie zadania.

<a id="i"></a>

### I. Keychain, zmiana kont i usuwanie danych

- [x] **I1 · P1 · Kod — nieudane usunięcie sekretu.** [AccountRoster.remove](../app/Sources/PaneCordKit/Services/AccountRoster.swift#L153) kasuje wpis oraz znacznik, potem ignoruje błąd tokens.remove. [AppSession](../app/Sources/PaneCordKit/Stores/AppSession.swift#L342) osobno usuwa aktywne poświadczenie. Zwrócić oddzielne wyniki z obu magazynów. Po błędzie nie wznawiać konta, pokazać ostrzeżenie i umożliwić ponowne czyszczenie bez przechowywania tokenu w UserDefaults. Test odmowy usunięcia każdego wpisu oraz ponownego uruchomienia.
- [x] **I2 · P1 · Kod — migracja poświadczeń.** [SessionKeychain](../app/Sources/PaneCordKit/Services/SessionKeychain.swift#L72) ma ścieżkę delete → add. Błąd add zostawia tylko kopię w pamięci procesu. Sprawdzić możliwość aktualizacji atrybutów w miejscu, w pozostałych przypadkach zastosować migrację z weryfikacją przed usunięciem starego wpisu. Test awarii każdego etapu i restartu bez użycia systemowego pęku kluczy.
- [x] **I3 · P1 · Test — nieaktualny znacznik.** [rememberToken](../app/Sources/PaneCordKit/Services/AccountRoster.swift#L166) pomija zapis przy zgodnym skrócie. Zasymulować brak elementu w magazynie mimo obecności znacznika. Unieważniać znacznik po potwierdzonym braku, przywrócić spójność po ponownym logowaniu bez dodatkowych odczytów Keychain na każdej aktualizacji profilu.
- [ ] **I4 · P1 · Kod — wybór aktywnego konta przed sukcesem.** [beginLoading](../app/Sources/PaneCordKit/Stores/AppSession.swift#L475) zapisuje token docelowy przez try? przed walidacją. Przetestować zamknięcie w trakcie A → B, błąd B i powrót do A. Utrwalać aktywny wybór po potwierdzeniu konta, także przy starcie z cache. Nie ukrywać błędu zapisu.
- [ ] **I5 · P1 · Test — zapomnienie nieaktywnego konta.** [removeAccount](../app/Sources/PaneCordKit/Stores/AppSession.swift#L517) usuwa m.in. wybór kanału i media. Sprawdzić osobno szkice, skrzynkę, historię pobrań i ustawienia. Ustalić zakres „zapomnij” widoczny użytkownikowi. W teście nie naruszyć danych konta aktywnego.

<a id="j"></a>

### J. AppKit, push-to-talk i cykl życia mediów

- [ ] **J1 · P0 · Test — utrata keyUp.** [Monitor](../app/Sources/PaneCordKit/Voice/PushToTalk.swift#L204) dopuszcza tryb tylko w aplikacji. [Zmiana aktywności](../app/Sources/PaneCord/PaneCordApp.swift#L51) ustawia fokus klienta. Sprawdzić sekwencję keyDown → utrata aktywności bez globalnego monitorowania → brak keyUp. W tym trybie wymusić zamknięcie bramki przy utracie aktywności i wymagać nowego naciśnięcia. Zachować świadomie skonfigurowane globalne PTT. Testować zdarzenia modelu, bez fizycznego wejścia.
- [ ] **J2 · P1 · Test — uśpienie i zmiana skrótu.** [VoiceController](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L706) trzyma własne held i opóźnienie zwolnienia, monitor przechowuje drugi stan. Wymusić uśpienie, zmianę urządzenia i utratę uprawnień przy wciśniętym skrócie. Po wznowieniu oba stany zamknięte, poprzedni timer nie zmienia nowej sesji.
- [x] **J3 · P1 · Test — bufor po zwolnieniu.** [Tap](../app/Sources/PaneCordKit/Voice/VoiceAudioEngine.swift#L396) sprawdza bramkę przed przekazaniem bufora, worker sprawdza generację urządzenia. Rozdzielić próbki zarejestrowane przed i po zamknięciu. Zmierzyć ogon dźwięku oraz pozostałość w assemblerze przy następnym naciśnięciu. Nie uznawać skonfigurowanego opóźnienia za awarię.
- [x] **J4 · P1 · Test — zniknięcie źródła Go Live.** [prepareForSharing](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift#L258) wyłącza fallback, [streamStopped](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift#L383) rozróżnia publikację od podglądu przez captureSize. Zachować istniejące zabezpieczenie. Test zamknięcia okna przed startem, podczas startu i w transmisji. Nigdy nie opublikować innego okna ani całego pulpitu.
- [ ] **J5 · P1 · Test — odpięcie kamery.** [CameraCapture](../app/Sources/PaneCordKit/Voice/CameraCapture.swift#L354) zatrzymuje aktywny tor z onFrame, podgląd może zmienić urządzenie. Sprawdzić odpięcie w trakcie startRunning, po pierwszej klatce i po stop. Żadna klatka zastępczej kamery nie ma wejść do aktywnej publikacji.
- [x] **J6 · P2 · Pomiar — kolejka kodera.** [VideoFrameGate](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L179) ogranicza tempo, ale [encode](../app/Sources/PaneCordKit/Voice/VideoEncoder.swift#L470) kolejkowaniem zatrzymuje bufory przed kodowaniem. Przy spowolnionym koderze mierzyć liczbę oczekujących CVPixelBuffer i czas stop, który wykonuje queue.sync oraz CompleteFrames. W razie narastania ograniczyć wejście i odrzucać stare klatki przed kodowaniem.
- [x] **J7 · P2 · Test — nakładające się zmiany kamery.** [VideoSendPath.stop](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L218) szereguje zmianę flag w zadaniach. Opóźnić poprzednią operację, przełączyć on → off → on oraz zmienić generację. Ostatni stan ma odpowiadać bieżącej kamerze, bez błędu ze starej próby.

<a id="k"></a>

### K. Powiadomienia i wiele okien

- [x] **K1 · P1 · Kod — gubienie intencji przy zmianie konta.** [routeNotification](../app/Sources/PaneCordKit/Stores/AppSession.swift#L800) ustawia pendingNotification, następnie switchAccount → beginLoading → [resetAttempt](../app/Sources/PaneCordKit/Stores/AppSession.swift#L558) zeruje je przed [install](../app/Sources/PaneCordKit/Stores/AppSession.swift#L931). Przekazać intencję do konkretnej próby już po resecie. Test otwarcia, odpowiedzi i oznaczenia jako przeczytane. Po udanej zmianie dokładnie jedno działanie na B, po anulowaniu lub powrocie do A zero wysyłek.
- [x] **K2 · P1 · Kod — ostatnie okno przejmuje callback.** [RootView](../app/Sources/PaneCordKit/Features/RootView.swift#L137) ustawia globalne onAction i bezwarunkowo zeruje je przy zniknięciu. Przenieść obsługę do obiektu sesji, który wybiera właściwe okno. Test dwóch okien zamykanych w obu kolejnościach i działania z samym menu bar. Uwzględnić, że dodatkowy model nie dostaje routera instalowanego przez AppSession.
- [x] **K3 · P1 · Test — model zachowany po logout.** [WindowModelRegistry](../app/Sources/PaneCordKit/Stores/WindowModelRegistry.swift#L25) trzyma dodatkowe modele do zwolnienia okna albo zmiany usługi. [resolveModel](../app/Sources/PaneCord/PaneCordApp.swift#L266) przy nil czyści lokalny stan widoku. Wymusić logout z dwoma otwartymi oknami bez ponownego logowania. Potwierdzić zwolnienie modeli i klienta przez słabe referencje oraz brak aktywnych zadań. Czyścić rejestr na końcu sesji.
- [ ] **K4 · P1 · Test — aktualizacje drugiego okna.** [Pętla zmian](../app/Sources/PaneCordKit/Stores/AppSession.swift#L947) przekazuje batch do jednego modelu. Zweryfikować w drugim oknie nową wiadomość, usunięcie, zmianę uprawnień, reset i odznaki. Jeśli brakuje aktualizacji, rozsyłać zdarzenia do modeli jednej sesji z jednym odbiorcą nextChanges. Powiadomienia i dźwięk wykonać tylko raz.
- [ ] **K5 · P2 · Test — link przy zimnym starcie.** [onOpenURL](../app/Sources/PaneCord/PaneCordApp.swift#L258) używa opcjonalnego windowModel. Dostarczyć poprawny link przed restore i w trakcie zmiany konta. W razie utraty zachować pojedynczą intencję z przypisaniem do konta, ponownie sprawdzić widoczność celu po gotowości i usunąć po anulowaniu.
- [ ] **K6 · P2 · Test — opóźniony baner.** [NotificationService](../app/Sources/PaneCordKit/Services/NotificationService.swift#L133) dodaje powiadomienie i osobno pobiera już dostarczone identyfikatory. Przełączyć konto pomiędzy tymi krokami. Sprawdzić, czy późny baner A pozostaje widoczny i czy jego akcja nie działa jako B. Nie usuwać banerów B.


<a id="l"></a>

### L. Procesy w tle, Rich Presence i granice sesji

- [x] **L1 · P1 · Kod — istniejące połączenia IPC po wyłączeniu opcji.** [Listener](../core/crates/pc-ffi/src/rpc_ipc.rs#L900) uruchamia osobne zadania handle_connection bez zachowania uchwytów. shutdown przerywa listener i czyści aktywność. Nie odwołuje już przyjętych połączeń, które posiadają kontekst publikacji. Objąć je wspólnym sygnałem zakończenia i śledzić do końca, odrzucić spóźnione publikacje. Test lokalnej pary strumieni w pamięci, przy aktywnej sesji wyłączyć IPC i sprawdzić, że po końcowym wyczyszczeniu aktywność nie wraca.
- [x] **L2 · P1 · Kod — czas życia serwera.** [Drop](../core/crates/pc-ffi/src/lib.rs#L724) zamyka RPC, [shutdown](../core/crates/pc-ffi/src/lib.rs#L5715) go nie zamyka. Wywołać wspólną, idempotentną procedurę przy zamknięciu klienta. Test zachowuje drugą referencję Arc po shutdown. Nie powinno być listenera, aktywnych połączeń ani zaległej publikacji.
- [x] **L3 · P1 · Kod — równoległy start i stop.** [start_rpc_ipc](../core/crates/pc-ffi/src/rpc_ipc.rs#L959) sprawdza istniejący serwer i zapisuje nowy w dwóch sekcjach krytycznych rozdzielonych operacją start. Uporządkować start, stop i shutdown per klient. Test dwóch okien próbujących włączyć tę samą funkcję i wyłączenia w trakcie startu. Jeden właściciel, brak osieroconej ścieżki.
- [x] **L4 · P1 · Test — Spotify po zmianie konta.** [Pętla Spotify](../app/Sources/PaneCordKit/Services/SpotifyPresence.swift#L424) używa słabej referencji, ale wiąże self na czas iteracji z uśpieniem. [resetAttempt](../app/Sources/PaneCordKit/Stores/AppSession.swift#L526) nie wywołuje jawnie tearDown Spotify. Wymusić zmianę przy trwającym żądaniu i w uśpieniu. Wymagać zatrzymania obserwatora, wyzerowania tokenu i braku dalszych odpytań. Nie polegać wyłącznie na deinit.
- [ ] **L5 · P2 · Pomiar — liczba usług na okno.** [AppModel.init](../app/Sources/PaneCordKit/Stores/AppModel.swift#L1016) współdzieli voice, tworzy osobne obiekty Spotify, IPC i obecności. Policzyć pętle i publikacje przy 1, 2 i 4 oknach z jednym kontem. Współdzielić tylko potwierdzone usługi sesyjne. Wybór kanału i wyszukiwanie mają pozostać lokalne.

<a id="m"></a>

### M. Wiadomości, formularze i szkice

- [x] **M1 · P1 · Kod — retry może powiadomić odbiorcę wbrew intencji.** [send](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L438) usuwa prefiksy @silent i /tts, zapamiętuje pełny draft tylko dla uploadu. [retry](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L491) rekonstruuje tekst bez [flag domyślnie równych false](../app/Sources/PaneCordKit/Models/DiscordModels.swift#L2292). Zachować parametry pierwotnego żądania do rozstrzygnięcia wyniku, usunąć po sukcesie lub odrzuceniu. Porównać obie operacje dla tekstu, odpowiedzi i załącznika, w tym nonce i dozwolone TTS.
- [x] **M2 · P1 · Kod — awaria przy powtórzonym ID formularza.** [InteractionResponse](../app/Sources/PaneCordKit/Models/InteractionResponse.swift#L54) → [ModalForm.parse](../app/Sources/PaneCordKit/Models/ModalForm.swift#L87) przyjmuje pola bez sprawdzenia unikalności → [ModalFormView](../app/Sources/PaneCordKit/Features/Chat/ModalFormView.swift#L47) zakłada unikalność w Dictionary i ForEach. Odrzucić niejednoznaczny formularz przed prezentacją z czytelnym błędem. Test powtórzenia ID w jednym i dwóch wierszach. Poprawne formularze nadal zachowują kolejność i wartości.
- [x] **M3 · P1 · Kod — szkice dwóch okien.** [saveDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4413) zastępuje cały słownik konta. Dwa modele mogą zapisać niezgodne kopie. Utworzyć dwa modele z jedną testową domeną UserDefaults, edytować różne kanały, odwrócić kolejność flush i ponownie odczytać. Współdzielić magazyn konta lub scalać zmiany per kanał wraz z usunięciami. Dla tej samej rozmowy ustalić kolejność według ostatniej edycji, nie czasu spóźnionego zapisu.
- [x] **M4 · P1 · Test — powrót szkicu po wylogowaniu.** [Debounce 300 ms](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4358) działa w każdym modelu. signOut czyści szkice modelu głównego. Uruchomić oczekujący zapis drugiego okna po wylogowaniu. Unieważnić wszystkie stare operacje przed czyszczeniem. Po powrocie do A szkic usunięty, dane B nietknięte.
- [x] **M5 · P1 · Kod — wadliwy zapis szkiców.** [decodeDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4407) konwertuje klucze tekstowe do UInt64 przed utworzeniem słownika. Dwa różne zapisy tej samej liczby mogą naruszyć wymóg unikalności. Preferować kanoniczny klucz, ominąć niepoprawne i zachować pozostałe wpisy. Test z poprawnym wpisem, aliasem liczbowym i błędnym kluczem.
- [ ] **M6 · P2 · Test — migracja i zamknięcie.** [activateDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4384) usuwa stary klucz przed udanym dekodowaniem, obserwator zakończenia procesu planuje asynchroniczny flush. Sprawdzić uszkodzone dane i zamknięcie dodatkowego okna natychmiast po wpisaniu tekstu. Nie pokazywać szkicu o nieustalonym właścicielu innemu kontu.
- [x] **M7 · P2 · Test — nonce wielu okien.** [ChannelTimeline](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L455) tworzy nonce z czasu i lokalnego licznika. Zamrozić zegar dla dwóch osi tej samej rozmowy i sprawdzić, czy potwierdzenie nie scala różnych wiadomości. W razie kolizji nadać identyfikatory per sesja, zachować ten sam nonce dla retry jednej wiadomości.
- [x] **M8 · P2 · Test — odpowiedź formularza po zmianie widoku.** [submitModal](../app/Sources/PaneCordKit/Stores/AppModel.swift#L3465) porównuje wartości formularza po await. Zamknąć i otworzyć identyczny formularz przed odpowiedzią. Stara odpowiedź nie może zamknąć nowej instancji ani nadpisać jej błędu. W razie regresji rozróżnić instancje prezentacji.

<a id="n"></a>

### N. AppKit i duże dane w interfejsie

- [x] **N1 · P2 · Pomiar — schowek.** [ComposerPaste](../app/Sources/PaneCordKit/Features/Chat/ComposerPaste.swift#L14) wykonuje konwersję TIFF → PNG podczas lokalnej obsługi zdarzenia. [ChatView](../app/Sources/PaneCordKit/Features/Chat/ChatView.swift#L1029) zapisuje obraz przed asynchronicznym stagingiem. Zmierzyć koszt dużego zrzutu, ograniczyć rozmiar i liczbę pikseli przed pełnym dekodowaniem. Po pobraniu niezbędnych danych przenieść kosztowną konwersję i zapis poza MainActor z zachowaniem bezpieczeństwa API.
- [x] **N2 · P2 · Kod — plik tymczasowy po błędzie.** [temporaryFile](../app/Sources/PaneCordKit/Features/Chat/ComposerPaste.swift#L36) tworzy katalog przed zapisem. Jeśli zapis rzuca błąd, wywołujący nie dostaje ścieżki do sprzątania i ignoruje błąd. Usunąć tylko katalog utworzony dla tej operacji i podać przyczynę użytkownikowi. Test braku miejsca i błędu częściowego zapisu.
- [x] **N3 · P2 · Test — wklejenie przy zmianie kanału.** Sprawdzić dwa szybkie wklejenia, anulowanie, edycję i przejście A → B podczas [stage](../app/Sources/PaneCordKit/Stores/AttachmentDraftStore.swift#L69). Zachować istniejące bramki generacji i limity. Żaden załącznik A nie może trafić do B. Sprzątanie ma nastąpić po odczycie, także po anulowaniu.
- [x] **N4 · P2 · Test — zamknięcie NSTableView.** [dismantleNSView](../app/Sources/PaneCordKit/Features/Chat/MessageListView.swift#L33) zapisuje wysokości. Obserwatorzy są usuwani w deinit. Testować demontaż przy aktywnym resize, podświetleniu i planowanym raporcie widoczności. Po zmianie kanału brak oznaczenia starego kanału jako przeczytanego. Używać bezpośrednio kontrolera bez symulowania kliknięć.
- [ ] **N5 · P2 · Pomiar — długa historia.** W [MessageListController](../app/Sources/PaneCordKit/Features/Chat/MessageListView.swift#L989) ujawnienie spoilera wyszukuje pasujące wiersze po całej liście. Zmierzyć 1 tys. i 10 tys. wiadomości z przewijaniem, zmianą szerokości, doładowaniem i edycją. Rejestrować liczbę przeliczonych wysokości, czas klatki p95 i przesunięcie kotwicy. Dodać indeks tylko przy wykazanym koszcie.
- [ ] **N6 · P2 · Test — niezależność okien.** Zmienić język podczas edycji w dwóch oknach. [MainWindowRoot](../app/Sources/PaneCord/PaneCordApp.swift#L257) łączy zmianę tożsamości widoku z rejestracją i zwolnieniem modelu. Zweryfikować zachowanie szkicu, zaznaczenia, właściwego celu skrótów, jednego monitora wklejania oraz jednej trwającej rozmowy.

<a id="o"></a>

### O. Wtyczki JavaScript

- [x] **O1 · P1 · Kod — dane po zmianie konta.** [clearAccountData](../app/Sources/PaneCordKit/Plugins/PluginHost.swift#L501) czyści indeks i cache hosta. [Wtyczka](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L300) ma odrębny cache z treścią wiadomości w kluczu oraz kontekst JS. Dodać jawny reset per konto i unieważnienie pracy w toku. Zachować ustawienia niezawierające danych konta. Test z syntetycznym tekstem A, po przełączeniu B brak starego wpisu i stanu wykonania. Nie stwierdzono przesłania danych poza aplikację.
- [x] **O2 · P1 · Kod — spóźniona transformacja.** [landDisplayTransform](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L335) przyjmuje wynik po await bez porównania generacji ustawień, konta i silnika. Opóźnić obliczenie, wyłączyć wtyczkę lub zmienić ustawienia i zwolnić wynik. Nie może odtworzyć starego cache ani oznaczyć nowego silnika jako wadliwego.
- [x] **O3 · P1 · Kod — blokowanie MainActor.** [ensureEngine](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L233) synchronicznie tworzy silnik. [Inicjalizator](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L464) czeka na semafor do 1,5 s przy limicie 0,5 s. To górna granica oczekiwania, nie zmierzony czas każdego startu. Przenieść przygotowanie na izolowanego wykonawcę, serializować start i stop. Test gotowości UI podczas opóźnionego startu i anulowania.
- [ ] **O4 · P1 · Test — długotrwałe wykonanie.** [Abandon](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L202) ogranicza listę referencji, nie zatrzymuje samodzielnie zajętego wątku. Przy braku mechanizmu przerwania nie uruchamiać kolejnych instancji bez kontroli. Testować kontrolowanym opóźnieniem i atrapą zegara. Izolację w osobnym procesie ocenić jako osobną decyzję po pomiarach.
- [ ] **O5 · P2 · Pomiar — kolejka renderowania.** Limit cache dotyczy gotowych wyników. Zmierzyć liczbę displayInFlight, pamięć i czas wygaszania po przewinięciu wielu wiadomości. W razie wzrostu ograniczyć pracę oczekującą, dać priorytet widocznym wierszom i zwalniać nieaktualne zadania.

<a id="p"></a>

### P. Transport, aktualizacje i pakowanie

- [ ] **P1 · P1 · Kod — pełne odpowiedzi HTTP w pamięci.** [Chromium](../core/crates/pc-transport/src/chromium.rs#L401), [native](../core/crates/pc-transport/src/native.rs#L58) i [URLSession](../app/PaneCordCore/Sources/PaneCordCore/URLSessionTransport.swift#L26) zbierają całe odpowiedzi w pokazanych ścieżkach. Ustalić budżet według rodzaju operacji na podstawie legalnych dużych danych. Egzekwować w trakcie odczytu po dekompresji, również bez Content-Length. Test wartości granicznej i przekroczenia o jeden bajt. Nie przenosić automatycznie limitu ramek Gateway na REST.
- [ ] **P2 · P1 · Test — zgodność transportów.** Porównać obsługę przekierowań, anulowania, limitów czasu, proxy i mapowania zamknięcia WebSocket w obu implementacjach aplikacji. Użyć lokalnego kontrolowanego transportu bez poświadczeń. Przy zmianie miejsca docelowego nie przenosić prywatnych nagłówków. Nie twierdzić, że nastąpił wyciek.
- [x] **P3 · P2 · Kod — przyczyna zamknięcia WebSocket.** [close](../app/PaneCordCore/Sources/PaneCordCore/URLSessionTransport.swift#L107) ucina UTF-8 do 123 bajtów bez kontroli granicy znaku. Przygotować testy tekstu wielobajtowego, pustego powodu i ponownego close. Wymagać prawidłowego UTF-8 i jednego zamknięcia.
- [x] **P4 · P2 · Kod — sprawdzanie aktualizacji.** [UpdateChecker](../app/Sources/PaneCordKit/Stores/UpdateChecker.swift#L133) zapisuje czas sprawdzenia przed walidacją odpowiedzi, a limit JSON sprawdza po pobraniu. Rozdzielić ostatnią próbę od sukcesu oraz stosować ograniczone opóźnienie po awarii. Przerwać zbyt duże pobranie przed parsowaniem. Test 404, 429, 5xx, błędnego JSON i poprawnej odpowiedzi.
- [x] **P5 · P2 · Test — pochodzenie aktualizacji.** Walidacja [isGitHub](../app/Sources/PaneCordKit/Stores/UpdateChecker.swift#L178) sprawdza host i protokół. Sprawdzić zgodność projektu, wydania i artefaktu z ustawionym repozytorium i wersją. W razie niezgodności nie oferować pobrania. Obecny przepływ przedstawia link, nie stwierdzono samoczynnej instalacji.
- [x] **P6 · P2 · Kod — powtarzalność kompilacji.** [build-core](../scripts/build-core.sh#L10) ponownie używa istniejącego Opus po samym sprawdzeniu obecności pliku. [build-opus](../scripts/build-opus.sh#L6) weryfikuje sumę przy budowie. Zapisać wersję, architekturę i parametry w metadanych artefaktu. Zmiana wersji powinna wymusić odtworzenie cache bez kasowania innych produktów.
- [x] **P7 · P2 · Test — natywny DAVE.** [Skrypt samodzielnego pakietu](../scripts/build-dave-supported.sh#L5) wymaga konkretnego SDK i pobiera przypiętą rewizję. Wyjaśnić oddzielnie wymagania pakietu i klienta produkcyjnego. Sprawdzić czystą kompilację i próbę uruchomienia bez publikacji. Zachować weryfikację zależności oraz ochronę materiału MLS w logach.

<a id="q"></a>

### Q. Kontrola jakości i granice audytu

- [x] **Q1 · P1 · Kod — niespójne lokalne wiązania.** Pierwsza próba testów Swift zakończyła się błędem braku takeVoiceDiagnostics w PaneClient, mimo że [eksport Rust](../core/crates/pc-ffi/src/voice.rs#L997) istnieje. [CI](../scripts/ci-local.sh#L41) i [README](../README.md#L86) przewidują przebudowę przed testami. Umieścić ten krok także przed samodzielnymi filtrami. Nie edytować ręcznie wygenerowanego Swift. Rozważyć szybki komunikat o niezgodności, jeżeli problem powtarza się po zmianie gałęzi.
- [ ] **Q2 · P1 · Test — scenariusz łączony.** Dwa okna A, szkic i transfer, rozmowa z PTT, oczekująca transformacja wtyczki, przejście do B i opóźnione odpowiedzi A. Wymagać zera nowych ramek i publikacji z A, braku treści A w B oraz zachowania już istniejących plików. Powtórzyć przy nieudanym starcie B i powrocie do A.
- [ ] **Q3 · P2 · Pomiar — cykle zasobów.** W kontrolowanym procesie testowym wykonać 30 cykli otwarcia i zamknięcia drugiego okna, wejścia i wyjścia z rozmowy oraz przełączenia kont. Raportować liczbę żywych modeli, obserwatorów, źródeł mediów, zadań i uchwytów. Oddzielić rozgrzanie cache od stałego przyrostu.
- [ ] **Q4 · P2 · Test — dalsza weryfikacja po przeglądzie R–Y.** Pogłębione testy dla natywnej kryptografii DAVE i granic FFI, kodeków i buforów natywnych, uprawnień moderacji, płatności, wyszukiwania, dostępności, wariantów sieci i pakietu podpisanego do dystrybucji. Dla każdego ustalić wejście, właściciela, anulowanie, limity, zestaw testów i realne zastosowanie w tej wersji. Brak przeglądu nie jest dowodem usterki.

### Jak uruchamiać kontrolę Swift

Z katalogu głównego po zmianie kodu Rust lub po przełączeniu gałęzi:

```bash
./scripts/build-core.sh
./scripts/swiftw test --package-path app --filter 'savingNeverOverwritesAndIsRemembered|saveAsReplacesTheChosenFile|aFailedDownloadLeavesNoFileAndCanBeRetried|cancellingStopsTheTransferAndWritesNothing|ModalFormParseTests|ModalFormValidationTests|ModalSubmitModelTests|PushToTalkTests|WindowModelRegistryTests|NotificationActionModelTests|RichPresenceIPCTests'
```

Skrypt build-core porównuje zawartość przed instalacją wygenerowanych plików. Po przebudowie release potwierdzono identyczność biblioteki statycznej z plikiem używanym przez Swift i niezmieniony czas modyfikacji identycznego nagłówka. Każdy zmieniony plik jest podmieniany osobno. Po zmianie ABI poczekać na zakończenie build-core przed rozpoczęciem kompilacji Swift.

Ten filtr uruchamia istniejące testy. Do każdego nowego przypadku dodać test w odpowiednim zestawie. Przygotować odrębne katalogi, domeny UserDefaults i testowe implementacje magazynu poświadczeń. Nie używać prywatnych kont, prawdziwego schowka, sprzętu ani syntetycznego mouse-down w kontrolkach AppKit.

<a id="wyniki"></a>

### Wyniki weryfikacji rozszerzenia

Próby izolowane uruchomiono przez Swift, wykorzystując fragmenty bieżących źródeł. Nie otwierano okien ani połączeń z kontem Discord. Próby nie zastępują testów integracyjnych.

| ID | Obserwacja | Granica wniosku |
|---|---|---|
| H1 | W pustym katalogu tymczasowym po wyborze nazwy utworzono osobny plik. Wywołanie publish zastąpiło jego zawartość pobraną treścią. | Potwierdzono operację na pliku testowym. Nie ma informacji o utracie danych użytkownika. |
| H4 | Dla rozszerzenia z 210 liter safeName zwróciło 211 bajtów i nazwę z kropką na początku. | Potwierdzono wynik funkcji, bez zapisu takiego pliku. |
| M2 | ModalForm.parse przyjął dwa pola z jednym wspólnym ID. | Potwierdzono brak walidacji. Widoku z niepoprawnymi danymi nie otwierano. |
| K1 | [Istniejący test](../app/Tests/PaneCordKitTests/NotificationActionTests.swift#L230) kończy się na przekazaniu akcji do funkcji routującej. | Nie wykonuje późniejszego resetAttempt ani instalacji modelu drugiego konta. |

**Testy Swift po przebudowie** — build-core.sh odtworzył wiązania, w tym takeVoiceDiagnostics. Filtr powyżej zakończył się wynikiem 49/49 w 7 zestawach. Pierwsze niepowodzenie wynikało z lokalnych artefaktów. Pełnego CI nie uruchamiano.

Do pomiaru Q3 włączyć ostrzeżenia kompilatora o silnym przechwyceniu modelu i osi czasu przez zewnętrzne domknięcia w [ChatView](../app/Sources/PaneCordKit/Features/Chat/ChatView.swift#L179). Sprawdzić zwolnienie RowActions po zamknięciu okna. Samo ostrzeżenie nie dowodzi wycieku pamięci.

## Przegląd uzupełniający — zakres Q4

Najpierw **T1** (przerwanie moderacji), **W1** (spójność danych proxy) i **R1** (wiarygodność informacji o szyfrowaniu). To niezależne poprawki. Dla każdej najpierw przygotować test konkretnej sekwencji zdarzeń. Nie wykonywać działań moderacyjnych na rzeczywistym serwerze. Oznaczenia Kod, Test i Pomiar mają znaczenie z sekcji H–Q.

<a id="r"></a>

### R. DAVE, warstwa natywna i UniFFI

[Pakiet aplikacji](../app/Package.swift#L21) → [pc-ffi](../core/crates/pc-ffi/src/voice.rs#L4) → [VoiceRuntime](../core/crates/pc-voice/src/runtime.rs#L5) → [Songbird z wymogiem DAVE](../core/crates/pc-voice/Cargo.toml#L19) → davey. [PaneCordDave](../native/PaneCordDave/Package.swift#L5) to osobny pakiet Swift/C++. Nie utożsamiać jego wyników ze stanem wysyłki produkcyjnej. W [mikserze](../core/vendor/songbird/src/driver/tasks/mixer/mod.rs#L722) i [kamerze](../core/vendor/songbird/src/driver/camera.rs#L664) są kontrole gotowości. Przegląd nie wykazał transmisji jawnego głosu ani obrazu.

- [x] **R1 · P1 · Kod — wskaźnik szyfrowania może być nieaktualny.** [Panel](../app/Sources/PaneCordKit/Voice/VoiceConnectionInfo.swift#L78) wnioskuje z wersji protokołu, a [record_dave](../core/vendor/songbird/src/driver/tasks/ws.rs#L455) aktualizuje statystyki przy potwierdzeniu heartbeat. Po zmianie grupy do kolejnego ACK może zostać poprzedni kod. Przenieść aktualizację do ścieżki zmiany stanu, rozróżnić negocjowanie, gotowość i przerwę. Test zmiany grupy bez kolejnego ACK. Stary kod ma zniknąć od razu. Nie logować jego wartości.
- [ ] **R2 · P1 · Test — zmiana epoki w aktywnej rozmowie.** Zasymulować przejście gotowa → oczekiwanie → nowa grupa, osobno dla mikrofonu, kamery i dźwięku Go Live. Mierzyć liczbę wyjściowych ramek na granicy sterownika. Podczas braku gotowości zero wysyłek, po wznowieniu brak próbki z poprzedniej epoki. Użyć istniejących lokalnych par DAVE z [testów wideo](../core/crates/pc-voice/src/camera.rs#L446).
- [x] **R3 · P1 · Kod — luka w zakresie CI.** [Workspace](../core/Cargo.toml#L4) wyklucza vendor/songbird. Testy pc-voice nie uruchamiają automatycznie [testu składania pakietów miksera](../core/vendor/songbird/src/driver/tasks/mixer/mod.rs#L1000). Dodać oddzielny krok dla zestawu zmian PaneCord z dokładnie produkcyjnymi funkcjami Cargo. Sprawdzić w raporcie obecność nazw testów i błąd przy zerowej liczbie przypadków.
- [ ] **R4 · P2 · Kod — rezerwacja nadajnika w samodzielnym pakiecie.** [makeOpusMedia](../native/PaneCordDave/Sources/PaneCordDave/Session.swift#L280) zajmuje generację przed operacjami, które mogą się nie udać, a [VoiceSender](../native/PaneCordDave/Sources/PaneCordDave/VoicePipeline.swift#L10) tworzy jeszcze koder. Przetestować błąd inicjalizacji na każdym etapie. Przy niepewnym stanie wymagać nowej generacji i podać jasny błąd. Nie znosić ograniczenia jednego nadajnika ani nie używać ponownie wykorzystanego stanu kryptograficznego.
- [ ] **R5 · P2 · Test — własność uchwytów.** W samodzielnym pakiecie sprawdzić [reset, commit i welcome](../native/PaneCordDave/Sources/PaneCordDave/Session.swift#L157) podczas aktywnego odbioru. Odbiornik starej generacji ma zwrócić notReady. Policzyć utworzenia i zwolnienia zasobów również po błędzie. W aplikacji powtórzyć test od strony Swift przez UniFFI po zmianie generacji rozmowy.

<a id="s"></a>

### S. Kodeki, obraz i dźwięk

- [x] **S1 · P1 · Kod — zmiana rozdzielczości bez zmiany kodeka.** [VideoDecoder](../app/Sources/PaneCordKit/Voice/VideoDecoder.swift#L302) zwraca istniejący opis formatu i sesję. [Zmiana kodeka](../app/Sources/PaneCordKit/Voice/VideoDecoder.swift#L283) je unieważnia, lecz nowe parametry tego samego kodeka mogą zostać pominięte. Test dwóch poprawnych klatek kluczowych H.264 o różnych rozmiarach, potem analogicznie HEVC. Odtworzyć sesję tylko po faktycznej zmianie parametrów. Sprawdzić rozmiar wynikowego bufora i powrót obrazu.
- [x] **S2 · P1 · Kod — zamrożony obraz wygląda na aktywny.** [applyVideoFrames](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1097) zapisuje czas przed udanym decode. Ciąg nieudanych prób może stale odświeżać [termin usunięcia kafelka](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1072). Oddzielić ostatni pakiet od ostatniej poprawnej klatki. Test poprawny obraz → ponad 2 s samych błędów → poprawna klatka. Oznaczyć przerwę lub usunąć stary obraz, potem wrócić bez ponownego wejścia.
- [x] **S3 · P1 · Test — limit dekoderów.** [Reguła kafelków](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1114) działa po udanej klatce. Sprawdzić liczbę instancji przed pierwszym sukcesem i przy rotacji uczestników. Uwzględnić istniejący limit 64 źródeł [w Rust](../core/crates/pc-voice/src/camera.rs#L136). Egzekwować budżet dekoderów niezależnie od liczby wyświetlanych kafelków. Po leave wszystkie zwolnione.
- [ ] **S4 · P2 · Pomiar — dekodowanie na MainActor.** [Kamery i ekran](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1045) dekodują synchronicznie w kontrolerze. Zmierzyć p95 opóźnienia obsługi mute i przewijania przy 1, 4 i 8 kamerach z równoległym ekranem. Przy przekroczeniu budżetu przenieść pracę do uporządkowanej kolejki per strumień. Nie gubić klatek referencyjnych przy scalaniu odświeżeń UI.
- [ ] **S5 · P2 · Test — kontrakt próbek.** [Opus Swift](../native/PaneCordAudio/Sources/PaneCordAudio/Opus.swift#L28) ma odrębne testy. Sprawdzić też produkcyjne przejście tap → konwerter → [1920 próbek Int16](../core/crates/pc-ffi/src/voice.rs#L1000) → Songbird. Dla wejść 44,1 i 48 kHz, mono i stereo porównać liczbę ramek, wpływ utraty pakietu oraz wyzerowanie zaległości po zmianie urządzenia. Bez mikrofonu fizycznego.

<a id="t"></a>

### T. Moderacja i uprawnienia

- [x] **T1 · P1 · Kod — „Anuluj” zamyka arkusz, seria trwa.** [MemberListView](../app/Sources/PaneCordKit/Features/Members/MemberListView.swift#L317) uruchamia Task bez zachowania uchwytu, [przycisk](../app/Sources/PaneCordKit/Features/Members/MemberListView.swift#L375) zeruje tylko bulkAction. [Pętle modelu](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4735) nie sprawdzają anulowania między osobami. Zachować uchwyt i wprowadzić „Zatrzymaj pozostałe”. Test zatrzymuje pierwszą odpowiedź, anuluje serię i sprawdza brak następnych wywołań. Nie obiecywać cofnięcia wykonanych zmian.
- [x] **T2 · P1 · Kod — kontekst potwierdzenia.** Widok pobiera selectedMembers w chwili potwierdzenia, model określa serwer z bieżącego scope po uruchomieniu zadania. Zachować serwer, konto, rodzaj operacji i potwierdzony zestaw ID. Przy zmianie kontekstu przed rozpoczęciem przerwać wykonanie. Test zmiany serwera między potwierdzeniem a wejściem do modelu oraz spóźnionego wyniku po zmianie widoku.
- [x] **T3 · P1 · Test — błąd całej sesji a odmowa jednej osoby.** Dziś catch w [ban](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4785) dopisuje błąd i kontynuuje serię. Zachować kontynuację po jednostkowej odmowie. Po utracie sesji lub anulowaniu zakończyć serię, oddzielić niewykonane od odrzuconych. Sprawdzić filtr ponowienia wyłącznie dla jawnie wybranych pozycji.
- [ ] **T4 · P1 · Test — nieznana hierarchia.** [RoleHierarchy](../app/Sources/PaneCordKit/Stores/AppModel+NavigationAdmin.swift#L13) celowo przepuszcza nieznane standing, decyzję podejmuje serwer. To nie jest dowód obejścia uprawnień. Sprawdzić pełną ścieżkę przy braku pozycji ról, odświeżaniu i utracie uprawnienia. Dla operacji nieodwracalnych pokazać oczekiwanie i ponownie zweryfikować kontekst przed potwierdzeniem.
- [ ] **T5 · P2 · Test — częściowy sukces.** Zasymulować zmianę listy członków po pierwszej odpowiedzi. Wynik przypisać do pierwotnego serwera. Nie zastępować zaznaczenia w innym oknie. Sprawdzić role, timeout, wyrzucenie i ban w jednej macierzy z [istniejącymi testami](../app/Tests/PaneCordKitTests/BulkModerationTests.swift#L240).

<a id="u"></a>

### U. Wyszukiwanie i nawigacja

- [x] **U1 · P1 · Kod — błąd kolejnej strony znika.** [loadMore](../app/Sources/PaneCordKit/Stores/MessageSearchModel.swift#L89) po błędzie sprawdza generację i kończy ładowanie bez komunikatu. Zachować wyniki, pokazać błąd pod listą oraz ponowienie z identycznym offsetem. Test sukces → błąd → sukces, bez duplikatów i przewinięcia do początku.
- [x] **U2 · P2 · Test — dwa zadania dla tej samej generacji.** [Panel](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L22) i [RootView](../app/Sources/PaneCordKit/Features/RootView.swift#L319) uruchamiają load w Task. Dwa wywołania begin przed startem obu zadań mogą odczytać najnowsze zapytanie. Przypisać wykonanie do numeru próby lub współdzielić jedno zadanie na generację. Test odwraca kolejność odpowiedzi.
- [x] **U3 · P2 · Kod — stare wyniki pod nowym zapytaniem.** [begin](../app/Sources/PaneCordKit/Stores/MessageSearchModel.swift#L46) zachowuje poprzednią listę w tym samym zakresie. [ResultList](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L125) podświetla już nowe terminy i pozostawia aktywne przyciski. Zachować termin przypisany do wyświetlonej strony albo jawnie oznaczyć poprzednie wyniki. Sprawdzić klawiaturę i czytnik ekranu podczas oczekiwania.
- [x] **U4 · P2 · Test — koniec dostępnej historii.** [Limit offsetu](../core/crates/pc-http/src/lib.rs#L1992) i hasMore kończą na 9975. Sprawdzić większy totalResults, strony zawierające tylko kontekst, duplikaty i pustą odpowiedź. Pokazać wskazówkę zawężenia filtrów, gdy serwer raportuje więcej wyników, niż można wyświetlić. Zachować przesuwanie według consumedCount.

<a id="v"></a>

### V. Dostępność i lokalizacja

- [ ] **V1 · P2 · Kod — angielskie podpowiedzi.** [Wyszukiwarka](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L226), [forum](../app/Sources/PaneCordKit/Features/Forum/ForumView.swift#L46) i [edycja uprawnień](../app/Sources/PaneCordKit/Features/Sidebar/ChannelPermissionsView.swift#L152) mają angielskie literały dostępności. Podłączyć do istniejącego mechanizmu lokalizacji, sprawdzić polskie nazwy i odmianę liczby wzmianek w [Theme](../app/Sources/PaneCordKit/DesignSystem/Theme.swift#L541).
- [ ] **V2 · P1 · Test — stan mikrofonu dostępny bez obrazu.** Sprawdzić etykietę, wartość i akcję kontrolek [panelu połączenia](../app/Sources/PaneCordKit/Voice/VoiceConnectionPanel.swift#L326) dla mute lokalnego, wyciszenia przez serwer, deafen i oczekującej synchronizacji A. Użytkownik czytnika musi wiedzieć, czy dźwięk jest aktualnie wysyłany. Nie polegać na kolorze przycisku.
- [ ] **V3 · P2 · Test — klawiatura i lista AppKit.** Przejść od wyszukiwania przez wynik do wiadomości oraz menu akcji bez hover. Sprawdzić przywracanie fokusu po zamknięciu arkusza, edycji i doładowaniu historii. Testy kontrolera nie mogą generować mouse-down. [Obecne testy](../app/Tests/PaneCordKitTests/AccessibilityTests.swift#L5) sprawdzają przede wszystkim tekst komunikatów.
- [ ] **V4 · P2 · Test — ukryta treść.** Zachować ochronę spoilera w [snippet](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L231). Porównać tekst wizualny i dostępności dla wiadomości, wyszukiwarki, banera i odpowiedzi, także przy obciętym spoilerze i załączniku. Ukryty fragment nie może znaleźć się w automatycznym odczycie.

<a id="w"></a>

### W. Sieć i konfiguracja proxy

- [x] **W1 · P1 · Kod — niespójny zapis hosta i hasła.** [ProxySettingsStore.save](../app/Sources/PaneCordKit/Services/ProxySettings.swift#L67) zapisuje adres i nazwę użytkownika w UserDefaults przed zmianą wspólnego wpisu Keychain. Po błędzie aktualizacji i restarcie nowa konfiguracja może zostać połączona z poprzednim hasłem. Nie potwierdzono transmisji takiego zestawu. Użyć osobnego identyfikatora konfiguracji, przygotować sekret przed przełączeniem aktywnego wpisu i posprzątać poprzedni po sukcesie. Test na testowym magazynie z odmową zapisu, usunięcia i przerwaniem operacji. Po restarcie tylko spójna konfiguracja albo jawny stan wymagający naprawy.
- [x] **W2 · P1 · Kod — brak dostępu do Keychain wygląda jak puste hasło.** [password](../app/Sources/PaneCordKit/Services/ProxySettings.swift#L103) zamienia błędy odczytu na pusty ciąg. Rozróżnić brak wpisu, odmowę i niedostępność. Nie nadpisywać istniejącego hasła po błędzie odczytu. Sprawdzić, że zapis ustawień z innej sekcji nie kasuje go przypadkiem.
- [ ] **W3 · P1 · Test — zakres systemowego proxy.** [Transport Chromium](../core/crates/pc-transport/src/chromium.rs#L569) opisuje brak obsługi PAC, [tekst ustawień](../app/Sources/PaneCordKit/Resources/en.lproj/Localizable.strings#L2586) ogólnie obiecuje ustawienia systemowe. Zweryfikować konfigurację statyczną, PAC i brak łączności. W razie braku obsługi pokazać ograniczenie, szczególnie gdy użytkownik wymaga pośrednika.
- [ ] **W4 · P1 · Test — macierz połączeń.** [Obecny test](../app/Tests/PaneCordKitTests/ProxyTests.swift#L109) używa URLSession i lokalnego listenera. Powtórzyć dla fabryki Chromium, WebView, odświeżenia multimediów, uploadu, SOCKS5 i IPv6. Potwierdzić brak cichej zmiany trasy po błędzie ręcznego proxy. [Voice UDP](../core/vendor/songbird/src/driver/connection/mod.rs#L189) i [voice WebSocket](../core/vendor/songbird/src/ws.rs#L45) traktować oddzielnie. UI już informuje, że rozmowy nie korzystają z ręcznego proxy.
- [ ] **W5 · P2 · Test — przełączenie trasy.** Przy [applyProxyChange](../app/Sources/PaneCordKit/Stores/AppSession.swift#L397) przetestować zalogowaną aplikację, aktywny formularz logowania, pobieranie oraz wznawianie z uśpienia. Po zatwierdzeniu ustawień nowe zadania muszą używać aktualnej konfiguracji. Sprawdzić, że anulowane zadanie nie przywraca poprzedniej sesji.

<a id="x"></a>

### X. Dystrybucja, podpis i zgodność artefaktów

- [x] **X1 · P1 · Kod i pakiet — brak informacji o transporcie.** [pc-ffi](../core/crates/pc-ffi/Cargo.toml) włącza Chromium, a [bundle-app](../scripts/bundle-app.sh#L69) kopiuje tylko informacje o głosie. W świeżym pakiecie potwierdzono brak [THIRD_PARTY_TRANSPORT_NOTICES.txt](../THIRD_PARTY_TRANSPORT_NOTICES.txt). Dołączyć go przed podpisaniem, sprawdzić zgodność obu dokumentów z zależnościami i zawartość gotowego pakietu. To ustalenie dotyczące plików, bez oceny prawnej.
- [x] **X2 · P1 · Kod — składanie pakietu w istniejącym katalogu.** [Skrypt](../scripts/bundle-app.sh#L41) tworzy strukturę na miejscu i zastępuje tylko aktualnie znalezione bundle. Usunięty wcześniej zasób może pozostać. Składać nowy pakiet obok docelowego, zweryfikować go przed podmianą i zachować działający poprzedni przy niepowodzeniu. Test dwóch kolejnych kompilacji z wycofanym zasobem i przerwanym podpisywaniem.
- [ ] **X3 · P1 · Test — osobne kryteria dla wydania.** Domyślny [podpis ad hoc](../scripts/bundle-app.sh#L89) wystarcza do lokalnej próby. Przed zewnętrzną dystrybucją sprawdzić oczekiwaną tożsamość, identyfikator zespołu, ustawienia hardened runtime, uprawnienia, wynik notaryzacji i uruchomienie na czystym Macu. Nie wysyłać pakietu w ramach tego audytu.
- [x] **X4 · P2 · Kod — wersja pakietu.** [Info.plist](../scripts/bundle-app.sh#L62) zapisuje CFBundleShortVersionString bez osobnego CFBundleVersion. Przed dystrybucją ustalić rosnący numer kompilacji, przetestować dwa wydania z tą samą wersją marketingową oraz tag przedpremierowy. Zachować istniejące testy resolve-version.
- [ ] **X5 · P2 · Test — pochodzenie artefaktu.** Odczytać rewizję, dirty, konfigurację i wersję z finalnego plist. Sprawdzić, czy raport awarii wskazuje ten sam build. W katalogu build podczas audytu znajdował się starszy release z rewizją c4f21dc2, a aktualne źródła miały 1fb47fff. Nie wiadomo, której wersji użyto w trakcie ograniczenia konta.
- [ ] **X6 · P2 · Test — uruchomienie poza drzewem budowy.** W lokalnej kopii sprawdzić dostęp do ikon, Twemoji, tłumaczeń, mikrofonu i kamery oraz obsługę schematów URL. Zweryfikować brak zależności dynamicznych od lokalnych katalogów kompilacji. Rozdzielić test struktury od próby uruchomienia z uprawnieniami macOS.

<a id="y"></a>

### Y. Funkcje premium i płatności

Nie znalazłem własnej obsługi płatności, formularza karty ani realizacji zakupów w przejrzanym kodzie aplikacji i pc-http. Znaleziono odczyt statusu premium, metadanych kosmetyków i lokalny wybór jakości. Nie ma podstaw do oceny systemu rozliczeń Discorda.

- [x] **Y1 · P1 · Kod — wtyczka rozszerza listę jakości.** [Kontroler](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L780) pobiera uprawnienia, lecz [polityka jakości](../app/Sources/PaneCordKit/Voice/ScreenShareQuality.swift#L105) zwraca wszystkie warianty, gdy [aktywny plugin](../app/Sources/PaneCordKit/Plugins/PluginHost.swift#L521) deklaruje odpowiednią funkcję. [FakeNitro](../app/Sources/PaneCordKit/Plugins/BuiltIn/FakeNitroPlugin.swift#L309) potrafi ją zadeklarować. Nie ma dowodu, że plugin działał podczas incydentu. Ograniczyć ofertę do potwierdzonych uprawnień niezależnie od ustawień dodatku. Test z włączonym i wyłączonym dodatkiem musi zwracać ten sam dozwolony zestaw.
- [x] **Y2 · P1 · Test — zmiana uprawnień w otwartym selektorze.** Pomiędzy [wyborem źródła](../app/Sources/PaneCordKit/Voice/ScreenShareSourcePicker.swift#L63) a startem zmienić konto, serwer, poziom boost lub dostępność danych. Zweryfikować kontekst i parametry ponownie przed rozpoczęciem transmisji. Przy odmowie wyświetlić dozwolony wariant i zaczekać na wybór. Nie ponawiać automatycznie odrzuconej konfiguracji.

### Wyniki przeglądu R–Y

| Co sprawdzono | Wynik | Ograniczenie |
|---|---|---|
| cargo test --offline -p pc-voice w katalogu core | 191 + 5 + 1 = 197 zaliczonych | Bez osobnych testów vendora Songbird |
| Swift, istniejący build testowy aplikacji | 145 testów z 14 zestawów oraz 23 funkcje testowe z plików moderacji zbiorczej, proxy i nawigacji | Bez konta Discord, bez prób moderacji na serwerze |
| ./scripts/swiftw test --package-path native/PaneCordAudio | 8 zaliczonych | Osobny pakiet Opus i bufor wyrównujący opóźnienie |
| ./scripts/test-resolve-version.sh | Wszystkie przypadki zaliczone | Nie sprawdza końcowego pakietu |
| Świeży debug w katalogu tymczasowym | codesign --verify --strict i plutil -lint przeszły, podpis ad hoc, wersja 0.1.0, dirty, rewizja 1fb47fff | Kontrola zasobów potwierdziła X1. Nie uruchamiano UI ani nie publikowano aplikacji |
| Wcześniejszy lokalny release | Podpis ad hoc i poprawny plist, wersja 0.0.1, dirty, rewizja c4f21dc2 | Nie zastąpiono go pakietem debug |

Nie sprawdzono implementacji matematycznej kryptografii, działania VoiceOver na żywym interfejsie, fizycznych urządzeń, pełnej macierzy sieci, podpisu dystrybucyjnego ani notaryzacji. Samodzielny PaneCordDave przejrzano statycznie. W środowisku nie było zbudowanego archiwum libPaneCordDaveDependencies. [Skrypt budowy](../scripts/build-dave-supported.sh#L10) pobiera odrębne źródła i przebudowuje zależności poza ścieżką aplikacji. Nie uruchamiano pełnego lokalnego CI. Przypadki R–Y są planem prac, a zaliczone testy dotyczą obecnego pokrycia.
