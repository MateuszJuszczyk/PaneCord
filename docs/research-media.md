# Media w wiadomościach: research

Stan na 2026-11-09. Źródła:
- [message](https://docs.discord.food/resources/message)
- [reference](https://docs.discord.food/reference)
- [sticker](https://docs.discord.food/resources/sticker)
- [emoji](https://docs.discord.food/resources/emoji)
- [cloud-uploads](https://docs.discord.food/topics/cloud-uploads)
- [components](https://docs.discord.food/resources/components)

Oznaczenia: **[U]** = nieudokumentowane; zachowanie trzeba zmierzyć w oficjalnym kliencie albo na prawdziwych payloadach. **[S]** = pochodzi ze streszczenia strony; zweryfikować przed użyciem.

## Załączniki
- Pola: `id`, `filename`, `title?`, `description?` (alt), `content_type?`, `size`, `url`, `proxy_url`, `width?`, `height?`, `placeholder?` (thumbhash), `placeholder_version?`, `duration_secs?`, `waveform?` (base64), `flags?`.
- `proxy_url` działa tylko dla obrazów i wideo z określonymi `width`/`height`. W pozostałych przypadkach zwraca 415.
- Flagi:

  | Flaga | Bit |
  |---|---|
  | `IS_CLIP` | 1<<0 |
  | `IS_THUMBNAIL` | 1<<1 |
  | `IS_REMIX` | 1<<2 |
  | **`IS_SPOILER`** | **1<<3** |
  | `CONTAINS_EXPLICIT_MEDIA` | 1<<4 |
  | **`IS_ANIMATED`** | **1<<5** |
- Spoiler rozpoznajemy po fladze. Prefiks `SPOILER_` w nazwie pliku jest **[U]**.

## CDN i media proxy
- Hosty:
  - `cdn.discordapp.com`: oryginał,
  - `media.discordapp.net`: te same ścieżki, z transformacjami `width`, `height`, `format`, `quality`,
  - `images-ext-*.discordapp.net`: proxy obrazów z zewnętrznych embedów.
- **Podpisane URL-e:** parametry `ex` (wygaśnięcie, hex), `is` (wystawienie) i `hm` (podpis), ważne ok. 14 dni. Dotyczą tylko załączników. Awatary, emoji i naklejki nie wygasają.
- **Odświeżanie:** `POST /api/v9/attachments/refresh-urls` z `{"attachment_urls": [...]}` (1–50 URL-i) zwraca `{"refreshed_urls": [{"original","refreshed"}]}`. Używamy przy odpowiedzi 403 lub po wygaśnięciu.
- **Obrazy statyczne** (awatar, ikona, emoji): parametry `size` (potęga dwójki 16–4096), `quality` (`lossless`/`high`/`low`), `animated=true` (WebP). Hash zaczynający się od `a_` oznacza wersję animowaną. **[S]**

## Emoji i naklejki
- Emoji w treści: `<:nazwa:id>` (statyczne), `<a:nazwa:id>` (animowane).
- URL emoji: `https://cdn.discordapp.com/emojis/{id}.webp?size=48`, dla animowanych dodatkowo `&animated=true`.
- Unicode emoji: oficjalny desktop rysuje Twemoji. My na macOS używamy systemowych.
- Naklejki: `sticker_items` (`id`, `name`, `format_type`).

  | Format | Wartość | URL |
  |---|---|---|
  | PNG | 1 | `cdn…/stickers/{id}.png` |
  | APNG | 2 | `cdn…/stickers/{id}.png` |
  | LOTTIE | 3 | JSON, renderujemy później |
  | GIF | 4 | `media.discordapp.net/stickers/{id}.gif` |

## Embedy
- Pola:
  - `title`, `type`, `description` (markdown), `url`, `timestamp`, `color`,
  - `footer{text, icon_url, proxy_icon_url}`,
  - `image` / `thumbnail` / `video` jako `{url, proxy_url, width, height, content_type, placeholder}`,
  - `provider{name, url}`, `author{name, url, icon_url, proxy_icon_url}`,
  - `fields[{name, value, inline}]` (max 25).
- **Renderujemy według obecnych pól, nie według `type`.** Dokumentacja wprost mówi, że typy są luźno zdefiniowane.
- Typy: `rich`, `image`, `video`, `gifv` (animowany GIF jako wideo: `video.url`, zapętlone bez dźwięku), `link`, `article`, `poll_result`, `auto_moderation_message`.
- Embedy o tym samym `url` są deduplikowane. Dodatkowe obrazy z duplikatów tworzą siatkę w pierwszym embedzie.
- **Embedy linków przychodzą zwykle w `MESSAGE_UPDATE`** już po `MESSAGE_CREATE`. Wynika to z tego, że proxy rozwija link asynchronicznie. Dlatego `MESSAGE_UPDATE` musi aktualizować widok.
- Flaga wiadomości `SUPPRESS_EMBEDS` (1<<2) wyłącza embedy.
- **[U] Reguły oficjalnego klienta,** przyjęte przez nas jako założenia:
  - pasek koloru z lewej,
  - wiadomość będąca samym URL-em z embedem typu `image` lub `gifv` pokazuje tylko media, bez tekstu,
  - wideo z miniaturą (YouTube) pokazuje miniaturę z przyciskiem odtwarzania, który otwiera link,
  - maksymalne rozmiary: około 400×300 dla obrazów w embedach i 550×350 dla podglądu załączników,
  - miniatura `thumbnail` przy embedach typu `rich`/`article`/`link` wyświetla się w prawym górnym rogu (około 80×80).

## Reakcje, odpowiedzi, forwardy
- Reakcja: `count`, `count_details{normal, burst}`, `me`, `me_burst`, `emoji{id?, name?, animated?}`, `burst_colors`.
- Odpowiedź: `message_reference.type = 0`. Stan `referenced_message` rozróżniamy tak:
  - obecny: pokazujemy cytat,
  - `null`: oryginał usunięty,
  - brak pola: stan nieznany.
- Forward: `message_reference.type = 1` + `message_snapshots[0].message` (`content`, `attachments`, `embeds`, `sticker_items`, `timestamp`).

## Wiadomości systemowe i specjalne
- Typ 7 USER_JOIN: tekst wybierany jest z 13 wariantów według `timestamp_ms % 13`.
- Typy 24 (automod) i 46 (wynik ankiety): renderujemy `embeds[0]`.
- **Wiadomości głosowe:** flaga `IS_VOICE_MESSAGE` (1<<13) i jeden załącznik `audio/ogg` (Opus) z `duration_secs` i `waveform`. AVFoundation nie dekoduje Opusa, więc odtwarzanie dodamy później. Na razie pokazujemy waveform i czas.
- **Components v2:** flaga 1<<15 sprawia, że `content` i `embeds` nie działają. Typy:

  | Typ | Komponent |
  |---|---|
  | 17 | CONTAINER (`accent_color`) |
  | 10 | TEXT_DISPLAY (markdown) |
  | 9 | SECTION (+ `accessory`) |
  | 11 | THUMBNAIL |
  | 12 | MEDIA_GALLERY |
  | 13 | FILE (`attachment://nazwa`) |
  | 14 | SEPARATOR |
  | 1 | ACTION_ROW |
  | 2 | BUTTON |

  Nieznane typy pomijamy.

## Do zmierzenia na prawdziwych payloadach
Zachowanie embedów dla linków Tenor i YouTube, gołego URL-a obrazka i wiadomości będącej samym linkiem. Do tego to, czy `gifv.video.url` jest zawsze w formacie MP4.
