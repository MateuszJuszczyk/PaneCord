# Privacy and safety settings

The account preferences Discord groups under **Privacy & Safety**, carried from the
gateway and the settings route through `pc-account`, `pc-http`, `pc-ffi` and the
`PrivacyPane` sheet in the settings window.

## What the core stores

`pc_account::UserSettings` gained sixteen fields. Every one is `Option`, so a
preference the gateway has not reported stays unknown rather than taking a default:

| Field | Type | Meaning |
|---|---|---|
| `explicit_content_filter` | `Option<u8>` | 0 off, 1 members without roles, 2 all messages |
| `friend_source_flags` | `Option<FriendSourceFlags>` | who may send a direct message |
| `default_guilds_restricted` | `Option<bool>` | block DMs from members of new servers |
| `restricted_guilds` | `Option<Vec<u64>>` | the guilds whose members cannot DM |
| `allow_accessibility_detection` | `Option<bool>` | let apps detect a screen reader |
| `detect_platform_accounts` | `Option<bool>` | let apps detect the platform |
| `passwordless` | `Option<bool>` | sign in without a password |
| `contact_sync_enabled` | `Option<bool>` | sync contacts from the device |
| `activity_joining_restricted` | `Option<bool>` | friends may join the activity |
| `view_nsfw_guilds` | `Option<bool>` | show age-restricted servers |
| `view_nsfw_commands` | `Option<bool>` | show age-restricted commands |
| `developer_mode` | `Option<bool>` | developer mode |
| `disable_games_tab` | `Option<bool>` | hide the games tab |
| `enable_tts_command` | `Option<bool>` | allow `/tts` |
| `stream_notifications_enabled` | `Option<bool>` | stream notifications |
| `show_current_game` | `Option<bool>` | show the game being played |

`FriendSourceFlags` is one object on the wire, so the three toggles travel together:

```rust
pub struct FriendSourceFlags {
    pub all: bool,
    pub mutual_guilds: bool,
    pub mutual_friends: bool,
}
```

`parse` reads a missing key as `false` and a payload that is not an object as
nothing at all, so a malformed value leaves the stored flags alone. `body` writes
the same three keys back.

## Reading

`fn user_settings(s: &mut AccountSnapshot, v: &Value)` is the single reader for both
`READY` and `USER_SETTINGS_UPDATE`. An omitted key leaves the stored preference
alone; a supplied key of the wrong type is ignored rather than treated as a reset.
Two fields are validated on the way in:

- `explicit_content_filter` is clamped to `<= 2`, so a level of 3 or more is dropped.
- `restricted_guilds` is read as a JSON array of **string** ids. Entries that are not
  strings, do not parse as `u64`, or are zero are dropped; the rest are kept in the
  order the server sent them.

## Writing

`pc_http::UserSettingsPatch` carries the same sixteen fields and builds the `PATCH
/users/@me/settings` body. The thirteen booleans join the existing
`for (key, value)` table, so a `None` field is simply absent from the body.

Three validations run before the transport:

| Rule | Error |
|---|---|
| `explicit_content_filter > 2` | `InvalidProfile` |
| `restricted_guilds` longer than `MAX_RESTRICTED_GUILDS` (200) | `InvalidProfile` |
| `restricted_guilds` containing zero or a duplicate | `InvalidProfile` |

`restricted_guilds` is serialized as an array of string ids, matching what the
gateway sends. An empty list is valid and clears the selection.

## FFI

`FriendSourceFlagsView` is a `uniffi::Record` with the three booleans.
`UserSettingsPatch` and `UserSettingsView` both gained the sixteen fields;
`UserSettingsView.restricted_guilds` is a plain `Vec<u64>` because the projection
has no way to express "not reported" for a list, and an empty list reads the same as
no restricted guilds.

## App

`AccountSettingsPatch` and `UserSettings` mirror the FFI records, and
`UserSettings.merging(_:)` folds every new field so a service without a projection
still shows the write. `MockDiscordClient` stores the patch and reports it back
through `userSettings()`.

`PrivacyPane` is a new tab in the settings window, next to **My Account**. It groups
the controls as Discord does:

- **Privacy** — the explicit-content-filter picker, accessibility detection, platform
  detection, contact sync, activity joining and passwordless.
- **Direct messages** — the three friend-source toggles.
- **Server direct messages** — `default_guilds_restricted` and a checkbox list of the
  guilds in the rail, with a count against the 200 cap.
