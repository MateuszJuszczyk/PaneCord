# Kolejne kroki (plan wykonawczy z 2026-11-13)

Stan uzgodniony z committed `main` na `6d9eeb7`. Ten plik opisuje pozostałą pracę i granice integracji; [status.md](status.md) opisuje funkcje, a [architecture.md](architecture.md) aktualne kontrakty. [Review z 2026-11-11](review-2026-11-11.md) zachowuje historyczne hipotezy P01–P24 i lokalizacje z wcześniejszego kodu; nie są one aktualnym wykazem błędów ani numerami linii. Obowiązują [CONTRIBUTING.md](../CONTRIBUTING.md), [DESIGN.md](../DESIGN.md) i [development.md](development.md).

## Najnowsza partia — odkrywanie gildii, dźwięk per użytkownik i egzekwowany push-to-talk (2026-11-18)

Odkrywanie gildii ma rdzeń, mostek i przeglądarkę. `pc-http` udostępnia `guild_discovery` (`GET /guilds/{guild}/discovery`, gdzie 404 daje brak wartości), `guild_discovery_categories`, `discovery_guilds` (kategoria, `offset`, limit 1–24) i `guild_discovery_valid`; zero ID to `Error::InvalidId`, a limit poza 1..=24 to `Error::InvalidChannelSettings`, oba przed transportem. `pc-ffi` eksponuje cztery wywołania jako `GuildDiscoveryView`, `DiscoveryCategoryView` i `DiscoveryGuildView`. `DiscordClientService` ma cztery metody, a `AppModel` cache'uje metadane, kategorię i strony per kategoria i zgłasza błędy przez `discoveryError`. Menu serwera ma **Discovery…**: arkusz pokazuje stan własnej gildii, kategorie po lewej i gildie wybranej kategorii po prawej, z **Load More** przy pełnej stronie (24 pozycje).

Dźwięk per użytkownik jest w rdzeniu. `pc_voice::runtime::VoiceRuntime` dzieli jeden tick miksowania na ramki per mówca, a `pc-ffi` eksponuje `receive_voice_pcm_per_user(generation)` zwracające `VoiceUserPcmFrame { generation, user_id, samples }`. SSRC jest przypisywany do użytkownika z gatewayowego `SPEAKING`, a ramka nieznanego SSRC jest odrzucana. Aplikacja czyta nadal wyłącznie miks przez `receive_voice_pcm`, więc suwaka głośności per użytkownik nie ma.

Push-to-talk jest egzekwowany, a urządzenie wraca do domyślnego. `PushToTalkGate` przepuszcza bufor przy aktywności głosowej zawsze, a przy push-to-talk tylko przy wciśniętym klawiszu; `PushToTalkKeyMonitor` instaluje monitor globalny i lokalny, a bez zaufania dostępności zgłasza, że klawisz działa tylko przy aktywnym oknie. `VoiceController` stosuje tryb przy starcie i przy zmianie, zamyka bramkę przy zakończeniu połączenia i obserwuje listę urządzeń, żeby podłączony ponownie endpoint został wybrany w trakcie rozmowy.

Preferencje konta mają kontrolki. `pc_account::UserSettings` trzyma motyw, język, kompaktowe wiadomości, media załączników w treści, embedy, autoodtwarzanie GIF-ów i animowane emoji; `AccountProjection.settings` rzutuje je jako `UserSettingsView`, a `AppModel.setUserSettings` wysyła `modify_user_settings` i odświeża projekcję. Sekcja **Preferences** panelu **My Account** ma picker motywu, pole języka, pięć przełączników i **Save Preferences**.

AutoModeration można tworzyć z aplikacji. `DiscordClientService` ma `createAutoModRule`, a arkusz **AutoMod…** otwiera **New Rule…** z formularzem `AutoModRuleForm` nad `AutoModRuleDraft`, którego `validationFailure` powtarza limity rdzenia w tej samej kolejności, więc odrzucany szkic nie trafia do usługi.

Odpowiedź interakcji jest renderowana. `InteractionResponse.parse` klasyfikuje treść callbacku po typie, a `AppModel.applyInteractionResponse` zamienia efemeryczną wiadomość na `InteractionNotice` z linią „Only you can see this”, a modal na komunikat, że ten build nie pokazuje formularza; `ChatView` rysuje powiadomienie nad kompozytorem tylko w kanale, w którym komenda poszła.

