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
| `pc-model` | `Message.tts` | read from the wire, defaulting to false |
| `pc-ffi` | `MessageView.tts` | projected through |
| `PaneCordKit` | `MessageDraft.tts` | carried on the draft, so a retry keeps the flag |
| `PaneCordKit` | `MessageDraft.splitTTSPrefix(_:)` | strips a leading `/tts` whole word |
| `ChannelTimeline` | `send(…, ttsAllowed:)` | splits the prefix only when the account allows it |
| `ChatView` | composer | passes `userSettings?.enableTtsCommand ?? true` |
| `SpokenMessage` | gate | decides whether an incoming message is read, and what it says |
| `AppModel` | `announceSpoken(_:)` | records the id and hands the words to `speech` |
| `AppSession` | `.messages` batch | reads each upsert after the row is in place |
| `SpeechSynthesizer` | `AVSpeechSynthesizer` | one voice, replacing whatever was reading |

The prefix composes with `@silent`: `@silent /tts hello` sends `hello` both silent
and spoken. `@silent` is stripped first, then `/tts`.

## Reading incoming messages

A message is read when all of these hold: the account allows the command, the
message belongs to the selected channel, any age interstitial has been
acknowledged, the message carries `tts`, it has been delivered, its author is
not the signed-in account, its body has something a voice can say, and it has
not been read already. `AppModel.spokenMessages` remembers IDs for the session
so edits and repeated deliveries stay silent. Ending the session stops playback.

`SpokenMessage.text(for:)` cleans the body before it reaches the voice:

| Input | Read as |
|---|---|
| `<:party:123>` / `<a:dance:123>` | `party` / `dance` |
| `<@123>`, `<@!123>`, `<@&123>`, `<#123>` | nothing |
| runs of whitespace | one space |
| markdown punctuation | left alone |

Mention tokens are dropped rather than read as digits, because the name table
lives in the view and the voice has no access to it. Markdown is left alone
because the synthesizer already ignores punctuation and stripping it would
mangle code and URLs.

The row draws a small `TTS` chip before the body, so a spoken message is
recognisable without hearing it.

## Why the prefix, not a slash-command entry

`/tts` is a built-in, not a registered application command, so it does not belong
in the slash-command suggestion list that the gateway fills. Typing it is the
whole interface, which is also how the official client treats it.

## Not covered

- **Only the selected channel is read.** The gateway batch is applied to the
  selected timeline, so a spoken message in a channel the reader is not looking at
  is not spoken. Discord behaves the same way.
- **No voice choice.** The system default voice reads everything; there is no
  per-account voice picker.
- **The three attachment senders take eight arguments**, so each carries
  `#[allow(clippy::too_many_arguments)]`, matching the other wide senders in
  `pc-http`.
- Nothing was verified against a live account; the field name comes from the
  official client, not from a captured session.
- The UI was never visually verified, and no audio was ever produced.
