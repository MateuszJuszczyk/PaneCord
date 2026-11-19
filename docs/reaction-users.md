# Lista reagujących

Reakcja niosła tylko licznik i flagę „to moja”. Nie było sposobu, żeby zobaczyć, kto się
pod nią kryje — Discord ma na to osobną trasę, której rdzeń nie miał.

Ta partia dodaje odczyt listy reagujących.

## Rdzeń (`pc-http`)

```rust
pub async fn reaction_users(
    &self,
    channel: u64,
    message: u64,
    emoji: String,
    after: Option<u64>,
    limit: u32,
) -> Result<Vec<pc_model::User>, Error>
```

`GET /channels/{channel}/messages/{message}/reactions/{emoji}?limit={limit}` plus
`&after={after}`, gdy podano kursor. Discord zwraca najnowszych pierwszych, więc `after`
stronicuje w głąb listy.

Kodowanie emoji było wcześniej wklejone w `set_reaction`; teraz obie trasy wołają wspólne
`encode_emoji`, bo zapis i odczyt muszą kodować identycznie. Surowe Unicode i `name:id`
przechodzą tę samą regułę.

Walidacja przed transportem: zerowy kanał, zerowa wiadomość, puste emoji, `limit` poza
`1..=100` i `after == Some(0)` to `Error::InvalidId`.

## Mostek (`pc-ffi`)

```rust
pub async fn reaction_users(
    &self,
    channel: u64,
    message: u64,
    emoji: String,
    after: Option<u64>,
    limit: u32,
) -> Result<Vec<AccountUser>, CoreError>
```

Rzutowanie to `AccountUser::from`, czyli ten sam kształt, którego używa projekcja konta:
`display_name` spada do `username`, gdy Discord nie podał nazwy globalnej, a avatar jest
liczony z hasha.

## Aplikacja

```swift
// DiscordClientService
func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                   after: Snowflake?, limit: Int) async throws -> [User]

// ChannelTimeline
public func reactionUsers(message id: Snowflake, reaction: Reaction,
                          after: Snowflake? = nil, limit: Int = 100) async -> [User]
```

`CoreDiscordClient` powtarza walidację i składa emoji tak samo jak `setReaction`, więc
reakcja własna i reakcja custom idą tą samą drogą. `ChannelTimeline.reactionUsers` zeruje
`lastError` przed żądaniem i ustawia go po porażce, zwracając pustą listę — arkusz pokazuje
wtedy komunikat zamiast kręcić spinnerem.

`MockDiscordClient` nie ma członkostwa per reakcja, więc odpowiada kontem, gdy reakcja jest
własna, i autorem wiadomości w przeciwnym razie. To wystarcza, żeby przećwiczyć stany
pusty, jednowierszowy i stronicowanie.

## UI

Pigułka reakcji ma w menu kontekstowym pozycję **Kto zareagował…**, która otwiera popover
przypięty do pigułki: emoji w nagłówku, lista nazw, znacznik bota jako ikona z podpowiedzią
i znacznik **Ty** przy własnym wierszu. Kliknięcie pigułki nadal przełącza reakcję — lista
jest osobną pozycją, bo przełączanie jest znacznie częstsze.

Popover stronicuje. `ReactionUserPage` czyta jedną odpowiedź: pełna strona (100 wpisów)
znaczy, że może być następna, krótsza jest ostatnia, a kursorem jest **ostatni** wiersz
strony, nie największy identyfikator. Przycisk **Wczytaj więcej** dociąga kolejną stronę od
tego kursora i dokleja ją do listy, pomijając użytkownika, którego lista już ma — Discord
potrafi powtórzyć osobę między stronami, gdy reakcja zmieni się w trakcie czytania, a
powtórzony identyfikator zepsułby tożsamość wierszy.

## Czego nie ma

- **Nic nie sprawdzono na żywym koncie.** Trasa, projekcja i mapowanie błędów są
  przećwiczone wyłącznie na atrapie transportu i na mocku.
- **UI nie jest zweryfikowane wizualnie.** Zrzuty ekranu są w tym środowisku zablokowane,
  więc popover, jego szerokość i zachowanie w wierszu tabeli są niepotwierdzone poza
  kompilacją.
- **Znacznik „Ty” pochodzi z lokalnego konta, nie z odpowiedzi.** Discord nie mówi na tej
  liście, kto jest kim; popover porównuje identyfikatory z zalogowanym członkiem.
- **Stronicowanie idzie tylko w jedną stronę.** Nie ma powrotu do poprzedniej strony ani
  skoku na koniec; lista rośnie w dół.
- **Mock nie modeluje prawdziwego członkostwa.** Lista z mocka to konto plus autor, nie
  zbiór osób, które faktycznie kliknęły.
