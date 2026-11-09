//! Discord data types shared by the core crates.
use serde::{Deserialize, Deserializer, Serialize, Serializer};

/// Discord snowflake, serialized as a decimal string.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Snowflake(pub u64);
impl Snowflake {
    /// Creation time in milliseconds since the Unix epoch.
    pub const fn timestamp_ms(self) -> u64 {
        (self.0 >> 22) + 1_420_070_400_000
    }
}
impl Serialize for Snowflake {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.0.to_string())
    }
}
impl<'de> Deserialize<'de> for Snowflake {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Input {
            String(String),
            Number(u64),
        }
        match Input::deserialize(deserializer)? {
            Input::String(s) => s.parse().map(Self).map_err(serde::de::Error::custom),
            Input::Number(n) => Ok(Self(n)),
        }
    }
}
macro_rules! integer_enum {
    ($name:ident { $($variant:ident = $value:literal),* $(,)? }) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(from = "u8", into = "u8")]
        pub enum $name { $($variant,)* Unknown(u8) }
        impl From<u8> for $name {
            fn from(value: u8) -> Self { match value { $($value => Self::$variant,)* other => Self::Unknown(other) } }
        }
        impl From<$name> for u8 {
            fn from(value: $name) -> Self { match value { $($name::$variant => $value,)* $name::Unknown(other) => other } }
        }
    };
}
integer_enum!(ChannelType { GuildText = 0, Dm = 1, GuildVoice = 2, GroupDm = 3, GuildCategory = 4, GuildAnnouncement = 5, AnnouncementThread = 10, PublicThread = 11, PrivateThread = 12, GuildStageVoice = 13, GuildDirectory = 14, GuildForum = 15, GuildMedia = 16 });
integer_enum!(MessageType { Default = 0, RecipientAdd = 1, RecipientRemove = 2, Call = 3, ChannelNameChange = 4, ChannelIconChange = 5, ChannelPinnedMessage = 6, UserJoin = 7, GuildBoost = 8, GuildBoostTier1 = 9, GuildBoostTier2 = 10, GuildBoostTier3 = 11, ChannelFollowAdd = 12, ThreadCreated = 18, Reply = 19, ChatInputCommand = 20, ThreadStarterMessage = 21, ContextMenuCommand = 23, AutoModerationAction = 24, PollResult = 46 });
#[allow(clippy::derivable_impls)]
impl Default for MessageType {
    fn default() -> Self {
        Self::Default
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct User {
    pub id: Snowflake,
    #[serde(default)]
    pub username: String,
    #[serde(default)]
    pub global_name: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub bot: bool,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Guild {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Channel {
    pub id: Snowflake,
    #[serde(rename = "type")]
    pub kind: ChannelType,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub parent_id: Option<Snowflake>,
    #[serde(default)]
    pub position: i32,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default)]
    pub recipients: Vec<User>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Attachment {
    pub id: Snowflake,
    #[serde(default)]
    pub filename: String,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub proxy_url: String,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default)]
    pub width: Option<u64>,
    #[serde(default)]
    pub height: Option<u64>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Emoji {
    #[serde(default)]
    pub id: Option<Snowflake>,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub animated: bool,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Reaction {
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub me: bool,
    pub emoji: Emoji,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MessageReference {
    #[serde(default)]
    pub message_id: Option<Snowflake>,
    #[serde(default)]
    pub channel_id: Option<Snowflake>,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub fail_if_not_exists: Option<bool>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Message {
    pub id: Snowflake,
    pub channel_id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    pub author: User,
    #[serde(default)]
    pub content: String,
    pub timestamp: String,
    #[serde(default)]
    pub edited_timestamp: Option<String>,
    #[serde(rename = "type", default)]
    pub kind: MessageType,
    #[serde(default)]
    pub flags: u64,
    #[serde(default)]
    pub mentions: Vec<User>,
    #[serde(default)]
    pub mention_roles: Vec<Snowflake>,
    #[serde(default)]
    pub mention_everyone: bool,
    #[serde(default)]
    pub attachments: Vec<Attachment>,
    #[serde(default)]
    pub embeds: Vec<serde_json::Value>,
    #[serde(default)]
    pub reactions: Vec<Reaction>,
    #[serde(default)]
    pub message_reference: Option<MessageReference>,
    #[serde(default)]
    pub referenced_message: Option<Box<Message>>,
    #[serde(default)]
    pub nonce: Option<serde_json::Value>,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub sticker_items: Vec<serde_json::Value>,
}
/// Distinguishes a missing field from an explicitly null field.
pub mod double_option {
    use serde::{Deserialize, Deserializer, Serialize, Serializer};
    pub fn deserialize<'de, D, T>(deserializer: D) -> Result<Option<Option<T>>, D::Error>
    where
        D: Deserializer<'de>,
        T: Deserialize<'de>,
    {
        Option::<T>::deserialize(deserializer).map(Some)
    }
    pub fn serialize<S, T>(value: &Option<Option<T>>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
        T: Serialize,
    {
        value.serialize(serializer)
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MessageUpdate {
    pub id: Snowflake,
    pub channel_id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub author: Option<User>,
    #[serde(default)]
    pub content: Option<String>,
    #[serde(default)]
    pub timestamp: Option<String>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub edited_timestamp: Option<Option<String>>,
    #[serde(rename = "type", default)]
    pub kind: Option<MessageType>,
    #[serde(default)]
    pub flags: Option<u64>,
    #[serde(default)]
    pub mentions: Option<Vec<User>>,
    #[serde(default)]
    pub mention_roles: Option<Vec<Snowflake>>,
    #[serde(default)]
    pub mention_everyone: Option<bool>,
    #[serde(default)]
    pub attachments: Option<Vec<Attachment>>,
    #[serde(default)]
    pub embeds: Option<Vec<serde_json::Value>>,
    #[serde(default)]
    pub reactions: Option<Vec<Reaction>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub message_reference: Option<Option<MessageReference>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub referenced_message: Option<Option<Box<Message>>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub nonce: Option<Option<serde_json::Value>>,
    #[serde(default)]
    pub pinned: Option<bool>,
    #[serde(default)]
    pub sticker_items: Option<Vec<serde_json::Value>>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GatewayPayload {
    pub op: u8,
    #[serde(default)]
    pub d: serde_json::Value,
    #[serde(default)]
    pub s: Option<u64>,
    #[serde(default)]
    pub t: Option<String>,
}
#[derive(Debug, Clone)]
pub enum GatewayEvent {
    MessageCreate(Message),
    MessageUpdate(MessageUpdate),
    MessageDelete {
        id: Snowflake,
        channel_id: Snowflake,
        guild_id: Option<Snowflake>,
    },
    Unknown {
        t: String,
    },
}
impl GatewayEvent {
    pub fn from_dispatch(t: &str, d: serde_json::Value) -> Result<Self, serde_json::Error> {
        match t {
            "MESSAGE_CREATE" => serde_json::from_value(d).map(Self::MessageCreate),
            "MESSAGE_UPDATE" => serde_json::from_value(d).map(Self::MessageUpdate),
            "MESSAGE_DELETE" => {
                #[derive(Deserialize)]
                struct Delete {
                    id: Snowflake,
                    channel_id: Snowflake,
                    guild_id: Option<Snowflake>,
                }
                let v: Delete = serde_json::from_value(d)?;
                Ok(Self::MessageDelete {
                    id: v.id,
                    channel_id: v.channel_id,
                    guild_id: v.guild_id,
                })
            }
            _ => Ok(Self::Unknown { t: t.to_owned() }),
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn enums_and_snowflakes() {
        let c: ChannelType = serde_json::from_str("99").unwrap();
        assert_eq!(c, ChannelType::Unknown(99));
        assert_eq!(serde_json::to_string(&c).unwrap(), "99");
        for s in ["\"123\"", "123"] {
            assert_eq!(
                serde_json::from_str::<Snowflake>(s).unwrap(),
                Snowflake(123)
            );
        }
        assert_eq!(serde_json::to_string(&Snowflake(123)).unwrap(), "\"123\"");
        assert_eq!(
            Snowflake(175928847299117063).timestamp_ms(),
            1_462_015_105_796
        );
    }
    #[test]
    fn update_and_unknown() {
        let a: MessageUpdate =
            serde_json::from_str(r#"{"id":"1","channel_id":"2","edited_timestamp":null}"#).unwrap();
        assert_eq!(a.edited_timestamp, Some(None));
        let b: MessageUpdate = serde_json::from_str(r#"{"id":"1","channel_id":"2"}"#).unwrap();
        assert_eq!(b.edited_timestamp, None);
        assert!(matches!(
            GatewayEvent::from_dispatch("NEW_EVENT", serde_json::Value::Null).unwrap(),
            GatewayEvent::Unknown { .. }
        ));
    }
    #[test]
    fn realistic_message() {
        let m: Message = serde_json::from_str(r#"{"id":"1","channel_id":"2","author":{"id":"3","username":"a","extra":true},"content":"reply","timestamp":"2024-01-01T00:00:00Z","type":19,"extra":42,"message_reference":{"message_id":"4"},"referenced_message":{"id":"4","channel_id":"2","author":{"id":"3","username":"a"},"timestamp":"2024-01-01T00:00:00Z"},"attachments":[{"id":"5","filename":"a.png","size":42,"url":"https://example.com/a","proxy_url":"https://example.com/p"}],"reactions":[{"count":1,"me":true,"emoji":{"id":null,"name":"👍"}}]}"#).unwrap();
        assert_eq!(m.kind, MessageType::Reply);
        assert_eq!(m.attachments.len(), 1);
        assert_eq!(m.reactions.len(), 1);
        assert!(m.referenced_message.is_some());
    }
}
