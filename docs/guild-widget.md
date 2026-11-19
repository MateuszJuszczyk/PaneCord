# Guild widget

The server widget is the small public card a guild can embed on a website. It shows the
server name, an invite, the online count and a few channels and members. PaneCord reads
and edits the settings and previews the card; it does not host or render the widget for
anyone else.

## Routes

| Call | Route | Notes |
|---|---|---|
| `guild_widget_settings` | `GET /guilds/{guild}/widget` | Requires `MANAGE_GUILD`. |
| `modify_guild_widget` | `PATCH /guilds/{guild}/widget` | Body `{enabled, channel_id}`. |
| `guild_widget` | `GET /guilds/{guild}/widget.json` | The anonymous payload. |

`channel_id` is the invite channel the public widget points at. Discord clears it when the
widget is disabled, so `modify_guild_widget` drops the channel in that case rather than
sending a channel a disabled widget cannot use.

## Types

`pc-http::widget`:

```rust
pub struct GuildWidgetSettings { pub enabled: bool, pub channel_id: Option<Snowflake> }
pub struct WidgetChannel { pub id: Snowflake, pub name: String, pub position: i64 }
pub struct WidgetMember { pub username: String, pub status: Option<String>, pub avatar_url: Option<String> }
pub struct GuildWidget {
    pub name: String,
    pub instant_invite: Option<String>,
    pub presence_count: u64,
    pub channels: Vec<WidgetChannel>,
    pub members: Vec<WidgetMember>,
}
```

`pc-ffi::widget` mirrors them as `GuildWidgetSettingsView`, `WidgetChannelView`,
`WidgetMemberView` and `GuildWidgetView`.

## Reading the payload

The public payload carries no member ids, only names, so `WidgetMember` has no id field and
the app uses the name as its identity. A channel entry with a zero or unparseable id is
dropped, as is a member with an empty or absent username. An empty `instant_invite` reads
as `None` rather than an empty URL. A payload with no fields at all reads as
`GuildWidget::default()`.

## Validation

Both settings calls reject a zero guild before any transport call, and
`modify_guild_widget` also rejects a zero channel. The FFI maps those to
`CoreError::InvalidState`.

## App surface

`AppModel.loadWidget(guild:)` reads the settings and, only when the widget is enabled, the
public payload. A disabled widget clears the cached preview instead of reporting a failure.
`AppModel.saveWidget(guild:enabled:channel:)` writes the settings and then re-reads both.
The sheet is **Server Widget…** in the server menu: an enable switch, an invite-channel
menu limited to text and announcement channels, and a preview of the card.

## Not covered

- Nothing was verified against a live account; the routes are exercised against fake
  transports and the mock client only.
- The sheet was never seen on screen, because screen capture is unavailable in this
  environment.
- The mock serves a synthetic payload built from its own seeded channels and members, so
  the preview in the mock is not Discord's real card.
- No widget image, no embed HTML and no theme options are read or written.
