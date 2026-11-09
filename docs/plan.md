# PaneCord: plan budowy

Plan opisuje kolejność prac bez dat. Każda faza kończy się działającym, testowalnym stanem. Szczegóły protokołu i źródła są w [`research.md`](research.md).

---

## Cele produktu

1. **Kompletny klient tekstowy już w MVP.** Wszystko, czego używa się na co dzień, poza voice i video.
2. **Natywny Liquid Glass** zgodny z HIG: glass w nawigacji, czysta treść.
3. **Wydajność lepsza niż Swiftcord:** < 225 MB RAM na dużym koncie i szybki start z cache.
4. **Na zawsze za darmo i otwarty:** GPL-3.0, bez telemetrii, bez paywalla.

Poza MVP: voice (v1.0), video i screen share (v1.x), motywy rozszerzone i pluginy (później).

---

## Kluczowe decyzje

| # | Decyzja | Uzasadnienie |
|---|---|---|
| D1 | **Rust core + SwiftUI/AppKit UI**, most przez **UniFFI 0.32** (proc-macro) | Wydajny, przenośny rdzeń i w 100% natywny glass |
| D2 | **macOS 26+, tylko Apple Silicon** | Liquid Glass wymaga 26. macOS 27 i tak nie wspiera Intela. Prostszy build (jeden target `aarch64-apple-darwin`) |
| D3 | **Rdzeń jest właścicielem stanu.** Swift dostaje snapshoty i diffy, niczego nie parsuje | Jedno źródło prawdy, łatwe testy w Rust, UI nie blokuje się na JSON |
| D4 | **Transport sieciowy wstrzykiwany do rdzenia** (trait `HttpTransport` / `WsTransport`). Na macOS implementacja w Swift przez `URLSession`, fallback `reqwest` + `tokio-tungstenite` do testów | Fingerprint TLS i HTTP/2 jest wtedy identyczny z Safari, więc spójny z deklarowanym klientem webowym. Discordo robi to samo (spoofing TLS), my mamy to za darmo. Do potwierdzenia w fazie 1 (pytanie 9 w research) |
| D5 | **Identyfikujemy się jako klient webowy Discorda w Safari** (spójne `User-Agent`, `X-Super-Properties`, IDENTIFY) | Najmniej odstające od normy. Abaddon stosuje to samo podejście |
| D6 | **Własne modele danych** (serde), `twilight-model` tylko jako inspiracja | User API ma pola i eventy, których brak w bibliotekach dla botów |
| D7 | **Cache w SQLite** (rusqlite) w rdzeniu + `client_state` w IDENTIFY | Natychmiastowy start z ostatnim stanem i lżejszy READY |
| D8 | **Lista wiadomości: `NSCollectionView`** z diffable data source. Komórki najpierw jako `NSHostingView` (SwiftUI), po profilowaniu ewentualnie czysty AppKit + TextKit 2 | Precyzyjne kotwiczenie scrolla przy doładowywaniu historii i zmiennej wysokości wierszy |
| D9 | **Parser markdown Discorda w Rust** (AST), renderowanie w Swift (`AttributedString`) | Logikę da się testować i przenieść na inne platformy. Swift tylko rysuje |
| D10 | **Media (obrazy, GIF, WebP, wideo) obsługuje Swift**: własny pipeline z cache pamięć + dysk i limitem współbieżności | Dekodowanie obrazów jest natywne dla platformy. Kolejne klienty mają tu bugi, więc to priorytet jakości |
| D11 | **Token w Keychain** (Security.framework, przez Swift) | Unikamy problemów z keyringiem, jakie mają discordo i Abaddon |
| D12 | **Dystrybucja: DMG podpisany Developer ID i notaryzowany, Sparkle (auto-update), Homebrew cask.** Bez Mac App Store | Pełna kontrola, brak recenzji Apple przy kliencie łamiącym ToS Discorda |
| D13 | **Licencja GPL-3.0, zero kodu ze Swiftcorda.** Kod Abaddona i discordo (GPL-3.0) możemy czytać i adaptować z atrybucją | Zgodność licencji i czysta historia |

---

## Architektura

