# Server settings

`PATCH /guilds/{id}` — the guild's name, images, description, moderation defaults,
notification defaults and preferred locale. Before this, `pc_account::Guild` carried only
`id`, `name`, `icon`, `roles`, `owner_id` and `unavailable`, so the client could show a
server but never edit one.

## Core

### `pc-account`

`Guild` gained thirteen fields:

| Field | Type | Notes |
|---|---|---|
| `verification_level` | `Option<u8>` | 0 none … 4 highest |
| `default_message_notifications` | `Option<u8>` | 0 all messages, 1 mentions |
| `explicit_content_filter` | `Option<u8>` | 0 disabled, 1 no-roles, 2 all |
| `afk_channel_id` | `Option<Snowflake>` | |
| `afk_timeout` | `Option<u32>` | seconds, one of the five presets |
| `system_channel_id` | `Option<Snowflake>` | |
| `system_channel_flags` | `Option<u8>` | bit 0 joins, bit 1 boosts |
| `mfa_level` | `Option<u8>` | 0 none, 1 elevated |
| `preferred_locale` | `Option<String>` | |
| `banner` | `Option<String>` | hash, not a URL |
| `splash` | `Option<String>` | hash, not a URL |
| `description` | `Option<String>` | |
| `features` | `Vec<String>` | |

`fn guild_settings(guild: &mut Guild, v: &Value)` folds a payload into the projection. It is
called from the `GUILD_CREATE | GUILD_UPDATE` arm and from the `READY` guild loop, so a
settings write and a gateway update land in the same place.

The numeric fields go through one `as_u64` table. The string fields use a `match v.get(key)`
that treats `Some(Null)` as *clear*, a string or number as *set*, and anything else as
*ignore* — a malformed value never wipes a stored one. `features` is read from a JSON array
of strings.

### `pc-http`

```rust
pub struct GuildPatch {
    pub name: Option<String>,
    pub icon: Option<Option<String>>,
    pub banner: Option<Option<String>>,
    pub splash: Option<Option<String>>,
    pub description: Option<Option<String>>,
    pub verification_level: Option<u8>,
    pub default_message_notifications: Option<u8>,
    pub explicit_content_filter: Option<u8>,
    pub afk_channel_id: Option<Option<Snowflake>>,
    pub afk_timeout: Option<u32>,
    pub system_channel_id: Option<Option<Snowflake>>,
    pub system_channel_flags: Option<u8>,
    pub mfa_level: Option<u8>,
    pub preferred_locale: Option<String>,
}

pub const AFK_TIMEOUTS: [u32; 5] = [60, 300, 900, 1800, 3600];
pub const MAX_GUILD_DESCRIPTION: usize = 300;

impl GuildPatch { pub fn body(&self) -> Result<serde_json::Value, Error>; }
pub async fn modify_guild(&self, guild: u64, patch: GuildPatch) -> Result<serde_json::Value, Error>;
```

The doubly-optional fields are how "leave it alone" and "clear it" stay distinct: `None`
omits the key, `Some(None)` sends `null`, `Some(Some(v))` sends the value.

`modify_guild` returns the raw response body rather than a typed guild, because
`pc_model::Guild` is only `id` + `name`; the FFI folds the body through the same
`GUILD_UPDATE` path the gateway uses.

Validation, all before transport:

| Rule | Error |
|---|---|
| name 2..=100 characters, no control characters | `InvalidName` |
| an image must start with `data:image/` | `InvalidImage` |
| description ≤ 300 characters, control characters other than `\n` rejected | `InvalidGuildSettings` |
| verification ≤ 4, notifications ≤ 1, filter ≤ 2, system flags ≤ 3, mfa ≤ 1 | `InvalidGuildSettings` |
| `afk_timeout` must be one of the five presets | `InvalidGuildSettings` |
| channel ids non-zero | `InvalidId` |
| locale through the existing `validate_locale` | `InvalidProfile` |
| an empty patch | `InvalidGuildSettings` |

## FFI

`core/crates/pc-ffi/src/guild_settings.rs`:

```rust
pub struct GuildSettingsView {   // uniffi::Record
    pub id: u64, pub name: String, pub owner_id: Option<u64>,
    pub icon_url: Option<String>, pub banner_url: Option<String>, pub splash_url: Option<String>,
    pub description: Option<String>,
    pub verification_level: Option<u8>, pub default_message_notifications: Option<u8>,
    pub explicit_content_filter: Option<u8>,
    pub afk_channel_id: Option<u64>, pub afk_timeout: Option<u32>,
    pub system_channel_id: Option<u64>, pub system_channel_flags: Option<u8>,
    pub mfa_level: Option<u8>, pub preferred_locale: Option<String>,
    pub features: Vec<String>,
}

pub struct GuildPatchView {      // uniffi::Record
    // every field above, plus a clear_* flag for each doubly-optional one
}

fn clearing<T>(value: Option<T>, clear: bool) -> Option<Option<T>>;
fn guild_patch(view: GuildPatchView) -> pc_http::GuildPatch;
fn guild_asset(kind: &str, guild: u64, hash: Option<&str>) -> Option<String>;
fn project_guild_settings(snapshot: &AccountSnapshot, guild: u64) -> Option<GuildSettingsView>;

impl PaneClient {
    pub fn guild_settings(&self, guild: u64) -> Option<GuildSettingsView>;   // sync, projection only
    pub async fn modify_guild(&self, guild: u64, patch: GuildPatchView) -> Result<GuildSettingsView, CoreError>;
}
```

`guild_settings` reads the projection and never touches the network, so opening the sheet is
free. `modify_guild` applies the response as a `GUILD_UPDATE` and pushes
`Change::AccountInvalidated`, so the rail and the member list see the new name.

