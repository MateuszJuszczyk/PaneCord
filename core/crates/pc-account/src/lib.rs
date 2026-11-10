use base64::{Engine, engine::general_purpose::STANDARD};
use prost::Message;
use serde_json::Value;
use std::{collections::BTreeMap, sync::RwLock};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Activity {
    pub kind: Option<u64>,
    pub name: Option<String>,
    pub state: Option<String>,
    pub details: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct User {
    pub id: String,
    pub username: Option<String>,
    pub display_name: Option<String>,
    pub avatar: Option<String>,
    pub bot: Option<bool>,
    pub status: Option<String>,
    pub activities: Vec<Activity>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Role {
    pub id: String,
    pub name: Option<String>,
    pub color: Option<u64>,
    pub position: Option<i64>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Guild {
    pub id: String,
    pub name: Option<String>,
    pub icon: Option<String>,
    pub roles: Option<Vec<Role>>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PrivateChannel {
    pub id: String,
    pub name: Option<String>,
    pub kind: Option<u64>,
    pub recipient_ids: Vec<String>,
    pub last_message_id: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildFolder {
    pub id: Option<String>,
    pub name: Option<String>,
    pub color: Option<u64>,
    pub guild_ids: Vec<String>,
}
/// Discord notification level. Unknown numeric values are retained for forward compatibility.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NotificationLevel {
    All,
    Mentions,
    Nothing,
    Inherit,
    Unknown(u64),
}
impl NotificationLevel {
    pub fn from_raw(value: u64) -> Self {
        match value {
            0 => Self::All,
            1 => Self::Mentions,
            2 => Self::Nothing,
            3 => Self::Inherit,
            n => Self::Unknown(n),
        }
    }
    pub fn raw(self) -> u64 {
        match self {
            Self::All => 0,
            Self::Mentions => 1,
            Self::Nothing => 2,
            Self::Inherit => 3,
            Self::Unknown(n) => n,
        }
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ChannelNotificationSettings {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildNotificationSettings {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
    pub channel_overrides: BTreeMap<String, ChannelNotificationSettings>,
}
fn notification_fields(level: &mut Option<NotificationLevel>, muted: &mut Option<bool>, v: &Value) {
    if let Some(n) = v.get("message_notifications").and_then(Value::as_u64) {
        *level = Some(NotificationLevel::from_raw(n));
    }
    if let Some(b) = v.get("muted").and_then(Value::as_bool) {
        *muted = Some(b);
    }
}
fn guild_notification(s: &mut AccountSnapshot, v: &Value) {
    let Some(id) = field(v, "guild_id") else {
        return;
    };
    let g = s.guild_notifications.entry(id).or_default();
    notification_fields(&mut g.message_notifications, &mut g.muted, v);
    // A supplied array is the complete override list; an omitted one leaves it unchanged.
    if let Some(overrides) = v.get("channel_overrides").and_then(Value::as_array) {
        let mut channels = BTreeMap::new();
        for c in overrides {
            if let Some(id) = field(c, "channel_id") {
                let mut entry = g.channel_overrides.get(&id).cloned().unwrap_or_default();
                notification_fields(&mut entry.message_notifications, &mut entry.muted, c);
                channels.insert(id, entry);
            }
        }
        g.channel_overrides = channels;
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Member {
    pub user_id: String,
    pub nick: Option<String>,
    pub avatar: Option<String>,
    pub roles: Vec<String>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MemberListItem {
    Member(String),
    Group { id: String, count: u64 },
}
const MEMBER_LIST_LIMIT: usize = 100;

/// Sparse indices in the first 100 slots; missing entries are unloaded, not empty.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MemberList {
    pub guild_id: String,
    pub channel_id: String,
    pub list_id: Option<String>,
    pub items: BTreeMap<usize, MemberListItem>,
    pub member_count: Option<u64>,
    pub online_count: Option<u64>,
}
#[derive(Clone, Debug, Default)]
pub struct AccountSnapshot {
    pub current_user_id: Option<String>,
    pub users: BTreeMap<String, User>,
    pub guilds: BTreeMap<String, Guild>,
    pub members: BTreeMap<String, BTreeMap<String, Member>>,
    pub selected_member_list: Option<MemberList>,
    pub guild_notifications: BTreeMap<String, GuildNotificationSettings>,
    pub private_channels: Vec<PrivateChannel>,
    pub guild_folders: Vec<GuildFolder>,
    pub guild_positions: Vec<String>,
    // Retained verbatim for forward compatibility; no settings write-back is performed.
    pub settings_payloads: Vec<Vec<u8>>,
}
impl AccountSnapshot {
    pub fn user(&self, id: &str) -> Option<&User> {
        self.users.get(id)
    }
    pub fn current_user(&self) -> Option<&User> {
        self.current_user_id.as_deref().and_then(|id| self.user(id))
    }
}
#[derive(Default)]
pub struct AccountState {
    inner: RwLock<AccountSnapshot>,
}
#[derive(Clone, PartialEq, Message)]
struct Settings {
    #[prost(message, optional, tag = "11")]
    status: Option<StatusSettings>,
    #[prost(message, optional, tag = "14")]
    folders: Option<Folders>,
}
#[derive(Clone, PartialEq, Message)]
struct StatusSettings {
    #[prost(message, optional, tag = "2")]
    custom: Option<CustomStatus>,
    #[prost(message, optional, tag = "1")]
    status: Option<Str>,
}
#[derive(Clone, PartialEq, Message)]
struct CustomStatus {
    #[prost(string, tag = "1")]
    text: String,
}
#[derive(Clone, PartialEq, Message)]
struct Folders {
    #[prost(fixed64, repeated, tag = "2")]
    positions: Vec<u64>,
    #[prost(message, repeated, tag = "1")]
    folders: Vec<Folder>,
}
#[derive(Clone, PartialEq, Message)]
struct Folder {
    #[prost(fixed64, repeated, tag = "1")]
    guild_ids: Vec<u64>,
    #[prost(message, optional, tag = "2")]
    id: Option<Int>,
    #[prost(message, optional, tag = "3")]
    name: Option<Str>,
    #[prost(message, optional, tag = "4")]
    color: Option<UInt>,
}
#[derive(Clone, PartialEq, Message)]
struct Int {
    #[prost(int64, tag = "1")]
    value: i64,
}
#[derive(Clone, PartialEq, Message)]
struct UInt {
    #[prost(uint64, tag = "1")]
    value: u64,
}
#[derive(Clone, PartialEq, Message)]
struct Str {
    #[prost(string, tag = "1")]
    value: String,
}
fn string(v: &Value) -> Option<String> {
    v.as_str()
        .map(str::to_owned)
        .or_else(|| v.as_u64().map(|x| x.to_string()))
}
fn field(v: &Value, key: &str) -> Option<String> {
    v.get(key).and_then(string)
}
fn assign(dst: &mut Option<String>, v: &Value, key: &str) {
    if v.get(key).is_some() {
        *dst = field(v, key);
    }
}
fn roles(v: &Value) -> Option<Vec<Role>> {
    v.get("roles")?.as_array().map(|a| {
        a.iter()
            .filter_map(|r| {
                Some(Role {
                    id: field(r, "id")?,
                    name: field(r, "name"),
                    color: r.get("color").and_then(Value::as_u64),
                    position: r.get("position").and_then(Value::as_i64),
                })
            })
            .collect()
    })
}
fn user(s: &mut AccountSnapshot, v: &Value) {
    let Some(id) = field(v, "id") else { return };
    let u = s.users.entry(id.clone()).or_insert_with(|| User {
        id,
        ..Default::default()
    });
    assign(&mut u.username, v, "username");
    assign(&mut u.display_name, v, "global_name");
    assign(&mut u.avatar, v, "avatar");
    if let Some(x) = v.get("bot") {
        u.bot = x.as_bool();
    }
}
fn presence(s: &mut AccountSnapshot, v: &Value) {
    if let Some(u) = v.get("user") {
        user(s, u);
    }
    let Some(id) = v
        .get("user")
        .and_then(|u| field(u, "id"))
        .or_else(|| field(v, "user_id"))
    else {
        return;
    };
    let u = s.users.entry(id.clone()).or_insert_with(|| User {
        id,
        ..Default::default()
    });
    assign(&mut u.status, v, "status");
    if let Some(activities) = v.get("activities").and_then(Value::as_array) {
        u.activities = activities
            .iter()
            .map(|a| Activity {
                kind: a.get("type").and_then(Value::as_u64),
                name: field(a, "name"),
                state: field(a, "state"),
                details: field(a, "details"),
            })
            .collect();
    }
}
fn presences(s: &mut AccountSnapshot, v: &Value) {
    if let Some(a) = v.as_array() {
        for x in a {
            if x.is_array() {
                presences(s, x)
            } else {
                presence(s, x)
            }
        }
    } else if v.get("user").is_some() || v.get("user_id").is_some() {
        presence(s, v);
    } else if let Some(o) = v.as_object() {
        for x in o.values() {
            presences(s, x);
        }
    }
}
fn member(s: &mut AccountSnapshot, guild: &str, v: &Value) -> Option<String> {
    let u = v.get("user")?;
    let id = field(u, "id")?;
    user(s, u);
    let m = s
        .members
        .entry(guild.to_owned())
        .or_default()
        .entry(id.clone())
        .or_insert_with(|| Member {
            user_id: id.clone(),
            ..Default::default()
        });
    assign(&mut m.nick, v, "nick");
    assign(&mut m.avatar, v, "avatar");
    if let Some(a) = v.get("roles").and_then(Value::as_array) {
        m.roles = a.iter().filter_map(string).collect();
    }
    if let Some(p) = v.get("presence") {
        presence(s, p);
    }
    Some(id)
}
fn list_item(s: &mut AccountSnapshot, guild: &str, v: &Value) -> Option<MemberListItem> {
    if let Some(m) = v.get("member") {
        return member(s, guild, m).map(MemberListItem::Member);
    }
    let g = v.get("group")?;
    Some(MemberListItem::Group {
        id: field(g, "id")?,
        count: g.get("count")?.as_u64()?,
    })
}
fn member_list_update(s: &mut AccountSnapshot, v: &Value) {
    let Some(guild) = field(v, "guild_id") else {
        return;
    };
    let Some(mut list) = s.selected_member_list.take() else {
        return;
    };
    if list.guild_id != guild || (list.list_id.is_some() && field(v, "id") != list.list_id) {
        s.selected_member_list = Some(list);
        return;
    }
    if list.list_id.is_none() {
        list.list_id = field(v, "id");
    }
    if let Some(n) = v.get("member_count").and_then(Value::as_u64) {
        list.member_count = Some(n);
    }
    if let Some(n) = v.get("online_count").and_then(Value::as_u64) {
        list.online_count = Some(n);
    }
    let index = |v: &Value| {
        v.as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .filter(|n| *n <= 100_000)
    };
    if let Some(ops) = v.get("ops").and_then(Value::as_array) {
        for op in ops {
            match op.get("op").and_then(Value::as_str) {
                Some("SYNC") => {
                    let Some(r) = op
                        .get("range")
                        .and_then(Value::as_array)
                        .filter(|r| r.len() == 2)
                    else {
                        continue;
                    };
                    let (Some(a), Some(b)) = (index(&r[0]), index(&r[1])) else {
                        continue;
                    };
                    let Some(items) = op.get("items").and_then(Value::as_array) else {
                        continue;
                    };
                    if b < a || items.len() != b - a + 1 {
                        continue;
                    }
                    for (i, item) in items
                        .iter()
                        .enumerate()
                        .take(MEMBER_LIST_LIMIT.saturating_sub(a))
                    {
                        if let Some(item) = list_item(s, &guild, item) {
                            list.items.insert(a + i, item);
                        } else {
                            list.items.remove(&(a + i));
                        }
                    }
                }
                Some("INSERT") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    if i >= MEMBER_LIST_LIMIT {
                        continue;
                    }
                    let Some(item) = op.get("item").and_then(|v| list_item(s, &guild, v)) else {
                        continue;
                    };
                    list.items = list
                        .items
                        .into_iter()
                        .filter_map(|(k, v)| {
                            if k >= i {
                                k.checked_add(1)
                                    .filter(|n| *n < MEMBER_LIST_LIMIT)
                                    .map(|n| (n, v))
                            } else {
                                Some((k, v))
                            }
                        })
                        .collect();
                    list.items.insert(i, item);
                }
                Some("UPDATE") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    if list.items.contains_key(&i)
                        && let Some(item) = op.get("item").and_then(|v| list_item(s, &guild, v))
                    {
                        list.items.insert(i, item);
                    }
                }
                Some("DELETE") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    list.items = list
                        .items
                        .into_iter()
                        .filter_map(|(k, v)| {
                            if k == i {
                                None
                            } else if k > i {
                                Some((k - 1, v))
                            } else {
                                Some((k, v))
                            }
                        })
                        .collect();
                }
                _ => {}
            }
        }
    }
    s.selected_member_list = Some(list);
}
fn channel(s: &mut AccountSnapshot, v: &Value) {
    let Some(id) = field(v, "id") else { return };
    let pos = s.private_channels.iter().position(|c| c.id == id);
    let mut c = pos
        .map(|i| s.private_channels.remove(i))
        .unwrap_or_else(|| PrivateChannel {
            id,
            ..Default::default()
        });
    assign(&mut c.name, v, "name");
    assign(&mut c.last_message_id, v, "last_message_id");
    if let Some(k) = v.get("type").and_then(Value::as_u64) {
        c.kind = Some(k);
    }
    if let Some(rs) = v.get("recipients").and_then(Value::as_array) {
        c.recipient_ids = rs
            .iter()
            .filter_map(|r| {
                user(s, r);
                field(r, "id")
            })
            .collect();
    }
    if let Some(rs) = v.get("recipient_ids").and_then(Value::as_array) {
        c.recipient_ids = rs.iter().filter_map(string).collect();
    }
    s.private_channels.push(c);
}
fn sort(s: &mut AccountSnapshot) {
    s.private_channels.sort_by(|a, b| {
        let key = |c: &PrivateChannel| {
            c.last_message_id
                .as_deref()
                .and_then(|x| x.parse::<u64>().ok())
                .or_else(|| c.id.parse().ok())
                .unwrap_or(0)
        };
        key(b).cmp(&key(a)).then_with(|| a.id.cmp(&b.id))
    });
}
fn own_sessions(s: &mut AccountSnapshot, v: &Value) {
    let Some(sessions) = v.as_array() else {
        return;
    };
    let Some(session) = sessions
        .iter()
        .find(|v| v.get("session_id").and_then(Value::as_str) == Some("all"))
        .or_else(|| sessions.first())
    else {
        return;
    };
    if let Some(id) = s.current_user_id.clone() {
        let mut presence = session.clone();
        presence["user_id"] = Value::String(id);
        presence_fn(s, &presence);
    }
}
fn presence_fn(s: &mut AccountSnapshot, v: &Value) {
    presence(s, v);
}
fn settings(s: &mut AccountSnapshot, v: &Value) -> Result<(), String> {
    let p = if v.is_string() {
        v.as_str()
    } else {
        v.get("proto")
            .or_else(|| v.get("settings"))
            .and_then(Value::as_str)
    };
    if let Some(p) = p {
        let bytes = STANDARD.decode(p).map_err(|e| e.to_string())?;
        let decoded = Settings::decode(bytes.as_slice()).map_err(|e| e.to_string())?;
        s.settings_payloads.push(bytes);
        if s.settings_payloads.len() > 32 {
            s.settings_payloads.remove(0);
        }
        if let Some(settings) = decoded.status
            && let Some(id) = s.current_user_id.clone()
        {
            let user = s.users.entry(id.clone()).or_insert_with(|| User {
                id,
                ..Default::default()
            });
            if let Some(status) = settings.status {
                user.status = Some(status.value);
            }
            if let Some(custom) = settings.custom {
                user.activities.retain(|a| a.kind != Some(4));
                if !custom.text.is_empty() {
                    user.activities.insert(
                        0,
                        Activity {
                            kind: Some(4),
                            state: Some(custom.text),
                            ..Default::default()
                        },
                    );
                }
            }
        }
        if let Some(f) = decoded.folders {
            s.guild_positions = f.positions.into_iter().map(|id| id.to_string()).collect();
            s.guild_folders = f
                .folders
                .into_iter()
                .map(|f| GuildFolder {
                    id: f.id.map(|x| x.value.to_string()),
                    name: f.name.map(|x| x.value),
                    color: f.color.map(|x| x.value),
                    guild_ids: f.guild_ids.into_iter().map(|x| x.to_string()).collect(),
                })
                .collect();
        }
    }
    Ok(())
}
fn legacy(s: &mut AccountSnapshot, v: &Value) {
    if let Some(positions) = v.get("guild_positions").and_then(Value::as_array) {
        s.guild_positions = positions.iter().filter_map(string).collect();
    }
    if let Some(id) = s.current_user_id.clone() {
        let user = s.users.entry(id.clone()).or_insert_with(|| User {
            id,
            ..Default::default()
        });
        assign(&mut user.status, v, "status");
        if let Some(custom) = v.get("custom_status") {
            user.activities.retain(|a| a.kind != Some(4));
            if let Some(text) = field(custom, "text").filter(|s| !s.is_empty()) {
                user.activities.insert(
                    0,
                    Activity {
                        kind: Some(4),
                        state: Some(text),
                        ..Default::default()
                    },
                );
            }
        }
    }
    if let Some(a) = v.get("guild_folders").and_then(Value::as_array) {
        s.guild_folders = a
            .iter()
            .map(|f| GuildFolder {
                id: field(f, "id"),
                name: field(f, "name"),
                color: f.get("color").and_then(Value::as_u64),
                guild_ids: f
                    .get("guild_ids")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().filter_map(string).collect())
                    .unwrap_or_default(),
            })
            .collect();
    }
}
impl AccountState {
    pub fn select_member_list(&self, guild_id: &str, channel_id: &str) {
        let mut state = self.inner.write().expect("account lock poisoned");
        if state
            .selected_member_list
            .as_ref()
            .is_some_and(|list| list.guild_id == guild_id && list.channel_id == channel_id)
        {
            return;
        }
        state.selected_member_list = Some(MemberList {
            guild_id: guild_id.into(),
            channel_id: channel_id.into(),
            ..Default::default()
        });
    }
    pub fn clear_member_list(&self) {
        self.inner
            .write()
            .expect("account lock poisoned")
            .selected_member_list = None;
    }
    pub fn apply_ready(&self, v: Value) -> Result<(), String> {
        let mut s = AccountSnapshot::default();
        if let Some(u) = v.get("user") {
            user(&mut s, u);
            s.current_user_id = field(u, "id");
        }
        if let Some(a) = v.get("users").and_then(Value::as_array) {
            for u in a {
                user(&mut s, u);
            }
        }
        if let Some(a) = v.get("guilds").and_then(Value::as_array) {
            for g in a {
                let p = g.get("properties").unwrap_or(g);
                if let Some(id) = field(g, "id").or_else(|| field(p, "id")) {
                    s.guilds.insert(
                        id.clone(),
                        Guild {
                            id,
                            name: field(p, "name"),
                            icon: field(p, "icon"),
                            roles: roles(g).or_else(|| roles(p)),
                        },
                    );
                }
                if let Some(p) = g.get("presences") {
                    presences(&mut s, p);
                }
            }
        }
        if let Some(a) = v.get("private_channels").and_then(Value::as_array) {
            for c in a {
                channel(&mut s, c);
            }
        }
        if let Some(p) = v.get("presences") {
            presences(&mut s, p);
        }
        if let Some(p) = v.get("merged_presences") {
            presences(&mut s, p);
        }
        if let Some(relationships) = v.get("relationships").and_then(Value::as_array) {
            for relationship in relationships {
                if let Some(u) = relationship.get("user") {
                    user(&mut s, u);
                }
            }
        }
        if let Some(a) = v
            .get("user_guild_settings")
            .and_then(|x| x.get("entries"))
            .and_then(Value::as_array)
        {
            for entry in a {
                guild_notification(&mut s, entry);
            }
        }
        if let Some(x) = v.get("user_settings") {
            legacy(&mut s, x);
        }
        if let Some(x) = v.get("user_settings_proto") {
            let _ = settings(&mut s, x);
        }
        if let Some(sessions) = v.get("sessions") {
            own_sessions(&mut s, sessions);
        }
        sort(&mut s);
        let mut current = self.inner.write().map_err(|e| e.to_string())?;
        s.selected_member_list = current.selected_member_list.take().map(|list| MemberList {
            guild_id: list.guild_id,
            channel_id: list.channel_id,
            ..Default::default()
        });
        *current = s;
        Ok(())
    }
    pub fn apply_dispatch(&self, name: &str, v: Value) -> Result<(), String> {
        let mut s = self.inner.write().map_err(|e| e.to_string())?;
        match name {
            "READY" => {
                drop(s);
                return self.apply_ready(v);
            }
            "READY_SUPPLEMENTAL" => {
                if let Some(p) = v.get("merged_presences") {
                    presences(&mut s, p);
                }
                if let Some(gs) = v.get("guilds").and_then(Value::as_array) {
                    for g in gs {
                        if let Some(p) = g.get("presences") {
                            presences(&mut s, p);
                        }
                    }
                }
                if let Some(a) = v.get("lazy_private_channels").and_then(Value::as_array) {
                    for c in a {
                        channel(&mut s, c);
                    }
                }
            }
            "PRESENCE_UPDATE" => presence(&mut s, &v),
            "GUILD_MEMBER_LIST_UPDATE" => member_list_update(&mut s, &v),
            "GUILD_MEMBER_ADD" | "GUILD_MEMBER_UPDATE" => {
                if let Some(guild) = field(&v, "guild_id") {
                    member(&mut s, &guild, &v);
                }
            }
            "GUILD_MEMBER_REMOVE" => {
                if let (Some(g), Some(id)) = (
                    field(&v, "guild_id"),
                    v.get("user").and_then(|u| field(u, "id")),
                ) && let Some(m) = s.members.get_mut(&g)
                {
                    m.remove(&id);
                }
            }
            "SESSIONS_REPLACE" => own_sessions(&mut s, &v),
            "MESSAGE_CREATE" => {
                if let Some(author) = v.get("author") {
                    user(&mut s, author);
                }
                if let Some(channel) = field(&v, "channel_id")
                    && let Some(c) = s.private_channels.iter_mut().find(|c| c.id == channel)
                {
                    c.last_message_id = field(&v, "id");
                }
            }
            "GUILD_CREATE" | "GUILD_UPDATE" => {
                if let Some(id) = field(&v, "id") {
                    let guild = s.guilds.entry(id.clone()).or_insert_with(|| Guild {
                        id,
                        ..Default::default()
                    });
                    let properties = v.get("properties").unwrap_or(&v);
                    assign(&mut guild.name, properties, "name");
                    assign(&mut guild.icon, properties, "icon");
                    if let Some(r) = roles(&v).or_else(|| roles(properties)) {
                        guild.roles = Some(r);
                    }
                }
            }
            "GUILD_DELETE" => {
                if v.get("unavailable").and_then(Value::as_bool) != Some(true)
                    && let Some(id) = field(&v, "id")
                {
                    s.guilds.remove(&id);
                }
            }

            "USER_GUILD_SETTINGS_UPDATE" => guild_notification(&mut s, &v),
            "USER_UPDATE" => user(&mut s, &v),
            "USER_SETTINGS_UPDATE" => legacy(&mut s, &v),
            "USER_SETTINGS_PROTO_UPDATE" => {
                if let Some(x) = v.get("settings")
                    && x.get("type").and_then(Value::as_u64).unwrap_or(1) == 1
                {
                    settings(&mut s, x)?;
                }
            }
            "CHANNEL_CREATE" | "CHANNEL_UPDATE" => {
                if v.get("guild_id").is_none_or(Value::is_null)
                    && (s
                        .private_channels
                        .iter()
                        .any(|c| Some(c.id.as_str()) == v.get("id").and_then(Value::as_str))
                        || matches!(v.get("type").and_then(Value::as_u64), Some(1 | 3)))
                {
                    channel(&mut s, &v);
                }
            }
            "CHANNEL_DELETE" => {
                if let Some(id) = field(&v, "id") {
                    s.private_channels.retain(|c| c.id != id);
                }
            }
            _ => {}
        }
        sort(&mut s);
        Ok(())
    }
    pub fn user(&self, id: &str) -> Option<User> {
        self.inner.read().ok()?.users.get(id).cloned()
    }
    pub fn snapshot(&self) -> AccountSnapshot {
        self.inner.read().expect("account lock poisoned").clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn guild_notification_ready_and_updates() {
        let state = AccountState::default();
        state.apply_ready(json!({"user_guild_settings":{"entries":[{"guild_id":"1","message_notifications":1,"muted":false,"channel_overrides":[{"channel_id":"2","message_notifications":3,"muted":true},{"channel_id":"3","message_notifications":99}]}]}})).unwrap();
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({"guild_id":"1","muted":true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(
            guild.message_notifications,
            Some(NotificationLevel::Mentions)
        );
        assert_eq!(guild.muted, Some(true));
        assert_eq!(
            guild.channel_overrides["3"].message_notifications,
            Some(NotificationLevel::Unknown(99))
        );
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","muted":false}],"message_notifications":"bad"})).unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(guild.channel_overrides.len(), 1);
        assert_eq!(
            guild.channel_overrides["2"].message_notifications,
            Some(NotificationLevel::Inherit)
        );
        assert_eq!(guild.channel_overrides["2"].muted, Some(false));
        state
            .apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":null}))
            .unwrap();
    }
    #[test]
    fn legacy_folders_keep_order() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"2"},{"id":"1"}],"user_settings":{"guild_folders":[{"guild_ids":["1"]},{"id":"8","guild_ids":["2"]}]}})).unwrap();
        assert_eq!(s.snapshot().guild_folders[0].guild_ids, ["1"]);
    }
    #[test]
    fn proto_folders() {
        let p = Settings {
            status: None,
            folders: Some(Folders {
                positions: vec![42],
                folders: vec![Folder {
                    guild_ids: vec![42],
                    id: Some(Int { value: 7 }),
                    name: None,
                    color: None,
                }],
            }),
        };
        let s = AccountState::default();
        s.apply_ready(json!({"user_settings_proto":STANDARD.encode(p.encode_to_vec())}))
            .unwrap();
        assert_eq!(s.snapshot().guild_folders[0].id.as_deref(), Some("7"));
    }
    #[test]
    fn dm_order_and_fallback() {
        let s = AccountState::default();
        s.apply_ready(json!({"private_channels":[{"id":"10","type":1},{"id":"2","type":1,"last_message_id":"20"}]})).unwrap();
        assert_eq!(s.snapshot().private_channels[0].id, "2");
    }
    #[test]
    fn presence_merge() {
        let s = AccountState::default();
        s.apply_ready(json!({"users":[{"id":"1","username":"a","avatar":"x"}]}))
            .unwrap();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"status":"idle"}),
        )
        .unwrap();
        let v = s.snapshot();
        let u = v.user("1").unwrap();
        assert_eq!(u.avatar.as_deref(), Some("x"));
        assert_eq!(u.status.as_deref(), Some("idle"));
    }
    #[test]
    fn supplemental_and_partial_user() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1","username":"a"}}))
            .unwrap();
        s.apply_dispatch("READY_SUPPLEMENTAL",json!({"merged_presences":{"friends":[{"user":{"id":"1"},"status":"dnd"}]},"lazy_private_channels":[{"id":"4","type":1}]})).unwrap();
        s.apply_dispatch("USER_UPDATE", json!({"id":"1","global_name":"A"}))
            .unwrap();
        let x = s.snapshot();
        assert_eq!(x.current_user().unwrap().username.as_deref(), Some("a"));
        assert_eq!(x.current_user().unwrap().status.as_deref(), Some("dnd"));
        assert_eq!(x.private_channels.len(), 1);
    }
}

