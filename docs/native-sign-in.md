# Native sign-in and the second factor

PaneCord can reach a session two ways: the QR code approved in the official app
(`pc_auth::run`, unchanged) and, since this batch, the email-and-password form
Discord's own login page submits. This document covers the second path.

Nothing here is verified against a live account. Every claim below is exercised
only against fake transports.

## Routes

All of them are anonymous. No request in this module carries an `Authorization`
header, and a test asserts that.

| Step | Route | Body |
|---|---|---|
| Password | `POST /auth/login` | `login`, `password`, `undelete: false`, `login_source: null`, `gift_code_sku_id: null` |
| Authenticator app | `POST /auth/mfa/totp` | `code`, `ticket`, `login_instance_id`, `login_source`, `gift_code_sku_id` |
| Text message | `POST /auth/mfa/sms` | same as above |
| Backup code | `POST /auth/mfa/backup` | same as above |
| Request a text message | `POST /auth/mfa/sms/send` | `ticket` |

Every request also sends `Content-Type: application/json`, `Referer:
https://discord.com/login` and `Origin: https://discord.com`, and carries a
30-second timeout.

## What one password submit returns

`LoginStep` is either `Token(String)` or `Mfa(MfaChallenge)`. A challenge holds
the ticket, the optional `login_instance_id`, and the three method flags. A
challenge that offers no method this client can answer is refused with
`UnsupportedMfa` rather than shown as an empty picker.

A `2xx` answer carrying a non-empty `required_actions` array is
`RequiredAction`: Discord signed the account in but wants a step only its own
page can finish, and the session that came with the answer is not used.

## Validation before transport

| Field | Rule | Failure |
|---|---|---|
| `login` | non-empty, at most 256 bytes, no control characters | `InvalidLogin` |
| `password` | non-empty, at most 1024 bytes | `InvalidLogin` |
| code, app or text message | exactly six ASCII digits after stripping everything else | `InvalidCode` |
| code, backup | exactly eight ASCII alphanumerics, lower-cased | `InvalidCode` |
| method | must be one the challenge offers | `UnsupportedMfa` |

A code of the wrong shape never leaves the machine, so a typo cannot burn an
attempt. The same normalization runs in `SignInForm` on the Swift side, so the
button is disabled before the call is made.

## Reading the answer

The body is capped at 64 KiB. A token, ticket or instance id must be printable
ASCII and at most 4096 bytes; anything else is `UnexpectedResponse`.

A refusal is mapped to a fixed label. The remote text is never read, so nothing
a server sends can reach the UI, and no credential is ever copied into an error.

| Condition | Label |
|---|---|
| `429` | `RateLimited(seconds)`, from `retry_after` or `Retry-After`, clamped to 1..86400 |
| `text/html` or `text/plain` body | `Blocked` (Cloudflare answered with a page) |
| `code: 60008` | `InvalidCode` |
| `code: 60006` or `60009` | `TicketExpired` |
| `suspended_user_token`, `required_actions`, `code: 20013/40002/40007`, `401`, `403` | `Restricted` |
| `400` with `errors.*._errors[].code` = `ACCOUNT_LOGIN_VERIFICATION_EMAIL` | `NewLocation` |
| `400` with `ACCOUNT_COMPROMISED_RESET_PASSWORD` | `PasswordReset` |
| `400` with `INVALID_TOTP_CODE` or `INVALID_CODE` | `InvalidCode` |
| any other `400` | `InvalidLogin` |
| any other status | `Rejected(status)` |
| `captcha_key` or `captcha_sitekey` present | `CaptchaRequired` |

`field_code` walks at most four levels and sixteen fields per level, so a
hostile nesting cannot make the walk unbounded.

## CAPTCHA

Not solved. A challenge is reported as `CaptchaRequired` and the UI points the
user at the QR code. This is the one thing that makes the password path fail on
an account Discord decides to challenge, and it is the reason the QR path stays
the default.

## Swift surface

- `SignInForm` — the pure form: `canSubmit`, `canSubmitCode`, `normalizedCode`,
  `codeLength`, and `methods(for:)` which lists only what a prompt offers.
- `SignInFailureMessage` — one localized sentence per `LoginFailure` case.
- `PasswordSignInView` — the form and the code step on one surface, with a
  method picker when the prompt offers more than one and a "send a code by text
  message" action when it offers SMS.
- `AppSession.usePasswordSignIn`, `submitSignIn`, `submitMfaCode`,
  `requestSmsCode` — the flow. Switching to the password form drops the QR
  session, because two sign-in attempts racing for the same keychain entry would
  leave whichever finished last.

The password and the code live only in the view's `@State` and in the argument
of one call. Neither is stored, logged, or put in a status line.

## Limitations

- Never run against a live account. The routes, the field names and the error
  codes come from the reference implementation and Discord's own page, not from
  an observed session.
- CAPTCHA is not solved, so a challenged account cannot sign in this way.
- A security key or passkey is not presented; such an account gets
  `UnsupportedMfa`.
- The `x-fingerprint` and `x-installation-id` headers the web page sends are not
  sent here. Whether Discord requires them for a first-time location is
  unverified.
- No proxy or route selection: the request goes out on the transport the app was
  built with.
- The UI was never visually verified. Screen capture is unavailable in this
  environment.
