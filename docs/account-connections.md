# Account connections

A connected account links the signed-in user's Discord profile to an account on another service — GitHub, Steam, Twitch and so on. Discord shows them on the profile and in the account settings.

## Core

`pc_http::connections` reads `GET /users/@me/connections` and removes one with `DELETE /users/@me/connections/{type}/{id}`, which answers 204 with no body.

`Connection` carries `id`, `name`, `kind` (Discord's `type`), and the five optional flags Discord reports: `revoked`, `verified`, `friend_sync`, `show_activity`, `two_way_link`, plus `visibility` where 0 is shown to everyone and 1 is hidden. A flag the payload omits stays `None` rather than defaulting to `false`, so the app can tell "not reported" from "off".

A malformed row — one without an `id` or a `type` — is skipped rather than failing the whole read, since one bad entry should not hide the rest. A body that is not an array is `Error::InvalidResponse`.

The delete route puts both values in the path, so both are validated before the transport. The type must be one of the fourteen documented tokens; anything else is `Error::InvalidName`. The id is opaque, so it is limited to the URL-safe set Discord uses (`A-Z a-z 0-9 - _ . : @`, at most 128 characters) and anything else is `Error::InvalidId`.

## Bridge

`ConnectionView` mirrors the record field for field. `user_connections` and `delete_user_connection` are the two exported calls.

## App

`AccountConnection` adds `serviceName` (Discord's own spelling — `Battle.net`, `eBay`, `Epic Games`, `League of Legends`, `Riot Games`, `X` for `twitter`), `symbolName` (an SF Symbol per service, `link` for an unknown type), `isHidden` and `isRevoked`.

`AppModel.loadConnections()` reads and caches; `removeConnection(_:)` deletes and drops the row. A failed removal keeps the row and reports `connectionError`, so the user can retry rather than wonder where it went. The **Connections** section of the My Account pane lists each account with its symbol, service name, account name and the flags Discord reports, and offers **Remove** per row and **Refresh** for the list.

## Not covered

- Nothing was verified against a live account; both routes are exercised against fake transports and the mock client only.
- The pane was never seen on screen, because screen capture is unavailable in this environment.
- There is no way to *add* a connection. Discord adds one through an OAuth2 authorization flow in a browser, which this client does not run.
- The per-connection switches Discord offers (show as activity, sync friends, two-way link, visibility) are read and displayed but not written; Discord's route for them is not part of the documented API.
- `integrations` on a connection is not projected: the app has no surface that would use it.
