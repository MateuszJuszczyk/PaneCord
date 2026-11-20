# Client identity

What PaneCord tells Discord about itself. Discord takes this description in two places and
they carry the same fields, so both are built from one `pc_identity::Identity`:

- the Gateway's `identify.d.properties` object, sent once per connection;
- the `X-Super-Properties` header on every REST request, which is standard base64 of the
  same JSON.

Before this module the Gateway sent a hardcoded `{"os":"Mac OS X","browser":"PaneCord",
"device":"PaneCord"}` — the same string on Linux and Windows — and REST sent no
`X-Super-Properties` at all.

## The fields

| Field | Source |
|---|---|
| `os` | `std::env::consts::OS`, spelled Discord's way: `Mac OS X`, `Windows`, `Linux` |
| `browser` | `PaneCord` |
| `device` | `PaneCord` |
| `client_version` | the crate's own `CARGO_PKG_VERSION` |
| `os_arch` | `std::env::consts::ARCH`, spelled Discord's way: `x64`, `arm64` |
| `system_locale` | `LC_ALL`, then `LC_MESSAGES`, then `LANG`, normalized to `xx-YY` |
| `client_launch_id` | a version-4 UUID made once per process |

`system_locale` is a locale, not a language: `pl_PL.UTF-8` becomes `pl-PL`, and a value with
no region (`pl`) or one that is not a locale at all (`C`, `POSIX`) is skipped rather than
passed through. With nothing usable the answer is `en-US`, which is what the field means
when unset.

`client_launch_id` is stable for the life of the process, so a Gateway reconnect resumes
under the same launch instead of looking like a new start.

## What is deliberately not sent

- **`X-Installation-ID`.** Discord issues this per device and PaneCord never receives one,
  so sending it would mean inventing a value. The field is left out until something
  actually stores an issued id.
- **Another client's name.** `browser` and `device` are `PaneCord`, and the user agent is
  PaneCord's own. Nothing here claims to be the official desktop client, and no Electron or
  Chromium version is advertised.
- **`os_version`, `client_build_number`, `native_build_number`.** Reading the OS version
  means spawning `sw_vers` or parsing a platform API, and a build number would have to be
  made up. Neither is required by the Gateway, so neither is sent.

## The message context

`MessageContext` is the second thing a request can say about itself, and only a message
create has one. Discord's web client sends `X-Context-Properties`, standard base64 of
`{"location":"…"}`, to record where the create started:

| Call | `location` |
|---|---|
| `send_message` | `chat_input` |
| `send_message_with_attachments` | `chat_input` |
| `forward_message` | `forwarding` |

Every other request carries no such header. The value is threaded through the request chain
as an `Option<MessageContext>` that only `request_with_context` fills, so a route added later
cannot pick one up by accident.

## Where it is wired

- `pc-http`: `HttpClient` holds an `Arc<Identity>` and adds `User-Agent` and
  `X-Super-Properties` to every request, including `logout`. `with_identity` replaces it;
  the default is the machine's own.
- `pc-ffi`: the Gateway identify uses `Identity::new().properties()`, and `client_identity()`
  projects the same identity to Swift as `ClientIdentityView`.
- Swift: the About pane shows the machine string (`Mac OS X · arm64 · en-US`) under the
  build line, so what Discord sees is visible without a debugger.

## Tests

`pc-identity` covers the OS and architecture spellings, the locale table and its rejections,
the launch id being a version-4 UUID with the right variant bits and stable within a launch,
every property being present, the super-properties decoding back to the same object, and the
identity naming PaneCord rather than another client.

`pc-http` covers the two headers on an ordinary request, a supplied identity replacing the
machine's own, and `logout` carrying them too. `pc-ffi` covers the projection agreeing with
the Gateway's launch id.

## Not verified

- Nothing here was checked against a live Discord account. The field names are the ones
  Discord's own clients send; how the service weighs any of them is undocumented, and no
  claim is made that sending them changes anything.
- The About pane was never seen on screen: screen capture is unavailable in this
  environment, so the new line's placement and the tertiary style are unconfirmed.
- `system_locale` reads the process environment. A GUI app launched from Finder inherits the
  login environment, which is what a user expects, but a launch from a shell with `LANG`
  unset reports `en-US` regardless of the system setting.
