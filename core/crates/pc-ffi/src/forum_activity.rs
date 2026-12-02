use pc_account::AccountState;
use serde_json::Value;

const PINNED_THREAD: u64 = 1 << 1;
const OBFUSCATED_CHANNEL: u64 = 1 << 17;

/// Post activity scoped to the current forum or media channel.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ForumPostActivity {
    pub guild: u64,
    pub forum: u64,
    pub thread: u64,
    pub latest_message: Option<u64>,
    pub reply_count: Option<u64>,
    pub pinned: Option<bool>,
    pub archived: Option<bool>,
    pub removed: bool,
    pub visible: Option<bool>,
    pub may_insert: bool,
    pub needs_refresh: bool,
}

impl From<pc_store::ForumPostActivity> for ForumPostActivity {
    fn from(activity: pc_store::ForumPostActivity) -> Self {
        Self {
            guild: activity.guild,
            forum: activity.forum,
            thread: activity.thread,
            latest_message: activity.latest_message,
            reply_count: activity.reply_count,
            pinned: activity.pinned,
            archived: activity.archived,
            removed: activity.removed,
            visible: activity.visible,
            may_insert: activity.may_insert,
            needs_refresh: activity.needs_refresh,
        }
    }
}

pub(super) fn visibility_changes(
    account: &AccountState,
    selection: Option<(u64, u64)>,
    data: &Value,
) -> impl Iterator<Item = pc_store::ForumPostActivity> {
    let selection =
        selection.filter(|(guild, _)| data.get("guild_id").and_then(snowflake) == Some(*guild));
    data.get("threads")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(move |thread| {
            let (_, forum) = selection?;
            if thread.get("parent_id").and_then(snowflake) != Some(forum)
                || !matches!(thread.get("type").and_then(Value::as_u64), Some(10 | 11))
            {
                return None;
            }
            let guild = selection?.0;
            let id = snowflake(thread.get("id")?)?;
            let hidden = obfuscated(thread.get("flags").and_then(Value::as_u64));
            if !hidden
                && account
                    .guild_channel(&guild.to_string(), &id.to_string())
                    .is_some_and(|channel| !obfuscated(channel.flags))
            {
                return None;
            }
            let mut activity = scoped_activity(account, selection, "THREAD_UPDATE", thread, true)?;
            activity.visible = Some(!hidden);
            Some(activity)
        })
}

pub(super) fn from_dispatch(
    account: &AccountState,
    selection: Option<(u64, u64)>,
    event: &str,
    data: &Value,
) -> Option<pc_store::ForumPostActivity> {
    scoped_activity(account, selection, event, data, false)
}

