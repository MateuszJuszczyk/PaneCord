//! Pure, conservative VIEW_CHANNEL evaluation. No fetching or UI policy.
use crate::{AccountSnapshot, AccountState};
use serde_json::Value;
use std::collections::{HashMap, HashSet};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Visibility {
    Allowed,
    Denied,
    Unknown,
}
/// Discord permission bits this crate evaluates.
pub const VIEW_CHANNEL: u64 = 1024;
pub const ADMINISTRATOR: u64 = 8;
pub const MANAGE_MESSAGES: u64 = 8192;
pub const MANAGE_CHANNELS: u64 = 1 << 4;
pub const CONNECT: u64 = 1 << 20;
pub const MANAGE_THREADS: u64 = 1 << 34;
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PermissionOverwrite {
    pub id: String,
    /// Discord overwrite type: 0 role, 1 member. Other values remain unknown.
    pub kind: u64,
    pub allow: Option<String>,
    pub deny: Option<String>,
}

pub(crate) fn raw_bitfield(v: &Value) -> Option<String> {
    let raw = v
        .as_str()
        .map(str::to_owned)
        .or_else(|| v.as_u64().map(|n| n.to_string()))?;
    (!raw.is_empty() && raw.bytes().all(|b| b.is_ascii_digit())).then_some(raw)
}
// Only low bits are needed. Wrapping arithmetic safely handles arbitrary-width decimal strings.
fn bits(raw: &str) -> Option<u64> {
    if raw.is_empty() || !raw.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(raw.bytes().fold(0_u64, |n, b| {
        n.wrapping_mul(10).wrapping_add(u64::from(b - b'0'))
    }))
}
pub(crate) fn parse_overwrites(v: &Value) -> Option<Vec<PermissionOverwrite>> {
    v.as_array()?
        .iter()
        .map(|v| {
            Some(PermissionOverwrite {
                id: crate::field(v, "id")?,
                kind: v.get("type")?.as_u64()?,
                allow: v.get("allow").and_then(raw_bitfield),
                deny: v.get("deny").and_then(raw_bitfield),
            })
        })
        .collect()
}
pub(crate) fn role_dispatch(s: &mut AccountSnapshot, name: &str, v: &Value) {
    let Some(g) = crate::field(v, "guild_id").and_then(|id| s.guilds.get_mut(&id)) else {
        return;
    };
    // An individual event cannot turn a missing role inventory into a complete one.
    let Some(roles) = &mut g.roles else {
        return;
    };
    if name == "GUILD_ROLE_DELETE" {
        if let Some(id) = crate::field(v, "role_id") {
            roles.retain(|r| r.id != id);
        }
    } else if let Some(v) = v.get("role")
        && let Some(id) = crate::field(v, "id")
    {
        let index = roles.iter().position(|r| r.id == id);
        let r = if let Some(i) = index {
            &mut roles[i]
        } else {
            roles.push(crate::Role {
                id,
                ..Default::default()
            });
            roles.last_mut().expect("inserted role")
        };
        crate::assign(&mut r.name, v, "name");
        crate::optional(&mut r.color, v, "color", Value::as_u64);
        crate::optional(&mut r.position, v, "position", Value::as_i64);
        if let Some(value) = v.get("permissions") {
            r.permissions = raw_bitfield(value);
        }
    }
}
impl AccountSnapshot {
    pub fn channel_visibility(&self, guild: &str, channel: &str, user: &str) -> Visibility {
        self.visibility(guild, channel, user)
            .unwrap_or(Visibility::Unknown)
    }
    /// Whether one user holds a specific permission bit in a channel. `Unknown` means
    /// the projection is incomplete, so callers must not treat it as granted.
    pub fn channel_permission(
        &self,
        guild: &str,
        channel: &str,
        user: &str,
        bit: u64,
    ) -> Visibility {
        match self.permission_bits(guild, channel, user) {
            Some(bits) if bits & bit != 0 => Visibility::Allowed,
            Some(_) => Visibility::Denied,
            None => Visibility::Unknown,
        }
    }
    fn visibility(&self, guild: &str, channel: &str, user: &str) -> Option<Visibility> {
        Some(
            if self.permission_bits(guild, channel, user)? & VIEW_CHANNEL != 0 {
                Visibility::Allowed
            } else {
                Visibility::Denied
            },
        )
    }
    /// Precomputed guild-level permission base for one user so scanning all channels in a
    /// guild avoids O(channels * member_roles * guild_roles) linear scans.
    fn guild_permission_base<'a>(
        &'a self,
        guild: &str,
        user: &str,
    ) -> Option<GuildPermissionBase<'a>> {
        let g = self.guilds.get(guild)?;
        if g.unavailable {
            return None;
        }
        if g.owner_id.as_deref() == Some(user) {
            return Some(GuildPermissionBase::All);
        }
        let roles = g.roles.as_ref()?;
        let member = self.members.get(guild)?.get(user)?;
        let ids = member.role_ids.as_ref()?;
        let role_map: HashMap<&str, Option<&str>> = roles
            .iter()
            .map(|r| (r.id.as_str(), r.permissions.as_deref()))
            .collect();
        let mut base = 0u64;
        for id in std::iter::once(guild).chain(ids.iter().map(String::as_str)) {
            let perms = (*role_map.get(id)?)?;
            base |= bits(perms)?;
        }
        if base & ADMINISTRATOR != 0 {
            return Some(GuildPermissionBase::All);
        }
        g.owner_id.as_ref()?;
        let role_ids: HashSet<&str> = ids.iter().map(String::as_str).collect();
        Some(GuildPermissionBase::Scoped { base, role_ids })
    }

    fn permission_bits_in_channels(
        channels: &std::collections::BTreeMap<String, crate::GuildChannel>,
        guild: &str,
        c: &crate::GuildChannel,
        user: &str,
        guild_base: Option<&GuildPermissionBase<'_>>,
    ) -> Option<u64> {
        let kind = c.kind?;
        if matches!(kind, 10..=12) {
            let parent = channels.get(c.parent_id.as_deref()?)?;
            // Reject malformed thread-parent chains, including cycles.
            if matches!(parent.kind?, 10..=12) {
                return None;
            }
            return match Self::permission_bits_in_channels(
                channels, guild, parent, user, guild_base,
            )? {
                bits if bits & VIEW_CHANNEL == 0 => Some(bits),
                // Private thread membership and manage-thread access are not projected yet.
                bits if kind != 12 => Some(bits),
                _ => None,
            };
        }
        if !matches!(kind, 0 | 2 | 4 | 5 | 13 | 14 | 15 | 16) {
            return None;
        }
        match guild_base? {
            GuildPermissionBase::All => Some(u64::MAX),
            GuildPermissionBase::Scoped { base, role_ids } => {
                let overwrites = c.permission_overwrites.as_ref()?;
                let mut stages = [(0, 0); 3];
                for o in overwrites {
                    let stage = match o.kind {
                        0 if o.id == guild => Some(0),
                        0 if role_ids.contains(o.id.as_str()) => Some(1),
                        1 if o.id == user => Some(2),
                        0 | 1 => None,
                        _ => return None,
                    };
                    if let Some(i) = stage {
                        stages[i].0 |= bits(o.deny.as_deref()?)?;
                        stages[i].1 |= bits(o.allow.as_deref()?)?;
                    }
                }
                let mut result = *base;
                for (deny, allow) in stages {
                    result = (result & !deny) | allow;
                }
                Some(result)
            }
        }
    }

    /// Channels a member with no roles cannot use, which Discord marks with a lock: hidden from
    /// `@everyone`, or for voice and stage channels closed to it. Categories and threads carry no
    /// mark, and a channel whose permissions are not fully known is left out rather than guessed.
    pub fn guild_private_channels(&self, guild: &str) -> HashSet<String> {
        let everyone = self
            .guilds
            .get(guild)
            .and_then(|g| g.roles.as_ref()?.iter().find(|role| role.id == guild))
            .and_then(|role| bits(role.permissions.as_deref()?));
        let (Some(base), Some(channels)) = (everyone, self.guild_channels.get(guild)) else {
            return HashSet::new();
        };
        if base & ADMINISTRATOR != 0 {
            return HashSet::new();
        }
        let private = |channel: &crate::GuildChannel| -> Option<bool> {
            let needed = match channel.kind? {
                0 | 5 | 14 | 15 | 16 => VIEW_CHANNEL,
                2 | 13 => VIEW_CHANNEL | CONNECT,
                _ => return None,
            };
            let mut result = base;
            for o in channel.permission_overwrites.as_ref()? {
                if o.kind == 0 && o.id == guild {
                    result = (result & !bits(o.deny.as_deref()?)?) | bits(o.allow.as_deref()?)?;
                }
            }
            Some(result & needed != needed)
        };
        channels
            .iter()
            .filter(|(_, channel)| private(channel) == Some(true))
            .map(|(id, _)| id.clone())
            .collect()
    }

    /// Final permission bitfield for one user in one channel, or `None` when the
    /// projection is incomplete. Threads inherit their parent's bits.
    pub fn permission_bits(&self, guild: &str, channel: &str, user: &str) -> Option<u64> {
        let g = self.guilds.get(guild)?;
        if g.unavailable {
            return None;
        }
        let channels = self.guild_channels.get(guild)?;
        let c = channels.get(channel)?;
        let base = self.guild_permission_base(guild, user);
        Self::permission_bits_in_channels(channels, guild, c, user, base.as_ref())
    }
}