- **Content** — the two NSFW toggles.
- **Advanced** — developer mode, games tab, `/tts`, stream notifications and the
  current-game toggle.

`RestrictedGuilds.toggling(_:in:)` keeps the selection sorted numerically and refuses
to grow past the cap rather than silently dropping an entry.

## Tests

| Crate / suite | Coverage |
|---|---|
| `pc-account` | each new preference from `READY`; the filter clamp; friend-source parsing including an empty object; `restricted_guilds` dropping zero, non-numeric and non-string entries; an update overwriting only supplied keys; malformed values keeping the stored ones |
| `pc-http` | the exact PATCH body with all sixteen fields; an empty `restricted_guilds`; rejection of a filter above 2, a zero id, a duplicate and a list over the cap, with no request reaching the transport |
| `pc-ffi` | the projection carrying every field from a `READY` payload |
| `AccountPreferencesTests` | the mock round-trip, a privacy-only patch not being empty, `merging` folding every field, and the projection mapping every field |
| `RestrictedGuildsTests` | numeric ordering, removal, involution, the cap, and flattening folders in rail order |

## Not verified

- Nothing ran against a live Discord account. The routes, the record projection and
  the error mapping are exercised only against fake transports and the mock client.
- The pane was never seen on screen: screen capture is unavailable in this
  environment, so the layout, the checkbox list height and the picker are unconfirmed.
- `restricted_guilds` is assumed to be an array of string ids on the wire, which the
  gateway's own payloads show but no live `PATCH` confirmed.
- The pane sends every field on every save, so a preference the core never reported is
  written with the pane's default rather than left alone.

## Message requests

The private-channel projection uses Discord's `is_message_request` flag. A one-to-one
DM with no friendship can still send messages. For a flagged request, accepting records
consent on that channel and leaves the friends list alone.

The acceptance route matches [Serein's client implementation](https://github.com/ViceVerse-cz/Serein/blob/912dba1f92786338b195879ea7185eefcd020d3e/crates/discord-api/src/user_actions.rs#L295-L308)
and is covered by local HTTP and gateway fixtures. Live interoperability remains unverified.

### Request settings

`filter_requests` and `unfiltered_guilds` are not in the legacy event at all. Discord moved
them into the `settings-proto/1` payload, so they are read and written there instead of
through `PATCH /users/@me/settings`.

#### Reading

`GET /users/@me/settings-proto/1` returns `{ "settings": "<base64>", "out_of_date": bool }`.
The base64 value is a protobuf message. Two fields matter:

| Outer tag | Meaning |
|---|---|
| 1 | data version, in its own submessage at tag 3 |
| 8 | privacy subtree |

Inside the privacy subtree:

| Tag | Meaning |
|---|---|
| 16 | `unfiltered_guilds`, repeated fixed64, packed or unpacked |
| 17 | `filtered_requests`, a `UInt32Value` wrapper; non-zero means filtered |

`out_of_date: true` means the blob is stale and is refused rather than read. The guild list
is sorted, deduplicated and stripped of zero ids on read, because the payload is not trusted
to have written it that way.

#### Writing

A save never rebuilds the blob. It re-reads it, splices only tags 16 and 17 into the privacy
subtree, and carries every other field through as raw bytes — the status, the folders, the
game-DM switches, and anything this client does not model. The request body is

```json
{ "settings": "<base64>", "required_data_version": <version> }
```

The version is the one from the read. Discord rejects a write built on a stale version, and
the client refuses one too: the caller passes the shape it edited, and a save whose base no
longer matches the current blob fails with `PrivacySettingsChanged` before any write. The
response is decoded and compared against what was asked for; a response that does not
confirm the change is reported rather than assumed to have worked.

`pc_http::privacy_settings` owns the wire work, `pc_ffi::privacy_settings` projects it as
`PrivacySettingsView`, and `AppModel.loadPrivacySettings` / `savePrivacySettings` drive the
pane. The pane's requests section has its own save button because it is a separate route
from the profile patch, so a failure there cannot undo the rest of the pane.

### Not verified, for this part

- Nothing ran against a live Discord account; the routes, the wire shape and the version
  guard are exercised only against fake transports and the mock client.
- The requests section was never seen on screen.
- Only these two fields are written. The `spam_filter` level (text tag 27) is read but not
  written, and the rest of the pane still goes through the legacy profile patch.