`guild_asset` builds the CDN URL and drops anything that is not a hash, so a `data:` URI
echoed back by the server never becomes an image URL.

## Vanity URL

The vanity invite is a separate endpoint, so it has its own record and its own two routes.

```rust
// pc-http
pub struct GuildVanityUrl { pub code: Option<String>, pub uses: u64 }
pub const MIN_VANITY_CODE: usize = 3;
pub const MAX_VANITY_CODE: usize = 32;
fn validate_vanity_code(code: &str) -> Result<(), Error>;

impl HttpClient {
    pub async fn guild_vanity_url(&self, guild: u64) -> Result<GuildVanityUrl, Error>;
    pub async fn modify_guild_vanity_url(&self, guild: u64, code: &str) -> Result<GuildVanityUrl, Error>;
}

// pc-ffi
pub struct GuildVanityUrlView { pub code: Option<String>, pub uses: u64 }   // uniffi::Record
fn project_guild_vanity_url(value: &pc_http::GuildVanityUrl) -> GuildVanityUrlView;

impl PaneClient {
    pub async fn guild_vanity_url(&self, guild: u64) -> Result<GuildVanityUrlView, CoreError>;
    pub async fn modify_guild_vanity_url(&self, guild: u64, code: String) -> Result<GuildVanityUrlView, CoreError>;
}
```

`code` is `None` for a guild that never claimed one, and also for a guild without the
`VANITY_URL` feature — Discord answers `404` in both cases, so the two are indistinguishable
from the client's side.

`validate_vanity_code` rejects before the transport: lowercase ASCII letters, digits and
single hyphens only, no leading or trailing hyphen, no doubled hyphen, length 3 to 32. A
violation is `Error::InvalidInviteCode`, the same variant the invite routes use for a
malformed code. A zero guild id is `Error::InvalidId`.

## App

- `GuildSettings` and `GuildSettingsPatch` in `Models/DiscordModels.swift`. The patch carries
  a `clear*` flag per doubly-optional field, because a doubly optional cannot cross the FFI
  boundary; `isEmpty` mirrors the core's empty-patch rejection.
- `DiscordClientService.guildSettings(guild:)` and `modifyGuild(guild:patch:)`, with defaults
  `nil` and `throw MessageSearchError.notImplemented`.
- `AppModel.guildSettingsByGuild`, `guildSettingsError`, `isSavingGuildSettings`,
  `guildSettings(for:)` (caches a load) and `updateGuildSettings(_:guild:)` (folds the answer
  into the cache and renames the rail node in place, so a rename shows without a refresh).
- `GuildSettingsSheet` — 520 wide, a 340-point scroll area, five sections: identity (name,
  description, icon, banner, splash), moderation (verification, explicit filter, MFA),
  channels (default notifications, system channel, join/boost suppression, AFK channel and
  timeout), advanced (preferred locale, community note) and vanity. Images come from a file
  importer through `AvatarUpload.dataURI(for:)`.
- `GuildSettingsValidation` holds the client-side checks: name 2...100, description ≤ 300,
  the five AFK presets, `nearestTimeout` (snaps a server value to a preset so the picker
  always has a tag) and `timeoutTitle`.
- `GuildVanityURL` (`code`, `uses`, `url`, `isClaimed`) and `GuildVanityValidation.codeError`
  in `Models/DiscordModels.swift`. The validation mirrors the core rule so the sheet rejects
  a bad code without a round trip; the field lowercases as you type.
- `DiscordClientService.guildVanityURL(guild:)` and `modifyGuildVanityURL(guild:code:)`, with
  throwing defaults.
- `AppModel.vanityURLByGuild`, `vanityError`, `isSavingVanity`, `vanityURL(for:)` (caches a
  load) and `updateVanityURL(code:guild:)` (trims and lowercases before validating, then
  folds the answer into the cache).
- The vanity section of `GuildSettingsSheet` has its own **Claim** button rather than riding
  on the sheet's **Save**, because it is a different endpoint. It shows the full invite link
  with a **Copy** button and the use count once a code is claimed.
- `SidebarSheet.settings(Snowflake)` and a **Server Settings…** entry in the server menu.

## Tests

| Suite | Count |
|---|---|
| `pc-account` `fidelity_tests` | 5 new |
| `pc-http` | 4 new |
| `pc-ffi` `guild_settings::tests` | 7 new |
| `GuildSettingsTests` (Swift) | 16 |
| `pc-http` vanity | 2 new |
| `pc-ffi` vanity | 2 new |
| `VanityURLTests` (Swift) | 13 |

The FFI tests use a `SettingsHttp` fixture that echoes the request body back as a full guild
and rewrites any `data:` value to `"{key}hash"`, so the round trip is exercised without a
network.

## Not verified

- The sheet was never seen on screen — screen capture is unavailable in this environment, so
  layout, spacing, the file importer and the pickers are unconfirmed by eye.
- Nothing ran against a live Discord account. The route, the validation and the projection
  are exercised only against fake transports and the mock.
- The mock seeds the first guild in the rail as a community server with every field set and
  leaves the rest bare, so the sparse state is reachable; a created guild has no settings.
- `preferred_locale` is a free-text field validated by shape, not a picker over Discord's
  locale list.
- The sheet does not expose `features`, `owner_id` or the guild's roles.
- The vanity section never clears a code: the core accepts an empty `code` as a clear, but
  the sheet's **Claim** button is disabled while the field is empty, so clearing is only
  reachable through the core. A **Clear** control is the obvious next step.
- The mock seeds a claimed code on the first guild in the rail only, so the unclaimed state
  is reachable; a created guild reports no code.
