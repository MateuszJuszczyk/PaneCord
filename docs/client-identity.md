# Client identity

PaneCord presents itself to Discord as the **official desktop client**, not as PaneCord. This
covers the Gateway `identify` and heartbeat, the REST headers, the sign-in flow, and the TLS
handshake for Discord hosts. The source of truth is `core/crates/pc-identity` and the
`chromium` feature of `core/crates/pc-transport`; this page does not repeat the values.

## Risk

- Third-party clients violate Discord's terms. Presenting another client's identity does not
  change that, and it is not a safety measure: an account can still be restricted or banned.
- Nothing here was verified against a live Discord account. How the service weighs any of it
  is undocumented.
- Do not test on an account you care about.

## Stored sessions

A token is tied to the identity it was issued under (`PROFILE_VERSION`). A token issued under
an older identity is discarded and the person signs in again.
