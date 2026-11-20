# Tagi forum

Forum miało tagi tylko do odczytu: `forum_details` zwracało `available_tags`, a post dało
się otagować i przetagować. Nie było sposobu, żeby tag utworzyć, zmienić mu nazwę, zmienić
kolejność, usunąć go ani oznaczyć jako tylko dla moderacji.

Ta partia dodaje zapis całego zestawu tagów.

## Rdzeń (`pc-http`)

```rust
pub struct ForumTag {
    pub id: pc_model::Snowflake,
    pub name: String,
    pub moderated: bool,
    pub emoji_id: Option<pc_model::Snowflake>,
    pub emoji_name: Option<String>,
}

/// One tag as the client sends it. `id` is absent for a tag Discord has not created yet.
pub struct ForumTagInput {
    pub id: Option<u64>,
    pub name: String,
    pub moderated: bool,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}

pub const MAX_FORUM_TAGS: usize = 20;
pub const MAX_FORUM_TAG_NAME: usize = 20;
pub const MAX_FORUM_TAG_EMOJI_NAME: usize = 32;

pub async fn set_forum_tags(
    &self,
    channel: u64,
    tags: &[ForumTagInput],
) -> Result<Vec<ForumTag>, ThreadActionError>
```

Discord nie ma trasy na pojedynczy tag, więc zmiana nazwy, kolejności, dodanie i usunięcie
to jedno `PATCH /channels/{channel}` z całym `available_tags`. Tag bez `id` jest nowy i
dostaje identyfikator w odpowiedzi; tag pominięty w żądaniu znika.

Walidacja przed transportem:

| Wejście | Wynik |
|---|---|
| `channel == 0` | `InvalidInput` |
| więcej niż 20 tagów | `InvalidInput` |
| nazwa pusta po przycięciu | `InvalidInput` |
| nazwa dłuższa niż 20 znaków | `InvalidInput` |
| `id == Some(0)` | `InvalidInput` |
| dwie nazwy identyczne po przycięciu | `InvalidInput` |
| dwa razy to samo `id` | `InvalidInput` |
| `emoji_id` i `emoji_name` naraz | `InvalidInput` |
| `emoji_id == Some(0)` | `InvalidInput` |
| `emoji_name` pusta po przycięciu | `InvalidInput` |
| `emoji_name` dłuższa niż 32 znaki | `InvalidInput` |

Nazwy są przycinane przed porównaniem i przed wysłaniem, więc `" Help "` i `"Help"` to
kolizja, a do Discorda jedzie `"Help"`.

## Mostek (`pc-ffi`)

```rust
pub struct ForumTagView {
    pub id: u64, pub name: String, pub moderated: bool,
    pub emoji_id: Option<u64>, pub emoji_name: Option<String>,
}
pub struct ForumTagInput {
    pub id: Option<u64>, pub name: String, pub moderated: bool,
    pub emoji_id: Option<u64>, pub emoji_name: Option<String>,
}

pub async fn set_forum_tags(
    &self,
    guild: u64,
    channel: u64,
    tags: Vec<ForumTagInput>,
) -> Result<Vec<ForumTagView>, CoreError>
```

Mostek czyta najpierw `forum_details`, żeby odrzucić kanał z innej gildii, zanim poleci
`PATCH`. Odpowiedź jest mapowana na `ForumTagView` bez dodatkowej walidacji, bo Discorda
jest jedynym autorem identyfikatorów.

## Aplikacja

```swift
// ForumClientService
func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag]

// ForumModel
func replaceTags(_ drafts: [ForumTagDraft]) async -> Bool
```

`ForumTagDraft` niesie `id: UInt64?`, `name`, `moderated`, `emojiID: UInt64?` i
`emojiName: String?`. `ForumTagRules.validate` przycina nazwy i emoji, i odrzuca zbiór,
który Discord by odrzucił, zwracając przycięte drafty — dzięki temu wysyłane jest
dokładnie to, co przeszło walidację. `CoreDiscordClient` woła walidację jeszcze raz przed
mostkiem, więc oba wejścia są pokryte.

`ForumTagRules.parseEmoji(_:)` czyta pole emoji wiersza: puste to brak emoji, same cyfry to
`ForumTagEmoji.custom(id)`, cokolwiek innego to `ForumTagEmoji.unicode(name)`. Zero jako
identyfikator i nazwa dłuższa niż 32 znaki są odrzucane. `ForumTag.emoji` oddaje to samo w
postaci nadającej się do rysowania: `imageURL` dla własnego emoji (CDN, `size=32`) i nil dla
unicode, który rysuje się jako tekst.