enum GuildPermissionBase<'a> {
    All,
    Scoped {
        base: u64,
        role_ids: HashSet<&'a str>,
    },
}

impl AccountState {
    /// Read all known channel decisions for the current user under one account lock.
    pub fn guild_channel_visibilities(&self, guild: &str) -> Option<Vec<(String, Visibility)>> {
        self.inner.read().ok()?.guild_channel_visibilities(guild)
    }
}

impl AccountSnapshot {
    /// All known channel decisions for the current user in one guild.
    pub fn guild_channel_visibilities(&self, guild: &str) -> Option<Vec<(String, Visibility)>> {
        let s = self;
        let g = s.guilds.get(guild)?;
        let user = s.current_user_id.as_deref();
        let base = if g.unavailable {
            None
        } else {
            user.and_then(|u| s.guild_permission_base(guild, u))
        };
        let Some(channels) = s.guild_channels.get(guild) else {
            return Some(Vec::new());
        };
        let mut out = Vec::with_capacity(channels.len());
        for (id, channel) in channels {
            let decision = if g.unavailable {
                Visibility::Unknown
            } else if let Some(user) = user {
                match AccountSnapshot::permission_bits_in_channels(
                    channels,
                    guild,
                    channel,
                    user,
                    base.as_ref(),
                ) {
                    Some(bits) if bits & VIEW_CHANNEL != 0 => Visibility::Allowed,
                    Some(_) => Visibility::Denied,
                    None => Visibility::Unknown,
                }
            } else {
                Visibility::Unknown
            };
            out.push((id.clone(), decision));
        }
        Some(out)
    }
}

