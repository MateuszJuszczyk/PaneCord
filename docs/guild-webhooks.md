# Webhooki serwera

Webhook dało się wcześniej utworzyć i usunąć tylko w kanale, w którym powstał. Nie było
listy webhooków całego serwera ani sposobu, żeby zmienić nazwę albo przenieść webhook do
innego kanału — jedynym wyjściem było usunięcie i utworzenie od nowa, co zmieniało token.

Ta partia dodaje dwie brakujące trasy Discorda i arkusz serwera nad nimi.

## Rdzeń (`pc-http`)

```rust
pub struct Webhook {
    pub id: Snowflake,
    pub name: Option<String>,
    pub channel_id: Option<Snowflake>,
    /// Set on the guild-wide list, where a webhook may belong to any channel.
    pub guild_id: Option<Snowflake>,
    pub token: Option<String>,
    pub avatar: Option<String>,
    pub user: Option<pc_model::User>,
    pub application_id: Option<Snowflake>,
}

pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<Webhook>, Error>
pub async fn modify_webhook(
    &self,
    webhook: u64,
    name: Option<String>,
    channel: Option<u64>,
    avatar: Option<String>,
) -> Result<Webhook, Error>
```

`guild_webhooks` to `GET /guilds/{guild}/webhooks`. `modify_webhook` to
`PATCH /webhooks/{webhook}` i wysyła wyłącznie pola, które podano — brak pola znaczy
„zostaw bez zmian”, a nie „wyczyść”. `channel_id` jedzie jako string, bo Discord tak
przyjmuje identyfikatory w tym ciele.

Walidacja przed transportem:

| Wejście | Wynik |
|---|---|
| `guild == 0` | `Error::InvalidId` |
| `webhook == 0` | `Error::InvalidId` |
| `channel == Some(0)` | `Error::InvalidId` |
| `name == Some("")` po przycięciu | `Error::InvalidName` |
| `name` dłuższe niż 80 znaków | `Error::InvalidName` |
| `avatar == Some("")` | `Error::InvalidImage` |
| wszystkie trzy pola puste | `Error::InvalidName` |

Ostatni wiersz jest po to, żeby `PATCH` z pustym ciałem nie poleciał: Discord odpowiada na
niego błędem, a klient nie ma czego pokazać.

## Mostek (`pc-ffi`)

```rust
pub struct WebhookView {
    pub id: u64,
    pub name: String,
    pub channel_id: u64,
    pub guild_id: Option<u64>,
    pub token: Option<String>,
    pub avatar_url: Option<String>,
    pub user: Option<AccountUser>,
    pub application_id: Option<u64>,
}

pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<WebhookView>, CoreError>
pub async fn modify_webhook(
    &self,
    webhook: u64,
    name: Option<String>,
    channel: Option<u64>,
    avatar: Option<String>,
) -> Result<WebhookView, CoreError>
```

`project_webhook` wypełnia `guild_id` z `Webhook::guild_id`, więc lista serwera i lista
kanału różnią się tylko tym polem.

## Aplikacja

```swift
// DiscordClientService
func guildWebhooks(guild: Snowflake) async throws -> [Webhook]
func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?, avatar: String?) async throws -> Webhook

// AppModel
public private(set) var guildWebhooksByGuild: [Snowflake: [Webhook]]
public func loadGuildWebhooks(guild: Snowflake) async
public func modifyWebhook(_ webhook: Snowflake, guild: Snowflake, name: String?,
                          channel: Snowflake?, avatar: String?) async
```

`Webhook` niesie `guildID: Snowflake?`. Obie metody usługi mają domyślne implementacje
rzucające `MessageSearchError.notImplemented`, więc każdy inny konformans działa bez zmian.

`AppModel.modifyWebhook` podmienia wiersz w `guildWebhooksByGuild` na odpowiedź rdzenia i
czyści cały `webhooksByChannel`, bo przeniesienie unieważnia listę i starego, i nowego
kanału. Czyszczenie jest grubsze niż potrzebne, ale arkusz kanału i tak czyta listę przy
każdym otwarciu.

`MockDiscordClient` składa listę serwera z list wszystkich kanałów i wypełnia `guildID`.
`modifyWebhook` przenosi webhook między kanałami, odrzuca nieznany kanał, zerowe ID i pustą
nazwę.

## UI

Nowy arkusz **Webhooks…** w menu serwera (`GuildWebhooksView`) listuje webhooki wszystkich
kanałów z nazwą kanału pod nazwą webhooka. Każdy wiersz ma ołówek otwierający
`GuildWebhookEditView` (nazwa + picker kanału docelowego) i kosz z potwierdzeniem. Token
jest zamaskowany do ostatnich czterech znaków, z kontrolką odsłonięcia.

Pole nazwy w arkuszu edycji przechodzi przez `WebhookDraft.validate`, więc pusta nazwa i
nazwa dłuższa niż 80 znaków są odrzucane przed wywołaniem usługi. Zapis bez zmiany wysyła
`nil` w obu polach, czyli żądanie bez ciała, którego rdzeń i tak by nie wysłał.

## Czego nie ma

- **Nic nie sprawdzono na żywym koncie.** Trasy, projekcja i mapowanie błędów są
  przećwiczone wyłącznie na atrapie transportu i na mocku.
- **UI nie jest zweryfikowane wizualnie.** Zrzuty ekranu są w tym środowisku zablokowane,
  więc układ arkusza, szerokości i picker kanału są niepotwierdzone poza kompilacją.
- **Brak wyboru avatara.** `modify_webhook` przyjmuje `avatar` jako data URI, ale arkusz
  nigdy go nie wysyła — nie ma pickera obrazu.
- **Token jest poświadczeniem.** Jest przenoszony, żeby UI mogło zbudować URL webhooka, i
  nigdy nie trafia do logu ani do komunikatu błędu; w wierszu jest domyślnie zamaskowany.
- **Kanały docelowe to tekst, ogłoszenia i forum.** Wątki i kanały głosowe nie są
  oferowane, bo Discord nie przyjmuje tam webhooka.
- **Brak tworzenia z poziomu serwera.** Arkusz serwera tylko listuje, edytuje i usuwa;
  nowy webhook nadal powstaje w arkuszu kanału, bo trasa tworzenia jest przypisana do
  kanału.
