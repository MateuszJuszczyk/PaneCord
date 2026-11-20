# Message display settings

Discord stores five message-display choices on the account and every client is
expected to honour them. PaneCord round-tripped all five through
`PATCH /users/@me/settings` and applied none of them: the toggles in
**Settings → My Account** changed the stored value and nothing on screen.

**Status: implemented, offline-tested, not verified against a live account.**
The field names are the ones the official client sends. The rendering was never
seen on screen — screen capture is unavailable in this environment.

## The five fields

| Field | Default | Applied |
|---|---|---|
| `renderEmbeds` | `true` | hides `EmbedsView` under the body |
| `inlineAttachmentMedia` | `true` | hides image and video attachments; file, voice and other cards stay |
| `gifAutoPlay` | `true` | requests animated attachments as stills |
| `animateEmoji` | `true` | requests animated stickers and jumbo emoji as stills |
| `messageDisplayCompact` | `false` | **not applied** — see below |

`UserSettings` keeps every field optional because a settings payload may omit
one. `MessageDisplayPreferences` resolves them once, with the official client's
defaults, so no view has to ask whether a value was reported.

```swift
struct MessageDisplayPreferences: Equatable, Sendable {
    var showsEmbeds: Bool
    var showsInlineMedia: Bool
    var playsGIFs: Bool
    var animatesEmoji: Bool
    init(_ settings: UserSettings?)
}
```

## Why compact mode is not read

`messageDisplayCompact` is Discord's two-state compact mode. PaneCord has its own
three-level `Density` (`compact`, `cozy`, `roomy`) in `AppearanceSettings`, stored
locally. Mapping the account flag onto `Density` would make the local picker and
the account flag fight over the same value, and there is no way to tell which one
the user meant. The flag still round-trips so the web client agrees; the row
height is the local setting's business.

## Row height

`RowContext.layoutKey` decides when a row is re-measured. It used to be the
`Density` alone, documented as "only these fields change row height". Hiding
embeds or inline media does change height, so the key became a struct:

```swift
struct RowLayoutKey: Hashable {
    var density: Density
    var showsEmbeds: Bool
    var showsInlineMedia: Bool
}
```

`playsGIFs` and `animatesEmoji` are deliberately absent: a still frame and a
playing animation occupy the same box, so toggling them must not throw away the
height cache.

## Where it is applied

| Site | Effect |
|---|---|
| `MessageRowView` | gates `EmbedsView`, passes the flags to `AttachmentsView`, `StickersView` and `JumboEmoji` |
| `AttachmentsView` | `showsInlineMedia` empties the visual list; `playsGIFs` reaches `VisualAttachment` |
| `ForwardedView` | the same three gates, so a forwarded message obeys the same settings |
| `ChatView`, `PinnedMessagesView` | build `RowContext.display` from `AppModel.userSettings` |

`VisualAttachment.openViewer` still requests the animated original. Opening the
viewer is an explicit action, so autoplay being off should not turn a deliberate
click into a still.

## Tests

`MessageDisplayPreferencesTests` and `RowLayoutKeyTests` in
`app/Tests/PaneCordKitTests/MessageDisplayPreferencesTests.swift` — 14 tests:
defaults with nil and empty settings, each field read independently, explicit
`true` not overridden, compact mode ignored, and the layout key changing for the
two height-affecting flags but not for the two animation flags.

## Not covered

- Nothing was verified against a live account; the field names come from the
  official client, not from a captured session.
- The UI was never visually verified. The build and tests prove the flags reach
  the views; they do not prove the layout looks right.
- `gifAutoPlay` only affects attachments. Animated emoji inside a message body
  are already requested as stills (`MessageContent.swift`), so the flag has
  nothing to change there.
- Embed media (a preview's own image) is not gated by `inlineAttachmentMedia`;
  hiding embeds entirely is the only control over it.