impl AccountState {
    /// Channels where the current user holds `MANAGE_MESSAGES`, under one account lock.
    /// Channels with an incomplete projection are omitted rather than assumed granted.
    pub fn guild_manageable_channels(&self, guild: &str) -> Option<Vec<String>> {
        let s = self.inner.read().ok()?;
        let g = s.guilds.get(guild)?;
        let user = s.current_user_id.as_deref()?;
        if g.unavailable {
            return Some(Vec::new());
        }
        let base = s.guild_permission_base(guild, user);
        let Some(channels) = s.guild_channels.get(guild) else {
            return Some(Vec::new());
        };
        Some(
            channels
                .iter()
                .filter(|(_, channel)| {
                    AccountSnapshot::permission_bits_in_channels(
                        channels,
                        guild,
                        channel,
                        user,
                        base.as_ref(),
                    )
                    .is_some_and(|bits| bits & MANAGE_MESSAGES != 0)
                })
                .map(|(id, _)| id.clone())
                .collect(),
        )
    }

    /// Whether the current user holds one permission bit in one channel, with channel
    /// overwrites applied. `Unknown` means the projection is incomplete, so a caller must
    /// not read it as granted.
    pub fn current_user_channel_permission(
        &self,
        guild: &str,
        channel: &str,
        bit: u64,
    ) -> Visibility {
        let Ok(s) = self.inner.read() else {
            return Visibility::Unknown;
        };
        let Some(user) = s.current_user_id.as_deref() else {
            return Visibility::Unknown;
        };
        s.channel_permission(guild, channel, user, bit)
    }

