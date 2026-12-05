# Voice idle timeout

The account preference Discord groups under **Voice & Video** that disconnects the
account from voice after a period of inactivity. It lives in the `settings-proto/1`
blob, not in the legacy settings event, so it is read and written there.

## Where it sits in the blob

`GET /users/@me/settings-proto/1` returns `{ "settings": "<base64>", "out_of_date": bool }`.
The base64 value is a protobuf message:

| Outer tag | Meaning |
|---|---|
| 1 | data version, in its own submessage at tag 3 |
| 5 | `voice_and_video` subtree |

Inside the voice subtree:

| Tag | Meaning |
|---|---|
| 2 | another voice switch, carried through untouched |
| 6 | `afk_timeout`, a `UInt32Value` wrapper at tag 1, in **seconds** |

`out_of_date: true` means the blob is stale and is refused rather than read.

## Reading

`pc_http::voice_settings::VoiceSettings` carries two facts:

```rust
pub struct VoiceSettings {
    pub idle_timeout: Option<u32>,
    pub version: u64,
}
```

`idle_timeout` is `None` when the blob does not name one, which is not the same as zero.
A value outside `IDLE_TIMEOUT_SECS` (`60..=3600`) is read as `None` rather than failing the
read, so an account Discord set elsewhere still opens. A blob with no data version, a
duplicate version or voice subtree, an unparseable base64 value, or a missing `settings`
key is refused with `UnsupportedVoiceSettings`.

## Writing

A save never rebuilds the blob. It re-reads it, splices only tag 6 into the voice subtree,
and carries every other field through as raw bytes — the status, the folders, the other
voice switches, and anything this client does not model. The request body is

```json
{ "settings": "<base64>", "required_data_version": <version> }
```

The caller passes the timeout it read as `base`. A save whose base no longer matches the
current blob fails with `VoiceSettingsChanged` before any write, so a stale edit cannot
overwrite a change made on another device. A save that asks for the value already stored
returns without a request. The response is decoded and compared against what was asked
for; a response that does not confirm the change is reported rather than assumed to have
worked.

A value outside the range is refused with `InvalidVoiceSettings` before the transport is
touched.

## FFI

`VoiceSettingsView` is a `uniffi::Record` with `idle_timeout: Option<u32>` and
`version: u64`. `PaneClient` exposes `voice_settings()` and
`save_voice_idle_timeout(base, seconds)`.

## App

`VoiceSettings` mirrors the record and carries `idleTimeoutRange`, the range the pane
offers. `AppModel.loadVoiceSettings` / `saveVoiceIdleTimeout` drive the control, applying
the edit optimistically and restoring the previous shape when the save is refused.

`VoiceVideoPane` gained an **Idle timeout** section: a picker of whole minutes (1, 5, 15,
30, 60) plus whatever the account already holds, so a value set on another device is shown
rather than silently dropped, and its own save button because it is a separate route from
the local device settings in the rest of the pane.

The **Microphone Test** shows the input level for the selected device and reflects the input
volume slider. Capture starts after an explicit click and microphone permission. Stopping the
test, switching the input or settings section, closing the window, or joining a call releases
capture. The meter is local and stores no audio.

## Tests

| Crate / suite | Coverage |
|---|---|
| `pc-http` | the read reporting the timeout and its version; a save reading first and patching only tag 6 while tag 2 survives; a save Discord ignores being reported; an unchanged value not being patched again; a stale base refused with no write; a value outside the range refused before the transport; an out-of-range value on the wire reading as unset; a blob with no version, an `out_of_date` flag, bad base64 or no `settings` key being refused; `valid()` rejecting a version above the wire field |
| `pc-ffi` | the round trip through the settings blob, the stale-base refusal, and the range refusal |
| `VoiceSettingsModelTests` | the seeded read, a save bumping the version, a refused save restoring the previous shape, a save before the first read, an out-of-range save, a bare service surfacing the read failure, and the range matching what the pane offers |

## Not verified

- Nothing ran against a live Discord account. The route, the wire shape and the version
  guard are exercised only against fake transports and the mock client.
- The section was never seen on screen: screen capture is unavailable in this environment,
  so the picker, the note and the save button are unconfirmed.
- Only tag 6 is written. The other voice switches in the same subtree are read past and
  carried through, never edited.
- The range `60..=3600` is what the client offers, not a bound Discord documented.
