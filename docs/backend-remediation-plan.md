# PaneCord — plan naprawy aplikacji macOS i backendu

## Weryfikacja prywatnej wersji na macOS · 12.12.2026

**Zakres** obejmuje aplikację z lokalnego drzewa na bazie `8626173c`. Nie publikujemy paczki. Testy używają połączeń lokalnych, tymczasowych baz i danych syntetycznych. Nie odtwarzano incydentu na koncie Discord.

**128 ze 130 kryteriów potwierdzonych w opisanym zakresie.** Z 47 wcześniejszych zaległości sprawdzono 45. Dwa otwarte punkty dotyczą danych o wcześniejszym incydencie i dystrybucji. Wynik planu nie potwierdza jeszcze całej rozmowy przez Discord ani braku ograniczeń konta.

### Zbudowana aplikacja

Paczka `build/private/PaneCord.app` ma wersję `0.2.0-private.1`, numer 698 i konfigurację Release dla arm64 od macOS 26. Aktualizacje są wyłączone. Flaga `dirty=true` oznacza, że w kompilacji są lokalne zmiany poza rewizją bazową. Nie nadpisano aplikacji w katalogu systemowym.

[Kontrola pakietu](../scripts/verify-bundle.sh) przeszła w katalogu budowania i po przeniesieniu kopii poza repozytorium. Obejmuje wpisy kamery i mikrofonu, schematy URL oraz brak dynamicznych bibliotek z katalogu deweloperskiego. W kopii uruchomiono plik wykonywalny z `--check-bundle` i wyborem języka. Otrzymano 15 różnych obrazów 1280 × 1280. W tym trybie aplikacja wczytuje ikonę, dekoduje Twemoji i sprawdza docelową wiadomość przez Rust dla obu schematów URL. Kończy pracę przed utworzeniem sesji. Nie rejestrowano schematów URL w systemie ani nie wywoływano awarii.

Plik wykonywalny i dSYM mają zgodny UUID `541A8B5D-2A72-33DE-B440-1FF1D405441B`. SHA-256 pliku wykonywalnego wynosi `988c56e49382d3a3e4808d0cef9b638fd258bfb8f9d99d99771c9f187ebac1c7`.

### Testy i pomiary

[Lokalne CI](../scripts/ci-local.sh) przeszło w **683 s** przy `CARGO_NET_OFFLINE=true PANECORD_NETWORK_TESTS=0`. Czas obejmuje czekanie na udostępnienie katalogu kompilacji przez SwiftPM. Rust zaliczył 1353 testów, Songbird 21. Swift Testing zgłosił 14 przypadków PaneCordCore i 2510 aplikacji w 293 zestawach. Z tych liczb pominięto odpowiednio dwa i jeden test sieciowy. Rust pominął test sieciowy i próbę wideo wymagającą plików wejściowych. Ta druga przeszła w osobnym kroku tego samego CI po przygotowaniu klatek przez VideoToolbox. Oba przypadki są poza sumą 1353. Pozostałe kroki objęły formatowanie, Clippy, wersjonowanie, kompilację i przebudowę UniFFI. Szerszy zestaw Songbird offline zaliczył 46 testów, w tym przypadki pokrywające się z CI. Dla wersji 699 przeszły też testy PaneCordAudio (8) i PaneCordDave (5). Po CI wersji 694 w dziesięciu kolejnych procesach uruchomiono po pięć testów dotyczących akcji z klawiatury, życia widoku, obsługi obu schematów URL, utraty mikrofonu i synchronizacji wyciszenia. Wszystkie 50 powtórzeń przeszło.

Po testach aplikacji Songbird dekoduje próbki z przebiegu aplikacji. Każde wejście 44,1 lub 48 kHz, mono lub stereo, daje po pominięciu jednej porcji 49–50 ramek po 1920 próbek Int16. Test porównuje każdy z dwóch kanałów próbka po próbce i sprawdza usuwanie zaległości przed zmianą źródła. W tym teście nie są otwierane urządzenia audio ani połączenie głosowe.

W pierwszym przebiegu dla wersji 698 [test wideo](../scripts/test-video-roundtrip.sh) zużył ponad 157 sekund na ponowną kompilację. Teraz w CI obie części korzystają z dopiero co zbudowanego programu testowego. Uruchomienie skryptu osobno nadal buduje testy. Poprzedni pełny przebieg z kompilacją trwał 743 s. Czas zależy też od zawartości pamięci podręcznej kompilatora.

### Dodatkowe zabezpieczenia z wersji 699

- **Podgląd i udostępnianie.** Po zatrzymaniu strumienia przez system [ScreenCapture](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift) kończy odbiór obrazu i dźwięku. Wcześniej lokalny podgląd mógł sam się wznowić i po zniknięciu wybranego okna pokazać główny ekran. [Podgląd](../app/Sources/PaneCordKit/Voice/ScreenPreview.swift) usuwa widoczną i oczekującą klatkę. [Testy](../app/Tests/PaneCordKitTests/ScreenCaptureTests.swift) wywołują obsługę zatrzymania bezpośrednio, z buforem pikseli i warstwą Core Animation. Nie naciskano przycisku w Centrum sterowania.
- **Logowanie.** [Zamknięcie arkusza](../app/Sources/PaneCordKit/Features/Login/WebLoginSheet.swift) dotyczy tylko próby, która go otworzyła. [Test](../app/Tests/PaneCordKitTests/SignInTests.swift) przekazuje spóźnioną zmianę widoczności poprzedniego arkusza i sprawdza zamknięcie aktualnego.
- **Wysyłka.** [Historia kanału](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift) potwierdza wysłanie załącznika mimo późnego błędu żądania i zachowuje nowszą edycję z Gateway. [Testy ponowienia](../app/Tests/PaneCordKitTests/UploadLifecycleTests.swift) sprawdzają też zwolnienie pamięci. Przy zbieżności `nonce` różnych autorów [test z dwoma użytkownikami](../app/Tests/PaneCordKitTests/MessageMutationRaceTests.swift) wymaga zachowania własnego wpisu. W osobnej próbie przed poprawką obie ścieżki pozostawiały tylko cudzy wpis. Po zmianie pozostają dwa, w tym własny oczekujący.
- **Powtórzenia.** Każdy z 20 procesów Rust zaliczył cztery testy uprawnień wideo, sceny, pełnej kolejki i spóźnionego uruchomienia emisji. W trzech procesach Swift ponowiono po 13 testów tych zmian, logowania, podglądu, błędu dekodera i potwierdzania wiadomości. Wszystkie przeszły.

### Zmiana uprawnień kanału w trakcie rozmowy

[Ocena uprawnień w Rust](../core/crates/pc-ffi/src/voice/access.rs) korzysta z jednej wersji danych o rolach członka i wyjątkach kanału. [Kontroler Swift](../app/Sources/PaneCordKit/Voice/VoiceController.swift) pyta o dostęp do kanału przed zgodą macOS na mikrofon. Rust ponawia kontrolę przed wysłaniem żądania dołączenia. W trakcie rozmowy przelicza dostęp po zmianach serwera, ról, członkostwa i kanału, również gdy nie ma zdarzenia `VOICE_STATE_UPDATE`.

