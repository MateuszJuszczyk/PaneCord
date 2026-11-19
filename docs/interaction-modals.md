# Component interactions and modal forms

Discord's client-side `POST /interactions` route accepts three callback types without an
interaction id or token: a slash command (type 2), a component press (type 3) and a modal
submit (type 5). The slash-command path already existed; this document covers the other
two and the type 9 callback that opens a form.

## Core

`pc-http::interactions` adds two methods on `HttpClient`.

```rust
pub enum ComponentKind { Button, StringSelect, UserSelect, RoleSelect, MentionableSelect, ChannelSelect }
impl ComponentKind {
    pub fn wire(self) -> u8;              // 2, 3, 5, 6, 7, 8
    pub fn from_wire(value: u8) -> Option<Self>;
    pub fn is_select(self) -> bool;
}

pub struct ModalInput { pub custom_id: String, pub value: String }

pub async fn message_component_interaction(
    &self, application: u64, guild: Option<u64>, channel: u64, message: u64,
    custom_id: &str, kind: ComponentKind, values: Vec<String>,
) -> Result<serde_json::Value, InteractionError>;

pub async fn submit_modal(
    &self, application: u64, guild: Option<u64>, channel: u64,
    custom_id: &str, inputs: Vec<ModalInput>,
) -> Result<serde_json::Value, InteractionError>;
```

A press sends:

```json
{"type":3,"application_id":"5","guild_id":"9","channel_id":"10","message_id":"11",
 "data":{"component_type":2,"custom_id":"vote:yes"}}
```

A select adds `"values":["a","b"]`; a button never carries values. A submit sends:

```json
{"type":5,"application_id":"5","guild_id":"9","channel_id":"10",
 "data":{"custom_id":"report","components":[
   {"type":1,"components":[{"type":4,"custom_id":"reason","value":"spam"}]}]}}
```

Each input becomes its own action row, which is the shape Discord's modal submit expects.
An absent guild omits `guild_id` rather than sending `null`, matching the slash-command
path.

### Validation, before transport

| Rule | Constant |
|---|---|
| application, channel and message ids are non-zero | — |
| a present guild id is non-zero | — |
| `custom_id` is non-empty and at most 100 characters | `MAX_CUSTOM_ID` |
| a button sends no values | — |
| a select sends at most 25 values, each non-empty and at most 100 characters | `MAX_SELECT_VALUES` |
| a modal carries 1 to 5 inputs | `MAX_MODAL_INPUTS` |
| every input id is unique and at most 100 characters | `MAX_CUSTOM_ID` |
| every input value is at most 4000 characters | `MAX_MODAL_VALUE` |

A rejected request returns `InteractionError::InvalidInput` and never reaches the
transport.

## Bridge

`pc-ffi::interactions` exposes `ComponentKind` as a `uniffi::Enum`, `ModalInputView` as a
record, and two methods on `PaneClient`:

```rust
pub async fn message_component_interaction(
    &self, application: u64, guild: Option<u64>, channel: u64, message: u64,
    custom_id: String, kind: ComponentKind, values: Vec<String>,
) -> Result<String, CoreError>;

pub async fn submit_modal(
    &self, application: u64, guild: Option<u64>, channel: u64,
    custom_id: String, inputs: Vec<ModalInputView>,
) -> Result<String, CoreError>;
```

Both return the callback body as compact JSON, the same shape
`invoke_application_command` returns.

## App

- `ComponentInteraction` gained `componentType: Int`, which `MessageControl.interaction`
  fills from the control: 2 for a button, the select's own kind otherwise.
  `CoreDiscordClient.componentKind(_:)` maps it to the bridge enum and rejects a type this
  build cannot press.
- `ModalForm` parses a type 9 payload into a title, a custom id and up to five
  `ModalInput` values (label, style, required, length bounds, placeholder, prefilled
  value). The interaction context supplies the application, channel and guild ids, because
  the callback body does not repeat them.
- `InteractionResponse.modal` now carries the `ModalForm` instead of a bare title, and
  `InteractionResponse.parse` takes the context as optional arguments so a caller that only
  classifies a body still works.
- `AppModel` holds `modalForm` and `isSubmittingModal`, clears the form on a channel change
  and on a session reset, and validates before sending: a required input must carry text,
  and every input must stay inside its own length bounds. A rejected form stays open and
  puts the reason on `commandError`.
- `ModalFormView` is the sheet: title, one field per input (a rounded field for a short
  input, a text editor for a paragraph one), the failure line and a Submit button. It is
  attached to the composer, so a form opened from a command or a component press appears
  over the channel it belongs to.
- `ChatView` now assigns `actions.componentInteraction`, which was declared but never
  wired, so a button press or a select pick on a message actually posts.

## Limits

- Nothing here is verified against a live Discord account. The wire contract is asserted
  against a fake transport, and the app path against the mock.
- The UI is never visually verified: screen capture is unavailable in this environment, so
  the sheet's layout, the field styles and the failure line are unconfirmed by eye.
- A modal submit is sent with the values the sheet holds. Discord's own client also sends
  the resolved component tree; this build sends the flat action-row form, which is what the
  route documents.
- A user, role, mentionable or channel select resolves its choices from the guild the client
  has loaded, so a guild whose member list has not been fetched yet offers no user choices
  and the control stays disabled. See [message action rows](message-action-rows.md).
- A modal opened by a component press is submitted with the application id of the message's
  author, which is the bot. A modal opened by a slash command uses the command's
  application id.