fn scoped_activity(
    account: &AccountState,
    selection: Option<(u64, u64)>,
    event: &str,
    data: &Value,
    from_sync: bool,
) -> Option<pc_store::ForumPostActivity> {
    let (guild, forum) = selection?;
    let is_thread_event = match event {
        "THREAD_CREATE" | "THREAD_UPDATE" | "THREAD_DELETE" => true,
        "MESSAGE_CREATE" | "MESSAGE_DELETE" | "MESSAGE_DELETE_BULK" => false,
        _ => return None,
    };
    let thread = snowflake(data.get(if is_thread_event { "id" } else { "channel_id" })?)?;
    if thread == forum
        || thread == guild
        || data
            .get("guild_id")
            .is_some_and(|id| snowflake(id) != Some(guild))
        || data
            .get("parent_id")
            .is_some_and(|id| snowflake(id) != Some(forum))
    {
        return None;
    }

    let guild_id = guild.to_string();
    let forum_id = forum.to_string();
    let selected = account.guild_channel(&guild_id, &forum_id)?;
    if !matches!(selected.kind, Some(15 | 16)) || obfuscated(selected.flags) {
        return None;
    }

    let thread_id = thread.to_string();
    let prior = account.guild_channel(&guild_id, &thread_id);
    let known_parent = prior
        .as_ref()
        .and_then(|channel| channel.parent_id.as_deref());
    let known_kind = prior.as_ref().and_then(|channel| channel.kind);
    let known_flags = prior.as_ref().and_then(|channel| channel.flags);
    if known_parent.is_some_and(|parent| parent != forum_id) {
        return None;
    }

    let mut activity = pc_store::ForumPostActivity {
        guild,
        forum,
        thread,
        ..Default::default()
    };
    if is_thread_event {
        let kind = match data.get("type") {
            Some(value) => {
                let kind = value.as_u64()?;
                if known_kind.is_some_and(|known| known != kind) {
                    return None;
                }
                kind
            }
            None => known_kind?,
        };
        let flags = data.get("flags").and_then(Value::as_u64);
        if !matches!(kind, 10 | 11) || (known_parent.is_none() && data.get("parent_id").is_none()) {
            return None;
        }
        if event == "THREAD_DELETE" {
            activity.removed = true;
        } else if event == "THREAD_UPDATE" && obfuscated(flags) {
            activity.visible = Some(false);
        } else {
            if flags.is_some_and(|flags| !obfuscated(Some(flags))) {
                activity.visible = Some(true);
            }
            if obfuscated(flags) || (!from_sync && flags.is_none() && obfuscated(known_flags)) {
                return None;
            }
            activity.latest_message = data.get("last_message_id").and_then(snowflake);
            activity.reply_count = data.get("message_count").and_then(Value::as_u64);
            activity.pinned = flags.map(|flags| flags & PINNED_THREAD != 0);
            activity.archived = data
                .pointer("/thread_metadata/archived")
                .and_then(Value::as_bool);
            let previously_archived = prior
                .as_ref()
                .and_then(|channel| channel.thread_metadata.as_ref())
                .and_then(|metadata| metadata.archived);
            activity.may_insert = event == "THREAD_CREATE"
                || (previously_archived == Some(true) && activity.archived == Some(false));
            activity.needs_refresh = activity.may_insert;
        }
    } else {
        match &prior {
            Some(_)
                if !matches!(known_kind, Some(10 | 11))
                    || known_parent.is_none()
                    || obfuscated(known_flags) =>
            {
                return None;
            }
            // A REST-loaded post may be missing from the gateway projection. Its message
            // event needs an explicit matching guild, and the UI checks loaded membership.
            None if data.get("guild_id").is_none() => return None,
            _ => {}
        }
        if event == "MESSAGE_CREATE" {
            activity.latest_message = Some(snowflake(data.get("id")?)?);
        }
        activity.needs_refresh = true;
    }

    // Check other guilds only for an otherwise eligible ID absent from this guild.
    if prior.is_none()
        && (account.channel_guild(&thread_id).is_some() || account.has_private_channel(&thread_id))
    {
        return None;
    }
    Some(activity)
}

fn snowflake(value: &Value) -> Option<u64> {
    value
        .as_u64()
        .or_else(|| value.as_str()?.parse().ok())
        .filter(|&id| id != 0)
}