    /// The current user's server-wide permission bits for every guild whose projection is
    /// complete enough to say. The owner and an administrator hold every bit.
    pub fn current_user_guild_permissions(&self) -> Vec<(String, u64)> {
        let Ok(s) = self.inner.read() else {
            return Vec::new();
        };
        let Some(user) = s.current_user_id.as_deref() else {
            return Vec::new();
        };
        s.guilds
            .keys()
            .filter_map(|guild| {
                let bits = match s.guild_permission_base(guild, user)? {
                    GuildPermissionBase::All => u64::MAX,
                    GuildPermissionBase::Scoped { base, .. } => base,
                };
                Some((guild.clone(), bits))
            })
            .collect()
    }

    /// The signed-in user's standing in the role hierarchy of every guild whose owner, roles
    /// and own membership are projected: who owns it and the position of the user's highest
    /// role (`@everyone` is 0). Discord lets a member act on another only when this is higher
    /// than the target's highest role; the owner is above every role.
    pub fn current_user_guild_standing(&self) -> Vec<(String, String, i64)> {
        let Ok(s) = self.inner.read() else {
            return Vec::new();
        };
        let Some(user) = s.current_user_id.as_deref() else {
            return Vec::new();
        };
        s.guilds
            .iter()
            .filter_map(|(id, guild)| {
                if guild.unavailable {
                    return None;
                }
                let owner = guild.owner_id.clone()?;
                let roles = guild.roles.as_ref()?;
                let own = s.members.get(id)?.get(user)?.role_ids.as_ref()?;
                let highest = roles
                    .iter()
                    .filter(|role| own.contains(&role.id))
                    .filter_map(|role| role.position)
                    .max()
                    .unwrap_or(0);
                Some((id.clone(), owner, highest))
            })
            .collect()
    }

