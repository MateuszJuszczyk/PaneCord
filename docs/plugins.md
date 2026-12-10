# Plugins

Plugins change how PaneCord sends and shows messages. They are listed in
**Settings → Plugins**, where each one has an on/off switch, a settings form built from its
schema, and its last error. Every plugin starts **off**.

There are two kinds:

- **Built-in plugins** are Swift types compiled into the app (`app/Sources/PaneCordKit/Plugins/BuiltIn`).
- **Installed plugins** are JavaScript files in
  `~/Library/Application Support/PaneCord/Plugins/<folder>/`. **Open Plugins Folder** creates
  and opens that folder; **Reload Plugins** reads it again without restarting the app.

## Built-in plugins

| Plugin | What it does |
| --- | --- |
| FakeNitro | Sends emoji and stickers the account cannot use as links (or, for animated stickers, as a GIF upload), draws such links as the real emoji or sticker, and unlocks the high screen-share presets. Turning it on first shows a one-time warning: it breaks Discord's Terms of Service and may put the account at risk. |
| FakeProfileThemes | Draws profile theme colours that other plugin users hid in their bio as invisible Unicode tag characters (`[#rrggbb,#rrggbb]` shifted to U+E0000). |

### FakeNitro details

- **Which emoji are rewritten.** Discord's own rule decides: Unicode emoji are always fine;
  an unavailable emoji never is; with Nitro (`premium_type` > 0) any emoji of the current
  server, or of another server when the channel grants *Use External Emoji* (direct messages
  always do); without Nitro only the current server's non-animated emoji. Every other
  `<:name:id>` / `<a:name:id>` becomes
  `[name](https://cdn.discordapp.com/emojis/<id>.<webp|gif>?size=<emojiSize>&name=<name>&lossless=true)`
  (or the bare URL), with a space added where the link would touch a word. Tokens inside
  code, escaped tokens (`\<:x:1>`) and emoji whose server PaneCord has not seen are left alone.
  The same rewrite runs when editing.
- **Stickers.** Standard pack stickers are free and never rewritten. A server sticker needs
  that server, or full Nitro and *Use External Stickers*. Otherwise a still or GIF sticker is
  sent as a link to `media.discordapp.net/stickers/<id>.<png|gif>`; an animated PNG sticker
  is converted to an animated GIF with ImageIO and uploaded as `<id>.gif` (this needs *Attach
  Files* and fewer than 10 attachments, otherwise the send is cancelled with an explanation).
  Lottie stickers only exist in standard packs, so they are always sent as stickers.
- **Embed check.** When something was rewritten and the channel does not grant *Embed Links*,
  PaneCord asks before sending ("Send Anyway"); "Don't ask again" turns the check off.
- **Picker.** With the plugin on, the composer's emoji picker offers a server menu to browse
  every server's emoji and stickers, and unavailable emoji become selectable.
- **Drawing.** A message that is only FakeNitro emoji/sticker links (and spaces) is drawn as
  emoji (jumbo when alone) or a sticker, and the duplicate image preview is hidden.
  *Transform compound sentences* applies the same to links inside longer messages. An
  animated sticker upload (`<id>.gif`) is drawn as the sticker when PaneCord knows that
  sticker. Hovering such an emoji (jumbo) or sticker explains that others see a link.
- **Stream quality.** `PluginHost.shared.isStreamQualityUnlocked` is true while the plugin
  and its *Unlock high screen-share quality* setting are on. Whether Discord accepts the
  higher presets without Nitro is not verified.

## Writing a JavaScript plugin

A plugin is a folder with two files:

```
Plugins/
  shout/
    manifest.json
    main.js
```

A complete example lives in [`docs/examples/plugins/shout`](examples/plugins/shout); copy the
folder into the plugins folder and press **Reload Plugins**.

### manifest.json

```json
{
  "id": "shout",
  "name": "Shout",
  "description": "Type !shout before a message to send it in capitals.",
  "author": "You",
  "version": "1.0.0",
  "settings": [
    { "key": "ending", "type": "choice", "title": "Ending", "default": "!",
      "options": [ { "value": "!", "label": "One !" }, { "value": "!!!", "label": "Three !!!" } ] },
    { "key": "editsToo", "type": "bool", "title": "Also when editing", "default": false },
    { "key": "repeat", "type": "int", "title": "Repeat", "default": 1, "min": 1, "max": 5 },
    { "key": "prefix", "type": "string", "title": "Prefix", "description": "Shown under the field.", "default": "" }
  ]
}
```

- `id`: lowercase letters, digits, `.`, `_` or `-`, at most 64 characters, unique, and not a
  built-in id. `name` is required; the rest is optional.
- `commands` (optional, at most 20): `{ "name": "shrug", "description": "…" }`. A name is
  lowercase letters, digits, `_` or `-`, at most 32 characters. See *Commands* below.
- `settings[].type`: `bool`, `int` (`min`/`max` clamp the value), `choice` (`options` with a
  `value` and `label`) or `string` (at most 500 characters). Values outside the schema are
  ignored. Settings are stored per plugin in the app's preferences.

