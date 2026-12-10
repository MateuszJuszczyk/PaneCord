# Multiple main windows

File → New Window (⌘N) opens another main window through the native `WindowGroup`.
Each window keeps its own selection state — scope, channel, friends/search, drafts
are per-window — because each window gets its own `AppModel`
(`WindowModelRegistry`): the first window to appear owns the session's model, later
windows get secondary models over the same service.

## One account per instance, for now

A second window for a *different* account is not possible yet, and the architecture
says why: there is exactly one signed-in session per app instance (one `PaneClient`,
one gateway connection in the Rust core, one keychain account). A per-account window
would need a per-window session — a second core client and gateway connection owned
by that window, with its own login lifecycle. The registry is built so that change
only replaces which model a window receives, but it is not implemented, and this
batch does not fake it: every window shows the signed-in account.

What the secondary window shares with the primary, deliberately:

- the same `DiscordClientService` (the Rust core client), so the gateway selection
  the core tracks (open channel drives membership sync) is last-window-wins;
- the same voice controller, so both windows show the one call instead of two
  controllers trying to join it. Voice commands from either window act on that call.

Everything else — timelines, caches, search, inbox — is per-window and independent.

## Verification

`WindowModelRegistryTests` covers vend/release semantics and independent selection.
The windows themselves were not driven on screen in this environment.