    /// Whether an event can change the current user's projected membership permissions.
    pub fn affects_current_member_visibility(&self, kind: &str, data: &Value) -> bool {
        let Ok(s) = self.inner.read() else {
            return false;
        };
        let Some(user) = s.current_user_id.as_deref() else {
            return false;
        };
        fn matches_member(v: &Value, user: &str) -> bool {
            let id = v
                .get("user")
                .and_then(|u| crate::field(u, "id"))
                .or_else(|| crate::field(v, "user_id"));
            id.as_deref() == Some(user)
        }
        match kind {
            "GUILD_MEMBER_ADD" | "GUILD_MEMBER_REMOVE" => matches_member(data, user),
            "GUILD_MEMBER_UPDATE" => data.get("roles").is_some() && matches_member(data, user),
            "GUILD_MEMBER_LIST_UPDATE" => {
                fn contains(v: &Value, user: &str) -> bool {
                    match v {
                        Value::Object(o) => {
                            o.get("member").is_some_and(|m| {
                                m.get("roles").is_some() && matches_member(m, user)
                            }) || o.values().any(|v| contains(v, user))
                        }
                        Value::Array(a) => a.iter().any(|v| contains(v, user)),
                        _ => false,
                    }
                }
                contains(data, user)
            }
            _ => false,
        }
    }
    /// Narrow read; never treats unknown metadata as permission to show or hide a channel.
    pub fn channel_visibility(&self, guild: &str, channel: &str, user: &str) -> Visibility {
        self.inner
            .read()
            .map(|s| s.channel_visibility(guild, channel, user))
            .unwrap_or(Visibility::Unknown)
    }
    /// Narrow read for one permission bit; `Unknown` when the projection is incomplete.
    pub fn channel_permission(
        &self,
        guild: &str,
        channel: &str,
        user: &str,
        bit: u64,
    ) -> Visibility {
        self.inner
            .read()
            .map(|s| s.channel_permission(guild, channel, user, bit))
            .unwrap_or(Visibility::Unknown)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn fixture() -> AccountState {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"u","avatar":"global"},"guilds":[{
            "id":"g","owner_id":"owner","icon":"icon",
            "roles":[{"id":"g","permissions":"0"},{"id":"r","permissions":"1024"},{"id":"s","permissions":"0"}],
            "members":[{"user":{"id":"u"},"roles":["r","s"],"avatar":"guild-avatar"}],
            "channels":[{"id":"c","type":0,"permission_overwrites":[]}]
        }]})).unwrap();
        s
    }
    fn view(s: &AccountState) -> Visibility {
        s.channel_visibility("g", "c", "u")
    }
    fn overwrite(s: &AccountState, entries: Value) {
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","permission_overwrites":entries}),
        )
        .unwrap();
    }
    #[test]
    fn precedence_table() {
        let cases = [
            (json!([]), Visibility::Allowed),
            (
                json!([{"id":"g","type":0,"deny":"1024","allow":"0"}]),
                Visibility::Denied,
            ),
            (
                json!([{"id":"g","type":0,"deny":"1024","allow":"0"},{"id":"r","type":0,"deny":"0","allow":"1024"}]),
                Visibility::Allowed,
            ),
            (
                json!([{"id":"r","type":0,"deny":"1024","allow":"0"},{"id":"s","type":0,"deny":"0","allow":"1024"}]),
                Visibility::Allowed,
            ),
            (
                json!([{"id":"r","type":0,"deny":"0","allow":"1024"},{"id":"u","type":1,"deny":"1024","allow":"0"}]),
                Visibility::Denied,
            ),
            (
                json!([{"id":"r","type":0,"deny":"1024","allow":"0"},{"id":"u","type":1,"deny":"0","allow":"1024"}]),
                Visibility::Allowed,
            ),
        ];
        for (entries, expected) in cases {
            let s = fixture();
            overwrite(&s, entries);
            assert_eq!(view(&s), expected);
        }
        let s = fixture();
        overwrite(&s, json!([{"id":"g","type":0,"deny":"1024","allow":"0"}]));
        assert_eq!(s.channel_visibility("g", "c", "owner"), Visibility::Allowed);
        s.apply_dispatch(
            "GUILD_ROLE_UPDATE",
            json!({"guild_id":"g","role":{"id":"r","permissions":"8"}}),
        )
        .unwrap();
        assert_eq!(view(&s), Visibility::Allowed);
    }
    #[test]
    fn everyone_and_arbitrary_width_decimal_fields() {
        let s = fixture();
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"roles":[]}),
        )
        .unwrap();
        assert_eq!(view(&s), Visibility::Denied);
        // 2^128 + VIEW_CHANNEL, beyond u128 as well as u64.
        s.apply_dispatch("GUILD_ROLE_UPDATE", json!({"guild_id":"g","role":{"id":"g","permissions":"340282366920938463463374607431768212480"}})).unwrap();
        assert_eq!(view(&s), Visibility::Allowed);
        overwrite(
            &s,
            json!([{"id":"u","type":1,"deny":"340282366920938463463374607431768212480","allow":0}]),
        );
        assert_eq!(view(&s), Visibility::Denied);
        for raw in [
            json!("-1"),
            json!("1e3"),
            json!(1.5),
            Value::Null,
            json!(""),
        ] {
            s.apply_dispatch(
                "GUILD_ROLE_UPDATE",
                json!({"guild_id":"g","role":{"id":"g","permissions":raw}}),
            )
            .unwrap();
            assert_eq!(view(&s), Visibility::Unknown);
        }
    }
    #[test]
    fn sparse_null_invalid_and_lifecycle_knownness() {
        let s = fixture();
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"nick":"new"}),
        )
        .unwrap();
        s.apply_dispatch(
            "GUILD_ROLE_UPDATE",
            json!({"guild_id":"g","role":{"id":"r","name":"renamed"}}),
        )
        .unwrap();
        s.apply_dispatch("CHANNEL_UPDATE", json!({"id":"c","topic":"topic"}))
            .unwrap();
        assert_eq!(view(&s), Visibility::Allowed);
        assert_eq!(
            s.snapshot().members["g"]["u"].avatar.as_deref(),
            Some("guild-avatar")
        );
        assert_eq!(s.user("u").unwrap().avatar.as_deref(), Some("global"));
        assert_eq!(s.snapshot().guilds["g"].icon.as_deref(), Some("icon"));
        overwrite(&s, Value::Null);
        assert_eq!(view(&s), Visibility::Unknown);
        overwrite(&s, json!([]));
        assert_eq!(view(&s), Visibility::Allowed);
        overwrite(&s, json!([{"type":0,"allow":"0","deny":"0"}]));
        assert_eq!(view(&s), Visibility::Unknown);
        overwrite(&s, json!([]));
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"roles":null}),
        )
        .unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"roles":["r"]}),
        )
        .unwrap();
        s.apply_dispatch("GUILD_DELETE", json!({"id":"g","unavailable":true}))
            .unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
        s.apply_dispatch("GUILD_CREATE", json!({"id":"g"})).unwrap();
        assert_eq!(view(&s), Visibility::Allowed);
        s.apply_dispatch("GUILD_ROLE_DELETE", json!({"guild_id":"g","role_id":"r"}))
            .unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
        s.apply_dispatch("READY", json!({"guilds":[{"id":"g"}]}))
            .unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
        assert!(s.snapshot().members.is_empty());
    }
    #[test]
    fn ready_merged_members_and_unknown_empty_roles() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"g","owner_id":"o","roles":[{"id":"g","permissions":"1024"}],"channels":[{"id":"c","type":0,"permission_overwrites":[]}]}],"merged_members":[[{"user_id":"u","roles":[]}]]})).unwrap();
        assert_eq!(view(&s), Visibility::Allowed);
        s.apply_ready(json!({"guilds":[{"id":"g","owner_id":"o","roles":[{"id":"g","permissions":"1024"}],"members":[{"user":{"id":"u"}}],"channels":[{"id":"c","type":0,"permission_overwrites":[]}]}]})).unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
    }
    #[test]
    fn partial_metadata_never_invents_a_decision() {
        for patch in [
            json!({"owner_id":null}),
            json!({"roles":null}),
            json!({"roles":[{"id":"g","permissions":"0"},{"id":"r"}]}),
        ] {
            let s = fixture();
            let mut patch = patch;
            patch["id"] = json!("g");
            s.apply_dispatch("GUILD_UPDATE", patch).unwrap();
            assert_eq!(view(&s), Visibility::Unknown);
        }
        let s = fixture();
        s.apply_dispatch(
            "GUILD_MEMBER_REMOVE",
            json!({"guild_id":"g","user":{"id":"u"}}),
        )
        .unwrap();
        assert_eq!(view(&s), Visibility::Unknown);
        assert_eq!(
            s.channel_visibility("missing", "c", "u"),
            Visibility::Unknown
        );
        assert_eq!(
            s.channel_visibility("g", "missing", "u"),
            Visibility::Unknown
        );
    }
    #[test]
    fn manage_messages_is_granted_only_with_evidence() {
        let s = fixture();
        // The fixture's role only carries VIEW_CHANNEL.
        assert_eq!(
            s.channel_permission("g", "c", "u", MANAGE_MESSAGES),
            Visibility::Denied
        );
        assert!(s.guild_manageable_channels("g").unwrap().is_empty());
        s.apply_dispatch(
            "GUILD_ROLE_UPDATE",
            json!({"guild_id":"g","role":{"id":"r","permissions":"9216"}}),
        )
        .unwrap();
        assert_eq!(
            s.channel_permission("g", "c", "u", MANAGE_MESSAGES),
            Visibility::Allowed
        );
        assert_eq!(s.guild_manageable_channels("g").unwrap(), vec!["c"]);
        // A channel overwrite can take it away again.
        overwrite(&s, json!([{"id":"r","type":0,"deny":"8192","allow":"0"}]));
        assert_eq!(
            s.channel_permission("g", "c", "u", MANAGE_MESSAGES),
            Visibility::Denied
        );
        assert!(s.guild_manageable_channels("g").unwrap().is_empty());
        // An incomplete projection is unknown, never granted.
        s.apply_dispatch(
            "GUILD_MEMBER_REMOVE",
            json!({"guild_id":"g","user":{"id":"u"}}),
        )
        .unwrap();
        assert_eq!(
            s.channel_permission("g", "c", "u", MANAGE_MESSAGES),
            Visibility::Unknown
        );
        assert!(s.guild_manageable_channels("g").unwrap().is_empty());
        assert!(s.guild_manageable_channels("missing").is_none());
    }

    #[test]
    fn threads_require_parent_and_private_access_evidence() {
        let s = fixture();
        for (id, kind, parent, expected) in [
            ("public", 11, "c", Visibility::Allowed),
            ("news", 10, "c", Visibility::Allowed),
            ("private", 12, "c", Visibility::Unknown),
            ("orphan", 11, "missing", Visibility::Unknown),
            ("cycle", 11, "cycle", Visibility::Unknown),
        ] {
            s.apply_dispatch(
                "THREAD_CREATE",
                json!({"guild_id":"g","id":id,"type":kind,"parent_id":parent}),
            )
            .unwrap();
            assert_eq!(s.channel_visibility("g", id, "u"), expected);
        }
        overwrite(&s, json!([{"id":"g","type":0,"deny":"1024","allow":"0"}]));
        assert_eq!(s.channel_visibility("g", "public", "u"), Visibility::Denied);
        assert_eq!(
            s.channel_visibility("g", "private", "u"),
            Visibility::Denied
        );
        s.apply_dispatch("CHANNEL_DELETE", json!({"id":"c"}))
            .unwrap();
        assert_eq!(
            s.channel_visibility("g", "public", "u"),
            Visibility::Unknown
        );
        s.apply_dispatch("GUILD_DELETE", json!({"id":"g"})).unwrap();
        assert!(!s.snapshot().members.contains_key("g"));
    }
}