fn obfuscated(flags: Option<u64>) -> bool {
    flags.is_some_and(|flags| flags & OBFUSCATED_CHANNEL != 0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn account() -> AccountState {
        let account = AccountState::default();
        account
            .apply_ready(json!({
                "user": {"id": "1"},
                "private_channels": [{"id": "43", "type": 1}],
                "guilds": [
                    {"id": "2",
                     "channels": [
                        {"id": "3", "type": 15}, {"id": "4", "type": 16},
                        {"id": "5", "type": 0}
                     ],
                     "threads": [
                        {"id": "30", "parent_id": "3", "type": 11, "flags": 2,
                         "thread_metadata": {"archived": true}},
                        {"id": "31", "parent_id": "4", "type": 11},
                        {"id": "32", "parent_id": "3", "type": 11, "flags": OBFUSCATED_CHANNEL}
                     ]},
                    {"id": "8",
                     "threads": [{"id": "40", "parent_id": "9", "type": 11}]}
                ]
            }))
            .unwrap();
        account
    }

    #[test]
    fn explicit_visibility_changes_remove_only_the_selected_forum_posts() {
        let account = account();
        let hidden = json!({"id": "30", "flags": OBFUSCATED_CHANNEL});
        let update = from_dispatch(&account, Some((2, 3)), "THREAD_UPDATE", &hidden).unwrap();
        assert_eq!(update.visible, Some(false));
        assert!(update.latest_message.is_none());
        let rest_only = json!({"id": "41", "guild_id": "2", "parent_id": "3", "type": 11,
                               "flags": OBFUSCATED_CHANNEL});
        assert!(
            from_dispatch(&account, Some((2, 3)), "THREAD_UPDATE", &rest_only)
                .unwrap()
                .visible
                == Some(false)
        );
        let sync = json!({
            "guild_id": "2",
            "threads": [
                {"id": "30", "parent_id": "3", "type": 11, "flags": OBFUSCATED_CHANNEL},
                {"id": "31", "parent_id": "4", "type": 11, "flags": OBFUSCATED_CHANNEL},
                {"id": "33", "parent_id": "3", "type": 11, "flags": 0}
            ]
        });
        assert_eq!(
            visibility_changes(&account, Some((2, 3)), &sync).collect::<Vec<_>>(),
            vec![
                update,
                pc_store::ForumPostActivity {
                    guild: 2,
                    forum: 3,
                    thread: 33,
                    visible: Some(true),
                    pinned: Some(false),
                    ..Default::default()
                }
            ]
        );
        assert_eq!(visibility_changes(&account, Some((8, 3)), &sync).count(), 0);
        account
            .apply_dispatch(
                "THREAD_UPDATE",
                json!({
                    "guild_id": "2", "id": "30", "flags": OBFUSCATED_CHANNEL
                }),
            )
            .unwrap();
        account
            .apply_dispatch(
                "THREAD_UPDATE",
                json!({
                    "guild_id": "2", "id": "41", "flags": OBFUSCATED_CHANNEL
                }),
            )
            .unwrap();
        let restored = json!({"guild_id": "2", "threads": [
            {"id": "30", "parent_id": "3", "type": 11},
            {"id": "41", "parent_id": "3", "type": 11}
        ]});
        let change = visibility_changes(&account, Some((2, 3)), &restored)
            .next()
            .unwrap();
        assert_eq!(change.visible, Some(true));
        account
            .apply_dispatch("THREAD_LIST_SYNC", restored)
            .unwrap();
        assert!(
            from_dispatch(
                &account,
                Some((2, 3)),
                "MESSAGE_CREATE",
                &json!({"channel_id": "30", "id": "91"})
            )
            .is_some()
        );
        assert!(
            from_dispatch(
                &account,
                Some((2, 3)),
                "MESSAGE_CREATE",
                &json!({"channel_id": "41", "id": "92"})
            )
            .is_some()
        );
    }

    #[test]
    fn thread_lifecycle_uses_wire_metadata_and_prior_archive_state() {
        let account = account();
        let unarchive = json!({
            "id": "30", "flags": 0, "last_message_id": "80", "message_count": 0,
            "thread_metadata": {"archived": false}
        });
        let activity = from_dispatch(&account, Some((2, 3)), "THREAD_UPDATE", &unarchive).unwrap();
        assert_eq!(
            activity,
            pc_store::ForumPostActivity {
                guild: 2,
                forum: 3,
                thread: 30,
                latest_message: Some(80),
                reply_count: Some(0),
                pinned: Some(false),
                visible: Some(true),
                archived: Some(false),
                may_insert: true,
                needs_refresh: true,
                removed: false,
            }
        );
        account.apply_dispatch("THREAD_UPDATE", unarchive).unwrap();
        let activity = from_dispatch(
            &account,
            Some((2, 3)),
            "THREAD_UPDATE",
            &json!({"id": "30", "thread_metadata": {"archived": false}}),
        )
        .unwrap();
        assert_eq!(activity.archived, Some(false));
        assert_eq!(activity.pinned, None);
        assert_eq!(activity.reply_count, None);
        assert_eq!(activity.latest_message, None);
        assert!(!activity.may_insert && !activity.needs_refresh);

        let activity = from_dispatch(
            &account,
            Some((2, 4)),
            "THREAD_CREATE",
            &json!({"id": "41", "guild_id": "2", "parent_id": "4", "type": 11, "flags": 2}),
        )
        .unwrap();
        assert_eq!(activity.pinned, Some(true));
        assert!(activity.may_insert && activity.needs_refresh);
        assert_eq!(activity.archived, None);

        let activity = from_dispatch(
            &account,
            Some((2, 3)),
            "THREAD_DELETE",
            &json!({"id": "30"}),
        )
        .unwrap();
        assert!(activity.removed);
        assert!(!activity.may_insert && !activity.needs_refresh);
    }

    #[test]
    fn message_activity_uses_ids_and_allows_scoped_rest_only_posts() {
        let account = account();
        let activity = from_dispatch(
            &account,
            Some((2, 3)),
            "MESSAGE_CREATE",
            &json!({"id": "93", "channel_id": "41", "guild_id": "2",
                    "message_count": 100, "content": "not part of forum activity"}),
        )
        .unwrap();
        assert_eq!(
            activity,
            pc_store::ForumPostActivity {
                guild: 2,
                forum: 3,
                thread: 41,
                latest_message: Some(93),
                needs_refresh: true,
                ..Default::default()
            }
        );
        for (event, data) in [
            ("MESSAGE_DELETE", json!({"channel_id": "30", "id": "93"})),
            (
                "MESSAGE_DELETE_BULK",
                json!({"channel_id": "30", "ids": ["93", "94"]}),
            ),
        ] {
            assert_eq!(
                from_dispatch(&account, Some((2, 3)), event, &data).unwrap(),
                pc_store::ForumPostActivity {
                    guild: 2,
                    forum: 3,
                    thread: 30,
                    needs_refresh: true,
                    ..Default::default()
                }
            );
        }
    }

    #[test]
    fn forum_activity_rejects_unverified_selections_and_conflicting_scope() {
        let account = account();
        let new_post = json!({"id": "41", "guild_id": "2", "parent_id": "3", "type": 11});
        for selection in [None, Some((8, 3)), Some((2, 5)), Some((2, 99))] {
            assert!(from_dispatch(&account, selection, "THREAD_CREATE", &new_post).is_none());
        }
        for data in [
            json!({"id": "30", "guild_id": "8"}),
            json!({"id": "30", "parent_id": "4"}),
            json!({"id": "31", "parent_id": "3"}),
            json!({"id": "30", "type": 12}),
            json!({"id": "5", "parent_id": "3", "type": 11}),
            json!({"id": "40", "guild_id": "2", "parent_id": "3", "type": 11}),
            json!({"id": "41", "guild_id": "2", "type": 11}),
            json!({"id": "41", "guild_id": "2", "parent_id": "3"}),
            json!({"id": "32"}),
        ] {
            assert!(
                from_dispatch(&account, Some((2, 3)), "THREAD_UPDATE", &data).is_none(),
                "{data}"
            );
        }
        for data in [
            json!({"id": "90", "channel_id": "3", "guild_id": "2"}),
            json!({"id": "90", "channel_id": "5", "guild_id": "2"}),
            json!({"id": "90", "channel_id": "31", "guild_id": "2"}),
            json!({"id": "90", "channel_id": "32", "guild_id": "2"}),
            json!({"id": "90", "channel_id": "40", "guild_id": "2"}),
            json!({"id": "90", "channel_id": "41", "guild_id": "8"}),
            json!({"id": "90", "channel_id": "41", "guild_id": "2", "parent_id": "4"}),
            json!({"id": "90", "channel_id": "41"}),
            json!({"id": "90", "channel_id": "43", "guild_id": "2"}),
        ] {
            assert!(
                from_dispatch(&account, Some((2, 3)), "MESSAGE_CREATE", &data).is_none(),
                "{data}"
            );
        }
    }
}
