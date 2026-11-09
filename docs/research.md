# PaneCord: research

Stan na 2026-11-09. Źródła podane przy każdej sekcji. **[?]** oznacza rzeczy niezweryfikowane, do sprawdzenia przed implementacją.

---

## 1. Istniejące klienty open source

| Klient | Stack | Stan | Licencja | Voice | Czego się od niego uczymy |
|---|---|---|---|---|---|
| [Swiftcord](https://github.com/SwiftcordApp/Swiftcord) | czysty SwiftUI, macOS 26+, Apple Silicon | `main` (legacy) zarchiwizowany. Gałąź `v2` ma tylko README i stronę, **źródła v2 nie są publiczne**. Issue [#198](https://github.com/SwiftcordApp/Swiftcord/issues/198): „3 years of silence” | brak na v2 | nie podano | Konkurent nr 1. Ma multi-account, pop-out okna i globalny skrót. Na M3 Pro deklaruje 225 MB RAM (oficjalny klient: 842 MB), więc to minimum, które musimy pobić. Najczęstsze bugi: nieskończone ładowanie po logowaniu (#182, #167) |
| [Accord](https://github.com/tealbathingsuit/accord) | Swift/SwiftUI, macOS 11+ | nieutrzymywany | BSD-4 | nie podano | Zakres funkcji, Homebrew cask. Brak auto-update to minus |
| [Abaddon](https://github.com/uowuo/abaddon) | C++ / GTK3, SQLite | sporadycznie | GPL-3.0 | **tak, z DAVE (libdave + mlspp)** | **Główna referencja dla voice i DAVE.** Ma remote auth (QR), cache na dysku (SQLite), limit równoległych pobrań obrazków (20) i prefetch. Identyfikuje się jako klient webowy |
| [discordo](https://github.com/ayn2op/discordo) | Go TUI | aktywny | GPL-3.0 | tak | Login: hasło, QR albo token. **Domyślnie podszywa się pod fingerprint TLS przeglądarki.** Bugi z keyringiem (#644, #417) |
| [Dorion](https://github.com/SpikeHD/Dorion) | Tauri (wrapper web app) | aktywny | GPL-3.0 | tak (przez web) | Nie implementuje protokołu. Pokazuje oczekiwania użytkowników: motywy, pluginy, push-to-talk, Rich Presence |
| [Vesktop](https://github.com/Vencord/Vesktop) | Electron | aktywny | GPL-3.0 | tak | Na macOS najczęściej zgłaszane problemy dotyczą screen share i dźwięku streamu (#1394, #1377) |
| [Legcord](https://github.com/Legcord/Legcord) | Electron | **End of Life** | OSL-3.0 | przez web | README twierdzi, że „Discord przenosi klienta na Rust” **[?]** |

**Natywne klienty w Rust** ([topic](https://github.com/topics/discord-client?l=rust)): prawie wszystkie są młode i mają po kilka gwiazdek. Wyróżniają się `chojs23/concord` (TUI, 1,7k★), `yapfast` (Slint, voice, ~30 MB RAM) i `Ak4ai/Litecord` (Slint, `dave-e2ee`). Żaden nie jest dojrzały. **[?]** Licencje niesprawdzone.

### Wnioski
1. **Nie ma dobrego, otwartego, natywnego klienta na macOS.** Accord jest porzucony, a źródła Swiftcorda v2 są zamknięte. Ta luka to nasza szansa.
2. Wrappery Electron i Tauri nie dają nic do skopiowania po stronie protokołu. Prawdziwe implementacje mają tylko Abaddon i discordo, a obie są na GPL-3.0, więc licencyjnie pasują do nas.
3. Powtarzające się błędy u innych, czyli to, czego musimy uniknąć:
   - zawieszanie się przy logowaniu lub ładowaniu READY,
   - ładowanie i cache obrazków,
   - przechowywanie tokena (keyring),
   - niekompletne `X-Super-Properties` (prowadzi do flag antyspamowych),
   - na macOS screen share i dźwięk streamu.

---

## 2. Discord user API

Główne źródło: [docs.discord.food](https://docs.discord.food), czyli nieoficjalna dokumentacja user API (Userdoccers).

### Gateway
- URL: `wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream`. API v9 jest domyślne dla klientów. Przy zstd-stream jeden kontekst dekompresji obsługuje całe połączenie.
- **IDENTIFY (op 2):** `token`, `properties` (Client Properties), `capabilities` (bitfield), `presence`, `client_state` (wersje dla cache: `guild_versions`, `read_state_version`, `user_guild_settings_version`…). Intencje: konto użytkownika domyślnie ma wszystkie, ale `MESSAGE_CONTENT` trzeba włączyć jawnie.
- **Capabilities** ([tabela](https://docs.discord.food/gateway/using-gateway#gateway-capabilities)): ważne dla nas to `VERSIONED_READ_STATES`, `VERSIONED_USER_GUILD_SETTINGS`, `DEDUPE_USER_OBJECTS`, `PRIORITIZED_READY_PAYLOAD`, `AUTH_TOKEN_REFRESH`, `USER_SETTINGS_PROTO`, `CLIENT_STATE_V2` i `PASSIVE_GUILD_UPDATE(_V2)`. Wartości przykładowej z dokumentacji (`1734653`) nie kopiujemy w ciemno, bo ma bity spoza tabeli.
- **READY + READY_SUPPLEMENTAL:** przy `PRIORITIZED_READY_PAYLOAD` pierwszy READY jest lekki, a członkowie, presence i stany voice przychodzą w supplemental. Dzięki temu UI pokazuje się szybciej.
- **Resume:** op 6 do `resume_gateway_url`. Zamknięcie socketu kodem 1000 lub 1001 kończy sesję (użytkownik przechodzi w offline), więc przy reconnect używamy innego kodu.
- **Heartbeat:** pierwszy z losowym jitterem, potem co `heartbeat_interval`. Op 1 lub op 40 (QoS). Brak ACK oznacza reconnect i resume.
- **Limity:** 120 eventów na 60 s na połączenie. Presence: 5 na 20 s.

### Lazy loading
- Subskrypcje gildii zachodzą, gdy użytkownik otwiera kanał. Wątki synchronizują się dopiero po subskrypcji.
- Op 8 Request Guild Members: max 100 wyników dla zapytania z prefiksem. Pełną listę dostają tylko osoby z uprawnieniami moderacyjnymi.
- **[?] Do doczytania:** op 37 „Guild Subscriptions Bulk” oraz `GUILD_MEMBER_LIST_UPDATE` (lista członków w prawym panelu). To kluczowe dla listy członków.

### Read states i unready ([read-state](https://docs.discord.food/topics/read-state))
- Wersjonowane `read_state` w READY: `last_acked_id`, `mention_count`, `badge_count`, `last_pin_timestamp`, `flags`.
- **Liczniki wzmianek liczy klient** przy MESSAGE_CREATE. Serwer tego nie robi, więc to logika do rdzenia.
- Ack: `POST /channels/{id}/messages/{id}/ack` (z `token`, który trzeba odsyłać) i `POST /read-states/ack-bulk`.
- **[?]** `user_guild_settings` (wyciszenia, powiadomienia): do doczytania w `/resources/user-settings`.

### Logowanie ([authentication](https://docs.discord.food/authentication))
- `POST /auth/login` zwraca `token` albo `mfa: true` + `ticket` i dostępne metody (`totp`, `sms`, `backup`, `webauthn`).
- `POST /auth/mfa/{type}` zwraca `token`.
- Logowanie z nowej lokalizacji wymaga weryfikacji mailem (`/auth/authorize-ip`) lub telefonem (błąd 70007).
- Przed logowaniem wysyłamy `X-Fingerprint`.
- **[?] Do doczytania:** captcha (hCaptcha, `captcha_key`, `captcha_rqtoken`) oraz QR remote auth. Abaddon i discordo mają QR, więc to dobra referencja.

### Nagłówki i rate limity
- `Authorization: <token>` (bez prefiksu), `User-Agent` zgodny z `browser_user_agent`, **`X-Super-Properties`** (base64 JSON z Client Properties; ważne dla systemów antyspamowych), `X-Discord-Locale`, `X-Discord-Timezone` **[?]**.
- 429 zwraca `retry_after` (float). `X-RateLimit-Scope: shared` nie liczy się do bana. Globalny limit: 50 req/s.
- **Ban IP na 24 h** przy ponad 10 000 błędnych odpowiedzi (401/403/429) w ciągu 10 minut. Rate limiter musi być bezbłędny.
- 403 z kodem `40333` oznacza blokadę Cloudflare (zły request albo User-Agent).

### Wiadomości
- Typy wiadomości: 0 DEFAULT, 19 REPLY, 21 THREAD_STARTER, 46 POLL_RESULT i inne. Flagi: `SUPPRESS_EMBEDS`, `IS_VOICE_MESSAGE`, `HAS_SNAPSHOT` (forward), `IS_COMPONENTS_V2`.
- Forwardy działają przez `message_reference.type = 1` + `message_snapshots`. Abaddon ma tu bug (#402).
- Ankiety: `poll` + eventy `MESSAGE_POLL_VOTE_ADD/REMOVE`.
- **[?] Upload załączników** (cloud upload: `POST /channels/{id}/attachments`, potem PUT, potem wiadomość): do potwierdzenia w `/topics/cloud-uploads`.

### Ryzyko konta
Dokumentacja wprost ostrzega: podejrzane sesje mogą zostać zablokowane. Abaddon i Legcord potwierdzają, że klienty firm trzecich mogą uruchomić filtr antyspamowy. Środki zaradcze opisuje `plan.md`, sekcja „Bezpieczeństwo konta”.

---

## 3. Voice, video, DAVE

Źródła: [voice-connections](https://docs.discord.food/topics/voice-connections), [daveprotocol.com](https://daveprotocol.com), [libdave](https://github.com/discord/libdave).

- **Flow:** gateway op 4, potem `VOICE_STATE_UPDATE` + `VOICE_SERVER_UPDATE`, potem voice WS (v8/v9): Identify (z `max_dave_protocol_version`), Hello, Ready (`ssrc`, `ip`, `port`, `modes`). Dalej UDP IP discovery, Select Protocol, Session Description (`secret_key`, `dave_protocol_version`) i Speaking.
- **Szyfrowanie transportu:** `aead_aes256_gcm_rtpsize` (preferowane) i `aead_xchacha20_poly1305_rtpsize` (**wymagane**). Wszystkie tryby `xsalsa20_*` są martwe od 2024-11-18.
- **DAVE (E2EE) jest obowiązkowe od 1 marca 2026** dla DM-ów, grup, kanałów głosowych i streamów (poza stage). Klient bez DAVE dostaje kod zamknięcia **4017**. Bez DAVE nie ma więc voice.
  - DAVE opiera się na MLS (RFC 9420) z ciphersuite 2 (P-256, AES128-GCM, SHA256). Klucze są per nadawca. Opcody 21–31, część binarna.
  - **libdave**: C++ na licencji MIT, zależne od mlspp i OpenSSL/BoringSSL. **[?]** Nie znaleziono C API ani bindingów Rust. Abaddon linkuje libdave bezpośrednio.
- **Video i screen share:** kodeki AV1, H265, H264 (domyślny), VP8, VP9, z simulcastem (`streams`, op 12, op 15). Go Live to **osobne** połączenie RTC z własnym WS i SSRC. Pakietyzacja per kodek nie jest udokumentowana.
- **[?] Rust:** `songbird` (voice, ekosystem serenity) i crate'y DAVE dla Rusta (np. `davey`, `dave-e2ee` z Litecord) trzeba sprawdzić. Mogą zaoszczędzić pisania FFI do C++.

---

## 4. Liquid Glass (macOS 26 / 27)

Źródła: WWDC25 [219](https://developer.apple.com/videos/play/wwdc2025/219/), [256](https://developer.apple.com/videos/play/wwdc2025/256/), [310](https://developer.apple.com/videos/play/wwdc2025/310/), [356](https://developer.apple.com/videos/play/wwdc2025/356/); WWDC26 [102](https://developer.apple.com/videos/play/wwdc2026/102/), [269](https://developer.apple.com/videos/play/wwdc2026/269/), [272](https://developer.apple.com/videos/play/wwdc2026/272/), [289](https://developer.apple.com/videos/play/wwdc2026/289/), [321](https://developer.apple.com/videos/play/wwdc2026/321/).

**Zasady HIG, które obowiązują nas wprost:**
- Glass jest **tylko w warstwie nawigacji i kontrolek**, nigdy w treści. Wiadomości i embedy nie są szklane.
- Nie kładziemy glass na glass. Wariantów `.regular` i `.clear` nie mieszamy. `.clear` tylko nad bogatymi mediami.
- Tintujemy wyłącznie akcje główne.

**API:**
- SwiftUI: `.glassEffect()`, `Glass.regular/.clear/.interactive()/.tint()`, `GlassEffectContainer`, `glassEffectID`/`glassEffectUnion` (morphing), `.buttonStyle(.glass/.glassProminent)`, `backgroundExtensionEffect()`, `scrollEdgeEffectStyle`. Dokładne sygnatury sprawdzamy w Xcode 27.
- AppKit: `NSGlassEffectView` (z `contentView`), `NSGlassEffectContainerView`, `NSSplitViewController` (sidebar dostaje glass automatycznie), `NSBackgroundExtensionView`, `NSSplitViewItemAccessoryViewController`. Na macOS 27 dodatkowo `cornerConfiguration` / `.containerConcentric`.
- **Nowości w macOS 27:** użytkownik ma suwak od „ultra clear” do „fully tinted”. Sidebary sięgają krawędzi okna. Efekt „bounce” na kliknięcie. Wszystkie okna mają jeden promień narożników. Przy kompilacji Xcode 27 nie da się wyłączyć Liquid Glass.
- **macOS 27 działa tylko na Apple Silicon.** Tahoe 26 to ostatni system dla Intela. **[?]** Informacja zależna od czasu, nie została tu zweryfikowana ze źródłem Apple; nie traktować jako faktu.
- Dostępność: Reduce Transparency, Increase Contrast, Reduce Motion i „show borders” system obsługuje sam. Własne kontrolki muszą to respektować.

**Lista wiadomości:** w SwiftUI `List` na macOS jest 6–16× szybsza niż wcześniej (WWDC25). `LazyVStack` szacuje jednak wysokości, co psuje kotwiczenie przewijania przy doładowywaniu historii od góry i przy wierszach zmieniających wysokość. W czacie zdarza się to stale. **Decyzja: `NSCollectionView` z diffable data source.** Prototypujemy i profilujemy.

**Hybryda SwiftUI + AppKit (WWDC26 272):** `NSHostingView`, `NSHostingMenu`, `@Observable` napędza też widoki AppKit (domyślnie w wydaniach 2026).

---

## 5. Most Rust ↔ Swift: UniFFI

Źródła: [docs](https://mozilla.github.io/uniffi-rs/latest/), [CHANGELOG](https://github.com/mozilla/uniffi-rs/blob/main/CHANGELOG.md).

- Wersja **0.32.2** (2026-09-22). Tryb proc-macro (`uniffi::setup_scaffolding!()`, `#[uniffi::export]`). Bindingi generuje `uniffi-bindgen-swift --xcframework --modulemap` w library mode.
- `async fn` mapuje się na Swift `async`. `async_runtime = "tokio"`. **Brak anulowania**, więc anulowanie robimy sami (token lub `cancel()`).
- Eventy z Rusta do Swifta idą przez **foreign traits** (`#[uniffi::export(foreign)]`); callback interfaces są „soft deprecated”. Callbacki przychodzą z dowolnego wątku, więc w Swifcie przeskakujemy na `@MainActor`. Metody muszą zwracać `Result`.
- Swift 6: wygenerowany kod jest w większości `Sendable`, implementacje foreign traitów też muszą być `Sendable`. Wiadome luki są w kodzie async.
- Pułapki:
  - bindingi i crate muszą mieć tę samą wersję (checksumy),
  - cykle referencji między Rustem a Swiftem cieką,
  - modulemap w XCFramework musi nazywać się `module.modulemap`.
- `cargo-swift` ułatwia pakowanie, ale nie ma jeszcze mapowania dla 0.32 **[?]**. Plan B: własny skrypt (`cargo build` + `uniffi-bindgen-swift` + `xcodebuild -create-xcframework`).
- Alternatywa: `swift-bridge` (async w obie strony). Zostajemy przy UniFFI, bo ma większy ekosystem i używa go Mozilla.

---

## 6. Rust: biblioteki

- `twilight` i `serenity` są nastawione na boty. **`twilight-model` da się użyć osobno**, więc rozważamy reużycie części typów. User API ma jednak sporo pól, których boty nie mają (READY, read states, settings proto). Decyzja: **własne modele**, z `twilight-model` jako inspiracją.
- Kandydaci:
  - `tokio`,
  - `tokio-tungstenite` (WS),
  - `zstd` (zstd-stream),
  - `serde` + `simd-json`/`sonic-rs` (parsowanie),
  - `reqwest`/`hyper` (HTTP, tylko jako fallback, patrz plan),
  - `rusqlite` (cache),
  - `opus` (voice),
  - `prost` (user settings proto).

---

## 7. Otwarte pytania do doczytania przed odpowiednimi fazami

1. `GUILD_MEMBER_LIST_UPDATE` i op 37: lista członków (faza 3).
2. Captcha (hCaptcha) i QR remote auth (faza 1). *Aktualizacja 2026-11-09: QR remote auth zaimplementowane i działa na prawdziwym koncie; CAPTCHA nadal otwarta.*
3. Cloud upload załączników (faza 4).
4. `user_guild_settings` i powiadomienia (faza 4).
5. Close codes gateway: które pozwalają na resume (faza 1).
6. `X-Discord-Timezone` i pełny zestaw Client Properties dla klienta webowego w Safari (faza 1).
7. Rust DAVE (`davey`, `dave-e2ee`) i `songbird`: status i licencje (v1.0 voice).
8. Teza Legcorda „Discord przechodzi na Rust”: czy zmienia to coś w protokole?
9. Czy fingerprint TLS z `URLSession` jest spójny z deklarowanym klientem Safari web (patrz plan, decyzja D4).