#[cfg(test)]
mod current_user_permission_tests {
    use super::*;
    use serde_json::json;

    /// `MUTE_MEMBERS` is what grants the microphone on a stage channel.
    const MUTE_MEMBERS: u64 = 1 << 22;

    fn fixture() -> AccountState {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"u"},"guilds":[{
            "id":"g","owner_id":"owner",
            "roles":[{"id":"g","permissions":"0"},{"id":"r","permissions":"4194304"}],
            "members":[{"user":{"id":"u"},"roles":["r"]}],
            "channels":[{"id":"c","type":13,"permission_overwrites":[]}]
        }]}))
        .unwrap();
        s
    }

    #[test]
    fn the_current_user_reads_its_own_channel_permission() {
        let s = fixture();
        assert_eq!(
            s.current_user_channel_permission("g", "c", MUTE_MEMBERS),
            Visibility::Allowed
        );
        // A bit the role does not carry is denied, not unknown.
        assert_eq!(
            s.current_user_channel_permission("g", "c", 1 << 1),
            Visibility::Denied
        );
    }

    #[test]
    fn a_channel_overwrite_can_take_the_bit_away() {
        let s = fixture();
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","permission_overwrites":[
                {"id":"r","type":0,"deny":"4194304","allow":"0"}]}),
        )
        .unwrap();
        assert_eq!(
            s.current_user_channel_permission("g", "c", MUTE_MEMBERS),
            Visibility::Denied
        );
    }

    #[test]
    fn private_channels_are_the_ones_everyone_cannot_use() {
        let s = AccountState::default();
        // VIEW_CHANNEL | CONNECT for everyone.
        s.apply_ready(json!({"user":{"id":"u"},"guilds":[
            {"id":"g","roles":[{"id":"g","permissions":"1049600"}],"channels":[
                {"id":"open","type":0,"permission_overwrites":[]},
                {"id":"hidden","type":0,"permission_overwrites":[{"id":"g","type":0,"allow":"0","deny":"1024"}]},
                {"id":"staff","type":0,"permission_overwrites":[{"id":"r","type":0,"allow":"0","deny":"1024"}]},
                {"id":"text-no-connect","type":0,"permission_overwrites":[{"id":"g","type":0,"allow":"0","deny":"1048576"}]},
                {"id":"voice-closed","type":2,"permission_overwrites":[{"id":"g","type":0,"allow":"0","deny":"1048576"}]},
                {"id":"category","type":4,"permission_overwrites":[{"id":"g","type":0,"allow":"0","deny":"1024"}]},
                {"id":"unknown","type":0}]},
            // Hidden for the whole server, opened in one channel.
            {"id":"h","roles":[{"id":"h","permissions":"0"}],"channels":[
                {"id":"closed","type":0,"permission_overwrites":[]},
                {"id":"opened","type":0,"permission_overwrites":[{"id":"h","type":0,"allow":"1024","deny":"0"}]}]},
            {"id":"admin","roles":[{"id":"admin","permissions":"8"}],"channels":[
                {"id":"x","type":0,"permission_overwrites":[{"id":"admin","type":0,"allow":"0","deny":"1024"}]}]}
        ]}))
        .unwrap();
        let private = |guild: &str| {
            let mut ids: Vec<_> = s
                .with_snapshot(|s| s.guild_private_channels(guild))
                .into_iter()
                .collect();
            ids.sort();
            ids
        };
        assert_eq!(private("g"), ["hidden", "voice-closed"]);
        assert_eq!(private("h"), ["closed"]);
        assert!(private("admin").is_empty());
        assert!(private("missing").is_empty());
    }

    #[test]
    fn the_current_user_standing_is_the_owner_and_highest_role_position() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"u"},"guilds":[{
            "id":"g","owner_id":"owner",
            "roles":[
                {"id":"g","permissions":"0","position":0},
                {"id":"low","permissions":"0","position":2},
                {"id":"high","permissions":"0","position":7},
                {"id":"other","permissions":"0","position":9}],
            "members":[{"user":{"id":"u"},"roles":["low","high"]}],
            "channels":[]
        }]}))
        .unwrap();
        assert_eq!(
            s.current_user_guild_standing(),
            vec![("g".to_owned(), "owner".to_owned(), 7)]
        );
    }

    #[test]
    fn standing_needs_the_owner_and_the_own_membership() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"u"},"guilds":[
            {"id":"nomember","owner_id":"o","roles":[{"id":"nomember","position":0}],"members":[],"channels":[]},
            {"id":"noowner","roles":[{"id":"noowner","position":0}],
             "members":[{"user":{"id":"u"},"roles":[]}],"channels":[]}]}))
        .unwrap();
        assert!(s.current_user_guild_standing().is_empty());
    }

    #[test]
    fn an_incomplete_projection_is_unknown_never_granted() {
        let s = fixture();
        assert_eq!(
            s.current_user_channel_permission("missing", "c", MUTE_MEMBERS),
            Visibility::Unknown
        );
        assert_eq!(
            s.current_user_channel_permission("g", "missing", MUTE_MEMBERS),
            Visibility::Unknown
        );
        // No signed-in account means no answer at all.
        let anonymous = AccountState::default();
        assert_eq!(
            anonymous.current_user_channel_permission("g", "c", MUTE_MEMBERS),
            Visibility::Unknown
        );
    }
}