```
┌──────────────────────── PaneCord.app (Swift) ────────────────────────┐
│  SwiftUI scenes / NavigationSplitView / glass design system          │
│  Features: Login · Guilds · Channels · Chat · Members · Settings     │
│  AppKit: MessageListController (NSCollectionView)                    │
│  Services: Keychain · Notifications · MediaPipeline · URLSession     │
│                 ▲ @Observable stores (MainActor)                     │
│                 │ diffy / eventy                                     │
├─────────────────┼──────────── UniFFI ────────────────────────────────┤
│                 │                                                    │
│  pc-ffi:  PaneClient (async API)  ·  EventSink (foreign trait)       │
│           HttpTransport / WsTransport (foreign traits, impl. Swift)  │
├──────────────────────────── Rust core ───────────────────────────────┤
│  pc-gateway   WS, zstd-stream, heartbeat/QoS, resume, dispatch       │
│  pc-http      endpoints, rate limiter (bucket/global/shared), retry  │
│  pc-store     stan w pamięci + SQLite, read states, mention counter  │
│  pc-markdown  parser Discord markdown → AST                          │
│  pc-model     typy (serde), snowflake, permissions                   │
│  pc-voice     (v1.0) voice WS, UDP, Opus, AEAD, DAVE                 │
└──────────────────────────────────────────────────────────────────────┘
```

### Przepływ danych
1. Gateway odbiera event, dekompresuje go i parsuje do `pc-model`.
2. `pc-store` aplikuje event: aktualizuje stan, SQLite (zapisy wsadowe) i liczniki unread.
3. Store emituje **diff** (`StoreChange`, np. `MessagesInserted{channel, ids}` albo `GuildUpdated{id}`) do `EventSink`.
4. Swift przeskakuje na `@MainActor`, dociąga potrzebne dane z rdzenia (`client.messages(channel, range)`) i aktualizuje `@Observable`.
5. Akcje UI (wyślij, edytuj, ack) wywołują `async fn` rdzenia, który robi optymistyczny update w store, a potem request HTTP.

### Szkic API FFI
```rust
#[uniffi::export(foreign)]
pub trait EventSink: Send + Sync { fn on_change(&self, change: StoreChange); }

#[uniffi::export(foreign)]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError>;
}

#[derive(uniffi::Object)]
pub struct PaneClient { /* ... */ }

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    #[uniffi::constructor]
    pub fn new(config: ClientConfig, sink: Arc<dyn EventSink>,
               http: Arc<dyn HttpTransport>, ws: Arc<dyn WsTransport>) -> Arc<Self>;
    pub async fn login(&self, req: LoginRequest) -> Result<LoginStep, CoreError>;
    pub async fn connect(&self, token: String) -> Result<(), CoreError>;
    pub fn guilds(&self) -> Vec<GuildSummary>;
    pub async fn messages(&self, channel: u64, before: Option<u64>, limit: u32) -> Result<Vec<MessageView>, CoreError>;
    pub async fn send_message(&self, channel: u64, draft: MessageDraft) -> Result<(), CoreError>;
    // ...
}
```

### Struktura repo
```
PaneCord/
├─ core/                     Cargo workspace
│  ├─ crates/pc-model
│  ├─ crates/pc-http
│  ├─ crates/pc-gateway
│  ├─ crates/pc-store
│  ├─ crates/pc-markdown
│  ├─ crates/pc-ffi          cdylib/staticlib + UniFFI
│  └─ crates/pc-cli          debug CLI (login, dump eventów, replay)
├─ app/
│  ├─ PaneCord.xcodeproj
│  ├─ PaneCord/              App, Features/, DesignSystem/, Services/
│  └─ PaneCordCore/          Swift package: wygenerowane bindingi + XCFramework
├─ scripts/build-core.sh     cargo build + uniffi-bindgen-swift + xcframework
├─ fixtures/                 zanonimizowane nagrania eventów gateway do testów
└─ docs/
```

---

## Bezpieczeństwo konta

Klienty firm trzecich łamią ToS Discorda. Celem jest wyglądać jak zwykły klient webowy i nigdy nie generować podejrzanego ruchu.

