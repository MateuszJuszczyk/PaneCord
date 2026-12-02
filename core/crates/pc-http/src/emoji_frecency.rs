//! The account's frequently used emoji, read from and written to `settings-proto/2`.
//!
//! The blob holds the GIF favourites and the two emoji rankings. A save never rebuilds it:
//! it re-reads the blob, rewrites only the entries it touched, and carries every other field
//! through as raw bytes.
use crate::guild_folders::{MAX_SETTINGS_RESPONSE, fields, message, varint, write_varint};
use crate::{Error, HttpClient};
use base64::{Engine as _, engine::general_purpose::STANDARD};

pub(crate) const FRECENCY_SETTINGS_ROUTE: &str = "/users/@me/settings-proto/2";

/// Ranked keys handed to the client. The picker shows far fewer.
pub const MAX_FREQUENT_EMOJI: usize = 32;
/// Longest emoji key accepted: a custom emoji id or a unicode emoji's Discord name.
pub const MAX_EMOJI_KEY: usize = 64;
/// Newest use times kept per entry, because the score only weighs recent uses.
pub const MAX_RECENT_USES: usize = 10;
/// Most entries one ranking subtree may hold.
const MAX_ENTRIES: usize = 500;
/// The ranking subtree is small; a larger one is not a payload this client wrote.
const MAX_SUBTREE: usize = 128 * 1024;
const DAY_MS: u64 = 24 * 60 * 60 * 1000;

/// Which ranking a use belongs to. Discord keeps the two apart, so an emoji used as a
/// reaction does not climb the message ranking.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EmojiUse {
    Message,
    Reaction,
}

impl EmojiUse {
    fn slot(self) -> usize {
        usize::from(self == Self::Reaction)
    }
    fn field(self) -> u64 {
        match self {
            Self::Message => 6,
            Self::Reaction => 13,
        }
    }
}

/// The account's two emoji rankings, most used first.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct EmojiFrecency {
    /// Keys used in messages.
    pub messages: Vec<String>,
    /// Keys used as reactions.
    pub reactions: Vec<String>,
    /// Discord's data version for the entire settings blob, not a ranking version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    pub version: u64,
}

/// Whether a key is one this client will store. A key is a custom emoji id or a unicode
/// emoji's Discord name, so it is short and carries no control characters.
pub fn valid_key(key: &str) -> bool {
    !key.is_empty() && key.len() <= MAX_EMOJI_KEY && !key.chars().any(char::is_control)
}

/// One `FrecencyItem`, with the fields this client does not rewrite kept raw.
struct Item {
    total: u32,
    recent: Vec<u64>,
    score: i32,
    rest: Vec<u8>,
}

impl Item {
    fn empty() -> Self {
        Self {
            total: 0,
            recent: Vec::new(),
            score: 0,
            rest: Vec::new(),
        }
    }
}

/// Keep only the newest `MAX_RECENT_USES` times, oldest first.
fn newest(recent: &mut Vec<u64>) {
    recent.sort_unstable();
    let excess = recent.len().saturating_sub(MAX_RECENT_USES);
    recent.drain(..excess);
}

fn item(bytes: &[u8]) -> Option<Item> {
    let mut item = Item::empty();
    for field in fields(bytes).ok()? {
        match field.number {
            1 => item.total = u32::try_from(field.integer().ok()?).unwrap_or(u32::MAX),
            // Repeated uint64, packed or not.
            2 => match field.message() {
                Ok(mut packed) => {
                    while !packed.is_empty() {
                        item.recent.push(varint(&mut packed).ok()?);
                    }
                }
                Err(_) => item.recent.push(field.integer().ok()?),
            },
            // int32, sign-extended on the wire.
            4 => item.score = field.integer().ok()? as i32,
            _ => item.rest.extend_from_slice(field.raw),
        }
    }
    newest(&mut item.recent);
    Some(item)
}

/// One `emojis` map entry as (key, value). The last key wins, as in protobuf; a repeated
/// value would merge on the service, so it is `None` and the entry is never rewritten.
fn entry(bytes: &[u8]) -> Result<(&[u8], Option<&[u8]>), Error> {
    let mut key = &[][..];
    let mut value = Some(&[][..]);
    let mut seen_value = false;
    for field in fields(bytes)? {
        match field.number {
            1 => key = field.message()?,
            2 => {
                let bytes = field.message()?;
                value = (!std::mem::replace(&mut seen_value, true)).then_some(bytes);
            }
            _ => {}
        }
    }
    Ok((key, value))
}