`ForumModel.replaceTags` podmienia `details` na odpowiedź i przycina filtr tagów
(`ForumTagFilter.prune`), bo filtr mógł wskazywać tag, który właśnie zniknął.

`MockDiscordClient` trzyma nadpisania per kanał, nadaje nowym tagom identyfikatory i
odrzuca `id`, którego kanał nie zna.

## UI

`ForumTagManagementSheet` otwiera się przyciskiem **Tagi…** w nagłówku forum, widocznym
tylko przy `MANAGE_CHANNELS` w gildii. Lista wierszy ma pole **Emotikona** (56 punktów),
pole nazwy, checkbox **Tylko moderacja** i kosz; **Dodaj tag** dokłada wiersz, a licznik
pokazuje `n z 20`. Zapis jest jeden — cały zbiór jedzie w jednym żądaniu — i arkusz zamyka
się tylko po potwierdzeniu przez usługę.

`ForumTagChip` rysuje emoji i nazwę razem i jest używany w trzech miejscach: w filtrze nad
listą postów, w wyborze tagów przy tworzeniu posta i w arkuszu przetagowania. Emoji jest
dekoracyjne — etykieta dostępności to sama nazwa tagu — a własne emoji, które jeszcze się
nie wczytało, zostawia puste miejsce zamiast ramki, żeby chip nie skakał.

Uprawnienie jest czytane z bitfieldy ról gildii, nie z nadpisań kanału, z tego samego
powodu co `moderationPermissions`: aplikacja nie cache'uje nadpisań.

## Czego nie ma

- **Nic nie sprawdzono na żywym koncie.** Trasa, projekcja i mapowanie błędów są
  przećwiczone wyłącznie na atrapie transportu i na mocku.
- **UI nie jest zweryfikowane wizualnie.** Zrzuty ekranu są w tym środowisku zablokowane,
  więc układ arkusza, szerokości pól i checkbox są niepotwierdzone poza kompilacją.
- **Emoji wpisuje się tekstem.** Wiersz ma pole **Emotikona**: same cyfry to
  identyfikator własnego emoji, cokolwiek innego to emoji unicode. Nie ma wyboru z listy
  emoji serwera ani z palety systemowej, więc własne emoji trzeba wkleić jako identyfikator.
- **Brak zmiany kolejności przeciąganiem.** Kolejność to kolejność wierszy na liście, więc
  przeniesienie tagu wymaga usunięcia go i dodania na końcu — co zmienia jego
  identyfikator i zrywa przypisania w istniejących postach.
- **Brak uprawnienia na poziomie kanału.** Członek, który dostał `MANAGE_CHANNELS` tylko
  nadpisaniem kanału, nie zobaczy przycisku.
- **Zapis nadpisuje cały zbiór.** Dwie osoby edytujące tagi równocześnie nadpiszą się
  nawzajem; ostatni zapis wygrywa, bo Discord nie ma wersjonowania tego zasobu.

## Reordering (2026-11-18)

Discord has no per-tag route, so the order of the `available_tags` array the client sends
is the order the tags appear in. `ForumTagOrder` holds the pure part:

```swift
public enum ForumTagOrder {
    public static func move<T>(_ items: [T], from: Int, to: Int) -> [T]
    public static func move<T: Identifiable>(_ items: [T], id: T.ID, to: Int) -> [T]
    public static func canMove(_ index: Int, in count: Int, up: Bool) -> Bool
}
```

`move` clamps nothing and traps nothing: an index outside the list, or a move onto itself,
returns the list unchanged, so a stale row cannot crash the sheet. `canMove` reports
whether a row has a neighbour in that direction, which is what disables the first row's up
button and the last row's down button.

The id overload exists for drag. A drag carries the row's `UUID`, not its index, so a row
deleted or reordered while the pointer is down cannot move the wrong element: an unknown id
returns the list unchanged. It resolves the id to an index and delegates to the index
overload, so both paths share one definition of "move".

Each row carries a grip on the left and the two-button chevron column beside it. The grip
is `.onDrag` and the row is the `.onDrop` target, so the same reorder is reachable by
pointer and by keyboard. The move is applied on drop rather than on hover, so the list does
not shuffle under the pointer. A reorder is saved with the rest of the set, since every
edit is one `PATCH`.

Neither the grip nor the chevron column has been checked visually, and the drag gesture has
not been exercised: the tests cover `ForumTagOrder` only, not the SwiftUI drop path.