#[cfg(test)]
mod fidelity_tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn legacy_and_deduplicated_presences_are_both_projected() {
        let state = AccountState::default();
        state.apply_ready(json!({"user":{"id":"1"},"users":[{"id":"2","username":"friend","avatar":"avatar"}],"presences":[{"user":{"id":"2"},"status":"idle","activities":[{"type":0,"name":"Game"}]}],"sessions":[{"session_id":"all","status":"dnd"}]})).unwrap();
        assert_eq!(state.user("2").unwrap().status.as_deref(), Some("idle"));
        assert_eq!(state.user("1").unwrap().status.as_deref(), Some("dnd"));
        state
            .apply_dispatch(
                "READY_SUPPLEMENTAL",
                json!({"merged_presences":{"friends":[{"user_id":"2","status":"online"}]}}),
            )
            .unwrap();
        let user = state.user("2").unwrap();
        assert_eq!(user.status.as_deref(), Some("online"));
        assert_eq!(user.activities[0].name.as_deref(), Some("Game"));
        assert_eq!(user.avatar.as_deref(), Some("avatar"));
    }
    #[test]
    fn new_dm_message_changes_order_without_erasing_identity() {
        let state = AccountState::default();
        state.apply_ready(json!({"private_channels":[{"id":"10","type":1,"last_message_id":"100","recipients":[{"id":"2","username":"friend"}]},{"id":"11","type":1,"last_message_id":"200"}]})).unwrap();
        assert_eq!(state.snapshot().private_channels[0].id, "11");
        state
            .apply_dispatch(
                "MESSAGE_CREATE",
                json!({"id":"300","channel_id":"10","author":{"id":"2","avatar":"new_avatar"}}),
            )
            .unwrap();
        assert_eq!(state.snapshot().private_channels[0].id, "10");
        assert_eq!(state.user("2").unwrap().username.as_deref(), Some("friend"));
    }
    #[test]
    fn protobuf_wire_fixture_preserves_unknown_data() {
        // Preloaded settings field14 -> folders field1 -> guild_ids packed fixed64.
        let wire = vec![
            0x72, 12, 0x0a, 10, 0x0a, 8, 42, 0, 0, 0, 0, 0, 0, 0, 0xf8, 0x07, 1,
        ];
        let state = AccountState::default();
        state
            .apply_ready(json!({"user_settings_proto":STANDARD.encode(&wire)}))
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.guild_folders[0].guild_ids, ["42"]);
        assert_eq!(snapshot.settings_payloads[0], wire);
    }
}