/// A readable entry with a valid key, for ranking.
fn readable(bytes: &[u8]) -> Option<(&str, Item)> {
    let (key, value) = entry(bytes).ok()?;
    let key = std::str::from_utf8(key).ok().filter(|key| valid_key(key))?;
    Some((key, item(value?)?))
}

/// Approximates the official client's frecency: total uses scaled by how recent the newest
/// uses are. The weights are this client's own, so the order is plausible rather than exact.
pub fn score(total: u32, recent: &[u64], now: u64) -> i32 {
    if recent.is_empty() {
        return 0;
    }
    let weight: u64 = recent
        .iter()
        .map(|&at| match now.saturating_sub(at) / DAY_MS {
            0..=3 => 100,
            4..=15 => 70,
            16..=30 => 50,
            31..=45 => 30,
            46..=80 => 10,
            _ => 0,
        })
        .sum();
    i32::try_from(u64::from(total) * weight / recent.len() as u64).unwrap_or(i32::MAX)
}

/// A decoded blob: the rankings plus the bytes a save has to put back.
struct Decoded {
    frecency: EmojiFrecency,
    /// The two ranking subtrees, or nil when the blob does not carry one.
    subtrees: [Option<Vec<u8>>; 2],
}

impl Decoded {
    /// Keys most used first, by the stored score and then total uses. Malformed entries are
    /// skipped, and an unreadable ranking is empty.
    fn ranked(&self, kind: EmojiUse) -> Vec<String> {
        let Some(Some(subtree)) = self.subtrees.get(kind.slot()) else {
            return Vec::new();
        };
        let Ok(entries) = fields(subtree) else {
            return Vec::new();
        };
        let mut ranked: Vec<(&str, i32, u32)> = Vec::new();
        for field in entries {
            if field.number != 1 {
                continue;
            }
            let Ok(bytes) = field.message() else {
                continue;
            };
            let Some((key, item)) = readable(bytes) else {
                continue;
            };
            // A repeated map key takes its last value, as the service does.
            let row = (key, item.score, item.total);
            if let Some(known) = ranked.iter_mut().find(|(known, ..)| *known == key) {
                *known = row;
            } else if ranked.len() < MAX_ENTRIES {
                ranked.push(row);
            }
        }
        ranked.sort_by(|a, b| b.1.cmp(&a.1).then(b.2.cmp(&a.2)).then(a.0.cmp(b.0)));
        ranked
            .into_iter()
            .take(MAX_FREQUENT_EMOJI)
            .map(|(key, ..)| key.to_owned())
            .collect()
    }
}

impl HttpClient {
    /// The account's two emoji rankings, read from the settings blob.
    pub async fn emoji_frecency(&self) -> Result<EmojiFrecency, Error> {
        Ok(decode(&self.frecency_blob("GET", None).await?)?.frecency)
    }

    /// Record one use of `key` and return the rankings Discord confirmed.
    ///
    /// The save re-reads the blob first, because the data version also moves for unrelated
    /// settings and cannot detect a concurrent ranking edit on its own. Only the entry for
    /// `key` is rewritten; every other entry and field is carried through as raw bytes.
    pub async fn record_emoji_use(
        &self,
        key: &str,
        kind: EmojiUse,
        now: u64,
    ) -> Result<EmojiFrecency, Error> {
        if !valid_key(key) {
            return Err(Error::InvalidEmojiFrecency);
        }
        let current = decode(&self.frecency_blob("GET", None).await?)?;
        let patch = encode_use(&current, key, kind, now)?;
        let body = serde_json::json!({
            "settings": patch,
            "required_data_version": current.frecency.version,
        });
        let bytes = self
            .frecency_blob("PATCH", Some(body.to_string().into_bytes()))
            .await?;
        let saved = decode(&bytes).map_err(|_| Error::EmojiFrecencyChanged)?;
        let ranked = saved.ranked(kind);
        if !ranked.iter().any(|saved| saved == key) {
            return Err(Error::EmojiFrecencyChanged);
        }
        Ok(saved.frecency)
    }

    /// The raw JSON envelope, not the decoded base64 value: the decoder needs the
    /// `out_of_date` flag and the size cap applies to the envelope.
    async fn frecency_blob(&self, method: &str, body: Option<Vec<u8>>) -> Result<Vec<u8>, Error> {
        let value: serde_json::Value = self
            .request(method, FRECENCY_SETTINGS_ROUTE.into(), body)
            .await?;
        let bytes = value.to_string().into_bytes();
        if bytes.len() > MAX_SETTINGS_RESPONSE {
            return Err(Error::UnsupportedEmojiFrecency);
        }
        Ok(bytes)
    }
}

