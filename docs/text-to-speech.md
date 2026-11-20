# Text-to-speech messages

Discord's `/tts` command sends a message with `tts: true`, and receiving clients
speak the body instead of only drawing it. The account can switch the command off
with `enableTtsCommand`. PaneCord had neither the flag nor the command, and stored
`enableTtsCommand` without reading it.

**Status: implemented, offline-tested, not verified against a live account.**
The field name is the one the official client sends. Nothing was spoken on a real
session — screen capture and audio capture are unavailable in this environment.

## Behaviour

| `enableTtsCommand` | Composer body | Result |
|---|---|---|
| `true` or unreported | `/tts hello` | sends `hello` with `tts: true` |
| `false` | `/tts hello` | sends `/tts hello` as ordinary text |
| either | `/ttsfoo` | ordinary text, the prefix is not a whole word |
| either | `/tts` alone | nothing is sent |

An unreported flag allows the command, matching the official client's default.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `pc-http` | `send_message(…, silent, tts)` | `apply_tts` sets `"tts": true`; a normal message omits the field rather than sending `false` |
| `pc-http` | `send_message_with_attachments(…, silent, tts)` | the multipart payload carries the same field |
| `pc-http` | `send_message_with_uploaded_attachments(…, silent, tts)` | the staged path carries it too |
| `pc-ffi` | `send_chat_message(…, silent, tts)` and both attachment senders | pass the flag through |
| `PaneCordKit` | `MessageDraft.tts` | carried on the draft, so a retry keeps the flag |
| `PaneCordKit` | `MessageDraft.splitTTSPrefix(_:)` | strips a leading `/tts` whole word |
| `ChannelTimeline` | `send(…, ttsAllowed:)` | splits the prefix only when the account allows it |
| `ChatView` | composer | passes `userSettings?.enableTtsCommand ?? true` |

The prefix composes with `@silent`: `@silent /tts hello` sends `hello` both silent
and spoken. `@silent` is stripped first, then `/tts`.

## Why the prefix, not a slash-command entry

`/tts` is a built-in, not a registered application command, so it does not belong
in the slash-command suggestion list that the gateway fills. Typing it is the
whole interface, which is also how the official client treats it.

## Not covered

- **Incoming TTS is not spoken.** The projected `Message` carries no `tts` field,
  so PaneCord cannot tell a spoken message from a drawn one and never plays audio.
  Adding it needs a core projection change first.
- **The three attachment senders take eight arguments**, so each carries
  `#[allow(clippy::too_many_arguments)]`, matching the other wide senders in
  `pc-http`.
- Nothing was verified against a live account; the field name comes from the
  official client, not from a captured session.
- The UI was never visually verified, and no audio was ever produced.
