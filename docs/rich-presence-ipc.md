# Rich Presence IPC server

Games and other local apps publish Rich Presence by talking to the desktop Discord
client over a Unix socket. PaneCord now serves the same sockets itself, so those apps
work against a PaneCord session exactly as they do against the official client.

## Wire protocol

Sources: Discord's RPC documentation (`docs.discord.com/developers/topics/rpc`) and
Discord Userdoccers' RPC topic.

- Socket directory resolves like the desktop client: `XDG_RUNTIME_DIR`, `TMPDIR`,
  `TMP`, `TEMP`, then `/tmp`. Sockets are `discord-ipc-0` … `discord-ipc-9`; the
  first free one wins. A socket file that accepts no connection is stale and is
  reclaimed; a live one is left alone. The bound socket is mode `0600`.
- Framing is two little-endian `u32`s (opcode, payload length) followed by JSON,
  capped at 64 KiB per packet.
- Opcodes: `0` HANDSHAKE, `1` FRAME, `2` CLOSE, `3` PING, `4` PONG. A PING is
  answered with a PONG carrying the same payload.
- The handshake must be opcode 0 with `{"v": 1, "client_id": "<snowflake>"}`. On
  success the server answers a FRAME `DISPATCH`/`READY` whose data carries `v`,
  `config` (`cdn_host`, `api_endpoint`, `environment`), and the current user
  (`id`, `username`, `discriminator`, `avatar`, `bot`). An invalid handshake, no
  signed-in user, or an application Discord does not know is closed with code 4000.
- `SET_ACTIVITY` is the only command served. Its `args.pid` must be a positive
  integer and `args.activity` must be present; `null` clears the activity. Replies
  echo the request `nonce`. Any other command gets `evt: "ERROR"` with code 4002.
  The authenticated RPC commands (AUTHORIZE/AUTHENTICATE, voice, guilds, chat) are
  deliberately not implemented: they need the OAuth authorization flow, and a game
  only publishing presence never uses them.

Activity fields follow the desktop client: `type` defaults to Playing (0) and only
0/1/2/3/5 are accepted; a missing `name` comes from the application registry;
timestamps arrive in seconds (millisecond values pass through); `party.id`/`size`,
`secrets`, `instance`, `state_url`, `details_url` and `status_display_type` validate
and pass through. Unsupported or malformed fields refuse the whole activity with an
ERROR frame and leave the previous one published.

## Asset resolution

As the desktop client does:

- uploaded asset names resolve through `GET /oauth2/applications/{id}/assets`
  (name → id, fetched once per application per server run); an unknown name drops
  the image and keeps its hover text;
- image URLs (including bare `host/path` addresses and `http://`, upgraded to
  HTTPS) resolve through `POST /applications/{id}/external-assets` into `mp:` keys;
- bare snowflake asset ids and already-resolved `mp:` keys pass through.

## Publishing and the toggle

The server lives in `pc-ffi` (`rpc_ipc.rs`) on the core's Tokio runtime and publishes
through `SessionPresence`'s new IPC slot: an explicit custom activity from Settings
wins over IPC, IPC wins over the detected local game, and Spotify Listening coexists
beside all of them. Several games may connect at once; the most recent setter is the
one shown, and a disconnect (or a null activity) falls back to the next setter, then
to the game slot. Signing out stops the server via the client drop.

Settings → Activity has **Allow apps to show activity (Rich Presence)**, on by
default per account (like the official client), persisted on this Mac. Turning it
off stops the listener, removes the socket, and clears the published activity.

## Limits

- No live verification against a real game client was possible here; the socket-pair
  and bound-socket tests in `pc-ffi` cover handshake, READY, SET_ACTIVITY (named
  assets, external URLs, secrets), PING/PONG, clearing, disconnect, and stale-socket
  reclaim against the fake REST transport.
- Join-secret delivery to other members depends on Discord accepting the published
  activity as-is; the app does not mint or verify secrets.