fn decode(bytes: &[u8]) -> Result<Decoded, Error> {
    if bytes.len() > MAX_SETTINGS_RESPONSE {
        return Err(Error::UnsupportedEmojiFrecency);
    }
    let response: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|_| Error::UnsupportedEmojiFrecency)?;
    if response
        .get("out_of_date")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
    {
        return Err(Error::UnsupportedEmojiFrecency);
    }
    let encoded = response
        .get("settings")
        .and_then(serde_json::Value::as_str)
        .ok_or(Error::UnsupportedEmojiFrecency)?;
    let wire = STANDARD
        .decode(encoded)
        .map_err(|_| Error::UnsupportedEmojiFrecency)?;
    let mut frecency = EmojiFrecency::default();
    let mut subtrees: [Option<Vec<u8>>; 2] = [None, None];
    let mut version_seen = false;
    for field in fields(&wire)? {
        match field.number {
            1 => {
                if version_seen {
                    return Err(Error::UnsupportedEmojiFrecency);
                }
                version_seen = true;
                for version in fields(field.message()?)? {
                    if version.number == 3 {
                        frecency.version = version.integer()?;
                    }
                }
            }
            6 | 13 => {
                let slot = usize::from(field.number == 13);
                if subtrees[slot].is_some() {
                    return Err(Error::UnsupportedEmojiFrecency);
                }
                let value = field.message()?;
                if value.len() > MAX_SUBTREE {
                    return Err(Error::UnsupportedEmojiFrecency);
                }
                subtrees[slot] = Some(value.to_vec());
            }
            _ => {}
        }
    }
    if !version_seen || frecency.version > u32::MAX.into() {
        return Err(Error::UnsupportedEmojiFrecency);
    }
    let mut decoded = Decoded { frecency, subtrees };
    decoded.frecency.messages = decoded.ranked(EmojiUse::Message);
    decoded.frecency.reactions = decoded.ranked(EmojiUse::Reaction);
    Ok(decoded)
}

fn encode_item(item: &Item, output: &mut Vec<u8>) {
    write_varint(1 << 3, output);
    write_varint(u64::from(item.total), output);
    let mut packed = Vec::new();
    for &at in &item.recent {
        write_varint(at, &mut packed);
    }
    message(2, &packed, output);
    write_varint(4 << 3, output);
    write_varint(i64::from(item.score) as u64, output);
    output.extend_from_slice(&item.rest);
}

/// Adds one use to `item` and writes the map entry.
fn encode_entry(key: &str, mut item: Item, now: u64, output: &mut Vec<u8>) {
    item.total = item.total.saturating_add(1);
    item.recent.push(now);
    newest(&mut item.recent);
    item.score = score(item.total, &item.recent, now);
    let mut value = Vec::new();
    encode_item(&item, &mut value);
    let mut encoded = Vec::new();
    message(1, key.as_bytes(), &mut encoded);
    message(2, &value, &mut encoded);
    message(1, &encoded, output);
}