#[cfg(test)]
mod member_tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn list_projection_stays_within_first_hundred_slots() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        let items: Vec<_> = (0..101)
            .map(|i| json!({"member":{"user":{"id":i.to_string()}}}))
            .collect();
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","ops":[{"op":"SYNC","range":[0,100],"items":items},{"op":"INSERT","index":0,"item":{"member":{"user":{"id":"new"}}}}]})).unwrap();
        let snapshot = s.snapshot();
        let list = snapshot.selected_member_list.unwrap();
        assert_eq!(list.items.len(), 100);
        assert_eq!(list.items[&0], MemberListItem::Member("new".into()));
        assert!(!list.items.contains_key(&100));
        assert!(!snapshot.users.contains_key("100"));
    }
    #[test]
    fn selection_survives_ready_but_resets_list_and_same_selection_is_stable() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"old","member_count":1,"ops":[{"op":"SYNC","range":[0,0],"items":[{"member":{"user":{"id":"u"}}}]}]})).unwrap();
        s.select_member_list("g", "c");
        assert_eq!(
            s.snapshot()
                .selected_member_list
                .unwrap()
                .list_id
                .as_deref(),
            Some("old")
        );
        s.apply_ready(json!({})).unwrap();
        let list = s.snapshot().selected_member_list.unwrap();
        assert_eq!(
            (list.guild_id.as_str(), list.channel_id.as_str()),
            ("g", "c")
        );
        assert!(list.list_id.is_none());
        assert!(list.member_count.is_none());
        assert!(list.items.is_empty());
    }
    #[test]
    fn sparse_list_operations_and_member_updates() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","member_count":2,"ops":[{"op":"SYNC","range":[1,2],"items":[{"group":{"id":"online","count":2}},{"member":{"user":{"id":"u","username":"Name"},"nick":"N","roles":["r"],"presence":{"user":{"id":"u"},"status":"online"}}}]}]})).unwrap();
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","ops":[{"op":"INSERT","index":2,"item":{"member":{"user":{"id":"v"}}}},{"op":"DELETE","index":1},{"op":"UPDATE","index":1,"item":{"member":{"user":{"id":"v"},"nick":"V"}}},{"op":"DELETE","index":999999999}]})).unwrap();
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"nick":null,"avatar":"a","roles":[]}),
        )
        .unwrap();
        let x = s.snapshot();
        let l = x.selected_member_list.unwrap();
        assert!(!l.items.contains_key(&0));
        assert_eq!(l.items[&1], MemberListItem::Member("v".into()));
        assert_eq!(l.items[&2], MemberListItem::Member("u".into()));
        assert_eq!(x.members["g"]["u"].nick, None);
        assert_eq!(x.members["g"]["u"].avatar.as_deref(), Some("a"));
        assert_eq!(x.users["u"].status.as_deref(), Some("online"));
        s.select_member_list("g", "other");
        assert!(s.snapshot().selected_member_list.unwrap().items.is_empty());
    }
}