1. Spójna tożsamość: `User-Agent` = `browser_user_agent` = Safari z systemu. `X-Super-Properties` z kompletem pól. Fingerprint TLS z `URLSession` (D4, D5).
2. **Rate limiter bez wyjątków:** buckety, global, `retry_after`, obsługa `shared`. Twardy bezpiecznik: gdy liczba 4xx rośnie, wstrzymujemy requesty (próg ban IP to 10 000 w 10 minut).
3. Zachowanie jak oficjalny klient: lazy subskrypcje dopiero przy otwarciu kanału, brak masowego pobierania członków i historii, brak automatyzacji.
4. Reconnect z backoffem i kodem zamknięcia ≠ 1000/1001. Resume zamiast ponownego IDENTIFY, gdy to możliwe.
5. Logowanie w pierwszej kolejności przez QR remote auth albo hasło + MFA z obsługą captchy w `WKWebView`. Bez ręcznego wklejania tokena jako ścieżki domyślnej.
6. Jasne ostrzeżenie w README i przy pierwszym uruchomieniu.

---

## Fazy

### Faza 0: fundament
- Cargo workspace i puste crate'y, projekt Xcode, Swift package `PaneCordCore`.
- `scripts/build-core.sh`: build Rust, bindingi, XCFramework. Aplikacja woła `PaneClient.version()`.
- Foreign traits `HttpTransport` i `WsTransport` zaimplementowane na `URLSession`, test round-trip.
- CI na GitHub Actions (runner macOS): `cargo fmt/clippy/test`, build aplikacji.
- **Szkielet UI z glassem na mockach:**
  - `NavigationSplitView`: kolumna gildii, kanały, czat, panel członków,
  - pływające pole wiadomości (`glassEffect`),
  - toolbar,
  - tło okna.
- Zasady projektu (`CONTRIBUTING.md`): styl kodu, konwencja commitów, polityka AI.

**Gotowe, gdy:** `xcodebuild` buduje aplikację z rdzeniem, a mockowy UI wygląda jak docelowy.

### Faza 1: logowanie i połączenie
- `pc-http`: klient, nagłówki (Super Properties), rate limiter, retry, mapowanie błędów (w tym `40333`, `10008`).
- Logowanie: `/auth/login`, MFA (TOTP, SMS, backup), autoryzacja nowej lokalizacji, captcha w `WKWebView`, QR remote auth. Token w Keychain i wylogowanie.
- `pc-gateway`: zstd-stream, Hello i heartbeat (z jitterem i QoS), IDENTIFY z capabilities i `client_state`, READY + READY_SUPPLEMENTAL, resume i reconnect, obsługa wszystkich close codes.
- `pc-store`: przyjęcie READY (gildie, kanały, role, użytkownicy, DM-y, relacje, read states, ustawienia). SQLite i start z cache.
- `pc-cli`: login i zrzut eventów do `fixtures/` (anonimizowany), replay w testach.

**Gotowe, gdy:** logujemy się (w tym z 2FA i captchą), połączenie wytrzymuje uśpienie Maca, zmianę sieci i reconnect, a ponowny start pokazuje dane z cache, zanim gateway skończy READY.

### Faza 2: nawigacja
- Lista gildii (foldery, kolejność, ikony, animowane ikony), DM-y i grupy, ikony unread i mention.
- Lista kanałów: kategorie, typy (tekst, ogłoszenia, forum, media, voice jako placeholder), **uprawnienia** (wyliczanie widoczności w Rust), wyciszenia, zwijanie kategorii.
- Nagłówek kanału, temat, przypięte. Przełącznik szybki (⌘K).
- Stan nawigacji i przywracanie okna, wiele okien i pop-out kanału.

**Gotowe, gdy:** nawigacja odpowiada oficjalnemu klientowi, a unready zgadzają się z rzeczywistością.

### Faza 3: wiadomości (rdzeń MVP)
- `MessageListController` (`NSCollectionView`): historia w obie strony, kotwiczenie scrolla, skok do wiadomości, grupowanie po autorze i czasie, separatory dni, „nowe wiadomości”.
- `pc-markdown`: pełny markdown Discorda (formatowanie, nagłówki, listy, cytaty, bloki kodu z podświetlaniem, spoilery, wzmianki, kanały, emoji, timestampy `<t:…>`).
- Embedy (rich, obrazy, wideo, linki), załączniki (obrazy, wideo, pliki, wiadomości głosowe z odtwarzaniem), naklejki, reakcje (dodawanie i lista), odpowiedzi, forwardy (snapshoty), ankiety (głosowanie), wiadomości systemowe.
- Wysyłanie: kompozytor (pływający glass) z autouzupełnianiem wzmianek, kanałów i emoji, odpowiedź, edycja (↑), usuwanie, wiadomości optymistyczne i retry, wskaźnik „pisze…”.
- Ack i read states, liczniki wzmianek (logika w rdzeniu).
- Lista członków: lazy (`GUILD_MEMBER_LIST_UPDATE`), role, statusy, profil użytkownika (popover).
- `MediaPipeline`: cache, downsampling, animacje, limit współbieżności.