### main.js

Hooks are functions on `module.exports` (or `exports`). Every hook is optional. They receive
plain JSON values; ids are strings.

```js
// Before a message is sent.
// message: { content, stickerIds: [String], attachmentNames: [String] }
// context: { channelId, guildId (null in DMs), isDirectMessage, premiumType }
module.exports.onSend = function (message, context) {
    return message.content + "!";            // a string replaces the content
};

// Before an edit is saved. message: { content }
module.exports.onEdit = function (message, context) {
    return { cancel: "Edits are disabled." }; // cancel with a reason shown to the user
};

// When a message is drawn. context: { channelId }. Returns the text to draw instead; the
// message itself is not changed. Runs often, so keep it fast and pure.
module.exports.renderContent = function (content, context) {
    return content.replace(/:shrug:/g, "¯\\_(ツ)_/¯");
};

// A /command declared in manifest.json. Typing "/shrug hello" and pressing Return calls this
// instead of sending the text. Return the text to send, { cancel: "notice" } to show a
// notice, or nothing to swallow the command.
module.exports.onCommand = function (name, argumentsText, context) {
    return argumentsText + " ¯\\_(ツ)_/¯";
};
```

A send or edit hook may return:

| Return value | Effect |
| --- | --- |
| `undefined` / `null` | No change. |
| a string | The new content. |
| `{ content: "…" }` | The new content. |
| `{ cancel: "reason" }` | The message is not sent; the reason is shown in an alert. |
| `{ confirm: { title, message, confirmLabel } }` | Ask first; Cancel stops the message. May be combined with `content`. |

Globals available to the script:

| API | Meaning |
| --- | --- |
| `PaneCord.settings.get(key)` | The setting's value, or its default. |
| `PaneCord.settings.set(key, value)` | Stores a value (validated against the schema). |
| `PaneCord.log(text)` | Writes to the unified log (subsystem `app.panecord`, category `plugins`). |

#### Commands

A plugin command works only when its plugin is enabled and the message is exactly
`/name arguments` with no attachment. It is not offered in the slash-command suggestions
and it takes precedence over a Discord command of the same name typed as plain text.
Built-in Swift plugins declare `commands` and implement `runCommand` instead.

### Sandbox and limits

- Each plugin runs in its own JavaScriptCore virtual machine on its own thread. There is no
  `fetch`, `XMLHttpRequest`, `WebSocket`, `require`, `process`, timers, file or network
  access: only the JavaScript language and the `PaneCord` object above.
- Evaluating `main.js` on enable and every hook call are time-limited (0.5 s; 0.1 s for
  `renderContent`). A call that runs over is stopped and the plugin is switched off.
  `renderContent` never runs on the main thread: the row draws the stored content while
  the transform runs on the plugin's own thread, and the row reloads once it lands.
- The limit uses JavaScriptCore's `JSContextGroupSetExecutionTimeLimit`, which is exported
  but not in the public headers. Residual risk: if a future macOS removes it, or it fails
  to stop a runaway script, PaneCord stops waiting after the limit, switches the plugin
  off, and replaces its VM with a fresh one the next time the plugin is enabled. The
  wedged thread itself cannot be killed safely, so it is abandoned and keeps running
  (consuming CPU and memory) until the app quits.
- An exception leaves the message unchanged and is shown under the plugin in Settings; three
  failures in a row switch the plugin off. Turning it back on resets the count.
- `main.js` may be at most 1 MB; returned content is capped at 4,000 characters.
- Memory use is not limited: there is no cap on the JavaScript heap, so a script can
  allocate until the process comes under memory pressure. The 1 MB source limit does not
  bound runtime allocations.

## Writing a built-in plugin

Conform a `@MainActor` class to `PaneCordPlugin` (`Plugins/PluginAPI.swift`) and add it to
`PluginHost.builtInPlugins()`. Implement only the hooks you need:

| Hook | Called |
| --- | --- |
| `willSend(_:in:)` | Before a message or sticker is sent. May rewrite content, sticker ids and attachments, cancel, or ask for confirmation. May `await`. |
| `willEdit(_:in:)` | Before an edit is saved. |
| `transformForDisplay(_:known:)` | When a message row is drawn; rewrite the drawn copy only. Results are cached per message and cleared when any plugin or setting changes. |
| `transformProfile(_:)` | When a profile is drawn. |
| `allowsPicking(_:)` | Whether the composer picker may offer an emoji or sticker the account cannot send. |
| `capabilities` | `.unlockStreamQuality`, `.pickAnyEmoji`. |
| `start(runtime:)` / `stop()` / `settingsDidChange()` | Lifecycle; `PluginRuntime` reads and writes the plugin's settings. |

`PluginChannelContext` tells a hook where the message goes: channel and guild ids, the
account's `premiumType`, the permissions a hook may need (*Embed Links*, *Attach Files*,
*Use External Emoji*, *Use External Stickers*; a permission the client cannot resolve yet
counts as granted), and the emoji and stickers whose server PaneCord has seen.
