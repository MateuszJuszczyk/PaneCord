# Accounts, security and platform integration

None of the Discord routes below has been run against a live account; coverage is
offline, with fake transports.

## CAPTCHA

When a sign-in, invite join, DM, friend request or security change is challenged,
`CaptchaRetry` shows one hCaptcha sheet and replays the request once with
`X-Captcha-Key`, `X-Captcha-Rqtoken` and `X-Captcha-Session-Id`. The web view uses a
non-persistent data store and is torn down with the sheet. UniFFI runs exports on
its own runtime, so the solution travels as an explicit argument and a Tokio
task-local inside `pc-http` applies it to that one call.

## Web sign-in

For passkeys, security keys and unsupported second factors, Discord's own sign-in
page can be shown in a non-persistent web view. The token the page sends is saved to
the Keychain; the web view and its data are discarded. Whether WebKit offers a
passkey to an embedded view is unverified.

## Accounts

Up to five. The running token stays in the session Keychain item; each saved account
has its own item, and `UserDefaults` holds only names and avatars. Switching restarts
the connection cleanly. Signing out removes that account and moves to the next one;
removing an account that is not running does not revoke its token on the server.

A password or two-factor change returns a new token. It is saved at once and used
when the sheet closes, or sooner if the gateway rejects the old one.

## Proxy

HTTP CONNECT or SOCKS5, applied through `URLSessionConfiguration.proxyConfigurations`
to REST, the gateway, media, downloads, the update check and the sign-in web views,
with no direct fallback. The password is in the Keychain. Voice (UDP) and the few
views that use `AsyncImage` do not go through it.

## Updates

`UpdateChecker` reads the latest GitHub release at most once a day (a setting, on by
default) and on request. It opens the download in the browser; it installs nothing.
Signed delta installs with Sparkle 2 would need a Developer ID certificate,
notarization, an EdDSA key pair and a hosted appcast.

## Menu bar and downloads

The menu bar item is off by default; while it is on, closing the window leaves the
app running. Attachments are saved by `DownloadCenter`: a file appears at its
destination only when complete and carries the quarantine attribute. History keeps
names and paths, never the signed address.

## Storage

Settings > Advanced shows the media and message caches, caps the media cache and
clears both. "Copy Diagnostics" contains build, system and connection facts only.