/// A patch replacing only the ranking subtree the use touches, against a fresh read.
fn encode_use(current: &Decoded, key: &str, kind: EmojiUse, now: u64) -> Result<String, Error> {
    let existing = current.subtrees[kind.slot()].as_deref().unwrap_or(&[]);
    let mut subtree = Vec::with_capacity(existing.len() + 64);
    let mut written = false;
    let mut entries = 0usize;
    for field in fields(existing)? {
        if field.number == 1 {
            entries += 1;
            // An entry whose key cannot be read might be this one; refuse the save.
            let (known, value) = entry(field.message()?)?;
            if known == key.as_bytes() {
                written = true;
                // An entry this client cannot fully read is kept rather than replaced.
                if let Some(item) = value.and_then(item) {
                    encode_entry(key, item, now, &mut subtree);
                    continue;
                }
            }
        }
        subtree.extend_from_slice(field.raw);
    }
    if !written {
        if entries >= MAX_ENTRIES {
            return Err(Error::InvalidEmojiFrecency);
        }
        encode_entry(key, Item::empty(), now, &mut subtree);
    }
    if subtree.len() > MAX_SUBTREE {
        return Err(Error::InvalidEmojiFrecency);
    }
    let mut patch = Vec::new();
    message(kind.field(), &subtree, &mut patch);
    Ok(STANDARD.encode(patch))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn item_wire(total: u32, recent: &[u64], score: i32) -> Vec<u8> {
        let mut wire = Vec::new();
        write_varint(1 << 3, &mut wire);
        write_varint(u64::from(total), &mut wire);
        let mut packed = Vec::new();
        for &at in recent {
            write_varint(at, &mut packed);
        }
        message(2, &packed, &mut wire);
        write_varint(4 << 3, &mut wire);
        write_varint(i64::from(score) as u64, &mut wire);
        wire
    }

    fn entry_wire(key: &str, total: u32, recent: &[u64], score: i32) -> Vec<u8> {
        let mut wire = Vec::new();
        message(1, key.as_bytes(), &mut wire);
        message(2, &item_wire(total, recent, score), &mut wire);
        wire
    }

    fn subtree(entries: &[(&str, u32, &[u64], i32)]) -> Vec<u8> {
        let mut wire = Vec::new();
        for (key, total, recent, score) in entries {
            message(1, &entry_wire(key, *total, recent, *score), &mut wire);
        }
        wire
    }

    /// A blob with a version, a GIF-favourites field this client does not model, and both
    /// rankings, so a save can be checked for collateral damage.
    fn blob(
        version: u64,
        messages: &[(&str, u32, &[u64], i32)],
        reactions: &[(&str, u32, &[u64], i32)],
    ) -> String {
        let mut wire = vec![10, 2, 24, version as u8];
        message(2, &[10, 3, b'g', b'i', b'f'], &mut wire);
        message(6, &subtree(messages), &mut wire);
        message(13, &subtree(reactions), &mut wire);
        STANDARD.encode(&wire)
    }

    #[tokio::test]
    async fn a_read_ranks_both_kinds_by_score_then_total() {
        let (client, fake) = client(vec![response(
            200,
            json!({"settings": blob(
                7,
                &[("joy", 3, &[1_000], 10), ("wave", 9, &[2_000], 90), ("rocket", 9, &[3_000], 90)],
                &[("tada", 1, &[4_000], 5)],
            )}),
            &[],
        )]);
        let frecency = client.emoji_frecency().await.unwrap();
        assert_eq!(frecency.version, 7);
        // Equal scores fall back to total uses, then to the key, so the order is stable.
        assert_eq!(frecency.messages, ["rocket", "wave", "joy"]);
        assert_eq!(frecency.reactions, ["tada"]);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/settings-proto/2"
        );
    }

    #[tokio::test]
    async fn a_use_rewrites_only_its_own_entry() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"settings": blob(7, &[("joy", 3, &[1_000], 10)], &[("tada", 1, &[4_000], 5)])}),
                &[],
            ),
            response(
                200,
                json!({"settings": blob(8, &[("joy", 4, &[1_000, 9_000], 40)], &[("tada", 1, &[4_000], 5)])}),
                &[],
            ),
        ]);
        let saved = client
            .record_emoji_use("joy", EmojiUse::Message, 9_000)
            .await
            .unwrap();
        assert_eq!(saved.version, 8);
        assert_eq!(saved.messages, ["joy"]);
        assert_eq!(saved.reactions, ["tada"]);

        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[1].1.method, "PATCH");
        let sent: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(sent["required_data_version"], json!(7));
        let patch = STANDARD.decode(sent["settings"].as_str().unwrap()).unwrap();
        let top = fields(&patch).unwrap();
        // Only the message ranking is written; the reaction ranking and the GIF field are
        // untouched by omission.
        assert_eq!(top.len(), 1);
        assert_eq!(top[0].number, 6);
        let entries = fields(top[0].message().unwrap()).unwrap();
        assert_eq!(entries.len(), 1);
        let (key, value) = entry(entries[0].message().unwrap()).unwrap();
        assert_eq!(key, b"joy");
        let item = item(value.unwrap()).unwrap();
        assert_eq!(item.total, 4);
        assert_eq!(item.recent, [1_000, 9_000]);
    }

    #[tokio::test]
    async fn a_new_key_is_appended_to_the_ranking() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"settings": blob(7, &[("joy", 3, &[1_000], 10)], &[])}),
                &[],
            ),
            response(
                200,
                json!({"settings": blob(8, &[("joy", 3, &[1_000], 10), ("wave", 1, &[9_000], 100)], &[])}),
                &[],
            ),
        ]);
        let saved = client
            .record_emoji_use("wave", EmojiUse::Message, 9_000)
            .await
            .unwrap();
        assert_eq!(saved.messages, ["wave", "joy"]);
        let requests = fake.requests.lock().unwrap();
        let sent: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        let patch = STANDARD.decode(sent["settings"].as_str().unwrap()).unwrap();
        let entries = fields(fields(&patch).unwrap()[0].message().unwrap()).unwrap();
        assert_eq!(entries.len(), 2, "the existing entry survives");
    }

    #[tokio::test]
    async fn a_reaction_use_writes_the_other_subtree() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"settings": blob(7, &[("joy", 3, &[1_000], 10)], &[])}),
                &[],
            ),
            response(
                200,
                json!({"settings": blob(8, &[("joy", 3, &[1_000], 10)], &[("tada", 1, &[9_000], 100)])}),
                &[],
            ),
        ]);
        client
            .record_emoji_use("tada", EmojiUse::Reaction, 9_000)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let sent: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        let patch = STANDARD.decode(sent["settings"].as_str().unwrap()).unwrap();
        assert_eq!(fields(&patch).unwrap()[0].number, 13);
    }

    #[tokio::test]
    async fn a_save_discord_ignores_is_reported() {
        let (client, _fake) = client(vec![
            response(
                200,
                json!({"settings": blob(7, &[("joy", 3, &[1_000], 10)], &[])}),
                &[],
            ),
            // The response still ranks the old key only, so the write did not land.
            response(
                200,
                json!({"settings": blob(8, &[("joy", 3, &[1_000], 10)], &[])}),
                &[],
            ),
        ]);
        assert!(matches!(
            client
                .record_emoji_use("wave", EmojiUse::Message, 9_000)
                .await,
            Err(Error::EmojiFrecencyChanged)
        ));
    }

    #[tokio::test]
    async fn an_unusable_key_is_refused_before_the_transport() {
        let (client, fake) = client(vec![]);
        for key in ["", "x".repeat(MAX_EMOJI_KEY + 1).as_str(), "a\u{0}b"] {
            assert!(matches!(
                client.record_emoji_use(key, EmojiUse::Message, 0).await,
                Err(Error::InvalidEmojiFrecency)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_blob_without_a_version_or_with_an_out_of_date_flag_is_refused() {
        let (client, _fake) = client(vec![
            // No field 1 at all, so there is no data version to guard a write with.
            response(200, json!({"settings": STANDARD.encode([50u8, 0])}), &[]),
            response(
                200,
                json!({"settings": blob(7, &[], &[]), "out_of_date": true}),
                &[],
            ),
            response(200, json!({"settings": "not base64!"}), &[]),
            response(200, json!({}), &[]),
        ]);
        for _ in 0..4 {
            assert!(matches!(
                client.emoji_frecency().await,
                Err(Error::UnsupportedEmojiFrecency)
            ));
        }
    }

    #[tokio::test]
    async fn a_blob_with_no_ranking_reads_as_empty() {
        let (client, _fake) = client(vec![response(
            200,
            json!({"settings": STANDARD.encode([10u8, 2, 24, 7])}),
            &[],
        )]);
        let frecency = client.emoji_frecency().await.unwrap();
        assert_eq!(frecency.version, 7);
        assert!(frecency.messages.is_empty());
        assert!(frecency.reactions.is_empty());
    }

    #[test]
    fn a_score_weighs_recent_uses_more_than_old_ones() {
        let now = 400 * DAY_MS;
        assert_eq!(score(0, &[], now), 0);
        // One use today is worth the full weight.
        assert_eq!(score(1, &[now], now), 100);
        // The same use a year ago is worth nothing.
        assert_eq!(score(1, &[now - 365 * DAY_MS], now), 0);
        // More total uses scale the score.
        assert_eq!(score(4, &[now], now), 400);
        // A future timestamp is treated as today rather than underflowing.
        assert_eq!(score(1, &[now + DAY_MS], now), 100);
    }

    #[test]
    fn only_the_newest_uses_are_kept() {
        let mut recent: Vec<u64> = (0..20).collect();
        newest(&mut recent);
        assert_eq!(recent.len(), MAX_RECENT_USES);
        assert_eq!(recent.first(), Some(&10));
        assert_eq!(recent.last(), Some(&19));
    }

    #[test]
    fn a_key_is_short_and_free_of_control_characters() {
        assert!(valid_key("joy"));
        assert!(valid_key("1234567890123456"));
        assert!(!valid_key(""));
        assert!(!valid_key(&"x".repeat(MAX_EMOJI_KEY + 1)));
        assert!(!valid_key("a\nb"));
    }
}
