# Account connections

A connected account links the signed-in user's Discord profile to an account on another service — GitHub, Steam, Twitch and so on. Discord shows them on the profile and in the account settings.

## Core

`pc_http::connections` reads `GET /users/@me/connections` and removes one with `DELETE /users/@me/connections/{type}/{id}`, which answers 204 with no body.

`Connection` carries `id`, `name`, `kind` (Discord's `type`), and the five optional flags Discord reports: `revoked`, `verified`, `friend_sync`, `show_activity`, `two_way_link`, plus `visibility` where 0 is shown to everyone and 1 is hidden. A flag the payload omits stays `None` rather than defaulting to `false`, so the app can tell "not reported" from "off".

A malformed row — one without an `id` or a `type` — is skipped rather than failing the whole read, since one bad entry should not hide the rest. A body that is not an array is `Error::InvalidResponse`.

The delete route puts both values in the path, so both are validated before the transport. The type must be one of the documented tokens (the full list from Discord Userdoccers' Connected Accounts topic, including services that can no longer be added so their existing connections can still be removed); anything else is `Error::InvalidName`. The id is opaque, so it is limited to the URL-safe set Discord uses (`A-Z a-z 0-9 - _ . : @`, at most 128 characters) and anything else is `Error::InvalidId`.

## Adding a connection

`GET /connections/{type}/authorize` answers `{url}` — the provider's OAuth page. `connection_authorize_url` accepts only the providers the desktop client offers this way (`ADDABLE_CONNECTION_TYPES`: Spotify, Twitch, YouTube, GitHub, Steam, Epic Games, Xbox, Battle.net, Riot Games, League of Legends, PlayStation, Facebook, X, Bluesky, Reddit, Bungie.net, Roblox, SoundCloud, Mastodon, TikTok) and returns the URL after checking it is a bounded HTTPS address.

The provider flow's redirect comes back to a `discord.com` callback page, which finishes the flow with the *browser's* Discord session (`POST /connections/{type}/callback`). A third-party client therefore cannot receive the code itself — there is no redirect a native app can capture. The app instead opens the authorize URL in the default browser, remembers the pending type, and refreshes the list when the user returns (app activation or Refresh). The connection appears server-side as soon as the browser flow completes, so the refresh finds it without any polling loop; Discord's `USER_CONNECTIONS_UPDATE` gateway event says the same thing to a listening session. `domain` is not offered: it has no OAuth flow (Discord verifies a DNS TXT record instead), and neither are `ebay`/`crunchyroll`/`amazon-music`/`paypal`, which the desktop client does not offer as addable connections.

## Bridge

`ConnectionView` mirrors the record field for field. `user_connections`, `delete_user_connection` and `connection_authorize_url` are the exported calls.

## App

`AccountConnection` adds `serviceName` (Discord's own spelling — `Battle.net`, `eBay`, `Epic Games`, `League of Legends`, `Riot Games`, `X` for `twitter`), `symbolName` (an SF Symbol per service, `link` for an unknown type), `isHidden` and `isRevoked`.

`AppModel.loadConnections()` reads and caches; `removeConnection(_:)` deletes and drops the row. A failed removal keeps the row and reports `connectionError`, so the user can retry rather than wonder where it went. The **Connections** section of the My Account pane lists each account with its symbol, service name, account name and the flags Discord reports, and offers **Remove** per row and **Refresh** for the list. **Add Connection** offers every addable provider the account is not already connected to; choosing one asks the core for the authorize address, opens it in the default browser and notes the pending type, and the list refreshes when the app becomes active again.

## Not covered

- Nothing was verified against a live account; both routes are exercised against fake transports and the mock client only.
- The pane was never seen on screen, because screen capture is unavailable in this environment.
- Adding a connection goes through the browser flow described above: the authorization finishes on a `discord.com` callback page in the browser, because that page — not this app — holds the Discord session the callback posts to. This was not verified against a live account; creating a real linked account to test it would change the test account's profile.
- The per-connection switches Discord offers (show as activity, sync friends, two-way link, visibility) are read and displayed but not written; Discord's route for them is not part of the documented API.
- `integrations` on a connection is not projected: the app has no surface that would use it.
