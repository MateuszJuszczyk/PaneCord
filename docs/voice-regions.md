# Voice regions

A voice or stage channel can be pinned to one RTP region, or left on automatic so Discord
picks the closest region for each call. The client needs two things for that: the list of
regions to offer, and a way to write the channel's `rtc_region`.

## Core

`core/crates/pc-http/src/voice_regions.rs`

```rust
pub struct VoiceRegion { id: String, name: String, optimal: bool, deprecated: bool,
                         custom: bool, primary: bool }

impl HttpClient {
    pub async fn voice_regions(&self) -> Result<Vec<VoiceRegion>, Error>;
    pub async fn guild_voice_regions(&self, guild: u64) -> Result<Vec<VoiceRegion>, Error>;
    pub async fn set_channel_region(&self, channel: u64, region: Option<&str>)
        -> Result<pc_model::Channel, Error>;
}
```

- `GET /voice/regions` is the global list; `GET /guilds/{guild}/regions` is the subset a guild
  allows. A guild that restricts its regions does not offer the rest, so the picker prefers the
  guild list and falls back to the global one.
- A row without an `id` is skipped rather than failing the read.
- A zero guild or channel is `Error::InvalidId` before the transport.
- A region id is a lowercase token that goes into a JSON body, so anything outside
  `[a-z0-9-]` (or longer than 64 characters) is `Error::InvalidName`.
- `set_channel_region` sends only `rtc_region`. `None` sends an explicit `null`, which clears
  the pin; an absent key would leave the region alone, so clearing cannot be expressed by
  omitting the field.

`pc_model::Channel` gained `rtc_region: Option<String>`, so the PATCH response carries the new
value back and the projection can show it.

## Bridge

`core/crates/pc-ffi/src/voice_regions.rs` exports `voice_regions()`,
`guild_voice_regions(guild)` and `set_channel_region(channel, region)` as `VoiceRegionView` and
`AccountChannel`. `AccountChannel` gained `rtc_region`, filled from the model.

## App

- `VoiceRegion` in `Models/VoiceRegion.swift` adds `label` (the name plus `closest` and
  `deprecated` when they apply) and `isSelectable`.
- `Channel` gained `rtcRegion`, defaulted to nil so every existing construction site still
  compiles; the guild channel listing, the edit response and the create response fill it.
- `AppModel` holds `voiceRegions`, `guildVoiceRegionsByGuild` and `voiceRegionError`, with
  `loadVoiceRegions()`, `loadGuildVoiceRegions(for:)`, `regions(for:)` and
  `setChannelRegion(_:region:)`. The last one folds the PATCH response into the cached channel
  through the same `applyChannelEdit` the name and topic edits use.
- `ChannelEditView` shows a **Region** picker for a voice or stage channel, with an
  **Automatic** entry that clears the pin. On an existing channel the region is written only
  when it changed, and only after the name and topic edit succeeded, because it is a separate
  route. On a new channel it goes into the create body instead, so a voice or stage channel is
  pinned from the first call rather than created and then edited. The create form also offers
  **Stage**, which the core now accepts as a creatable kind.

## Not covered

- **Nothing was verified against a live account.** The routes, the projection and the error
  mapping are exercised only against fake transports and the mock client.
- **The picker was never seen on screen.** Screen capture is unavailable in this environment,
  so the layout and the picker's behaviour are unconfirmed by eye.
- **A region on a non-voice channel is refused.** `create_guild_channel` rejects `rtc_region`
  for anything but a voice or stage channel rather than sending a field Discord ignores, and a
  malformed region id is refused before the transport.
- **The voice connection panel does not show the region a live call is using.** That value
  comes from the voice websocket handshake, not from the channel, and is not projected.
- **A deprecated region is still offered.** A channel may already be pinned to one, so the
  picker keeps it and only the label says so.