Wszystko ma testy offline; wyglądu arkuszy, panelu i powiadomienia nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: suwak głośności per użytkownik nad `receive_voice_pcm_per_user`, podział na role mówcy i słuchacza na Stage oraz prośba o głos, lista obserwowanych kanałów w UI (dziś `followedChannels` jest tylko cache'em w `AppModel`), mały obraz aktywności, picker GIF-ów, rozmowy DM, video i screenshare, multi-account, lokalizacja, dostępność, prośby o wiadomość, dystrybucja i podpis, weryfikacja wizualna oraz sprawdzenie na żywym koncie.

## Najnowsza partia — kanały ogłoszeniowe, tworzenie reguł AutoModeration i dopełnianie okna (2026-11-18)

Kanały ogłoszeniowe mają rdzeń, mostek i UI. `pc-model` niesie `FollowedChannel { channel_id, webhook_id }`, a `pc-http` udostępnia `crosspost_message` (`POST /channels/{channel}/messages/{message}/crosspost`, bez treści) i `follow_announcement_channel` (`POST /channels/{channel}/followers` z `webhook_channel_id`). Zero ID jest odrzucane jako `InvalidId`, a obserwowanie kanału w nim samym jako `InvalidChannelSettings`, oba przed transportem. `pc-ffi` eksponuje oba wywołania: pierwsze zwraca `MessageView`, drugie `FollowedChannelView`. Aplikacja ma `FollowedChannel`, flagę `MessageFlags.crossposted` z `Message.isCrossposted`, obie metody usługi z domyślnymi implementacjami rzucającymi, mapowanie rdzenia i mock. Menu kontekstowe wiadomości pokazuje **Publish** tylko w kanale ogłoszeniowym przy `MANAGE_MESSAGES`, a pozycja jest wyłączona, gdy wiadomość ma już flagę `CROSSPOSTED`. Menu kontekstowe nagłówka kanału ogłoszeniowego ma **Follow…**, które otwiera arkusz `FollowAnnouncementView` z kanałami tekstowymi gildii w kolejności sidebara, bez kanału źródłowego. `AppModel` dokłada potwierdzony wiersz do osi czasu, zapisuje obserwację w `followedChannels` i zgłasza oba błędy przez `announcementError`, który czyści najbliższy sukces.

Tworzenie reguł AutoModeration jest w rdzeniu i mostku. `pc-http::create_automod_rule` wysyła `POST /guilds/{guild}/auto-moderation/rules`. Walidacja przed transportem obejmuje gildię, kanał alertu i listy wyjątków, nazwę, `event_type` 1..=2, `trigger_type` 1..=6, wymóg słowa kluczowego albo wzorca dla reguły słów kluczowych, limit wzmianek 1..=100 dla reguły spamu wzmiankami, długości słowa kluczowego (60 znaków), wzorca (260) i wpisu listy dozwolonych (60), timeout 60–2 419 200 sekund oraz wymóg co najmniej jednej akcji. Klucze metadanych wyzwalacza są wysyłane tylko wtedy, gdy są podane, a akcje powstają z flag blokady, alertu i timeoutu. `pc-ffi` eksponuje to samo wywołanie i rzutuje odpowiedź istniejącym projektorem `AutoModRuleView`. `DiscordClientService` nie ma tej metody, więc arkusz **AutoMod…** pozostaje tylko do odczytu i nie da się z niego dodać reguły.

Okno wiadomości dopełnia się po skoku w obie strony. `pc-http` udostępnia `messages_after` (kursor `after`, od najstarszej, limit 1–100) i `messages_around`, które teraz waliduje ID i limit zamiast go przycinać; `pc-ffi` eksponuje `channel_messages_after` i `channel_messages_around` przez istniejący snapshot. `DiscordClientService` ma `messages(channel:after:limit:)` i `messages(channel:around:limit:)` z domyślnymi implementacjami rzucającymi. `ChannelTimeline.open(target:)` zachowuje wczytane okno, gdy cel już w nim jest, i doładowuje stronę, po której cel leży: `loadNewer`, gdy cel zamyka okno, `loadOlder`, gdy je otwiera. Cel poza oknem najpierw ładuje stronę `around`, która dostarcza obie strony w jednym żądaniu. `mergeWindow` używa istniejącej ścieżki scalania, więc strona poza kolejnością dopisuje się na początku albo na końcu według ID, duplikaty są odrzucane, a widoczny wiersz zachowuje kotwicę przez pasujący `TimelineChange`. Kontekst pozostaje tylko do odczytu, bo wysyłanie jest nadal bramkowane przez `contextTarget == nil`.

Wszystko ma testy offline; wyglądu menu, arkusza obserwacji i arkusza AutoModeration nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: lista obserwowanych kanałów w UI (dziś `followedChannels` jest tylko cache'em w `AppModel`), weryfikacja wizualna oraz sprawdzenie na żywym koncie.

## Najnowsza partia — komendy w kompozytorze, Rich Presence i stan mówienia (2026-11-18)

Komendy aplikacji mają punkt wejścia w kompozytorze. `SlashCommandAutocomplete` rozpoznaje token tylko wtedy, gdy ukośnik otwiera bufor kompozytora, a kursor zostaje w pierwszym słowie, więc ukośnik w środku wiadomości nigdy nie otwiera listy. Lista zawiera wyłącznie komendy chat-input, dopasowania prefiksu idą przed podciągiem, limit to osiem pozycji, a podświetlenie przeżywa zawężenie zapytania. `SlashCommandChoice.of` wybiera formularz, gdy komenda ma wymagane opcje, a w przeciwnym razie natychmiastowe wysłanie. `ChatView` wstawia `/nazwa ` i albo otwiera arkusz `SlashCommandFormView` z jednym polem na opcję (lista wyboru to picker, boolean to przełącznik, reszta to pole tekstowe, a Send jest zablokowany, dopóki każde pole nie ma wartości), albo wysyła komendę od razu i czyści kompozytor po sukcesie. `AppModel` cache'uje listę per gildia w `applicationCommandsByGuild` i zgłasza błędy przez `commandError`, który czyści najbliższy sukces. `CoreDiscordClient` scala komendy gildii i globalne po ID i sortuje po nazwie, ale `applicationIDs` zwraca pustą listę, bo projekcja konta nie niesie ID aplikacji — prawdziwy klient nie ma więc dziś czego listować, a mock seeduje dwie komendy chat-input. Treść odpowiedzi interakcji wraca jako ciąg JSON i nie jest renderowana.

Rich Presence ma pełny ładunek w projekcji. `pc_account::Activity` niesie `url`, `emoji`, `assets`, `timestamps`, `party` i `buttons`; parsowanie jest tolerancyjne — podobiekt, który nie jest obiektem, zostawia pole nieobecne, przycisk bez etykiety albo URL jest pomijany, a znaczniki czasu przyjmują także napis z liczbą. `pc-ffi` rzutuje je na `ActivityEmojiView`, `ActivityAssetsView`, `ActivityTimestampsView`, `ActivityPartyView` i `ActivityButtonView` i dokłada `AccountUser.activityViews`; lista `activities` z jednolinijkowymi podsumowaniami zostaje i obie powstają z tego samego filtra, więc są wyrównane indeksem. Aplikacja mapuje to na `RichActivity` i pomija rodzaj 4, żeby własny status zachował zwykłą linię. Karta profilu rysuje blok na aktywność: duży obraz (albo emoji, albo placeholder), nazwę, `details`, `state`, linię składu drużyny, tykający czas (odliczanie co sekundę, „pozostało” albo „Ended” przy znaczniku końca) i przyciski przez istniejącą politykę URL; mały obraz i jego tekst są przenoszone, ale nie rysowane. Wiersz członka pokazuje nazwę aktywności jako przyciętą drugą linię. Mock seeduje jedną pełną i jedną minimalną aktywność.

Stan mówienia jest projekcją. `pc_account::VoiceState` ma `speaking` i `speaking_soundboard`, wypełniane z gatewayowego `SPEAKING` (bit 0 mikrofon, bit 1 soundboard); zerowy ładunek czyści oba, zdarzenie nie niesie kanału, więc odświeża tylko istniejący wpis, przejście do innego kanału czyści oba znaczniki, a wyjście z głosu usuwa wpis razem z nimi. `VoiceStateView` niesie oba pola. Aplikacja je czyta: `VoiceParticipant` ma `speaking` i `speakingSoundboard`, panel obrysowuje nazwę mówiącego kolorem akcentu i oznacza dźwięk soundboardu osobną ikoną, a `VoiceController` odświeża listę co sekundę w trakcie połączenia i anuluje ten timer w `stop()`.

Wszystko ma testy offline; wyglądu listy komend, arkusza formularza, bloków aktywności i wskaźnika nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: mały obraz aktywności, weryfikacja wizualna oraz sprawdzenie na żywym koncie.

## Najnowsza partia — soundboard i komendy aplikacji (2026-11-18)

Soundboard ma rdzeń, mostek i UI. `pc-model` niesie `SoundboardSound` z opcjonalnym `guild_id`, `volume`, `emoji_id`, `emoji_name`, `available` i `user_id`; `pc-http` udostępnia `default_soundboard_sounds`, `guild_soundboard_sounds`, `create_guild_soundboard_sound`, `modify_guild_soundboard_sound`, `delete_guild_soundboard_sound` i `send_soundboard_sound` na `/soundboard-default-sounds`, `/guilds/{guild}/soundboard-sounds` i `/channels/{channel}/send-soundboard-sound`, a `pc-ffi` eksponuje wszystkie sześć jako `SoundboardSoundView`. Walidacja przed transportem obejmuje zero ID, nazwę pustą, dłuższą niż 32 znaki albo ze znakami kontrolnymi, ładunek `data:audio/<typ>;base64,` (własny wariant `Error::InvalidAudio`, a nie `InvalidImage`), głośność poza 0.0..=1.0, nazwę emoji ponad 64 znaki oraz wywołanie zmiany bez żadnego pola.

Aplikacja ma `SoundboardSound` z limitami i walidacją nazwy, sześć metod usługi z domyślnymi implementacjami rzucającymi, mapowanie rdzenia i mock, który seeduje dźwięki domyślne i gildii, warstwuje mutacje i zapisuje ostatnie odtworzenie. `AppModel` cache'uje dźwięki domyślne i per gildia, dokłada utworzenie, zmianę i usunięcie do cache'u i zgłasza błędy przez `soundboardError`, który czyści najbliższy sukces. Panel połączonego głosu ma siatkę `SoundboardPicker` z dźwiękami domyślnymi i gildii, wyłącza niedostępny dźwięk i pokazuje błąd odtworzenia w linii. Menu serwera ma **Soundboard…**: arkusz listuje dźwięki gildii z głośnością i emoji, edytuje nazwę, głośność i emoji w miejscu, usuwa za potwierdzeniem i wgrywa MP3 albo OGG do 512 KB jako base64 data URI; plik jest sprawdzany pod kątem typu i rozmiaru przed odczytem, więc odrzucony plik nie trafia do usługi. Odtworzenie jest wyłącznie żądaniem do rdzenia — aplikacja nie odtwarza dźwięku lokalnie.

Komendy aplikacji są w rdzeniu i mostku. `pc-model` niesie `ApplicationCommand`, `CommandOption` i `CommandChoice`, przy czym `kind` idzie po polu przewodowym `type`, a każde opcjonalne i kolekcjonowane pole ma wartość domyślną, więc minimalny ładunek się parsuje. `pc-http` udostępnia `global_application_commands`, `guild_application_commands` i `invoke_application_command` na `POST /interactions`; wywołanie buduje treść interakcji typu 2 i pomija `guild_id` przy wywołaniu w DM. Zero ID jest odrzucane jako `InvalidId`, a wartość opcji, która nie jest tablicą, jako `InvalidChannelSettings`, oba przed transportem. `pc-ffi` rzutuje trzy rekordy na `ApplicationCommandView`, `CommandOptionView` i `CommandChoiceView`, sprowadzając wartość wyboru do tekstu; `invoke_application_command` przyjmuje opcje jako ciąg JSON, bo uniffi nie ma typu JSON, i zwraca treść odpowiedzi jako zwarty JSON, a nieparsowalny ciąg daje `CoreError::InvalidState`.

Wszystko ma testy offline; wyglądu siatki i arkusza nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: wyrównanie dolnego limitu nazwy dźwięku (aplikacja wymaga 2 znaków, rdzeń odrzuca tylko nazwę pustą), weryfikacja wizualna siatki i arkusza oraz sprawdzenie na żywym koncie.

## Najnowsza partia — dziennik audytu, ekran powitalny, emoji unicode i Stage (2026-11-18)

Dziennik audytu pokazuje różnice pól. `AuditLogEntry` w `pc-http` niesie `changes` i `options`, których wcześniej nie było w projekcji; `AuditLogChange` trzyma `key` oraz opcjonalne `old_value` i `new_value`, bo utworzenie pola nie ma starej wartości, a usunięcie nowej. Wpis bez `key` odrzuca własny deserializator, więc jeden zepsuty element nie przewraca całej strony. `pc-ffi` rzutuje oba pola na `AuditLogChangeView` i tekstowe `options` przez jeden helper: napis traci cudzysłowy, liczba i boolean zachowują postać literalną, tablica i obiekt zachowują zwarty JSON, a `null` daje brak wartości. Przeglądarka rysuje pod wpisem każdą zmianę jako `klucz: stara → nowa`, ze starą wartością przekreśloną i nową podświetloną, oraz osobną linię `options`; znane klucze mają czytelne etykiety, a nieznane zachowują surową nazwę.

Ekran powitalny gildii ma rdzeń, mostek i arkusz. `pc-model` niesie `WelcomeScreen` i `WelcomeChannel`, `pc-http` udostępnia `guild_welcome_screen` i `modify_guild_welcome_screen` na `/guilds/{guild}/welcome-screen`, a `pc-ffi` eksponuje oba jako `WelcomeScreenView` i `WelcomeChannelView`. Walidacja przed transportem obejmuje zero ID, opis do 140 znaków (z `\n`, bez pozostałych znaków kontrolnych), opis kanału do 42 znaków bez znaków kontrolnych, najwyżej pięć kanałów i brak powtórzonego kanału. Menu serwera ma **Welcome Screen…**: arkusz z polem opisu, do pięciu wierszy kanałów, przełącznikiem włączenia i walidacją po stronie klienta w tej samej kolejności co rdzeń, więc odrzucany ekran nie trafia do sieci. `AppModel` cache'uje ekran per gildia i zgłasza błędy przez `welcomeScreenError`, który czyści najbliższy sukces.

Picker emoji w kompozytorze jest przeglądarką. Katalog unicode ma osiem kategorii z paskiem kategorii i polem wyszukiwania; emoji serwera pozostają osobną, pierwszą kategorią, a wyszukiwanie obejmuje jednocześnie je i katalog unicode. Zapytanie dopasowuje podciąg kodu skrótu i podciąg słowa kluczowego bez rozróżniania wielkości liter, a puste zapytanie zwraca cały katalog. Wybór wstawia znak w miejscu kursora przez tę samą ścieżkę co token emoji serwera, więc wiadomość nie wymaga renderowania po stronie klienta. Katalog jest kuratorowany, a nie pełnym zestawem Discorda.

Stage ma cykl życia instancji w rdzeniu i mostku. `pc-model` niesie `StageInstance`, `pc-http` udostępnia odczyt, utworzenie, zmianę i zakończenie na `/stage-instances`, a `pc-ffi` eksponuje wszystkie cztery jako `StageInstanceView`. Odczyt kanału bez żywej instancji zwraca brak wartości zamiast błędu, bo to normalny stan kanału Stage. Walidacja przed transportem obejmuje zero ID, temat 1–120 znaków bez znaków kontrolnych, poziom prywatności 1 albo 2 oraz puste wywołanie zmiany. `DiscordClientService` ma wszystkie cztery metody, a `StagePanel` wisi nad czatem, gdy wybrany kanał jest kanałem Stage: pokazuje żywy temat i poziom prywatności albo formularz startu, pozwala edytować temat i zakończyć Stage za potwierdzeniem, a błędy pokazuje z `stageError`.

Wszystko ma testy offline; wyglądu arkuszy i pickera nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: role mówcy i słuchacza na Stage oraz prośba o głos (dziś dołączenie do kanału Stage otwiera tę samą rozmowę głosową co kanał guild voice, bez podziału ról), flaga `enabled` ekranu powitalnego w projekcji rdzenia (dziś aplikacja wyprowadza ją z treści, więc ekran wyłączony z zachowanym opisem odczyta się po zapisie jako włączony), weryfikacja wizualna oraz sprawdzenie na żywym koncie.

## Najnowsza partia — AutoModeration, zaplanowane wydarzenia i przypięcia (2026-11-18)

AutoModeration ma rdzeń, mostek i arkusz. `pc-model` niesie `AutoModRule` z metadanymi wyzwalacza i listą akcji, `pc-http` udostępnia `automod_rules`, `modify_automod_rule` (włącz/wyłącz i zmiana nazwy) oraz `delete_automod_rule` na `/guilds/{guild}/auto-moderation/rules`, a `pc-ffi` eksponuje je z rekordami widoków. Zero ID, nazwa pusta, dłuższa niż 100 znaków albo ze znakami kontrolnymi oraz wywołanie bez żadnego pola są odrzucane przed transportem. Menu serwera ma **AutoMod…**: arkusz tylko do odczytu z jednym wierszem na regułę, odznaką wyzwalacza, linią podsumowania, przełącznikiem włączenia oraz zmianą nazwy i usunięciem za potwierdzeniem. `AppModel` cache'uje reguły per gildia i zgłasza błędy przez `autoModError`, który czyści najbliższy sukces. Trasa tworzenia jest w rdzeniu i mostku (patrz partia wyżej), ale `DiscordClientService` nie ma tej metody, więc arkusz pozostaje tylko do odczytu.

Zaplanowane wydarzenia gildii są w rdzeniu i mostku. `pc-model` niesie `ScheduledEvent` i `ScheduledEventMetadata`, `pc-http` udostępnia listę, tworzenie, zmianę, usunięcie i listę zainteresowanych na `/guilds/{guild}/scheduled-events`, a `pc-ffi` eksponuje wszystkie pięć wywołań jako `ScheduledEventView`. Walidacja przed transportem obejmuje ID, długość nazwy i opisu oraz znaki kontrolne, typ encji 1..=3, status 1..=4, kształt ISO-8601 czasu rozpoczęcia, koniec nie wcześniejszy niż początek, kanał wymagany dla Stage i głosu oraz zabroniony dla wydarzeń zewnętrznych, a także puste wywołanie zmiany. `DiscordClientService` ma wszystkie pięć metod, a menu serwera otwiera **Events…**: arkusz listuje wydarzenia ze statusem, czasem rozpoczęcia, miejscem i liczbą zainteresowanych, tworzy i edytuje je w edytorze inline i usuwa za potwierdzeniem. `AppModel` cache'uje wydarzenia per gildia i zgłasza błędy przez `scheduledEventError`.

Przypięcia mają UI. Menu kontekstowe wiadomości oferuje Pin/Unpin, gdy bieżący użytkownik ma `MANAGE_MESSAGES` w kanale, a etykieta idzie za stanem z cache; arkusz przypiętych wiadomości odpina wiersz na miejscu i usuwa go dopiero po potwierdzeniu przez usługę. `AppModel` trzyma `pinnedMessageIDs` per kanał i `pinError`, który czyści najbliższy sukces.

Wszystko ma testy offline; wyglądu arkuszy nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane. Nie wykonano żadnych operacji na żywym koncie.

Do wykonania: weryfikacja wizualna arkuszy oraz sprawdzenie na żywym koncie.

## Najnowsza partia — ustawienia konta, urządzenia audio i Markdown (2026-11-17)

Edycja profilu i preferencji konta jest w rdzeniu i mostku: `modify_current_user` wysyła `PATCH /users/@me` z nazwą użytkownika, nazwą wyświetlaną, avatarem jako data URI albo jawnym usunięciem avatara, a `modify_user_settings` wysyła `PATCH /users/@me/settings` ze statusem, własnym statusem, motywem, językiem, kompaktowymi wiadomościami, mediami załączników w treści, embedami, autoodtwarzaniem GIF-ów i animowanymi emoji. Oba wywołania walidują pola przed transportem (nazwa użytkownika 2–32 znaki `a-z`, cyfry, `.` i `_`; nazwa wyświetlana 1–32 znaki; avatar `data:image/…;base64,`; własny status do 128 znaków; motyw `dark`/`light`; język do 35 znaków; puste wywołanie jest odrzucane), składają wynik do projekcji konta i emitują `AccountInvalidated`. Nieudane trafienie w projekcję nie przerywa zapisu.

`pc-account` składa `USER_SETTINGS_UPDATE` według jednego zestawu reguł: brakujący klucz zostawia zapisaną wartość, `custom_status: null` czyści status, a wartość o złym kształcie jest ignorowana zamiast czyścić. Emoji własnego statusu jest przenoszone w polu `name` aktywności rodzaju 4, bo ten rodzaj nigdy nie używa `name` do niczego innego.

Panel **My Account** w Ustawieniach zmienia i usuwa avatar (PNG, JPEG albo GIF do 8 MB jako data URI), edytuje nazwę użytkownika i wyświetlaną z walidacją po stronie klienta, wybiera status oraz tekst i emoji własnego statusu i pokazuje linię błędu z `accountSettingsError`. Motyw, język, kompaktowe wiadomości, embedy, autoodtwarzanie GIF-ów i animowane emoji są przyjmowane przez rdzeń i mostek, ale nie mają kontrolki.

Panel **Voice & Video** wybiera wejście i wyjście po UID urządzenia CoreAudio, ustawia głośność wejścia i wyjścia, tryb wejścia (aktywność głosowa albo push-to-talk) i opis klawisza push-to-talk. Wybór jest zapisywany w `UserDefaults` pod `PaneCord.voiceDevices` i stosowany do węzłów `AVAudioEngine` przy starcie oraz przy zmianie w trakcie połączenia; nieudane przełączenie zachowuje poprzednie urządzenie i zgłasza błąd istniejącą ścieżką błędów głosu. Push-to-talk jest tylko zapisany i nie bramkuje przechwytywania.

`StickerView` niesie `description` i `tags`, więc arkusz **Stickers…** pokazuje je i zapisuje na ścieżce rdzenia; naklejki w wiadomościach (`StickerItem`) nadal zgłaszają pusty opis i tagi, bo typ przewodowy ich nie ma. `pin_message` i `unpin_message` są w FFI obok `set_message_pin`, którego nadal używa klient Swift.

Renderer wiadomości obsługuje span kodu w linii i backslash przed interpunkcją ASCII: run n backticków domyka run tej samej długości, treść jest monospace i wyłącza pozostałe reguły inline, niezamknięty span zostaje dosłowny, a backslash przed znakiem interpunkcyjnym renderuje ten znak i znika. Obie reguły nie działają w spanie kodu ani w bloku ogrodzonym.

Wszystko ma testy offline; wyglądu nowych paneli nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane.

Do wykonania: dźwięk per użytkownik w aplikacji, rozmowy DM, Stage, video i screenshare, weryfikacja wizualna paneli oraz sprawdzenie na żywym koncie.

## Najnowsza partia — uczestnicy głosu, przypisywanie ról i naklejki (2026-11-17)

Głos ma projekcję uczestników: `pc-account` trzyma `VoiceState` i mapę `voice_states` kluczowaną po ID użytkownika, wypełnianą z READY i z `VOICE_STATE_UPDATE`; payload z `channel_id: null` usuwa wpis. `pc-ffi` udostępnia `VoiceStateView` i `voice_states(guild, channel)`, a `MemberView` niesie `mute` i `deaf`. `DiscordClientService` ma `VoiceParticipant` i `voiceParticipants(guild:channel:)`, `VoiceController` odświeża listę przy dołączeniu, przy wyjściu i na żądanie — nieudane odświeżenie zachowuje poprzednią listę i nie ustawia błędu połączenia — a `VoiceConnectionPanel` rysuje wiersz na uczestnika z ikonami wyciszenia i ogłuszenia serwera, własnego oraz wyciszenia przez serwer.

Menu członka ma podmenu **Roles** z rolami do przypisania jako przełącznikami; `AppModel.assignableRoles(guild:)` pomija `@everyone` i role zarządzane, a `AppModel.setMemberRoles` wysyła cały zbiór ról, bo usługa go zastępuje. Podmenu jest wyłączone dla siebie, a komunikat w wierszu nazywa dodaną lub usuniętą rolę.

Naklejki gildii mają rdzeń, mostek i UI: `create_guild_sticker`, `modify_guild_sticker` i `delete_guild_sticker` w `pc-http`/`pc-ffi` oraz arkusz **Stickers…** w menu serwera, który wgrywa PNG, APNG albo GIF do 512 KB jako base64 data URI i pozwala edytować nazwę, opis i tagi. Plik jest sprawdzany pod kątem typu i rozmiaru przed odczytem, więc odrzucony plik nie trafia do usługi.

Stan wyciszenia i ogłuszenia serwera jest widoczny: `Member` niesie `isServerMuted` i `isServerDeafened`, wiersz członka pokazuje ikonę dla każdego z nich, a podmenu **Voice** wyłącza akcję, która już obowiązuje. Wywołanie tylko z ogłuszeniem nie czyści już istniejącego wyciszenia w mocku, co odpowiada rdzeniowi wysyłającemu wyłącznie przekazane flagi.

`@everyone` można przefarbować w arkuszu ról; zmiana nazwy, hoist, mention, usuwanie i kolejność pozostają dla niego wyłączone.

Wszystko ma testy offline; wyglądu nowych widoków nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane.

Do wykonania: dźwięk per użytkownik w aplikacji, rozmowy DM, Stage, video i screenshare, weryfikacja wizualna arkuszy oraz sprawdzenie na żywym koncie.

## Najnowsza partia — moderacja głosu, role, emoji i separator (2026-11-17)

Moderacja głosu ma UI: menu członka ma podmenu **Voice** z Server Mute, Server Deafen, Remove Server Mute i Remove Server Deafen; Server Mute i Server Deafen wymagają natywnego potwierdzenia, a całe podmenu jest wyłączone dla bieżącego użytkownika. `set_member_voice_state(guild, user, mute, deaf)` wysyła `PATCH /guilds/{guild}/members/{user}` z podanymi flagami i odrzuca wywołanie bez żadnej z nich jako `Error::InvalidChannelSettings`; `CoreDiscordClient`, `MockDiscordClient` i `AppModel.setMemberVoiceState` są podłączone, a po wywołaniu odświeżana jest lista członków. `MemberView` i `Member` niosą teraz mute/deaf, więc menu pokazuje aktualny stan i wyłącza akcję, która już obowiązuje.

Okna wyciszenia są w UI: `update_channel_notifications` przyjmuje `mute_config` (`selected_time_window` i ISO 8601 `end_time`), `suppress_everyone` i `suppress_roles`, projekcja konta odczytuje wszystkie trzy pola, a `ChannelNotificationsView` oferuje 15 minut, 1 godzinę, 8 godzin, 24 godziny i wyciszenie do ręcznego wyłączenia oraz przełączniki `@everyone` i wzmianek ról, wyłączone przy niewyciszonym kanale. Stan widoku przeniesiono do `@Observable ChannelNotificationsModel`.

Role gildii mają rdzeń, mostek i UI: `create_guild_role`, `modify_guild_role`, `delete_guild_role` i `modify_guild_role_positions` w `pc-http`/`pc-ffi` oraz arkusz **Roles…** w menu serwera, uporządkowany od najwyższej pozycji z `@everyone` na końcu, z paletą kolorów, przełącznikami hoist i mentionable, usuwaniem za potwierdzeniem i przesuwaniem o jedną pozycję. Role zarządzane są tylko do odczytu, a `@everyone` można przefarbować. Lista początkowa pochodzi z projekcji READY, która nie niesie flag hoist/mentionable/managed, więc odznaki i blokada ról zarządzanych pojawiają się dopiero po odpowiedzi mutacji.

Emoji gildii mają rdzeń, mostek i UI: `create_guild_emoji`, `modify_guild_emoji` i `delete_guild_emoji` w `pc-http`/`pc-ffi` oraz arkusz **Emoji…** w menu serwera, który listuje emoji gildii, wgrywa PNG, JPEG albo GIF do 256 KB jako base64 data URI, zmienia nazwę i usuwa za potwierdzeniem. Plik jest sprawdzany pod kątem typu i rozmiaru przed odczytem, więc odrzucony plik nie trafia do usługi. Arkusz woła `model.service` bezpośrednio, bez cache'u w `AppModel`, i trzyma własny stan błędu.

Separator nieprzeczytanych jest zasilany danymi: `AppModel.lastReadID(for:)` zwraca potwierdzony znacznik znanego kanału, a `ChatView` przekazuje go razem z flagą nieprzeczytanych. `MessageListPlan.unreadDividerIndex(items:lastRead:hasUnread:)` wyznacza pierwszy nieprzeczytany wiersz, a separator jest rysowany wewnątrz tego wiersza, więc tożsamość wierszy, wysokości i kotwica przewijania pozostają bez zmian.

Wszystko ma testy offline; wyglądu nowych widoków nie sprawdzono wizualnie, a zrzuty ekranu są w tym środowisku zablokowane.

Do wykonania: weryfikacja wizualna arkuszy oraz sprawdzenie na żywym koncie.

## Najnowsza partia — 2026-11-17

Podstawowe akcje konta są podłączone: wpisywanie, pin/unpin, forward, pełny profil, grupowe DM (utwórz/zmień/dodaj/usuń/opuść), zaproszenia i opuszczanie serwera, wyszukiwanie członków, zmiana nicku/kick/ban/timeout, lista banów z odbanowaniem, dziennik audytu serwera, slowmode kanału z odliczaniem w kompozytorze, usuwanie cudzych wiadomości przy `MANAGE_MESSAGES` oraz edycja/tworzenie/usuwanie kanałów. Presence/status (op 3), znane liczniki wzmianek, trwałe szkice i powiadomienia macOS są podłączone; typing ma globalny backoff, a `join_invite` parsuje rzeczywistą odpowiedź zaproszenia i zgłasza CAPTCHA. Pełna synchronizacja członków gildii przez op 8 i chunki jest podłączona do inspektora z limitem 10 000 członków. Bounded SQLite cache przywraca konto, nawigację i ostatnie wiadomości przed READY. Parser markdown w Rust istnieje i zasila podglądy powiadomień. Picker emoji i naklejek serwera wstawia tokeny w miejscu kursora i wysyła naklejki przez `sticker_ids`. Autouzupełnianie `@`/`#`/`:` podpowiada członków, role, kanały i emoji serwera, a Return/Tab zatwierdza podpowiedź tylko przy widocznej liście. Inbox wzmianek w pasku narzędzi zbiera najnowsze wzmianki, oznacza kanał jako przeczytany przy otwarciu i uzupełnia historię jako przeczytaną. Wszystko ma testy offline; brak weryfikacji na koncie. [Kontrakt](basic-actions.md), [cache](offline-cache.md), [emoji i naklejki](emoji-stickers.md), [autouzupełnianie](composer-autocomplete.md), [inbox](mention-inbox.md). Kolejne podstawowe luki: picker GIF-ów, video/Stage/DM calls, multi-account i premium.

## Najnowsza partia — 2026-11-14

Ankiety mają read-only pion model/cache/FFI/Swift. Mutacje i eventy głosowania pozostają otwarte. Wątki mają nowe operacje HTTP, ale wymagają FFI, rekoncyliacji i UI. Voice ma test usuwania MLS, realne discovery UDP i samodzielny bounded transport AEAD z historią kluczy; następna granica to integracja z Control, DAVE/Opus i lifecycle sesji, potem urządzenia i UI. Testy offline nie potwierdzają działania na koncie. Szczegóły: [ankiety](polls.md), [wątki](thread-actions.md), [voice](voice-integration-progress.md). Poniższe historyczne punkty B0–B10 nie zastępują tego zakresu.

## Aktualizacje po bazie planu

Zintegrowano już archiwa wątków, listę Friends i jawne pojedyncze akcje relacji/otwierania DM, opcjonalne akcenty Glass/Opaque oraz konserwatywne automatyczne ack. Dalsze priorytety: rzeczywista negocjacja i media DAVE, sterownik głosowy/UDP i Opus/audio, potem integracja w aplikacji. Moduły koordynatora, wire/packet/AEAD i samodzielny natywny adapter cyklu życia libdave są testowane offline, ale nie umożliwiają jeszcze rozmowy. [Mapa aktualnych źródeł](open-source-reference-map.md) zawiera przypięte implementacje do wykorzystania. Poniższa tabela zachowuje historyczną bazę `8303ad8`; bieżący [status](status.md) i kontrakty mają pierwszeństwo.

## Postęp wdrożenia

| Partia | Stan na bazie `8303ad8` | Pozostała weryfikacja / zakres |
|---|---|---|
| B0 | Naprawione waveform i WrapLayout; czysty build z diagnostyką | CI zielone dla `70d639b`; kolejne pushe weryfikować osobno |
| B1 | Zaimplementowane: domyślny DR, strict verify, migracja ACL przez delete/add, `acl-v2`, fallback i warning, fake backend | Ręczne ACL/prompt i podpis istniejącym certyfikatem; bez automatycznych operacji na Keychainie |
| B2 | Zaimplementowane: zachowanie dekodera po anulowaniu, uporządkowane READY, ACK podczas bariery projekcji, settings z epoką/anulowaniem | Porównanie na żywym koncie |
| B3 | Zaimplementowane: snapshot tickets, ograniczone tombstones, READY reset, rekoncyliacja Swift i ochrona późnych odpowiedzi wysyłki | Ręczne przewijanie i porównanie na koncie |
| B4 | Zaimplementowane: bounded limiter, breaker, wake/network probe i DEBUG+mock guards | Ręczne sleep/wake i sieć; wspólne rezerwacje bucketów M05 poza partią |
| B5 | Zaimplementowane: H10 linki, M12 prywatność cache, M15 spoilery, M17 niedostępne kontrolki, L04 aktywny draft/kursor | Light/dark, VoiceOver, Full Keyboard Access, IME i dostarczenie caret/focus w natywnym UI |
| B6 | Częściowo: batching, przyrostowa tabela/wysokości, retencja, media/emoji budgets, kolejka dysku i signposty | Porcjowanie bufora transportu, szersze ownership URLSession, anulowanie emoji per wiersz, ręczne scroll/resize/media i pomiary okna |
| B7 | Fundament rdzenia/FFI i adapter Swift kanałów zintegrowane | Pozostałe szerokie invalidacje i korelacja list członków; nie deklarujemy zakończenia B7 |
| B8 | Silnik Rust, FFI i polityka Denied/Unknown w Swift | Odkrywanie nieotrzymanych kanałów/wątków i uzupełnianie brakujących danych uprawnień |
| B9 | Projekcja read state i jawny HTTP ack jako fundamenty | FFI, unread, wzmianki i automatyczny ack pozostają do wdrożenia |
| B10 | CDN video/gifv z dzierżawą pliku; Reduce Motion dla gifv i przycisk play | Ręczne odtwarzanie/wygląd, ogólna obsługa klawiatury mediów i animacji |

B1–B5 mają syntetyczną weryfikację implementacji; nie oznacza to zamknięcia kryteriów ręcznych. QR i wczytywanie rzeczywistej historii są historycznie potwierdzone przez użytkownika. Nie przenosimy tego potwierdzenia na późniejsze funkcje. Adapter Swift kanałów jest zintegrowany i przeszedł 140 testów aplikacji. Fundament uprawnień Rust przeszedł testy workspace, Clippy i formatowanie; FFI i adapter Swift są podłączone; ukrywane jest wyłącznie pewne Denied.

## Zasady integracji

- Root integruje wyniki i ma już autoryzację commitów/pushy; implementerzy nie commitują ani nie pushują. Wspólny checkout wymaga ścisłej własności plików, bez cofania cudzych zmian. Wspólne dokumenty aktualizuje wyznaczony właściciel.
- Regresje są syntetyczne, deterministyczne i offline: fake transporty, service doubles, zatrzymany czas i jawne bariery zamiast pollingu czasu. Osobny `--scratch-path` izoluje SwiftPM. Bieżące zadania implementacyjne nie obejmują aplikacji/przeglądarki, konta, sieci, Keychaina, live cache ani screenshotów.
- Komendy bramki i opt-in checks są w [development.md](development.md#tests-and-checks). Po zmianie linkowanego Rust/FFI root regeneruje mostek przez `./scripts/build-core.sh`; wygenerowanych bindings i biblioteki nie commitujemy. Raportujemy faktycznie uruchomione kontrole, nie historyczne liczby jako aktualny wynik.
- UI zachowuje neutralne Liquid Glass. Obecny kod: sidebar 0, panel 0.12 light / 0.18 dark, content 0.28 light / 0.30 dark; Increase Contrast 0.50 / 0.80 / 0.92, Reduce Transparency 1. Nie zmieniamy tych wartości ani `DESIGN.md` w ramach napraw dokumentacji. Historyczna rozbieżność z projektem nie blokuje niezwiązanych poprawek.
- GPL-3.0, ograniczenia bezpieczeństwa konta i uczciwa tożsamość PaneCord pozostają bez zmian. Bez automatyzacji konta, masowego pobierania i obchodzenia limitera.

## B0–B5: kryteria pozostające po implementacji

**B0:** poprawki waveform i WrapLayout przeszły lokalny czysty build z `-warn-long-expression-type-checking=400`. Zdalne [CI dla 70d639b](https://github.com/MateuszJuszczyk/PaneCord/actions/runs/43288214366) oraz wcześniejszego `9e93f55` zakończyły się sukcesem. To nie potwierdza przyszłych pushy. Logi obu jobów zawierają wersję Swift.

**B1:** runtime migruje nieoznaczony wpis przez delete/add pod domyślnym ACL nowo podpisanej aplikacji; oznaczone zapisy aktualizują wartość. `acl-v2` jest znacznikiem schematu tworzenia, nie audytem ACL. `WhenUnlockedThisDeviceOnly` nie jest gwarancją file-based macOS Keychain. Pozostają ręczne prompty/migracja i opcjonalna istniejąca tożsamość podpisu; [szczegóły](development.md#signing-and-distribution). Identifier-only DR nie wraca. Developer ID i notaryzacja pozostają przyszłymi decyzjami dystrybucyjnymi.

**B2:** testy obejmują anulowanie zstd, READY/projekcję i heartbeat. Rzeczywisty handshake/sesja po tych zmianach wymaga osobnego porównania. Pobieranie fallback settings jest session-owned i epoch-checked; nie blokuje pętli eventów.

**B3:** Reset jest już obsługiwany w Swift i czyści cache Rust na świeżym READY; RESUMED zachowuje cache. Gateway wygrywa z późnym snapshotem REST, a nonce echo kończy pending. Tombstones mają limit 1024 ID/kanał, message cache 1500 wierszy/kanał i 16 kanałów; aktualizacje poza cache i przepełnione tombstones pozostają ograniczeniem. Brak pełnego okna w Rust/SQLite. Ręczne kotwiczenie scrolla pozostaje otwarte.

**B4:** normalizacja message ID i rejestry mają ograniczone rozmiary. Breaker liczy 401/403/429 poza `scope=shared`, zatrzymując kolejne zwykłe żądania po 100 w przesuwnych 10 min; jest to konserwatywny lokalny budżet PaneCord, nie próg Discorda. Logout pozostaje best effort. Wake/offline→online ma debounce 2 s i probe ACK 5 s przed resume; pierwszy network snapshot nie wywołuje probe. Debug hooki wymagają DEBUG i jawnego mocka. Pozostają ręczne lifecycle checks oraz osobne M05.

**B5:** URL policy/router, redakcja i lazy reveal spoilerów, prywatność mediów oraz wyłączone niedostępne kontrolki są zaimplementowane. Brak label metadata daje tylko walidację URL, nie pełne wykrywanie maskowania. Minimalny markdown i konserwatywne spoiler excerpts nie są pełnym AST Discorda. Shift/Option-Return operuje na zaznaczeniu aktywnego compose/edit draftu, ze stale-selection fallbackiem na koniec. Testy prezentacji nie dowodzą działania VoiceOver, IME ani natywnego caret/focus. Ogólna klawiatura mediów/tabeli pozostaje B10/M18.

## B6: zintegrowane części i pozostała praca

- Ordered batching: jeden końcowy commit na paczkę. Przyrostowy NSTableView aktualizuje konkretne wiersze i sąsiadów grupowania, z pełnymi fallbackami dla resetu/kanału, duplikatów i zmiany kolejności. Cache wysokości przycina stare wersje bez zatrzymywania wiadomości.
- [Retencja](timeline-retention.md): 1500 sent rows plus pending/failed; starsza paginacja zatrzymuje się na limicie. LRU celuje w osiem timeline'ów z ochroną selekcji, delivery i operacji; może przekroczyć osiem. Evicted obiekty są retired, a powrót odczytuje historię.
- [Media budgets](media-budget.md): 64 MiB decoded target, osobny 64 MiB animation lease budget, cztery pobrania, per-consumer cancellation i pressure eviction. Nie jest to bound RSS; żywe widoki i frameworki mają własną pamięć.
- [Dysk](media-disk-io.md): I/O na szeregowej utility queue poza lifecycle lock. Teardown jest logicznie synchroniczny, fizyczne usunięcie asynchroniczne i best effort; testy cleanup używają jawnej bariery. Legacy/crash leftovers nie są czytane ani skanowane. Nie ma root scavengera.
- [Emoji](emoji-cache.md): 256 obrazów / 8 MiB pikseli, 32 pending loads, 16 placeholder sizes; teardown i generacja odrzucają stare wyniki. Anulowanie per znikający wiersz pozostaje otwarte.
- [Pomiar](performance.md): osobne obserwacje Debug test process dla 10k wiadomości / 300 zmian pokazują 301 → 4 commity i 4 → 1 pełne reloady; height calculations pozostają 500. Harness omija AppSession (`consume=0`) i zwiększa cap jawnie. Timingi i lifetime peak RSS procesu testowego nie dowodzą app RAM ani 120 Hz.

Pozostają porcjowanie buforowania transportu, szersze zarządzanie zasobami URLSession, ręczne kotwiczenie/resize/media flicker oraz pomiary okna, idle CPU i długiej sesji. Obecne poprawki nie dowodzą pełnego ograniczenia pamięci procesu.

## B7: kanały i wąskie delty

Committed core/FFI zapewnia `projected_guild_channels` i coalesced `ChannelsChanged`. [channel-ffi.md](channel-ffi.md) opisuje pola i provenance: `list_received` nie oznacza kompletności ani permission visibility; brak kanału w częściowej liście sam nie dowodzi usunięcia. Adapter Swift obsługuje invalidation/Reset, odczyt lokalny z REST fallback oraz rewalidację selekcji po znanym delete/guild removal. Testy spy service potwierdzają ograniczenie REST i zachowanie wybranego kanału przy częściowym resecie. Szczegóły: [channel-navigation.md](channel-navigation.md).

M09 częściowo zintegrowane: Swift konsumuje wąskie delty użytkowników, obecności i znanych kanałów prywatnych, z odczytami i aktualizacją na batch. Inni konsumenci zachowują szeroką invalidację; member, guild, settings, supplemental i nieznane zdarzenia oraz mieszane batche korzystają z szerokiego odświeżenia. [Kontrakt](account-deltas-consumption.md). Pozostają dalsze wąskie delty. M14: `INVALIDATE`, generacja subskrypcji i odrzucanie starej listy. L01: usunięcie startowego `GET /users/@me` dopiero po fixture potwierdzającym równoważność READY. Regresje: AccountPresentationTests, MemberProjectionTests, NavigationRaceTests i ThreadsTests.

## B8: uprawnienia, pełne ⌘K i nawigacja wyszukiwania

B8 jest częściowo zintegrowane. Fundament uprawnień Rust jest zintegrowany w `e2459cd`: owner/admin/@everyone/role/member overwrites oraz syntetyczne allow/deny/unknown cases. Publiczne wątki używają rodzica, prywatne zachowują Unknown bez danych członkostwa. [Kontrakt](channel-permissions.md). FFI i Swift używają tego wyniku dla sidebara, wyboru wątków, ⌘K i resolvera search; brak decyzji pozostaje Unknown. ⌘K indeksuje też otrzymane kanały nieodwiedzonych gildii ([kontrakt](quick-switcher.md)); skok do trafienia jest podłączony dla znanych kanałów/DM/wątków, z ograniczeniami opisanymi w [message-jump.md](message-jump.md).

⌘K obejmuje lokalnie otrzymane kanały nieodwiedzonych gildii; odkrywanie nieotrzymanych kanałów pozostaje poza indeksem. Resolver `from:` ma używać wspólnego indeksu użytkowników. Search i przypięcia już otwierają ograniczony kontekst znanej wiadomości; brak odkrywania nieznanych wątków i paginacji naprzód. Kontekst jest tylko do odczytu do udanego powrotu do najnowszych. Ręczne przewijanie i dostępność wymagają weryfikacji. Regresje: MessageSearchTests i ThreadsTests.

## B9: unread, wzmianki i ack

Projekcja READY/MESSAGE_ACK i jawny prymityw HTTP ack są zaimplementowane jako fundamenty ([projekcja](read-state-projection.md), [HTTP](read-ack-http.md)); FFI i Swift są podłączone do konserwatywnych wskaźników dla kanałów z oboma znanymi ID ([kontrakt](unread-integration.md)). Do wykonania: liczniki zamkniętych kanałów w rdzeniu i `Badges`; debounce ack tylko dla kluczowego okna, widocznego kanału i pozycji na dole. Bez acków hurtowych. Syntetyczne testy mają objąć własne wiadomości, wzmianki, MESSAGE_ACK, niewidoczne kanały i złączenie szybkiej serii w jeden ack. Regresje: ChannelNotificationTests.

## B10: wideo, gifv i ruch

Po budżetach B6: player-owned plik w cache sesji, limity rozmiaru i istniejąca polityka URL/redirect; niedostępne remote video daje czytelny fallback przez URLOpenPolicy. Reduce Motion ma zatrzymywać animację na pierwszej klatce z jawnym play i reagować na zmianę ustawienia. Natywne przyciski/accessibility actions dla reveal/viewer/video oraz ręczny Full Keyboard Access pozostają otwarte. Regresje: MediaRenderingTests, fake downloader/redirect/size/logout oraz polityka ruchu. CDN inline video/gifv jest podłączone do dzierżaw prywatnych plików; providerzy zewnętrzni używają routera URL. Lokalny mock playback jest osobny. [Kontrakt](video-playback.md).

## Później

`client_state`/`capabilities`, prefetch, pełne okno w Rust, M05 rezerwacje bucketów, M10 parsowanie odpowiedzi, M20 anulowanie pojedynczych odczytów i L05 lokalizacja wymagają osobnych decyzji/partii. Bounded SQLite cache (`pc-cache`) jest już podłączony i przywraca konto, nawigację i ostatnie wiadomości przed READY. Bez dodawania capabilities bez fixture zgodnego READY. Kolejny review po integracji B7 powinien ocenić finalny kod, nie historyczne numery linii.

HTTP `messages_around` i `messages_after` są zaimplementowane i testowane offline; skok z wyszukiwarki/przypięcia jest podłączony do FFI i osobnego okna kontekstu, które dopełnia się po stronie celu. [Kontrakt](message-around.md).


## Preferencje dalszego rozwoju

Użytkownik preferuje autonomiczny, ciągły rozwój projektu. Opcjonalne motywy oraz lokalne rozszerzenia w stylu FakeNitro są kierunkami do zaplanowania i pozostają niezrealizowane w tej bazie. Lokalne rozszerzenia nie nadają serwerowych uprawnień ani subskrypcji Discord Nitro.
