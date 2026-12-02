# Message action rows

A bot message can carry buttons and select menus under its body. The client had a parser
and a view for them, but nothing fed the parser: `Message` carried only the Components v2
tree, which has no `custom_id`, no select options and no bounds. So in the real client every
action row was invisible, and the press path had no control to press.

## Model

`pc-model::Component` gained the fields an action row needs:

```rust
pub custom_id: Option<String>,
pub placeholder: Option<String>,
pub min_values: Option<u8>,
pub max_values: Option<u8>,
pub options: Vec<SelectOption>,

pub struct SelectOption {
    pub label: String,
    pub value: String,
    pub description: Option<String>,
    pub emoji: Option<Emoji>,
    pub default: bool,
}
```

Every field is `#[serde(default)]`, so a payload that omits them still deserializes.

## Bridge

`ComponentView` gained `custom_id`, `placeholder`, `min_values`, `max_values`,
`options: Vec<SelectOptionView>` and `emoji: Option<EmojiView>`. An empty `custom_id` or
`placeholder` is projected as `None`, so a malformed payload cannot produce a control with
an empty id.

## App

- `MessageComponent` carries the same fields, plus `disabled`, which the projection had
  dropped.
- `MessageComponents.from(_:)` builds the action rows from the flat pre-order tree the core
  projects: a top-level node of type 1 is a row, and the nodes whose `parent` is that row's
  index are its controls. A node this build cannot read is dropped on its own, so one
  malformed control never hides its siblings.
- `MessageRowView` derives the rows from `message.components` when the caller passes none,
  so the real list renders them without a second parse of the raw payload.
- `MessageSelectOptions` carries the guild-scoped choices a user, role, mentionable or
  channel select resolves from, because Discord sends no options for those kinds.
  `AppModel.selectOptions(guild:)` builds them from the members, roles and channels it has
  already loaded; a DM has no guild, so every list is empty.
- `MessageComponentsView` resolves a select's choices from its own options first and from
  the guild source second. A select that accepts more than one value opens a checklist
  popover instead of a menu, because a menu closes on the first pick.

## Limits

- Nothing here is verified against a live Discord account. The projection is asserted
  against a hand-written payload, and the app path against the mock.
- The UI is never visually verified: screen capture is unavailable in this environment, so
  the checklist popover, the button row spacing and the emoji-only button are unconfirmed by
  eye.
- A guild-scoped select lists what the client has loaded. A guild whose member list has not
  been fetched yet offers no user choices, and the control stays disabled rather than
  showing an empty menu.
- The checklist popover does not preselect the options a payload marks `default`; it starts
  empty, so a submit always carries an explicit choice.
- A select whose `max_values` is above one but whose `min_values` is zero still requires a
  confirm press, even when nothing is picked.

In Components v2, buttons and selects use the same interaction sender at their position in the component tree, including buttons attached to sections. The containing spoiler must be revealed before a control is available. The interaction addresses the application specified by an application-owned webhook. The account’s known channel supplies the guild for history messages that omit it. [Discord message object](https://docs.discord.com/developers/resources/message#message-object)