| Stan | Skutek w aplikacji |
|---|---|
| Brak potwierdzenia `VIEW_CHANNEL` lub `CONNECT` | Próba dołączenia zatrzymuje się. Trwająca rozmowa kończy się lokalnie, nawet przy zajętej kolejce wyjścia. |
| Brak `SPEAK` na zwykłym kanale | Pierwsze żądanie ma ustawione wyciszenie. Działa odsłuch, a [silnik dźwięku](../app/Sources/PaneCordKit/Voice/VoiceAudioEngine.swift) pomija wejście także po zmianie urządzenia. |
| Brak `USE_VAD` na zwykłym kanale | Do nadawania potrzebne są skonfigurowany PTT, aktywna aplikacja i przytrzymany skrót. Zwolnienie kończy nadawanie bez dodatkowego czasu na dokończenie słowa. Bez konfiguracji PTT dołączenie daje tylko odsłuch. |
| Przywrócenie uprawnień głosowych | Rozszerzenie dostępu do mikrofonu wymaga ponownego dołączenia. Sama zmiana roli nie uruchamia mikrofonu ani rozmowy. |
| Brak [uprawnienia `STREAM`](https://docs.discord.com/developers/topics/permissions) | Kamera i [udostępnianie ekranu](https://support.discord.com/hc/en-us/articles/360040816151-Go-Live-and-Screen-Share) są niedostępne. Utrata uprawnienia zatrzymuje publikację obrazu i dźwięku ekranu. Rozmowa i odbiór cudzej transmisji mogą trwać dalej. |
| Ponowne przyznanie wideo | Włączenie kamery lub udostępnienie ekranu wymaga ponownej decyzji użytkownika. Nie trzeba wychodzić z rozmowy. |
| Scena lub rozmowa prywatna | Na [scenie](https://support.discord.com/hc/en-us/articles/1500005513722-Stage-Channels-FAQ) oprócz uprawnienia do wideo trzeba być mówcą. Samo zaproszenie nie wystarcza. Rozmowa prywatna nie zależy od ról serwera. |

[Test przez Swift i Rust](../app/Tests/PaneCordKitTests/VoiceBridgeLifecycleTests.swift) przekazuje przez lokalny Gateway kolejne zmiany uprawnień roli, członkostwa i wyjątku kanału. Sprawdza blokadę próbek przed transportem, wyciszenie w komunikacie wychodzącym, opuszczenie i ponowne dołączenie. [Testy kontrolera](../app/Tests/PaneCordKitTests/VoiceControllerTests.swift) sprawdzają brak pytania o wejście, zmianę trybu, utratę aktywności i skrót. [Test konfiguracji urządzenia](../app/Tests/PaneCordKitTests/VoiceAudioEngineTests.swift) obejmuje brak wejścia przy dostępnej, utraconej i domyślnej trasie mikrofonu. Nie uruchamiano urządzeń w tych testach.

[Kamera](../app/Tests/PaneCordKitTests/VideoSendTests.swift) i [wybór ekranu](../app/Sources/PaneCordKit/Voice/ScreenShareSourcePicker.swift) zapamiętują numer rozmowy oraz numer aktywnego uprawnienia. Rust odrzuca spóźnione operacje, nawet gdy uprawnienie wróciło pomiędzy kolejnymi odczytami stanu w aplikacji. [Go Live](../core/crates/pc-ffi/src/voice/screen.rs) sprawdza dodatkowo numer publikacji dla obrazu i dźwięku, żeby klatki z poprzedniego udostępnienia nie trafiły do kolejnego. [Testy ekranu](../app/Tests/PaneCordKitTests/ScreenShareSendTests.swift) obejmują zmianę uprawnienia w trakcie przygotowywania źródła i podczas oglądania innej osoby. Zatrzymanie wysyłki następuje w rdzeniu przy obsłudze zmiany. Aplikacja zamyka lokalne źródło przy błędzie wysyłki lub kolejnym odczycie stanu. Odstęp w pętli odczytu wynosi 200 ms, a czas zamknięcia urządzenia zależy też od obciążenia i macOS.

Po CI wersji 698 sześć testów przeszło w 10 kolejnych procesach. Pięć dotyczyło uprawnień, PTT i konfiguracji audio, a szósty [odtwarzania i przewijania Ogg Opus](../app/Tests/PaneCordKitTests/VoiceAttachmentPlaybackTests.swift). Ten ostatni wcześniej mógł przeoczyć cały klip podczas obciążenia głównego wątku. W takim przypadku powtarza odtwarzanie przed sprawdzeniem ręcznej pauzy. [Test przekierowania HTTP 307](../app/PaneCordCore/Tests/PaneCordCoreTests/TransportLoopbackTests.swift) zaliczył oddzielnie 100 powtórzeń. Serwer testowy teraz czeka na kompletne żądanie przed odpowiedzią i sprawdza oba bajty wysyłanego pliku. Zmiany dotyczą tylko testów.

### Powrót do rozmowy i ograniczenia głosu

- [Zmiana kanału](../app/Tests/PaneCordKitTests/VoiceBridgeLifecycleTests.swift) mogła anulować zapis wyciszenia. Test sprawdza flagi pierwszego komunikatu do nowego kanału w prawdziwym kliencie Swift i Rust z lokalnym Gateway. Dotyczy osobno wyciszenia mikrofonu i wyłączenia odsłuchu.
- [Zmiana proxy i nieudane przełączenie konta](../app/Tests/PaneCordKitTests/OfflineAccountLifecycleTests.swift) zachowują wyciszenie tylko dla powracającego właściciela sesji. Flagi pozostają w pamięci. Nie jest przywracana rozmowa, kamera, transmisja ani stan naciśnięcia przycisku PTT.
- [Wybudzenie](../app/Tests/PaneCordKitTests/AccountSwitchTests.swift) sprawdzono przez zdarzenie systemowe wprowadzone do klienta. Potwierdzenie sprawnego połączenia nie pozostawia komunikatu o ponownym łączeniu. Brak odpowiedzi wymusza wznowienie Gateway. Do rozmowy trzeba dołączyć ręcznie, a pierwsze żądanie zachowuje wyciszenie.
- [Sterownik w Rust](../core/crates/pc-ffi/src/voice.rs) sprawdza ograniczenia własnej sesji przy przyjmowaniu każdej ramki. Wyciszenie serwerowe blokuje wejście. Wyłączenie odsłuchu przez serwer blokuje też odtwarzanie rozmowy i dźwięku oglądanej transmisji. Zaproszenie na scenę nie otwiera mikrofonu przed przyjęciem. Te zdarzenia nie zmieniają lokalnych ustawień wysyłanych do Gateway.
- [Kontroler w Swift](../app/Tests/PaneCordKitTests/VoiceControllerTests.swift) odczytuje stan co 200 ms. Po otrzymaniu ograniczenia zamyka przekazywanie próbek i zwalnia PTT. Zdjęcie blokady nie odwołuje wyciszenia użytkownika. Samo zamknięcie tej ścieżki nie oznacza wyłączenia urządzenia w macOS.

### Dźwięk po wyciszeniu i podczas długiej rozmowy

- **Po wznowieniu mikrofonu** pierwsza ramka ciszy z nowego źródła miała u odbiorcy szczyt 862 w skali Int16. Pakiety ciszy omijają koder, więc zachował próbki sprzed wyciszenia. [Mikser](../core/vendor/songbird/src/driver/tasks/mixer/mod.rs) zeruje teraz stan Opus przy przejściu do wyciszenia. Test sprawdza próg poniżej 100 i powrót obu tonów. Dotyczy to dźwięku sprzed zamknięcia bramki. Nie wykryto zbierania próbek przez zamkniętą bramkę.
- **Przy przejściu licznika RTP przez 65535** odbiornik traktował następną wartość 0 jak stratę 65535 pakietów. [Odbiornik](../core/vendor/songbird/src/driver/tasks/udp_rx/ssrc_state.rs) uzupełnia teraz wyłącznie braki zgłoszone przez bufor, po 20 ms. Dla sekwencji 65534, 65535, 0, brak 1, 2 wyjście mono i stereo zgadza się z dekoderem odniesienia próbka po próbce.
- [Test dwóch lokalnych uczestników](../core/vendor/songbird/src/driver/tasks/mixer/panecord_tests/loopback.rs) łączy osobne sesje DAVE przez UDP na tym samym Macu. Sprawdza tor mikrofonu i dźwięk ekranu na tonach 450 i 1000 Hz, uszkodzony pakiet, zmianę kolejności, ponowne użycie SSRC, wyciszenie i wznowienie. W obu trybach szyfrowania transportu odbiornik zwraca też identyczne bajty jednej syntetycznej jednostki H.264. Test dostarcza lokalnie dane sygnalizacyjne i nie wyświetla obrazu. Oba nowe testy przeszły w 10 osobnych procesach.
- [Próba VideoToolbox → Rust → VideoToolbox](../scripts/test-video-roundtrip.sh) przekazuje dwie syntetyczne klatki w pasy z kodera Swift przez normalizację SPS, DAVE, podział RTP i złożenie u drugiego uczestnika. Po odszyfrowaniu obie klatki są identyczne bajt po bajcie z wejściem po normalizacji. Dekoder Swift odczytał najpierw 320 × 240, potem 640 × 360. Ten test korzysta z katalogu tymczasowego, bez kamery i sieci.
- [Test wygaśnięcia zamrożonej kamery](../app/Tests/PaneCordKitTests/VideoDecodeTests.swift) wcześniej zależał od tego, czy główny wątek wykona ostatnie sprawdzenie przed końcem pętli. W pierwszym równoległym przebiegu nie zdążył. Test używa teraz tego samego zegara dla odbioru i wygaszenia. Po 20 błędnych klatkach obraz jest obecny przy 2000 ms od ostatniej dobrej klatki, znika przy 2001 ms i wraca po kolejnej dobrej klatce.

Po CI wersji 697 powtórzono w 10 osobnych procesach pięć testów dotyczących zmiany kanału, głosu w moście Swift–Rust, wyciszenia i PTT, wybudzenia oraz zamrożenia obrazu. Zaliczone 50 z 50.

Pomiary debug na tym samym kodzie co wersja 694 wykonano po zakończeniu kompilacji, w trzech osobnych przebiegach każdego testu. W tabeli podano mediany z trzech wartości p95. Każda seria obejmuje 20 pomiarów po rozgrzewce. Zegar startuje przed dekodowaniem klatki. Kończy się po obsłudze lokalnego wyciszenia i oddzielnie po przewinięciu niewidocznej tabeli AppKit. Pomiar nie obejmuje odpowiedzi serwera ani czasu wyświetlenia obrazu na monitorze.

| Kamery zgłoszone równolegle z ekranem | Wyciszenie | Przewijanie |
|---:|---:|---:|
| 1 | 1,31 ms | 15,09 ms |
| 4 | 1,63 ms | 15,85 ms |
| 8 przy limicie 6 dekoderów kamer | 1,32 ms | 14,06 ms |

Najwyższe pojedyncze p95 z tych serii wyniosły 1,66 ms i 15,90 ms. Równoległy przebieg całego CI dla zmian z kompilacji 694 dawał do 93,15 ms i 102,16 ms. Obciążenie głównego wątku przez pozostałe testy silnie wpływa na wyniki. To nie jest pomiar płynności rzeczywistej rozmowy.

Dla 24 przewinięć ze zmianami szerokości mediana p95 wyniosła 13,71 ms przy 1 tys. i 12,34 ms przy 10 tys. wiadomości. W obu przypadkach odnotowano 106 przeliczeń wysokości i zero przesunięcia kotwicy po dodaniu historii i edycji. Czas wyszukiwania wiersza spoilera w CI dla kompilacji 694 wyniósł średnio 0,56 ms i 5,59 ms. Nie dodano indeksu utrzymywanego przy każdej zmianie listy. We wcześniejszym pomiarze podczas równoczesnej kompilacji pojawił się wynik 246,60 ms dla krótszej listy. Wyników z różnych obciążeń nie używamy jako dowodu przyspieszenia.

### Granice prywatnego wydania

- **V3** · [Testy AppKit](../app/Tests/PaneCordKitTests/SearchNavigationGenerationTests.swift) działają bez aktywowania okien. W pełnym widoku SwiftUI po zmianie kanału i wybraniu wyniku fokus przechodzi do tabeli. Osobny test przekazuje ⇧F10 do tabeli, wywołuje pozycje menu AppKit bez interaktywnego śledzenia kursora i sprawdza powrót z edytora oraz po zamknięciu arkusza. Zmiana treści i wstawienie historii zachowują wybór. Usunięcie wiersza unieważnia powrót. Bez odsłuchu VoiceOver i fizycznej klawiatury.
- **X6** · W [lokalnym teście urządzeń](../app/Sources/PaneCordKit/Voice/LocalMediaCheck.swift) z gotowej wersji 694 mikrofon dostarczył 14 pełnych ramek PCM po 1920 próbek przed zamknięciem bramki, 0 w badanych 200 ms po jej zamknięciu i 9 po wznowieniu. Kamera dostarczyła 5 klatek z poprawnymi znacznikami czasu i wymiarami, po czym sesja się zatrzymała. Urządzenia pracowały kolejno. Nie zapisywano nagrań. [Sprawdzenie przeniesionej kopii](releasing.md#private-app-checks) potwierdziło oba uprawnienia również dla wersji 698. W wersji 698 odczytano stan uprawnień w obu kopiach bez ponownego uruchamiania urządzeń. Test nie mierzy jakości głosu ani obrazu.
- **Próba okna** · Przed zmianami z wersji 699 w osobnym procesie testowym skompilowano [kod przechwytywania](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift) z dostępem tylko do własnego testowego okna przez `SCShareableContent.currentProcess`. Okno 640 × 360 poza pulpitem zmieniało kolory. ScreenCaptureKit dostarczył 25 klatek. Po ograniczeniu tempa 22 klatki przeszły przez koder i dekoder H.264. W 150 ms po zatrzymaniu, mimo zmiany koloru, nie odebrano kolejnych. To jednorazowa próba od utworzenia strumienia, z pominięciem wyboru źródła i zgody na dostęp do pulpitu. Nie przechwytywano ekranu użytkownika ani dźwięku systemowego.
- **Pozostaje weryfikacja na żywo** · Logowanie do usługi, rozmowa z drugim uczestnikiem, jakość odbioru zdalnego, obraz i dźwięk udostępnionego ekranu po drugiej stronie, fizyczne odłączenie źródła, zmiana sieci i wybudzenie. Te scenariusze wykraczają poza samą kontrolę X6.
- **Poza zakresem aplikacji** · W punkcie 0 brakuje dokładnego komunikatu, godziny i wersji z oryginalnego incydentu. Nie należy go odtwarzać na kolejnym koncie. X3 dotyczy wyłącznie dystrybucji zewnętrznej.

### Porównanie z Serein

W [opisie logowania Serein](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/docs/authentication.md) kod QR może odnowić się do czterech razy po wygaśnięciu lub odrzuceniu. PaneCord czeka na decyzję użytkownika. Przy starcie bez pamięci podręcznej sprawdza właściciela z REST i READY przed utrwaleniem wyboru. [Serein zachowuje osobną kopię startową dla każdego konta](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/docs/storage-policy.md). PaneCord trzyma tylko ostatniego właściciela, więc powrót na poprzednie konto wymaga połączenia. To świadomy koszt ograniczenia danych na dysku. Nie było równoległego pomiaru wydajności obu aplikacji ani danych o częstości ograniczania kont.

[Serein opisuje](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/README.md) listę skrótów, szybką edycję i usuwanie z klawiatury. W PaneCord lista skrótów obejmuje też ⇧F10 dla akcji zaznaczonej wiadomości. Weryfikujemy utrzymanie wyboru podczas doładowania historii i powrót do właściwego wiersza po akcji. Nie porównano obu aplikacji w tym samym środowisku użytkownika.

[Zasady przyjęte w Serein](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/docs/voice.md#L237-L242) obejmują zmianę uprawnień w trakcie rozmowy. PaneCord sprawdza wymienione tam uprawnienia na zwykłych kanałach głosowych. Osobno sprawdza `STREAM` przy nadawaniu obrazu i utratę prawa do publikacji w trakcie rozmowy. Dla sceny stosuje osobne reguły mówcy. Zakres poszczególnych uprawnień podaje [dokumentacja Discorda](https://docs.discord.com/developers/topics/permissions). Zaliczenie testu lokalnego nie dowodzi zachowania w usłudze.

[Pomiar zespołu Serein na macOS](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/README.md#measured-performance-vs-official-discord) podaje **129,7 MB pamięci i 8,1% CPU** podczas jednoczesnego przeglądania kanałów, rozmowy i udostępniania ekranu przy 60 kl./s. To punkt odniesienia do pobicia. Żeby porównać obie aplikacje, trzeba użyć tego samego Maca, źródła obrazu, jakości, kanałów, liczby rozmówców i przedziału pomiarowego. Wyniki ukrytej tabeli i procesu testowego mają inny zakres. Nie rozstrzygają, który klient zużywa mniej zasobów.

### Co sprawdzono wśród 47 wcześniejszych zaległości

| Obszar | Dowód i granice |
|---|---|
| Incydent, B, D, G | REST 429, zamknięcia 4004 i 4008, op 9 oraz awarie mediów mają rozłączne ścieżki. [Testy Gateway](../core/crates/pc-gateway/src/lib.rs) używają czasu wirtualnego, również 600 s po zatrzymaniu. [Próby sesji](../app/Tests/PaneCordKitTests/AccountSwitchTests.swift) sprawdzają ręczne wznowienie po odmowie zapisu. Jedna baza SQLite ma wyłącznego właściciela i generację. Przełączenie usuwa poprzedni cache, a niepowiązane dane lokalne zostawia w osobnych magazynach. |
| E, F | Test przyjętej, powtórzonej i ponownie uruchomionej transmisji obserwuje zapis do lokalnego WebSocket. Etap `media_ready` pojawia się przy pierwszym gotowym odczycie konkretnej publikacji. Zdarzenia zapisu można pominąć przy pełnej kolejce diagnostycznej, aby nie zatrzymać sygnalizacji. [Testy FFI](../core/crates/pc-ffi/src/voice/screen.rs) rozróżniają błąd, zamknięcie i opóźnienie kolejki. |
| Weryfikacja A–G, I4–I5 | AppSession przełącza dwie sesje w jednej tymczasowej bazie. Odpowiedź HTTP 204 lub 403 zostaje wstrzymana do sprawdzenia usunięcia lokalnych danych A. B czeka z otwarciem bazy. Zamknięcie w trakcie przełączenia zachowuje ostatni potwierdzony wybór. Widok usunięcia nieaktywnego konta określa zakres w 15 językach. |
| H5 | [Test zapisu](../app/Tests/PaneCordKitTests/DownloadTests.swift) na tymczasowym woluminie APFS, 32 MiB. Od końca przesyłania do podmiany pliku upłynęło 17,14 ms. Kwarantanna została zachowana. Anulowanie zajęło 1,02 ms i zostawiło oryginalny plik. Pojedynczy przebieg bez pomiaru fizycznego dysku zewnętrznego. |
| K4–K6, L5, M6 | [Dwa kanały przez UniFFI](../app/Tests/PaneCordKitTests/WindowSubscriptionTests.swift), zmiany dostępu, odznak i reset, link przed przywróceniem oraz spóźniony baner. Identyfikatory żądania i grupy są przypisane do konta. [Rejestr okien](../app/Tests/PaneCordKitTests/WindowModelRegistryTests.swift) mierzy liczbę wywołań startu IPC i sprawdza tożsamość usług dla 1, 2 i 4 okien. Natychmiastowe zamknięcie edytora zapisuje ostatnią zmianę. Dane bez właściciela pozostają nieprzypisane. |
| N5–N6 | [Tabela AppKit](../app/Tests/PaneCordKitTests/MessageListLifecycleTests.swift) przewija 1 tys. i 10 tys. wiadomości, zmienia szerokość, dodaje historię i edytuje treść. Przy zmianie szerokości zniknęło kopiowanie całej tablicy wysokości. Zmiana języka odtwarza widoki dwóch niewidocznych okien. W każdym pozostaje jeden monitor wklejania, powiązany z właściwym oknem. Test obejmuje kanały, szkice, PTT i wspólną rozmowę. |
| O4–O5, Q2–Q3 | [Testy wtyczek](../app/Tests/PaneCordKitTests/JavaScriptPluginTests.swift) sprawdzają blokadę startu, limit dwóch maszyn JS i kolejkę renderowania. Nie można wymusić zakończenia zajętego wątku. [Izolowany proces](../app/Tests/PaneCordKitTests/OfflineAccountLifecycleTests.swift) obejmuje PTT, ostatnią ramkę, wtyczkę, transfer i dwie projekcje. Po 30 cyklach sprawdza słabe referencje, zakończenie odbioru zmian i mediany liczby deskryptorów z cykli 6–10 i 26–30. |
| P1–P2, W3–W5 | [URLSession](../app/PaneCordCore/Tests/PaneCordCoreTests/TransportLoopbackTests.swift) oraz [Rust](../core/crates/pc-transport/tests/loopback.rs) używają lokalnych odbiorców. Zatrzymanie 307 obejmuje również wysyłanie plików. Z [polityki REST](../core/crates/pc-http/src/lib.rs) do odczytu strumienia przechodzą budżety profilu 256 KiB, forum 512 KiB, wątków serwera 2 MiB, ustawień 6 MiB i katalogu gier 32 MiB. Pozostałe odpowiedzi zachowują górną granicę 64 MiB. Próby objęły gzip, strumień bez Content-Length, limit i dodatkowy bajt, anulowanie, timeout, CONNECT, SOCKS5h, IPv6 i niedostępny pośrednik. Chromium nie interpretuje PAC ani systemowego SOCKS. Wymagany pośrednik trzeba podać ręcznie. UDP i WebSocket rozmów pozostają poza tym ustawieniem. WebView jest wyłączony w Release. |
| J1–J2, J5, R2, R4–R5 | Utrata aktywności, uprawnień, wejścia lub kamery jest testowana na zdarzeniach kontrolera. Songbird zatrzymuje mikrofon, dźwięk ekranu i kamerę podczas zmiany grupy. [Oddzielny pakiet DAVE](../native/PaneCordDave/Tests/PaneCordDaveTests/SessionTests.swift) wstrzykuje błędy inicjalizacji i porównuje bilans utworzonych i zwolnionych uchwytów. Produkcyjny sterownik jest odrębną implementacją. |
| S4–S5 | [Próba wideo](../app/Tests/PaneCordKitTests/VideoDecodeTests.swift) wykorzystuje rzeczywiste klatki H.264 i przewijanie poza ekranem. [Próba przechwytywania](../app/Tests/PaneCordKitTests/VoiceBridgeLifecycleTests.swift) podaje 50 buforów z jedną luką na wariant wejścia. Te same ramki trafiają do sprawdzenia generacji przez UniFFI i do [dekodera Songbird](../core/crates/pc-voice/src/runtime.rs) w lokalnym CI. Oddzielne etapy łączy plik tymczasowy. Nie uruchamiamy aktywnego serwera głosowego. |
| T4–T5, V1–V4 | [Moderacja](../app/Tests/PaneCordKitTests/BulkModerationTests.swift) zatrzymuje kolejne operacje po utracie uprawnienia. Widok pilnuje konta, serwera i aktualnego zadania. Czytnik ma osobne wartości stanu mikrofonu, polskie formy liczebników i ukryte nazwy plików ze spoilerem. Shift+F10 wywołuje menu wspólnych akcji w tabeli. Kontrola odczytu obejmuje też odpowiedź, wyszukiwanie, TTS i powiadomienia. |
| A, V2 | [Stan głosu](../core/crates/pc-ffi/src/voice.rs) raportuje, czy najnowsza zmiana czeka na miejsce w kolejce. [Kontroler](../app/Tests/PaneCordKitTests/VoiceControllerTests.swift) usuwa ostrzeżenie dopiero po odczycie zgodnych flag dla tej samej generacji i kanału, gdy zmiana przestała czekać. Wyciszenie pozostaje aktywne. Przyjęcie do kolejki nie jest potwierdzeniem od serwera. |
| K, N, Q, V3 | Przed naprawą po zamknięciu okna pozostawały w pamięci model konta oraz akcje wierszy. Teraz [widok czatu](../app/Sources/PaneCordKit/Features/Chat/ChatView.swift) przekazuje do akcji tylko potrzebne wartości i powiązania. Próba z dwoma kanałami sprawdza zwolnienie tabeli, akcji i modelu. [Testy nawigacji](../app/Tests/PaneCordKitTests/MessageJumpTests.swift) obejmują edycję w historii, odpowiedź po powrocie do najnowszej strony, zmianę kanału i błąd pobierania. |
| Q4, X | Weryfikacja szczegółowa R–Y dotyczy funkcji dostępnych w tej wersji, w tym ponownej kontroli jakości transmisji. Klient nie zawiera własnej realizacji płatności. Kontrola instalatora publicznego i wymogów dystrybucji jest wyłączona z zadania. |
| X6 | Wcześniej aplikacja deklarowała schemat `panecord://`, ale [parser Rust](../core/crates/pc-model/src/links.rs) go odrzucał. [Próba Swift → Rust → model](../app/Tests/PaneCordKitTests/DeepLinkTests.swift) potwierdza przejście do jednej wiadomości przez `panecord://channels/…`, `panecord://-/channels/…` i `discord://-/channels/…`. Błędne identyfikatory oraz obce hosty własnego schematu są odrzucane. Nie testowano wyboru domyślnej aplikacji w Launch Services. |
| J, S, V2 | [Silnik audio](../app/Sources/PaneCordKit/Voice/VoiceAudioEngine.swift) po utracie ręcznie wybranego mikrofonu zachowuje tor odsłuchu i nie wybiera zastępczego mikrofonu. Wybór systemowy śledzi zmiany urządzeń domyślnych. [Testy](../app/Tests/PaneCordKitTests/VoiceAudioEngineTests.swift) obejmują słuchawki bez dostępnego strumienia wejściowego, niepełny bufor i kopiowanie wyłącznie bieżących próbek. [Test kontrolera](../app/Tests/PaneCordKitTests/VoiceControllerTests.swift) sprawdza zamknięcie bramki, synchronizację i powrót urządzenia przy lokalnym wyciszeniu. |
| Diagnostyka głosu | [Test FFI](../core/crates/pc-ffi/src/voice.rs) wykazał wcześniej, że dowolny klucz z `CALL_UPDATE` pojawiał się w logu. Log obejmuje teraz rodzaj zdarzenia z ustalonej listy. Usunięto też formatowanie pełnych błędów połączenia i transmisji w publicznych logach. |

## Punkt wyjścia i archiwum przeglądów

Pierwotny przegląd z 11.12.2026 · rewizja `1fb47fff` · macOS / Swift → UniFFI → Rust

**Rekomendacja na teraz** — wstrzymać testy z prawdziwym kontem. Przed powrotem do prób sprzętowych zweryfikować mikrofon po uśpieniu, aktywne urządzenia i zmiany trasy sieciowej w odizolowanym środowisku. Diagnostykę ograniczenia prowadzić równolegle na zapisanych, zanonimizowanych zdarzeniach. Żaden z poniższych błędów nie dowodzi przyczyny decyzji Discorda.

**130 zadań w 25 obszarach.** A–G obejmują pierwotny przegląd. H–Q dodają 25 ustaleń z kodu, 26 scenariuszy do sprawdzenia i 7 pomiarów. R–Y dodają 36 zadań z przeglądu Q4. Liczba zadań obejmuje też weryfikację, nie jest liczbą wykrytych awarii.

### Archiwalne wyniki poprzedniego przeglądu integracyjnego

Przebieg przed przygotowaniem kandydata do wydania `CARGO_NET_OFFLINE=true PANECORD_NETWORK_TESTS=0 ./scripts/ci-local.sh` zakończył się wynikiem **PASS w 264 s**. Rust zaliczył 1332 testy, jeden został pominięty. Songbird zaliczył 17 testów. Swift Testing zgłosił powodzenie 8 przypadków PaneCordCore i 2461 przypadków aplikacji w 293 zestawach, w tych liczbach pominięto odpowiednio 2 i 1 test sieciowy. Przeszły też formatowanie, Clippy, rozwiązywanie wersji, generowanie UniFFI i budowanie aplikacji. Sprawdzony osobno pakiet debug 102 powstał przed ostatnią poprawką edytora. Nie jest artefaktem końcowego CI ani wydaniem do dystrybucji.

Opisy ustaleń odnoszą się do rewizji bazowej. Zaznaczenie oznacza sprawdzenie danego kryterium w opisanym środowisku. Puste pole może oznaczać także wdrożoną zmianę bez pełnego testu. Pomiary debug są lokalne i nie stanowią budżetu wydajności dla innych komputerów.

| Obszar | Co działa w lokalnym kodzie | Pozostały zakres |
|---|---|---|
| A, E, F, J, R, S, Y | Bramka PCM przed wysyłką, ograniczenie kolejki, lokalny stop, ponowny start po zdalnym DELETE, zmiana grupy DAVE, H.264 i HEVC, kontrola jakości po przygotowaniu źródła | Fizyczna kamera, mikrofon, uśpienie, zmiany zgód, analiza wątków i uchwytów w pełnej rozmowie |
| B, C, D, G | Generacja właściciela SQLite również przy A → B → A. READY otwiera wysyłkę po potwierdzeniu projekcji. Trzy odrzucenia sesji lub błędy protokołu zatrzymują kolejne próby. 4008 zatrzymuje od razu | Macierz utraty sieci i wybudzeń, integracja z rzeczywistym magazynem poświadczeń, sprawdzenie wersji dystrybucyjnej na drugim Macu |
| H, I, K, L | Zapis z ponownym wyborem celu, rotacja poświadczeń, wspólne usługi okien, zamykanie RPC z klientem | Drugi wolumin, uprawnienia systemowe, akcje rzeczywistych banerów po przełączeniu |
| M, N, T, U, V | Szkice wielu okien, konwersja TIFF poza MainActor, walidacja przed kolejną operacją moderacji, komunikat o limicie wyszukiwania | Język podczas pracy w dwóch oknach, VoiceOver i obsługa klawiaturą w rzeczywistym UI |
| O, P, Q, W, X | Start JS poza MainActor, limit kolejki, ograniczenia odpowiedzi HTTP, rotacja konfiguracji proxy, oddzielny katalog pakietu i weryfikacja przed podmianą | Pełna macierz transportów i PAC, pomiary całego procesu z mediami i JS, podpis dystrybucyjny i notaryzacja |

### Wymagania dystrybucyjne poza zakresem wersji prywatnej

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

**Songbird.** [Rozszerzony przebieg offline](../scripts/test-songbird-offline.sh) generuje materiały lokalnie i uruchamia testy w katalogu tymczasowym. Przeszło 46 testów, odfiltrowano 16. Nie potwierdza to integracji z zewnętrznymi usługami. Obowiązkowy zestaw CI obejmuje 21 testów mediów i DAVE.

**Pakiet X1, X2 i X4.** Dwa lokalne pakiety debug `0.1.0-beta.1` z numerami 101 i 102 powstały poza drzewem projektu bez rejestracji w macOS. Wersja 102 usunęła testowy stary zasób. [Kontrola](../scripts/verify-bundle.sh) sprawdziła podpis ad hoc, pliki informacji o zależnościach, języki, identyfikatory, zasoby i ścieżki bibliotek. Zmiana podpisanego zasobu w kopii została wykryta. Wymuszono przerwanie etapu podpisywania wersji 103 przed instalacją. Plik Info.plist wersji 102 zachował identyczny skrót, a cały pakiet ponownie przeszedł weryfikację. Nie uruchamiano aplikacji ani nie podpisywano jej do dystrybucji.

**Wcześniejsze przebiegi przed ostatnią integracją**

**Próby integracji.** Dwa filtrowane przebiegi Swift po zmianach w oknach, formularzach i wiadomościach zaliczyły odpowiednio 145 i 85 testów. Zakresy mogą się pokrywać. Po odbudowaniu biblioteki Rust i ponownym linkowaniu pełny przebieg aplikacji z wyłączonymi testami sieciowymi zaliczył 2423 testy w 292 zestawach. Obejmował odrzucenie starego bufora przy ponownym otwarciu PTT, zdarzenia osi czasu, migrację testowego magazynu poświadczeń i błąd usuwania starszego hasła proxy. Dwa nowe testy kont początkowo czytały dane za wcześnie. Po uwzględnieniu czasu projekcji konta oba przeszły w pełnym przebiegu. Na sprzęcie sprawdzić również szybkie puszczenie i ponowne przytrzymanie klawisza, gdy bufor starej wypowiedzi czeka jeszcze w kolejce.

**Konta I5, Q2 i Q3.** Trzy przypadki w [OfflineAccountLifecycleTests](../app/Tests/PaneCordKitTests/OfflineAccountLifecycleTests.swift) zaliczyły także 10 oddzielnych powtórzeń. Testy używają procesów potomnych, tymczasowych domen ustawień i pamięciowego magazynu tokenów. Sprawdzają A → B, odrzucenie B z powrotem do A, dwa modele okien, spóźniony transfer, zachowanie pliku i czyszczenie indeksu mediów. W 30 cyklach po zakończeniu odbioru zmian zwolniono obserwowane modele, obserwatorów, kontroler głosu i klienta. Do uzupełnienia pozostaje ten sam scenariusz z aktywnym PTT, próbkami audio i oczekującym wynikiem JS. Nie mierzono wszystkich deskryptorów procesu.

**Zakres usuwania nieaktywnego konta.** Znika lokalny token, zapis wyboru kanału oraz historia pobrań. Pozostają szkice, wzmianki, ulubione kanały i same pobrane pliki. Sprawdzono zachowanie danych drugiego konta. Przed rozszerzeniem zakresu usuwania uzgodnić treść potwierdzenia w interfejsie i zasady zachowania szkiców. Pliki zapisane przez użytkownika pozostawić na dysku.

**AppKit N4–N5.** Po zmianie demontażu tabeli przeszło 27 testów z filtrem MessageList, w tym 7 nowych. Kontroler przy zamykaniu zapisuje wysokości jeden raz, anuluje pracę związaną z rozmiarem i fokusem, odrzuca spóźnione raporty widoczności. Dopasowanie spoilera w kompilacji debug trwało około 0,71 ms dla 1002 wierszy oraz 7,04 ms dla 10 008 wierszy. Pomiar obejmuje samo wyszukiwanie, bez przewijania i wyznaczania wysokości. Przed decyzją o indeksie zmierzyć w release p95 czasu klatki i przesunięcie kotwicy podczas interakcji. Sprawdzić oznaczenie przeczytania w rzeczywistym aktywnym oknie.

**Wtyczki O3–O5.** Przeszły 33 testy z filtrem Plugin. Uruchomienie skryptu jest serializowane poza MainActor. Zmiana konta unieważnia stary start. Limit dwóch żywych silników na identyfikator pozostaje po ponownym skanowaniu. Zablokowany silnik zajmuje miejsce aż do zwolnienia, limit nie zatrzymuje trwale zawieszonego kodu. W próbie 2000 żądań po 512 bajtów kolejka osiągnęła 64 wpisy, czyli 32 KiB samej treści, i opróżniła się w 38 ms. Pominięte wiersze mogą ponowić próbę przy kolejnym rysowaniu. Wzrost pamięci procesu o 21,5 MiB obejmował równoległe testy i wymaga pomiaru w izolacji.

**Pakiet lokalny.** Pierwszy pakiet debug zbudowany do katalogu tymczasowego bez rejestracji przeszedł kontrolę podpisu ad hoc przez `codesign --verify --strict`. Sprawdzono numer kompilacji, rewizję, znacznik lokalnych zmian i zgodność pliku informacji o transporcie z repozytorium. Próba poprzedza dalsze zmiany Swift. Nie stanowi potwierdzenia gotowości do dystrybucji.

**Weryfikacja częściowa.** Po powiązaniu zadań startowych z cyklem życia klienta powtórzono kontrolę formatowania, Clippy z odrzucaniem ostrzeżeń i pełny zestaw Rust. W przebiegu `cargo test --offline --all-features` w katalogu `core` przeszło 1317 testów. Test sieciowy `gateway_hello` pozostał pominięty. Po zmianie obsługi DAVE ponowiono 522 testy bibliotek pc-voice i pc-ffi z wynikiem pozytywnym. Te przebiegi nakładają się. Kolejne zmiany wymagają ponowienia testów przed wydaniem.

**Dwa osobne zestawy testów DAVE.** Produkcyjny klient korzysta ze sterownika Songbird przez pc-voice. [Osobny krok lokalnego CI](../scripts/test-songbird.sh) wykonał 21 testów z funkcjami Cargo klienta. Sprawdza też nazwy ośmiu obowiązkowych przypadków, w tym brak wysyłki podczas zmiany grupy, powrót po wyciszeniu i przejście licznika RTP przez zero. Samodzielny pakiet Swift PaneCordDave wymaga w skrypcie SDK macOS 26.5 i arm64. W świeżym katalogu zbudowano przypięte libdave, uruchomiono testy upstream, próbę uruchomienia i 5 testów Swift, w tym negocjację dwóch lokalnych uczestników z Opus. vcpkg ostrzegł o katalogach debug/include i debug/share w porcie mlspp. Żaden z tych przebiegów nie wymagał konta Discord.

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

[Serein opisuje profil Electron](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/docs/authentication.md), a [README projektu](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/README.md) wprost ostrzega o ryzyku utraty konta. Brakuje danych o liczbie kont, czasie obserwacji i decyzjach Discorda. Nie można z tego wyprowadzić zerowego ryzyka. [Polityka Discorda](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023) zabrania m.in. automatyzacji zwykłych kont i modyfikowania klienta. Nie wiemy, jak Discord sklasyfikował tę sesję.

W PaneCordzie [opis tożsamości](../core/crates/pc-identity/src/lib.rs#L18) rozróżnia profil i rzeczywisty transport. [Fabryka Swift](../app/Sources/PaneCordKit/Stores/AppSession.swift#L954) zwykle wybiera [transport Chromium](../core/crates/pc-ffi/src/lib.rs#L17476), z możliwością powrotu do URLSession. Sam komentarz o TLS nie wystarcza do ustalenia użytej ścieżki. Nie zmieniać parametrów profilu na podstawie pojedynczego incydentu.

### Odniesienie do Serein i granice logowania

Porównanie z [opisem logowania Serein](https://github.com/ViceVerse-cz/Serein/blob/41b857bd197cb3079d63a5b47f620d285cde8907/docs/authentication.md) dotyczy zachowania po błędzie. Nie ma porównywalnych danych o ograniczeniach kont. Ocena dotyczy tylko wymienionego zachowania, bez wnioskowania o decyzjach Discorda.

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
- [x] Oddzielić HTTP 429, błąd uwierzytelnienia 4004 na głównym Gateway, op 9, nieudany handshake głosowy oraz ograniczenie widoczne w oficjalnej aplikacji. Żadne z pierwszych czterech samo nie potwierdza ostatniego. [Obsługa ograniczeń DM](account-restrictions.md) dotyczy konkretnych operacji.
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
- [x] Dopiero jeśli wymagane jest zachowanie osobnego cache offline dla wielu kont, zaplanować osobne katalogi z migracją. Minimalna poprawka może zachować jedną bazę z wyłącznym właścicielem. Nie kasować szkiców ani wpisów Keychain w ramach migracji cache. **Decyzja** · Pozostaje jedna baza z kontrolą właściciela i generacji.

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
- [x] Z kontrolowanym zegarem sprawdzić serię op 9 true/false, 4004, 4008, brak sieci, wybudzenie i anulowanie. Po zatrzymaniu przez 10 minut czasu testowego licznik otwarć pozostaje stały. Sprawdzić, że ręczne wznowienie nie tworzy dwóch pętli.

<a id="e"></a>

## E. Go Live po zakończeniu przez serwer

[VoicePacer](../core/crates/pc-gateway/src/lib.rs#L235) zapamiętuje klucz po Start i usuwa go po lokalnym Stop lub pełnym resecie. [STREAM_DELETE w FFI](../core/crates/pc-ffi/src/voice/screen.rs#L490) usuwa lokalną sesję. Gateway nie usuwa wtedy odpowiadającego wpisu. Przy nadal aktywnej rozmowie kolejny Start dla tego samego klucza może zostać odfiltrowany, choć FFI już czeka na odpowiedź.

- [x] Dodać obsługę usunięcia konkretnego klucza w VoicePacer przed przekazaniem zdarzenia dalej. Uporządkować active_streams, watched_streams i last_watch. Nie resetować innych transmisji, mute ani stanu kanału.
- [x] Testować przez rzeczywistą kolejkę Gateway i kontrolowany transport w pamięci. Start K → zdalny DELETE K bez lokalnego Stop → Start K musi dać dwa wysłane starty łącznie. Dwa lokalne Start K bez DELETE nadal dają jeden. Sprawdzić też obcy klucz, powtórzony DELETE, ponowne oglądanie, spóźnione zdarzenie po zmianie rozmowy i zachowanie timeoutu.
- [x] Rozróżnić w diagnostyce przyjęcie do kolejki, odfiltrowanie, zapis do socketu i uzyskanie gotowości mediów. Istniejący test voice_pacer_drops_repeats_and_stream_flaps_only obejmuje lokalny Stop, więc nie zamyka tej regresji.

<a id="f"></a>

## F. Kamera, opuszczenie rozmowy i przeciążenie

[Wyłączenie kamery](../core/crates/pc-ffi/src/voice.rs#L1015) może zwrócić sukces mimo braku miejsca na self_video=false. To błąd sygnalizacji. Nie stwierdzono dalszej transmisji obrazu. [Stop ekranu](../core/crates/pc-ffi/src/voice/screen.rs#L408) czeka na miejsce bez własnego terminu w SendingStop. [Leave](../core/crates/pc-ffi/src/voice.rs#L696) również czeka na reserve, a [kolejny join](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L493) czeka na poprzedni leave.

- [x] Najpierw zatrzymać lokalne źródła i odrzucać spóźnione klatki. Dla kamery wykorzystać oczekujący stan z A, aktualizować go wyłącznie dla tej samej generacji. Oddzielić powodzenie lokalnego stop od wyniku sygnalizacji.
- [x] Ograniczyć oczekiwanie na miejsce w kolejce dla stop/leave. Po przekroczeniu terminu anulować oczekujące zadanie i zakończyć lokalną generację. Jeżeli stan serwera pozostaje nieznany, zgłosić to przed następnym join. Nie wysyłać starego leave do nowej rozmowy. Zachować kontrolę numeru próby transmisji.
- [x] [Warstwa Swift](../app/Sources/PaneCordKit/Voice/VoiceClientService.swift#L200) obecnie ignoruje błąd stopVoiceScreen. Przekazać użytkownikowi wynik końcowy, a do diagnostyki wyłącznie kategorię błędu.
- [x] Testy pełnej, zamkniętej i odblokowanej kolejki. Kamera on → off → on, ekran z dźwiękiem → leave → nowy kanał, odmowa dostępu do urządzenia i utrata Gateway. Po stop zero nowych klatek starego źródła, brak zaległego zadania, brak komendy starej generacji w nowej rozmowie.

<a id="g"></a>

## G. Logowanie i granice przechowywania danych

- [x] Udokumentować osobno [hasło i MFA](../core/crates/pc-auth/src/login.rs#L589), [QR](../core/crates/pc-auth/src/lib.rs#L129) oraz [WebView](../app/Sources/PaneCordKit/Features/Login/WebLoginSheet.swift#L24). WebView odczytuje nagłówek Authorization strony. Priorytetem jest usunięcie zależności od przechwytywania poświadczeń. Ścieżka pozostaje wyłącznie w debug. Skrypt testujący pakiet release wykrywa obecność obserwatora w binarium.
- [x] Sporządzić macierz wymaganych funkcji i oficjalnie dostępnych uprawnień według [OAuth2 Discorda](https://docs.discord.com/developers/topics/oauth2). Nie zakładać, że OAuth2 zastąpi pełną sesję użytkownika. Oznaczyć funkcje bez wspieranego dostępu i przed usunięciem funkcji uzgodnić zakres produktu.
- [x] Zdalny logout obecnie ignoruje status HTTP i timeout. Zwrócić wynik potwierdzony, odrzucony lub nieznany. Zawsze wykonać lokalne wylogowanie i zgłosić błąd czyszczenia niezależnie od sieci. Testy 204, 401, 429, timeout i błąd Keychain. Nie twierdzić, że sesja została zdalnie odwołana bez potwierdzenia.
- [x] [DiskWriter](../core/crates/pc-ffi/src/disk.rs#L85) utrwala okrojony READY przez usuwanie wybranych pól. Zastąpić to jawnym zestawem danych potrzebnych do startu offline. Test doda nowe, nieznane pole wrażliwe również wewnątrz obiektu i potwierdzi jego brak po odczycie z SQLite. Oddzielnie przejrzeć cykl życia cookies urządzenia. Nie traktować ich automatycznie jak tokenu konta.
- [x] Ujednolicić opis transportu w pc-identity i pc-transport z faktyczną fabryką. Testować wybór obsługiwanej ścieżki i zachowanie ustawień proxy bez ingerowania w mechanizmy wykrywania Discorda.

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

- [x] Dołożyć testy AppSession z dwiema lokalnymi sesjami, chwilową bazą i kontrolowaną odpowiedzią logout. Uruchomić przez pełny zestaw Swift. Bez fizycznej myszy, klawiatury, kamery i konta Discord. Nie generować mouse-down na AppKit.
- [x] Przy zmianach eksportowanego interfejsu przebudować wiązania UniFFI i sprawdzić ścieżkę Swift → Rust. W scenariuszach współbieżności sterować kolejnością barierami, nie przypadkowymi opóźnieniami.
- [x] Przed każdym push uruchomić lokalne CI i odnotować wynik oraz całkowity czas w opisie PR. Wynik zielony wymaga także testów nowych przypadków A–G. Samo przejście dotychczasowych testów nie oznacza rozwiązania incydentu. **Ta runda** · Wyłącznie lokalnie. Brak nowego PR i pushu.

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
- [x] **H5 · P2 · Pomiar — zapis na MainActor.** Operacja publish jest synchroniczna w zadaniu dziedziczącym aktora. Zmierzyć zapis dużego pliku na innym woluminie i anulowanie. Gdy blokuje UI, przenieść I/O poza aktora, zachowując kwarantannę, obsługę braku miejsca i jedno zakończenie zadania.

<a id="i"></a>

### I. Keychain, zmiana kont i usuwanie danych

- [x] **I1 · P1 · Kod — nieudane usunięcie sekretu.** [AccountRoster.remove](../app/Sources/PaneCordKit/Services/AccountRoster.swift#L153) kasuje wpis oraz znacznik, potem ignoruje błąd tokens.remove. [AppSession](../app/Sources/PaneCordKit/Stores/AppSession.swift#L342) osobno usuwa aktywne poświadczenie. Zwrócić oddzielne wyniki z obu magazynów. Po błędzie nie wznawiać konta, pokazać ostrzeżenie i umożliwić ponowne czyszczenie bez przechowywania tokenu w UserDefaults. Test odmowy usunięcia każdego wpisu oraz ponownego uruchomienia.
- [x] **I2 · P1 · Kod — migracja poświadczeń.** [SessionKeychain](../app/Sources/PaneCordKit/Services/SessionKeychain.swift#L72) ma ścieżkę delete → add. Błąd add zostawia tylko kopię w pamięci procesu. Sprawdzić możliwość aktualizacji atrybutów w miejscu, w pozostałych przypadkach zastosować migrację z weryfikacją przed usunięciem starego wpisu. Test awarii każdego etapu i restartu bez użycia systemowego pęku kluczy.
- [x] **I3 · P1 · Test — nieaktualny znacznik.** [rememberToken](../app/Sources/PaneCordKit/Services/AccountRoster.swift#L166) pomija zapis przy zgodnym skrócie. Zasymulować brak elementu w magazynie mimo obecności znacznika. Unieważniać znacznik po potwierdzonym braku, przywrócić spójność po ponownym logowaniu bez dodatkowych odczytów Keychain na każdej aktualizacji profilu.
- [x] **I4 · P1 · Kod — wybór aktywnego konta przed sukcesem.** [beginLoading](../app/Sources/PaneCordKit/Stores/AppSession.swift#L475) zapisuje token docelowy przez try? przed walidacją. Przetestować zamknięcie w trakcie A → B, błąd B i powrót do A. Utrwalać aktywny wybór po potwierdzeniu konta, także przy starcie z cache. Nie ukrywać błędu zapisu.
- [x] **I5 · P1 · Test — zapomnienie nieaktywnego konta.** [removeAccount](../app/Sources/PaneCordKit/Stores/AppSession.swift#L517) usuwa m.in. wybór kanału i media. Sprawdzić osobno szkice, skrzynkę, historię pobrań i ustawienia. Ustalić zakres „zapomnij” widoczny użytkownikowi. W teście nie naruszyć danych konta aktywnego.

<a id="j"></a>

### J. AppKit, push-to-talk i cykl życia mediów

- [x] **J1 · P0 · Test — utrata keyUp.** [Monitor](../app/Sources/PaneCordKit/Voice/PushToTalk.swift#L204) dopuszcza tryb tylko w aplikacji. [Zmiana aktywności](../app/Sources/PaneCord/PaneCordApp.swift#L51) ustawia fokus klienta. Sprawdzić sekwencję keyDown → utrata aktywności bez globalnego monitorowania → brak keyUp. W tym trybie wymusić zamknięcie bramki przy utracie aktywności i wymagać nowego naciśnięcia. Zachować świadomie skonfigurowane globalne PTT. Testować zdarzenia modelu, bez fizycznego wejścia.
- [x] **J2 · P1 · Test — uśpienie i zmiana skrótu.** [VoiceController](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L706) trzyma własne held i opóźnienie zwolnienia, monitor przechowuje drugi stan. Wymusić uśpienie, zmianę urządzenia i utratę uprawnień przy wciśniętym skrócie. Po wznowieniu oba stany zamknięte, poprzedni timer nie zmienia nowej sesji.
- [x] **J3 · P1 · Test — bufor po zwolnieniu.** [Tap](../app/Sources/PaneCordKit/Voice/VoiceAudioEngine.swift#L396) sprawdza bramkę przed przekazaniem bufora, worker sprawdza generację urządzenia. Rozdzielić próbki zarejestrowane przed i po zamknięciu. Zmierzyć ogon dźwięku oraz pozostałość w assemblerze przy następnym naciśnięciu. Nie uznawać skonfigurowanego opóźnienia za awarię.
- [x] **J4 · P1 · Test — zniknięcie źródła Go Live.** [prepareForSharing](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift#L258) wyłącza fallback, [streamStopped](../app/Sources/PaneCordKit/Voice/ScreenCapture.swift#L383) rozróżnia publikację od podglądu przez captureSize. Zachować istniejące zabezpieczenie. Test zamknięcia okna przed startem, podczas startu i w transmisji. Nigdy nie opublikować innego okna ani całego pulpitu.
- [x] **J5 · P1 · Test — odpięcie kamery.** [CameraCapture](../app/Sources/PaneCordKit/Voice/CameraCapture.swift#L354) zatrzymuje aktywny tor z onFrame, podgląd może zmienić urządzenie. Sprawdzić odpięcie w trakcie startRunning, po pierwszej klatce i po stop. Żadna klatka zastępczej kamery nie ma wejść do aktywnej publikacji.
- [x] **J6 · P2 · Pomiar — kolejka kodera.** [VideoFrameGate](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L179) ogranicza tempo, ale [encode](../app/Sources/PaneCordKit/Voice/VideoEncoder.swift#L470) kolejkowaniem zatrzymuje bufory przed kodowaniem. Przy spowolnionym koderze mierzyć liczbę oczekujących CVPixelBuffer i czas stop, który wykonuje queue.sync oraz CompleteFrames. W razie narastania ograniczyć wejście i odrzucać stare klatki przed kodowaniem.
- [x] **J7 · P2 · Test — nakładające się zmiany kamery.** [VideoSendPath.stop](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L218) szereguje zmianę flag w zadaniach. Opóźnić poprzednią operację, przełączyć on → off → on oraz zmienić generację. Ostatni stan ma odpowiadać bieżącej kamerze, bez błędu ze starej próby.

<a id="k"></a>

### K. Powiadomienia i wiele okien

- [x] **K1 · P1 · Kod — gubienie intencji przy zmianie konta.** [routeNotification](../app/Sources/PaneCordKit/Stores/AppSession.swift#L800) ustawia pendingNotification, następnie switchAccount → beginLoading → [resetAttempt](../app/Sources/PaneCordKit/Stores/AppSession.swift#L558) zeruje je przed [install](../app/Sources/PaneCordKit/Stores/AppSession.swift#L931). Przekazać intencję do konkretnej próby już po resecie. Test otwarcia, odpowiedzi i oznaczenia jako przeczytane. Po udanej zmianie dokładnie jedno działanie na B, po anulowaniu lub powrocie do A zero wysyłek.
- [x] **K2 · P1 · Kod — ostatnie okno przejmuje callback.** [RootView](../app/Sources/PaneCordKit/Features/RootView.swift#L137) ustawia globalne onAction i bezwarunkowo zeruje je przy zniknięciu. Przenieść obsługę do obiektu sesji, który wybiera właściwe okno. Test dwóch okien zamykanych w obu kolejnościach i działania z samym menu bar. Uwzględnić, że dodatkowy model nie dostaje routera instalowanego przez AppSession.
- [x] **K3 · P1 · Test — model zachowany po logout.** [WindowModelRegistry](../app/Sources/PaneCordKit/Stores/WindowModelRegistry.swift#L25) trzyma dodatkowe modele do zwolnienia okna albo zmiany usługi. [resolveModel](../app/Sources/PaneCord/PaneCordApp.swift#L266) przy nil czyści lokalny stan widoku. Wymusić logout z dwoma otwartymi oknami bez ponownego logowania. Potwierdzić zwolnienie modeli i klienta przez słabe referencje oraz brak aktywnych zadań. Czyścić rejestr na końcu sesji.
- [x] **K4 · P1 · Test — aktualizacje drugiego okna.** [Pętla zmian](../app/Sources/PaneCordKit/Stores/AppSession.swift#L947) przekazuje batch do jednego modelu. Zweryfikować w drugim oknie nową wiadomość, usunięcie, zmianę uprawnień, reset i odznaki. Jeśli brakuje aktualizacji, rozsyłać zdarzenia do modeli jednej sesji z jednym odbiorcą nextChanges. Powiadomienia i dźwięk wykonać tylko raz.
- [x] **K5 · P2 · Test — link przy zimnym starcie.** [onOpenURL](../app/Sources/PaneCord/PaneCordApp.swift#L258) używa opcjonalnego windowModel. Dostarczyć poprawny link przed restore i w trakcie zmiany konta. W razie utraty zachować pojedynczą intencję z przypisaniem do konta, ponownie sprawdzić widoczność celu po gotowości i usunąć po anulowaniu.
- [x] **K6 · P2 · Test — opóźniony baner.** [NotificationService](../app/Sources/PaneCordKit/Services/NotificationService.swift#L133) dodaje powiadomienie i osobno pobiera już dostarczone identyfikatory. Przełączyć konto pomiędzy tymi krokami. Sprawdzić, czy późny baner A pozostaje widoczny i czy jego akcja nie działa jako B. Nie usuwać banerów B.


<a id="l"></a>

### L. Procesy w tle, Rich Presence i granice sesji

- [x] **L1 · P1 · Kod — istniejące połączenia IPC po wyłączeniu opcji.** [Listener](../core/crates/pc-ffi/src/rpc_ipc.rs#L900) uruchamia osobne zadania handle_connection bez zachowania uchwytów. shutdown przerywa listener i czyści aktywność. Nie odwołuje już przyjętych połączeń, które posiadają kontekst publikacji. Objąć je wspólnym sygnałem zakończenia i śledzić do końca, odrzucić spóźnione publikacje. Test lokalnej pary strumieni w pamięci, przy aktywnej sesji wyłączyć IPC i sprawdzić, że po końcowym wyczyszczeniu aktywność nie wraca.
- [x] **L2 · P1 · Kod — czas życia serwera.** [Drop](../core/crates/pc-ffi/src/lib.rs#L724) zamyka RPC, [shutdown](../core/crates/pc-ffi/src/lib.rs#L5715) go nie zamyka. Wywołać wspólną, idempotentną procedurę przy zamknięciu klienta. Test zachowuje drugą referencję Arc po shutdown. Nie powinno być listenera, aktywnych połączeń ani zaległej publikacji.
- [x] **L3 · P1 · Kod — równoległy start i stop.** [start_rpc_ipc](../core/crates/pc-ffi/src/rpc_ipc.rs#L959) sprawdza istniejący serwer i zapisuje nowy w dwóch sekcjach krytycznych rozdzielonych operacją start. Uporządkować start, stop i shutdown per klient. Test dwóch okien próbujących włączyć tę samą funkcję i wyłączenia w trakcie startu. Jeden właściciel, brak osieroconej ścieżki.
- [x] **L4 · P1 · Test — Spotify po zmianie konta.** [Pętla Spotify](../app/Sources/PaneCordKit/Services/SpotifyPresence.swift#L424) używa słabej referencji, ale wiąże self na czas iteracji z uśpieniem. [resetAttempt](../app/Sources/PaneCordKit/Stores/AppSession.swift#L526) nie wywołuje jawnie tearDown Spotify. Wymusić zmianę przy trwającym żądaniu i w uśpieniu. Wymagać zatrzymania obserwatora, wyzerowania tokenu i braku dalszych odpytań. Nie polegać wyłącznie na deinit.
- [x] **L5 · P2 · Pomiar — liczba usług na okno.** [AppModel.init](../app/Sources/PaneCordKit/Stores/AppModel.swift#L1016) współdzieli voice, tworzy osobne obiekty Spotify, IPC i obecności. Policzyć pętle i publikacje przy 1, 2 i 4 oknach z jednym kontem. Współdzielić tylko potwierdzone usługi sesyjne. Wybór kanału i wyszukiwanie mają pozostać lokalne.

<a id="m"></a>

### M. Wiadomości, formularze i szkice

- [x] **M1 · P1 · Kod — retry może powiadomić odbiorcę wbrew intencji.** [send](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L438) usuwa prefiksy @silent i /tts, zapamiętuje pełny draft tylko dla uploadu. [retry](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L491) rekonstruuje tekst bez [flag domyślnie równych false](../app/Sources/PaneCordKit/Models/DiscordModels.swift#L2292). Zachować parametry pierwotnego żądania do rozstrzygnięcia wyniku, usunąć po sukcesie lub odrzuceniu. Porównać obie operacje dla tekstu, odpowiedzi i załącznika, w tym nonce i dozwolone TTS.
- [x] **M2 · P1 · Kod — awaria przy powtórzonym ID formularza.** [InteractionResponse](../app/Sources/PaneCordKit/Models/InteractionResponse.swift#L54) → [ModalForm.parse](../app/Sources/PaneCordKit/Models/ModalForm.swift#L87) przyjmuje pola bez sprawdzenia unikalności → [ModalFormView](../app/Sources/PaneCordKit/Features/Chat/ModalFormView.swift#L47) zakłada unikalność w Dictionary i ForEach. Odrzucić niejednoznaczny formularz przed prezentacją z czytelnym błędem. Test powtórzenia ID w jednym i dwóch wierszach. Poprawne formularze nadal zachowują kolejność i wartości.
- [x] **M3 · P1 · Kod — szkice dwóch okien.** [saveDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4413) zastępuje cały słownik konta. Dwa modele mogą zapisać niezgodne kopie. Utworzyć dwa modele z jedną testową domeną UserDefaults, edytować różne kanały, odwrócić kolejność flush i ponownie odczytać. Współdzielić magazyn konta lub scalać zmiany per kanał wraz z usunięciami. Dla tej samej rozmowy ustalić kolejność według ostatniej edycji, nie czasu spóźnionego zapisu.
- [x] **M4 · P1 · Test — powrót szkicu po wylogowaniu.** [Debounce 300 ms](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4358) działa w każdym modelu. signOut czyści szkice modelu głównego. Uruchomić oczekujący zapis drugiego okna po wylogowaniu. Unieważnić wszystkie stare operacje przed czyszczeniem. Po powrocie do A szkic usunięty, dane B nietknięte.
- [x] **M5 · P1 · Kod — wadliwy zapis szkiców.** [decodeDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4407) konwertuje klucze tekstowe do UInt64 przed utworzeniem słownika. Dwa różne zapisy tej samej liczby mogą naruszyć wymóg unikalności. Preferować kanoniczny klucz, ominąć niepoprawne i zachować pozostałe wpisy. Test z poprawnym wpisem, aliasem liczbowym i błędnym kluczem.
- [x] **M6 · P2 · Test — migracja i zamknięcie.** [activateDrafts](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4384) usuwa stary klucz przed udanym dekodowaniem, obserwator zakończenia procesu planuje asynchroniczny flush. Sprawdzić uszkodzone dane i zamknięcie dodatkowego okna natychmiast po wpisaniu tekstu. Nie pokazywać szkicu o nieustalonym właścicielu innemu kontu.
- [x] **M7 · P2 · Test — nonce wielu okien.** [ChannelTimeline](../app/Sources/PaneCordKit/Stores/ChannelTimeline.swift#L455) tworzy nonce z czasu i lokalnego licznika. Zamrozić zegar dla dwóch osi tej samej rozmowy i sprawdzić, czy potwierdzenie nie scala różnych wiadomości. W razie kolizji nadać identyfikatory per sesja, zachować ten sam nonce dla retry jednej wiadomości.
- [x] **M8 · P2 · Test — odpowiedź formularza po zmianie widoku.** [submitModal](../app/Sources/PaneCordKit/Stores/AppModel.swift#L3465) porównuje wartości formularza po await. Zamknąć i otworzyć identyczny formularz przed odpowiedzią. Stara odpowiedź nie może zamknąć nowej instancji ani nadpisać jej błędu. W razie regresji rozróżnić instancje prezentacji.

<a id="n"></a>

### N. AppKit i duże dane w interfejsie

- [x] **N1 · P2 · Pomiar — schowek.** [ComposerPaste](../app/Sources/PaneCordKit/Features/Chat/ComposerPaste.swift#L14) wykonuje konwersję TIFF → PNG podczas lokalnej obsługi zdarzenia. [ChatView](../app/Sources/PaneCordKit/Features/Chat/ChatView.swift#L1029) zapisuje obraz przed asynchronicznym stagingiem. Zmierzyć koszt dużego zrzutu, ograniczyć rozmiar i liczbę pikseli przed pełnym dekodowaniem. Po pobraniu niezbędnych danych przenieść kosztowną konwersję i zapis poza MainActor z zachowaniem bezpieczeństwa API.
- [x] **N2 · P2 · Kod — plik tymczasowy po błędzie.** [temporaryFile](../app/Sources/PaneCordKit/Features/Chat/ComposerPaste.swift#L36) tworzy katalog przed zapisem. Jeśli zapis rzuca błąd, wywołujący nie dostaje ścieżki do sprzątania i ignoruje błąd. Usunąć tylko katalog utworzony dla tej operacji i podać przyczynę użytkownikowi. Test braku miejsca i błędu częściowego zapisu.
- [x] **N3 · P2 · Test — wklejenie przy zmianie kanału.** Sprawdzić dwa szybkie wklejenia, anulowanie, edycję i przejście A → B podczas [stage](../app/Sources/PaneCordKit/Stores/AttachmentDraftStore.swift#L69). Zachować istniejące bramki generacji i limity. Żaden załącznik A nie może trafić do B. Sprzątanie ma nastąpić po odczycie, także po anulowaniu.
- [x] **N4 · P2 · Test — zamknięcie NSTableView.** [dismantleNSView](../app/Sources/PaneCordKit/Features/Chat/MessageListView.swift#L33) zapisuje wysokości. Obserwatorzy są usuwani w deinit. Testować demontaż przy aktywnym resize, podświetleniu i planowanym raporcie widoczności. Po zmianie kanału brak oznaczenia starego kanału jako przeczytanego. Używać bezpośrednio kontrolera bez symulowania kliknięć.
- [x] **N5 · P2 · Pomiar — długa historia.** W [MessageListController](../app/Sources/PaneCordKit/Features/Chat/MessageListView.swift#L989) ujawnienie spoilera wyszukuje pasujące wiersze po całej liście. Zmierzyć 1 tys. i 10 tys. wiadomości z przewijaniem, zmianą szerokości, doładowaniem i edycją. Rejestrować liczbę przeliczonych wysokości, czas klatki p95 i przesunięcie kotwicy. Dodać indeks tylko przy wykazanym koszcie.
- [x] **N6 · P2 · Test — niezależność okien.** Zmienić język podczas edycji w dwóch oknach. [MainWindowRoot](../app/Sources/PaneCord/PaneCordApp.swift#L257) łączy zmianę tożsamości widoku z rejestracją i zwolnieniem modelu. Zweryfikować zachowanie szkicu, zaznaczenia, właściwego celu skrótów, jednego monitora wklejania oraz jednej trwającej rozmowy.

<a id="o"></a>

### O. Wtyczki JavaScript

- [x] **O1 · P1 · Kod — dane po zmianie konta.** [clearAccountData](../app/Sources/PaneCordKit/Plugins/PluginHost.swift#L501) czyści indeks i cache hosta. [Wtyczka](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L300) ma odrębny cache z treścią wiadomości w kluczu oraz kontekst JS. Dodać jawny reset per konto i unieważnienie pracy w toku. Zachować ustawienia niezawierające danych konta. Test z syntetycznym tekstem A, po przełączeniu B brak starego wpisu i stanu wykonania. Nie stwierdzono przesłania danych poza aplikację.
- [x] **O2 · P1 · Kod — spóźniona transformacja.** [landDisplayTransform](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L335) przyjmuje wynik po await bez porównania generacji ustawień, konta i silnika. Opóźnić obliczenie, wyłączyć wtyczkę lub zmienić ustawienia i zwolnić wynik. Nie może odtworzyć starego cache ani oznaczyć nowego silnika jako wadliwego.
- [x] **O3 · P1 · Kod — blokowanie MainActor.** [ensureEngine](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L233) synchronicznie tworzy silnik. [Inicjalizator](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L464) czeka na semafor do 1,5 s przy limicie 0,5 s. To górna granica oczekiwania, nie zmierzony czas każdego startu. Przenieść przygotowanie na izolowanego wykonawcę, serializować start i stop. Test gotowości UI podczas opóźnionego startu i anulowania.
- [x] **O4 · P1 · Test — długotrwałe wykonanie.** [Abandon](../app/Sources/PaneCordKit/Plugins/JavaScriptPlugin.swift#L202) ogranicza listę referencji, nie zatrzymuje samodzielnie zajętego wątku. Przy braku mechanizmu przerwania nie uruchamiać kolejnych instancji bez kontroli. Testować kontrolowanym opóźnieniem i atrapą zegara. Izolację w osobnym procesie ocenić jako osobną decyzję po pomiarach.
- [x] **O5 · P2 · Pomiar — kolejka renderowania.** Limit cache dotyczy gotowych wyników. Zmierzyć liczbę displayInFlight, pamięć i czas wygaszania po przewinięciu wielu wiadomości. W razie wzrostu ograniczyć pracę oczekującą, dać priorytet widocznym wierszom i zwalniać nieaktualne zadania.

<a id="p"></a>

### P. Transport, aktualizacje i pakowanie

- [x] **P1 · P1 · Kod — pełne odpowiedzi HTTP w pamięci.** [Chromium](../core/crates/pc-transport/src/chromium.rs#L401), [native](../core/crates/pc-transport/src/native.rs#L58) i [URLSession](../app/PaneCordCore/Sources/PaneCordCore/URLSessionTransport.swift#L26) zbierają całe odpowiedzi w pokazanych ścieżkach. Ustalić budżet według rodzaju operacji na podstawie legalnych dużych danych. Egzekwować w trakcie odczytu po dekompresji, również bez Content-Length. Test wartości granicznej i przekroczenia o jeden bajt. Nie przenosić automatycznie limitu ramek Gateway na REST. **Realizacja** · Zastosowano limity wynikające z istniejących kontraktów parserów. Dla pozostałych tras 64 MiB jest pułapem zapasowym. Nie ma pomiarów ruchu z prawdziwego konta.
- [x] **P2 · P1 · Test — zgodność transportów.** Porównać obsługę przekierowań, anulowania, limitów czasu, proxy i mapowania zamknięcia WebSocket w obu implementacjach aplikacji. Użyć lokalnego kontrolowanego transportu bez poświadczeń. Przy zmianie miejsca docelowego nie przenosić prywatnych nagłówków. Nie twierdzić, że nastąpił wyciek.
- [x] **P3 · P2 · Kod — przyczyna zamknięcia WebSocket.** [close](../app/PaneCordCore/Sources/PaneCordCore/URLSessionTransport.swift#L107) ucina UTF-8 do 123 bajtów bez kontroli granicy znaku. Przygotować testy tekstu wielobajtowego, pustego powodu i ponownego close. Wymagać prawidłowego UTF-8 i jednego zamknięcia.
- [x] **P4 · P2 · Kod — sprawdzanie aktualizacji.** [UpdateChecker](../app/Sources/PaneCordKit/Stores/UpdateChecker.swift#L133) zapisuje czas sprawdzenia przed walidacją odpowiedzi, a limit JSON sprawdza po pobraniu. Rozdzielić ostatnią próbę od sukcesu oraz stosować ograniczone opóźnienie po awarii. Przerwać zbyt duże pobranie przed parsowaniem. Test 404, 429, 5xx, błędnego JSON i poprawnej odpowiedzi.
- [x] **P5 · P2 · Test — pochodzenie aktualizacji.** Walidacja [isGitHub](../app/Sources/PaneCordKit/Stores/UpdateChecker.swift#L178) sprawdza host i protokół. Sprawdzić zgodność projektu, wydania i artefaktu z ustawionym repozytorium i wersją. W razie niezgodności nie oferować pobrania. Obecny przepływ przedstawia link, nie stwierdzono samoczynnej instalacji.
- [x] **P6 · P2 · Kod — powtarzalność kompilacji.** [build-core](../scripts/build-core.sh#L10) ponownie używa istniejącego Opus po samym sprawdzeniu obecności pliku. [build-opus](../scripts/build-opus.sh#L6) weryfikuje sumę przy budowie. Zapisać wersję, architekturę i parametry w metadanych artefaktu. Zmiana wersji powinna wymusić odtworzenie cache bez kasowania innych produktów.
- [x] **P7 · P2 · Test — natywny DAVE.** [Skrypt samodzielnego pakietu](../scripts/build-dave-supported.sh#L5) wymaga konkretnego SDK i pobiera przypiętą rewizję. Wyjaśnić oddzielnie wymagania pakietu i klienta produkcyjnego. Sprawdzić czystą kompilację i próbę uruchomienia bez publikacji. Zachować weryfikację zależności oraz ochronę materiału MLS w logach.

<a id="q"></a>

### Q. Kontrola jakości i granice audytu

- [x] **Q1 · P1 · Kod — niespójne lokalne wiązania.** Pierwsza próba testów Swift zakończyła się błędem braku takeVoiceDiagnostics w PaneClient, mimo że [eksport Rust](../core/crates/pc-ffi/src/voice.rs#L997) istnieje. [CI](../scripts/ci-local.sh#L41) i [README](../README.md#L86) przewidują przebudowę przed testami. Umieścić ten krok także przed samodzielnymi filtrami. Nie edytować ręcznie wygenerowanego Swift. Rozważyć szybki komunikat o niezgodności, jeżeli problem powtarza się po zmianie gałęzi.
- [x] **Q2 · P1 · Test — scenariusz łączony.** Dwa okna A, szkic i transfer, rozmowa z PTT, oczekująca transformacja wtyczki, przejście do B i opóźnione odpowiedzi A. Wymagać zera nowych ramek i publikacji z A, braku treści A w B oraz zachowania już istniejących plików. Powtórzyć przy nieudanym starcie B i powrocie do A.
- [x] **Q3 · P2 · Pomiar — cykle zasobów.** W kontrolowanym procesie testowym wykonać 30 cykli otwarcia i zamknięcia drugiego okna, wejścia i wyjścia z rozmowy oraz przełączenia kont. Raportować liczbę żywych modeli, obserwatorów, źródeł mediów, zadań i uchwytów. Oddzielić rozgrzanie cache od stałego przyrostu.
- [x] **Q4 · P2 · Test — dalsza weryfikacja po przeglądzie R–Y.** Pogłębione testy dla natywnej kryptografii DAVE i granic FFI, kodeków i buforów natywnych, uprawnień moderacji, płatności, wyszukiwania, dostępności, wariantów sieci i pakietu podpisanego do dystrybucji. Dla każdego ustalić wejście, właściciela, anulowanie, limity, zestaw testów i realne zastosowanie w tej wersji. Brak przeglądu nie jest dowodem usterki.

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
- [x] **R2 · P1 · Test — zmiana epoki w aktywnej rozmowie.** Zasymulować przejście gotowa → oczekiwanie → nowa grupa, osobno dla mikrofonu, kamery i dźwięku Go Live. Mierzyć liczbę wyjściowych ramek na granicy sterownika. Podczas braku gotowości zero wysyłek, po wznowieniu brak próbki z poprzedniej epoki. Użyć istniejących lokalnych par DAVE z [testów wideo](../core/crates/pc-voice/src/camera.rs#L446).
- [x] **R3 · P1 · Kod — luka w zakresie CI.** [Workspace](../core/Cargo.toml#L4) wyklucza vendor/songbird. Testy pc-voice nie uruchamiają automatycznie [testu składania pakietów miksera](../core/vendor/songbird/src/driver/tasks/mixer/mod.rs#L1000). Dodać oddzielny krok dla zestawu zmian PaneCord z dokładnie produkcyjnymi funkcjami Cargo. Sprawdzić w raporcie obecność nazw testów i błąd przy zerowej liczbie przypadków.
- [x] **R4 · P2 · Kod — rezerwacja nadajnika w samodzielnym pakiecie.** [makeOpusMedia](../native/PaneCordDave/Sources/PaneCordDave/Session.swift#L280) zajmuje generację przed operacjami, które mogą się nie udać, a [VoiceSender](../native/PaneCordDave/Sources/PaneCordDave/VoicePipeline.swift#L10) tworzy jeszcze koder. Przetestować błąd inicjalizacji na każdym etapie. Przy niepewnym stanie wymagać nowej generacji i podać jasny błąd. Nie znosić ograniczenia jednego nadajnika ani nie używać ponownie wykorzystanego stanu kryptograficznego.
- [x] **R5 · P2 · Test — własność uchwytów.** W samodzielnym pakiecie sprawdzić [reset, commit i welcome](../native/PaneCordDave/Sources/PaneCordDave/Session.swift#L157) podczas aktywnego odbioru. Odbiornik starej generacji ma zwrócić notReady. Policzyć utworzenia i zwolnienia zasobów również po błędzie. W aplikacji powtórzyć test od strony Swift przez UniFFI po zmianie generacji rozmowy.

<a id="s"></a>

### S. Kodeki, obraz i dźwięk

- [x] **S1 · P1 · Kod — zmiana rozdzielczości bez zmiany kodeka.** [VideoDecoder](../app/Sources/PaneCordKit/Voice/VideoDecoder.swift#L302) zwraca istniejący opis formatu i sesję. [Zmiana kodeka](../app/Sources/PaneCordKit/Voice/VideoDecoder.swift#L283) je unieważnia, lecz nowe parametry tego samego kodeka mogą zostać pominięte. Test dwóch poprawnych klatek kluczowych H.264 o różnych rozmiarach, potem analogicznie HEVC. Odtworzyć sesję tylko po faktycznej zmianie parametrów. Sprawdzić rozmiar wynikowego bufora i powrót obrazu.
- [x] **S2 · P1 · Kod — zamrożony obraz wygląda na aktywny.** [applyVideoFrames](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1097) zapisuje czas przed udanym decode. Ciąg nieudanych prób może stale odświeżać [termin usunięcia kafelka](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1072). Oddzielić ostatni pakiet od ostatniej poprawnej klatki. Test poprawny obraz → ponad 2 s samych błędów → poprawna klatka. Oznaczyć przerwę lub usunąć stary obraz, potem wrócić bez ponownego wejścia.
- [x] **S3 · P1 · Test — limit dekoderów.** [Reguła kafelków](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1114) działa po udanej klatce. Sprawdzić liczbę instancji przed pierwszym sukcesem i przy rotacji uczestników. Uwzględnić istniejący limit 64 źródeł [w Rust](../core/crates/pc-voice/src/camera.rs#L136). Egzekwować budżet dekoderów niezależnie od liczby wyświetlanych kafelków. Po leave wszystkie zwolnione.
- [x] **S4 · P2 · Pomiar — dekodowanie na MainActor.** [Kamery i ekran](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L1045) dekodują synchronicznie w kontrolerze. Zmierzyć p95 opóźnienia obsługi mute i przewijania przy 1, 4 i 8 kamerach z równoległym ekranem. Przy przekroczeniu budżetu przenieść pracę do uporządkowanej kolejki per strumień. Nie gubić klatek referencyjnych przy scalaniu odświeżeń UI.
- [x] **S5 · P2 · Test — kontrakt próbek.** [Opus Swift](../native/PaneCordAudio/Sources/PaneCordAudio/Opus.swift#L28) ma odrębne testy. Sprawdzić też produkcyjne przejście tap → konwerter → [1920 próbek Int16](../core/crates/pc-ffi/src/voice.rs#L1000) → Songbird. Dla wejść 44,1 i 48 kHz, mono i stereo porównać liczbę ramek, wpływ utraty pakietu oraz wyzerowanie zaległości po zmianie urządzenia. Bez mikrofonu fizycznego.

<a id="t"></a>

### T. Moderacja i uprawnienia

- [x] **T1 · P1 · Kod — „Anuluj” zamyka arkusz, seria trwa.** [MemberListView](../app/Sources/PaneCordKit/Features/Members/MemberListView.swift#L317) uruchamia Task bez zachowania uchwytu, [przycisk](../app/Sources/PaneCordKit/Features/Members/MemberListView.swift#L375) zeruje tylko bulkAction. [Pętle modelu](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4735) nie sprawdzają anulowania między osobami. Zachować uchwyt i wprowadzić „Zatrzymaj pozostałe”. Test zatrzymuje pierwszą odpowiedź, anuluje serię i sprawdza brak następnych wywołań. Nie obiecywać cofnięcia wykonanych zmian.
- [x] **T2 · P1 · Kod — kontekst potwierdzenia.** Widok pobiera selectedMembers w chwili potwierdzenia, model określa serwer z bieżącego scope po uruchomieniu zadania. Zachować serwer, konto, rodzaj operacji i potwierdzony zestaw ID. Przy zmianie kontekstu przed rozpoczęciem przerwać wykonanie. Test zmiany serwera między potwierdzeniem a wejściem do modelu oraz spóźnionego wyniku po zmianie widoku.
- [x] **T3 · P1 · Test — błąd całej sesji a odmowa jednej osoby.** Dziś catch w [ban](../app/Sources/PaneCordKit/Stores/AppModel.swift#L4785) dopisuje błąd i kontynuuje serię. Zachować kontynuację po jednostkowej odmowie. Po utracie sesji lub anulowaniu zakończyć serię, oddzielić niewykonane od odrzuconych. Sprawdzić filtr ponowienia wyłącznie dla jawnie wybranych pozycji.
- [x] **T4 · P1 · Test — nieznana hierarchia.** [RoleHierarchy](../app/Sources/PaneCordKit/Stores/AppModel+NavigationAdmin.swift#L13) celowo przepuszcza nieznane standing, decyzję podejmuje serwer. To nie jest dowód obejścia uprawnień. Sprawdzić pełną ścieżkę przy braku pozycji ról, odświeżaniu i utracie uprawnienia. Dla operacji nieodwracalnych pokazać oczekiwanie i ponownie zweryfikować kontekst przed potwierdzeniem.
- [x] **T5 · P2 · Test — częściowy sukces.** Zasymulować zmianę listy członków po pierwszej odpowiedzi. Wynik przypisać do pierwotnego serwera. Nie zastępować zaznaczenia w innym oknie. Sprawdzić role, timeout, wyrzucenie i ban w jednej macierzy z [istniejącymi testami](../app/Tests/PaneCordKitTests/BulkModerationTests.swift#L240).

<a id="u"></a>

### U. Wyszukiwanie i nawigacja

- [x] **U1 · P1 · Kod — błąd kolejnej strony znika.** [loadMore](../app/Sources/PaneCordKit/Stores/MessageSearchModel.swift#L89) po błędzie sprawdza generację i kończy ładowanie bez komunikatu. Zachować wyniki, pokazać błąd pod listą oraz ponowienie z identycznym offsetem. Test sukces → błąd → sukces, bez duplikatów i przewinięcia do początku.
- [x] **U2 · P2 · Test — dwa zadania dla tej samej generacji.** [Panel](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L22) i [RootView](../app/Sources/PaneCordKit/Features/RootView.swift#L319) uruchamiają load w Task. Dwa wywołania begin przed startem obu zadań mogą odczytać najnowsze zapytanie. Przypisać wykonanie do numeru próby lub współdzielić jedno zadanie na generację. Test odwraca kolejność odpowiedzi.
- [x] **U3 · P2 · Kod — stare wyniki pod nowym zapytaniem.** [begin](../app/Sources/PaneCordKit/Stores/MessageSearchModel.swift#L46) zachowuje poprzednią listę w tym samym zakresie. [ResultList](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L125) podświetla już nowe terminy i pozostawia aktywne przyciski. Zachować termin przypisany do wyświetlonej strony albo jawnie oznaczyć poprzednie wyniki. Sprawdzić klawiaturę i czytnik ekranu podczas oczekiwania.
- [x] **U4 · P2 · Test — koniec dostępnej historii.** [Limit offsetu](../core/crates/pc-http/src/lib.rs#L1992) i hasMore kończą na 9975. Sprawdzić większy totalResults, strony zawierające tylko kontekst, duplikaty i pustą odpowiedź. Pokazać wskazówkę zawężenia filtrów, gdy serwer raportuje więcej wyników, niż można wyświetlić. Zachować przesuwanie według consumedCount.

<a id="v"></a>

### V. Dostępność i lokalizacja

- [x] **V1 · P2 · Kod — angielskie podpowiedzi.** [Wyszukiwarka](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L226), [forum](../app/Sources/PaneCordKit/Features/Forum/ForumView.swift#L46) i [edycja uprawnień](../app/Sources/PaneCordKit/Features/Sidebar/ChannelPermissionsView.swift#L152) mają angielskie literały dostępności. Podłączyć do istniejącego mechanizmu lokalizacji, sprawdzić polskie nazwy i odmianę liczby wzmianek w [Theme](../app/Sources/PaneCordKit/DesignSystem/Theme.swift#L541).
- [x] **V2 · P1 · Test — stan mikrofonu dostępny bez obrazu.** Sprawdzić etykietę, wartość i akcję kontrolek [panelu połączenia](../app/Sources/PaneCordKit/Voice/VoiceConnectionPanel.swift#L326) dla mute lokalnego, wyciszenia przez serwer, deafen i oczekującej synchronizacji A. Użytkownik czytnika musi wiedzieć, czy dźwięk jest aktualnie wysyłany. Nie polegać na kolorze przycisku.
- [x] **V3 · P2 · Test — klawiatura i lista AppKit.** Przejść od wyszukiwania przez wynik do wiadomości oraz menu akcji bez hover. Sprawdzić przywracanie fokusu po zamknięciu arkusza, edycji i doładowaniu historii. Testy kontrolera nie mogą generować mouse-down. [Próby AppKit i SwiftUI](../app/Tests/PaneCordKitTests/SearchNavigationGenerationTests.swift) obejmują też odrzucenie spóźnionego wyniku i powtórzeń skrótu.
- [x] **V4 · P2 · Test — ukryta treść.** Zachować ochronę spoilera w [snippet](../app/Sources/PaneCordKit/Features/Search/MessageSearchPanel.swift#L231). Porównać tekst wizualny i dostępności dla wiadomości, wyszukiwarki, banera i odpowiedzi, także przy obciętym spoilerze i załączniku. Ukryty fragment nie może znaleźć się w automatycznym odczycie.

<a id="w"></a>

### W. Sieć i konfiguracja proxy

- [x] **W1 · P1 · Kod — niespójny zapis hosta i hasła.** [ProxySettingsStore.save](../app/Sources/PaneCordKit/Services/ProxySettings.swift#L67) zapisuje adres i nazwę użytkownika w UserDefaults przed zmianą wspólnego wpisu Keychain. Po błędzie aktualizacji i restarcie nowa konfiguracja może zostać połączona z poprzednim hasłem. Nie potwierdzono transmisji takiego zestawu. Użyć osobnego identyfikatora konfiguracji, przygotować sekret przed przełączeniem aktywnego wpisu i posprzątać poprzedni po sukcesie. Test na testowym magazynie z odmową zapisu, usunięcia i przerwaniem operacji. Po restarcie tylko spójna konfiguracja albo jawny stan wymagający naprawy.
- [x] **W2 · P1 · Kod — brak dostępu do Keychain wygląda jak puste hasło.** [password](../app/Sources/PaneCordKit/Services/ProxySettings.swift#L103) zamienia błędy odczytu na pusty ciąg. Rozróżnić brak wpisu, odmowę i niedostępność. Nie nadpisywać istniejącego hasła po błędzie odczytu. Sprawdzić, że zapis ustawień z innej sekcji nie kasuje go przypadkiem.
- [x] **W3 · P1 · Test — zakres systemowego proxy.** [Transport Chromium](../core/crates/pc-transport/src/chromium.rs#L569) opisuje brak obsługi PAC, [tekst ustawień](../app/Sources/PaneCordKit/Resources/en.lproj/Localizable.strings#L2586) ogólnie obiecuje ustawienia systemowe. Zweryfikować konfigurację statyczną, PAC i brak łączności. W razie braku obsługi pokazać ograniczenie, szczególnie gdy użytkownik wymaga pośrednika. **Granica** · Ograniczenia PAC i systemowego SOCKS ustalono z implementacji. Próba sieciowa używała ręcznie wskazanych pośredników, bez zmiany systemowych preferencji.
- [x] **W4 · P1 · Test — macierz połączeń.** [Obecny test](../app/Tests/PaneCordKitTests/ProxyTests.swift#L109) używa URLSession i lokalnego listenera. Powtórzyć dla fabryki Chromium, WebView, odświeżenia multimediów, uploadu, SOCKS5 i IPv6. Potwierdzić brak cichej zmiany trasy po błędzie ręcznego proxy. [Voice UDP](../core/vendor/songbird/src/driver/connection/mod.rs#L189) i [voice WebSocket](../core/vendor/songbird/src/ws.rs#L45) traktować oddzielnie. UI już informuje, że rozmowy nie korzystają z ręcznego proxy. **Granica** · W docelowej konfiguracji Release nie ma logowania przez WebView. Test tego wariantu dotyczy jedynie formularza w Debug.
- [x] **W5 · P2 · Test — przełączenie trasy.** Przy [applyProxyChange](../app/Sources/PaneCordKit/Stores/AppSession.swift#L397) przetestować zalogowaną aplikację, aktywny formularz logowania, pobieranie oraz wznawianie z uśpienia. Po zatwierdzeniu ustawień nowe zadania muszą używać aktualnej konfiguracji. Sprawdzić, że anulowane zadanie nie przywraca poprzedniej sesji.

<a id="x"></a>

### X. Dystrybucja, podpis i zgodność artefaktów

- [x] **X1 · P1 · Kod i pakiet — brak informacji o transporcie.** [pc-ffi](../core/crates/pc-ffi/Cargo.toml) włącza Chromium, a [bundle-app](../scripts/bundle-app.sh#L69) kopiuje tylko informacje o głosie. W świeżym pakiecie potwierdzono brak [THIRD_PARTY_TRANSPORT_NOTICES.txt](../THIRD_PARTY_TRANSPORT_NOTICES.txt). Dołączyć go przed podpisaniem, sprawdzić zgodność obu dokumentów z zależnościami i zawartość gotowego pakietu. To ustalenie dotyczące plików, bez oceny prawnej.
- [x] **X2 · P1 · Kod — składanie pakietu w istniejącym katalogu.** [Skrypt](../scripts/bundle-app.sh#L41) tworzy strukturę na miejscu i zastępuje tylko aktualnie znalezione bundle. Usunięty wcześniej zasób może pozostać. Składać nowy pakiet obok docelowego, zweryfikować go przed podmianą i zachować działający poprzedni przy niepowodzeniu. Test dwóch kolejnych kompilacji z wycofanym zasobem i przerwanym podpisywaniem.
- [ ] **X3 · P1 · Test — osobne kryteria dla wydania.** Domyślny [podpis ad hoc](../scripts/bundle-app.sh#L89) wystarcza do lokalnej próby. Przed zewnętrzną dystrybucją sprawdzić oczekiwaną tożsamość, identyfikator zespołu, ustawienia hardened runtime, uprawnienia, wynik notaryzacji i uruchomienie na czystym Macu. Nie wysyłać pakietu w ramach tego audytu. **Wyłączone z zakresu prywatnego.**
- [x] **X4 · P2 · Kod — wersja pakietu.** [Info.plist](../scripts/bundle-app.sh#L62) zapisuje CFBundleShortVersionString bez osobnego CFBundleVersion. Przed dystrybucją ustalić rosnący numer kompilacji, przetestować dwa wydania z tą samą wersją marketingową oraz tag przedpremierowy. Zachować istniejące testy resolve-version.
- [x] **X5 · P2 · Test — pochodzenie artefaktu.** Odczytać rewizję, dirty, konfigurację i wersję z finalnego plist. Sprawdzić, czy raport awarii wskazuje ten sam build. W katalogu build podczas audytu znajdował się starszy release z rewizją c4f21dc2, a aktualne źródła miały 1fb47fff. Nie wiadomo, której wersji użyto w trakcie ograniczenia konta. **Granica** · Tożsamość bieżącego pliku i jego symboli sprawdzana przez UUID. Nie wywołujemy awarii na koncie.
- [x] **X6 · P2 · Test — uruchomienie poza drzewem budowy.** W lokalnej kopii sprawdzić dostęp do ikon, Twemoji, tłumaczeń, mikrofonu i kamery oraz obsługę schematów URL. Zweryfikować brak zależności dynamicznych od lokalnych katalogów kompilacji. Rozdzielić test struktury od próby uruchomienia z uprawnieniami macOS. **Wynik 694** · Kontrola kopii, próba przyznanych uprawnień i lokalny test urządzeń opisane na początku dokumentu.

<a id="y"></a>

### Y. Funkcje premium i płatności

Nie znalazłem własnej obsługi płatności, formularza karty ani realizacji zakupów w przejrzanym kodzie aplikacji i pc-http. Znaleziono odczyt statusu premium, metadanych kosmetyków i lokalny wybór jakości. Nie ma podstaw do oceny systemu rozliczeń Discorda.

- [x] **Y1 · P1 · Kod — wtyczka rozszerza listę jakości.** [Kontroler](../app/Sources/PaneCordKit/Voice/VoiceController.swift#L780) pobiera uprawnienia, lecz [polityka jakości](../app/Sources/PaneCordKit/Voice/ScreenShareQuality.swift#L105) zwraca wszystkie warianty, gdy [aktywny plugin](../app/Sources/PaneCordKit/Plugins/PluginHost.swift#L521) deklaruje odpowiednią funkcję. [FakeNitro](../app/Sources/PaneCordKit/Plugins/BuiltIn/FakeNitroPlugin.swift#L309) potrafi ją zadeklarować. Nie ma dowodu, że plugin działał podczas incydentu. Ograniczyć ofertę do potwierdzonych uprawnień niezależnie od ustawień dodatku. Test z włączonym i wyłączonym dodatkiem musi zwracać ten sam dozwolony zestaw.
- [x] **Y2 · P1 · Test — zmiana uprawnień w otwartym selektorze.** Pomiędzy [wyborem źródła](../app/Sources/PaneCordKit/Voice/ScreenShareSourcePicker.swift#L63) a startem zmienić konto, serwer, poziom boost lub dostępność danych. Zweryfikować kontekst i parametry ponownie przed rozpoczęciem transmisji. Przy odmowie wyświetlić dozwolony wariant i zaczekać na wybór. Nie ponawiać automatycznie odrzuconej konfiguracji.

### Historyczne wyniki przeglądu R–Y przed wdrożeniem poprawek

| Co sprawdzono | Wynik | Ograniczenie |
|---|---|---|
| cargo test --offline -p pc-voice w katalogu core | 191 + 5 + 1 = 197 zaliczonych | Bez osobnych testów vendora Songbird |
| Swift, istniejący build testowy aplikacji | 145 testów z 14 zestawów oraz 23 funkcje testowe z plików moderacji zbiorczej, proxy i nawigacji | Bez konta Discord, bez prób moderacji na serwerze |
| ./scripts/swiftw test --package-path native/PaneCordAudio | 8 zaliczonych | Osobny pakiet Opus i bufor wyrównujący opóźnienie |
| ./scripts/test-resolve-version.sh | Wszystkie przypadki zaliczone | Nie sprawdza końcowego pakietu |
| Świeży debug w katalogu tymczasowym | codesign --verify --strict i plutil -lint przeszły, podpis ad hoc, wersja 0.1.0, dirty, rewizja 1fb47fff | Kontrola zasobów potwierdziła X1. Nie uruchamiano UI ani nie publikowano aplikacji |
| Wcześniejszy lokalny release | Podpis ad hoc i poprawny plist, wersja 0.0.1, dirty, rewizja c4f21dc2 | Nie zastąpiono go pakietem debug |

W pierwotnym przeglądzie nie sprawdzono implementacji matematycznej kryptografii, działania VoiceOver na żywym interfejsie, fizycznych urządzeń, pełnej macierzy sieci, podpisu dystrybucyjnego ani notaryzacji. Samodzielny PaneCordDave przejrzano statycznie. W środowisku nie było zbudowanego archiwum libPaneCordDaveDependencies. [Skrypt budowy](../scripts/build-dave-supported.sh#L10) pobiera odrębne źródła i przebudowuje zależności poza ścieżką aplikacji. Nie uruchamiano pełnego lokalnego CI. Aktualne wyniki znajdują się na początku dokumentu.