**Gotowe, gdy:** płynny scroll (120 Hz) na długim, ciężkim kanale, a profilowanie RAM i CPU mieści się w budżecie (patrz „Jakość”).

### Faza 4: kompletny klient tekstowy
- Wątki (lista, dołączanie, archiwa, tworzenie), **fora i kanały media** (lista postów, tagi, sortowanie, tworzenie postu).
- Upload załączników (cloud upload, drag & drop, wklejanie, postęp, spoiler), emoji picker, sticker picker, GIF (wyszukiwarka Discorda).
- Wyszukiwarka wiadomości (filtry `from:`, `in:`, `has:`…), skrzynka wzmianek.
- Powiadomienia macOS (`UNUserNotificationCenter`) zgodne z `user_guild_settings`, Focus, badge w Docku. Ustawienia powiadomień per serwer i kanał.
- Znajomi i relacje (dodawanie, prośby, blokowanie), status i custom status, edycja profilu (podstawowa).
- Zaproszenia (dołączanie, tworzenie), podstawowa moderacja (kick, ban, timeout, usuwanie wiadomości).
- Ustawienia aplikacji i konta: wygląd, powiadomienia, prywatność, skróty klawiszowe.
- Multi-account (przełączanie).

**Gotowe, gdy:** zwykły użytkownik może używać PaneCord jako jedynego klienta, nie licząc voice.

### Faza 5: motywy, dopracowanie, wydanie MVP
- **Silnik motywów:** akcent, tło okna (kolory, gradienty, tapety), gęstość, czcionki, intensywność glassa (w zgodzie z systemowym suwakiem w macOS 27), import i eksport motywów (JSON).
- Dostępność: VoiceOver, Reduce Transparency/Motion, Increase Contrast, „show borders”, Dynamic Type tam, gdzie to możliwe.
- Lokalizacja (EN, PL na start).
- Crash reporting **lokalnie** (opt-in, bez telemetrii), log diagnostyczny do eksportu.
- Podpisywanie, notaryzacja, Sparkle, Homebrew cask, strona projektu, decyzja o upublicznieniu repo.

**Gotowe (MVP):** publiczne wydanie 1.0-beta.

### v1.0: voice
- Weryfikacja Rust DAVE (`davey`, `dave-e2ee`) albo FFI do `libdave` (C++, MIT).
- `pc-voice`: voice WS v8/v9, UDP i IP discovery, `aead_aes256_gcm_rtpsize` / `aead_xchacha20_poly1305_rtpsize`, Opus, jitter buffer, **DAVE** (bez niego dostaniemy 4017).
- Audio w Swift (AVAudioEngine / Core Audio, wybór urządzeń, push-to-talk, VAD, redukcja szumów, głośność per użytkownik).
- UI: kanały głosowe, lista mówiących, pływający panel połączenia (glass), rozmowy w DM-ach.

### v1.x: video i screen share
- Kamera (VideoToolbox, H264/H265/AV1), simulcast, odbiór wielu strumieni.
- Go Live przez ScreenCaptureKit (z dźwiękiem aplikacji, czyli dokładnie to, czego brakuje w Vesktop na macOS).

### Później
Pluginy (API + sandbox), rozszerzone motywy, fake emoji, iOS i iPadOS (ten sam rdzeń), Linux i Windows (rdzeń + inne UI).

---

## Jakość i budżety

| Metryka | Cel |
|---|---|
| RAM, duże konto (100+ serwerów), po 10 minutach przeglądania | **< 200 MB** |
| Zimny start do UI z cache | **< 1 s** |
| Scroll długiego kanału z mediami | bez gubienia klatek na 120 Hz |
| Czas od wysłania do pojawienia się wiadomości (optymistycznie) | natychmiast |

- **Testy:** unit testy w Rust (parser, store, rate limiter), testy replay na nagranych fixturach gateway, snapshot testy markdown, testy UI dla krytycznych ścieżek (logowanie, wysyłanie).
- **Profilowanie** w każdej fazie od 3: Instruments (SwiftUI, Allocations, Time Profiler).
- **Code review** każdego PR, CI musi być zielone.
