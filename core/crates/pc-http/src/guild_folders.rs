//! Writing the account's server folders back to `settings-proto/1`.
//! See docs/guild-folders.md.
//!
//! The blob holds every account setting, so a save must never rebuild it. The folder
//! subtree is spliced into the bytes that were just read, and every field this module
//! does not model — the status, the guild positions, unknown entry fields — is carried
//! through untouched. A save therefore starts with a fresh read, and the caller's base
//! layout only guards the read-to-write window.
use crate::{Error, HttpClient};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use std::collections::{HashMap, HashSet};

/// Discord allows 200 joined servers, but a stored layout can keep servers that were left.
pub const MAX_FOLDERS: usize = 1000;
pub(crate) const MAX_GUILDS: usize = 1000;
pub const MAX_NAME_CHARS: usize = 100;
pub const MAX_NAME_BYTES: usize = 400;
/// Discord accepts a 5 MiB base64 settings value; leave bounded room for its JSON envelope.
pub(crate) const MAX_SETTINGS_RESPONSE: usize = 6 * 1024 * 1024;
const MAX_FOLDER_WIRE: usize = 128 * 1024;
const MAX_FIELDS: usize = 4096;

/// One entry of the sidebar layout. A folder has an `id`; a server shown outside any
/// folder has no `id` and exactly one guild.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildFolderEntry {
    pub id: Option<u64>,
    pub guild_ids: Vec<u64>,
    pub name: Option<String>,
    pub color: Option<u32>,
}

/// The whole sidebar layout, in the order the rail draws it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildFolderLayout {
    pub folders: Vec<GuildFolderEntry>,
    /// Discord's data version for the entire settings blob. It moves for every account
    /// setting, so it only guards the read-to-write window and is never a folder version.
    pub version: u64,
}

impl GuildFolderLayout {
    /// A layout Discord will accept: at most [`MAX_FOLDERS`] entries, distinct non-zero
    /// folder ids, distinct non-zero guild ids, one guild per id-less entry, a colour
    /// inside `0xRRGGBB` and a name without control characters.
    pub fn valid(&self) -> bool {
        if self.folders.len() > MAX_FOLDERS || self.version > u32::MAX.into() {
            return false;
        }
        let mut guilds = HashSet::new();
        let mut folders = HashSet::new();
        self.folders.iter().all(|folder| {
            folder.id.is_none_or(|id| id != 0 && folders.insert(id))
                && (folder.id.is_some() || folder.guild_ids.len() == 1)
                && folder.color.is_none_or(|color| color <= 0x00ff_ffff)
                && folder.name.as_ref().is_none_or(|name| {
                    name.len() <= MAX_NAME_BYTES
                        && name.chars().count() <= MAX_NAME_CHARS
                        && !name.chars().any(char::is_control)
                })
                && folder.guild_ids.len() <= MAX_GUILDS
                && folder
                    .guild_ids
                    .iter()
                    .all(|id| *id != 0 && guilds.insert(*id))
        }) && guilds.len() <= MAX_GUILDS
    }
}

/// A decoded blob: the layout plus the bytes a save has to put back.
struct Decoded {
    layout: GuildFolderLayout,
    /// Folder-subtree fields other than the entries, such as the guild positions.
    other: Vec<u8>,
    /// Unknown fields of each entry, keyed by the entry they belong to after normalization.
    unknown: HashMap<Key, Vec<u8>>,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum Key {
    Folder(u64),
    Server(u64),
}

fn entry_key(entry: &GuildFolderEntry) -> Option<Key> {
    match entry.id {
        Some(id) => Some(Key::Folder(id)),
        None => entry.guild_ids.first().copied().map(Key::Server),
    }
}

impl HttpClient {
    /// The account's server folders, read from the settings blob.
    pub async fn guild_folder_layout(&self) -> Result<GuildFolderLayout, Error> {
        let bytes = self.settings_blob().await?;
        Ok(decode_layout(&bytes)?.layout)
    }

    /// Replace the folder entries, keeping every other account setting.
    ///
    /// `base` is the layout the caller edited. The save re-reads the blob first and
    /// refuses when the folders moved since, because the data version also moves for
    /// unrelated settings and cannot detect a concurrent folder edit on its own.
    pub async fn save_guild_folder_layout(
        &self,
        base: &GuildFolderLayout,
        next: GuildFolderLayout,
    ) -> Result<GuildFolderLayout, Error> {
        if !next.valid() {
            return Err(Error::InvalidFolderSettings);
        }
        let current = decode_layout(&self.settings_blob().await?)?;
        if current.layout.folders != base.folders {
            return Err(Error::FolderSettingsChanged);
        }
        let patch = encode_patch(&current, &next)?;
        let body = serde_json::json!({
            "settings": patch,
            "required_data_version": current.layout.version,
        });
        let bytes = self
            .settings_blob_with("PATCH", Some(body.to_string().into_bytes()))
            .await?;
        let saved = decode_layout(&bytes)
            .map_err(|_| Error::FolderSettingsChanged)?
            .layout;
        if saved.folders != next.folders {
            return Err(Error::FolderSettingsChanged);
        }
        Ok(saved)
    }

    async fn settings_blob(&self) -> Result<Vec<u8>, Error> {
        self.settings_blob_with("GET", None).await
    }

    /// The raw JSON envelope, not the decoded base64 value: the decoder needs the
    /// `out_of_date` flag and the size cap applies to the envelope.
    pub(crate) async fn settings_blob_with(
        &self,
        method: &str,
        body: Option<Vec<u8>>,
    ) -> Result<Vec<u8>, Error> {
        let value: serde_json::Value = self
            .request(method, "/users/@me/settings-proto/1".into(), body)
            .await?;
        let bytes = value.to_string().into_bytes();
        if bytes.len() > MAX_SETTINGS_RESPONSE {
            return Err(Error::UnsupportedFolderSettings);
        }
        Ok(bytes)
    }
}

fn decode_layout(bytes: &[u8]) -> Result<Decoded, Error> {
    if bytes.len() > MAX_SETTINGS_RESPONSE {
        return Err(Error::UnsupportedFolderSettings);
    }
    let response: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|_| Error::UnsupportedFolderSettings)?;
    if response
        .get("out_of_date")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
    {
        return Err(Error::UnsupportedFolderSettings);
    }
    let encoded = response
        .get("settings")
        .and_then(serde_json::Value::as_str)
        .ok_or(Error::UnsupportedFolderSettings)?;
    let wire = STANDARD
        .decode(encoded)
        .map_err(|_| Error::UnsupportedFolderSettings)?;
    let mut layout = GuildFolderLayout::default();
    let mut other = Vec::new();
    let mut unknown = HashMap::new();
    let mut version_seen = false;
    let mut folders_seen = false;
    for field in fields(&wire)? {
        match field.number {
            1 => {
                if version_seen {
                    return Err(Error::UnsupportedFolderSettings);
                }
                version_seen = true;
                for version in fields(field.message()?)? {
                    if version.number == 3 {
                        layout.version = version.integer()?;
                    }
                }
            }
            14 => {
                if folders_seen {
                    return Err(Error::UnsupportedFolderSettings);
                }
                folders_seen = true;
                let value = field.message()?;
                if value.len() > MAX_FOLDER_WIRE {
                    return Err(Error::UnsupportedFolderSettings);
                }
                let mut entries = Vec::new();
                for entry in fields(value)? {
                    if entry.number == 1 {
                        if entries.len() >= MAX_FOLDERS {
                            return Err(Error::UnsupportedFolderSettings);
                        }
                        entries.push(decode_entry(entry.message()?)?);
                    } else {
                        other.extend_from_slice(entry.raw);
                    }
                }
                (layout.folders, unknown) = normalize(entries);
            }
            _ => {}
        }
    }
    if !version_seen || !layout.valid() {
        return Err(Error::UnsupportedFolderSettings);
    }
    Ok(Decoded {
        layout,
        other,
        unknown,
    })
}

fn decode_entry(bytes: &[u8]) -> Result<(GuildFolderEntry, Vec<u8>), Error> {
    let mut entry = GuildFolderEntry::default();
    let mut unknown = Vec::new();
    for field in fields(bytes)? {
        match field.number {
            1 => {
                let packed = if field.wire_type == 1 {
                    field.value
                } else {
                    field.message()?
                };
                if !packed.len().is_multiple_of(8)
                    || entry.guild_ids.len() + packed.len() / 8 > MAX_GUILDS
                {
                    return Err(Error::UnsupportedFolderSettings);
                }
                for id in packed.as_chunks::<8>().0 {
                    entry.guild_ids.push(u64::from_le_bytes(*id));
                }
            }
            2 => entry.id = Some(wrapper_integer(field.message()?)?),
            3 => {
                let mut name = String::new();
                for value in fields(field.message()?)? {
                    if value.number == 1 {
                        name = String::from_utf8_lossy(value.message()?)
                            .chars()
                            .map(|c| if c.is_control() { ' ' } else { c })
                            .take(MAX_NAME_CHARS)
                            .collect();
                    }
                }
                entry.name = Some(name);
            }
            4 => {
                entry.color = u32::try_from(wrapper_integer(field.message()?)?)
                    .ok()
                    .filter(|color| *color <= 0x00ff_ffff)
            }
            _ => unknown.extend_from_slice(field.raw),
        }
    }
    Ok((entry, unknown))
}

/// Other clients leave layouts Discord's own client still draws. Instead of rejecting
/// them, keep each server's first placement, split id-less groups into standalone
/// servers, drop empty id-less entries and give zero or repeated folder ids a fresh one.
fn normalize(
    entries: Vec<(GuildFolderEntry, Vec<u8>)>,
) -> (Vec<GuildFolderEntry>, HashMap<Key, Vec<u8>>) {
    let mut folder_ids = HashSet::new();
    let keeps_id: Vec<bool> = entries
        .iter()
        .map(|(entry, _)| entry.id.is_some_and(|id| id != 0 && folder_ids.insert(id)))
        .collect();
    let mut next_id = 1;
    let mut guilds = HashSet::new();
    let mut folders = Vec::new();
    let mut unknown = HashMap::new();
    for ((mut entry, fields), keeps_id) in entries.into_iter().zip(keeps_id) {
        entry.guild_ids.retain(|id| *id != 0 && guilds.insert(*id));
        if entry.id.is_some() && !keeps_id {
            while !folder_ids.insert(next_id) {
                next_id += 1;
            }
            entry.id = Some(next_id);
        }
        if entry.id.is_none() && entry.guild_ids.len() != 1 {
            let mut ids = entry.guild_ids.into_iter();
            let Some(first) = ids.next() else {
                continue;
            };
            folders.push(GuildFolderEntry {
                guild_ids: vec![first],
                ..GuildFolderEntry::default()
            });
            folders.extend(ids.map(|id| GuildFolderEntry {
                guild_ids: vec![id],
                ..GuildFolderEntry::default()
            }));
            if !fields.is_empty() {
                unknown.insert(Key::Server(first), fields);
            }
            continue;
        }
        if !fields.is_empty()
            && let Some(key) = entry_key(&entry)
        {
            unknown.insert(key, fields);
        }
        folders.push(entry);
    }
    (folders, unknown)
}

/// Replaces only the folder entries. Existing positions and unknown subtree or entry
/// fields survive, so a rename cannot disturb the status or the guild order.
fn encode_patch(current: &Decoded, next: &GuildFolderLayout) -> Result<String, Error> {
    if !next.valid() || next.version != current.layout.version {
        return Err(Error::InvalidFolderSettings);
    }
    let mut subtree = current.other.clone();
    for folder in &next.folders {
        let mut encoded = entry_key(folder)
            .and_then(|key| current.unknown.get(&key))
            .cloned()
            .unwrap_or_default();
        let ids: Vec<u8> = folder
            .guild_ids
            .iter()
            .flat_map(|id| id.to_le_bytes())
            .collect();
        message(1, &ids, &mut encoded);
        if let Some(id) = folder.id {
            integer_wrapper(2, id, &mut encoded);
        }
        if let Some(name) = &folder.name {
            let mut wrapper = Vec::new();
            message(1, name.as_bytes(), &mut wrapper);
            message(3, &wrapper, &mut encoded);
        }
        if let Some(color) = folder.color {
            integer_wrapper(4, color.into(), &mut encoded);
        }
        message(1, &encoded, &mut subtree);
    }
    if subtree.len() > MAX_FOLDER_WIRE {
        return Err(Error::InvalidFolderSettings);
    }
    let mut patch = Vec::new();
    message(14, &subtree, &mut patch);
    Ok(STANDARD.encode(patch))
}

pub(crate) fn wrapper_integer(bytes: &[u8]) -> Result<u64, Error> {
    let mut number = 0;
    for field in fields(bytes)? {
        if field.number == 1 {
            number = field.integer()?;
        }
    }
    Ok(number)
}

pub(crate) struct Field<'a> {
    pub(crate) number: u64,
    pub(crate) wire_type: u8,
    pub(crate) value: &'a [u8],
    pub(crate) raw: &'a [u8],
}

impl<'a> Field<'a> {
    pub(crate) fn message(&self) -> Result<&'a [u8], Error> {
        if self.wire_type == 2 {
            Ok(self.value)
        } else {
            Err(Error::UnsupportedFolderSettings)
        }
    }

    pub(crate) fn integer(&self) -> Result<u64, Error> {
        if self.wire_type != 0 {
            return Err(Error::UnsupportedFolderSettings);
        }
        let mut value = self.value;
        varint(&mut value)
    }
}

pub(crate) fn varint(input: &mut &[u8]) -> Result<u64, Error> {
    let mut value = 0;
    for shift in (0..70).step_by(7) {
        let (&byte, rest) = input
            .split_first()
            .ok_or(Error::UnsupportedFolderSettings)?;
        *input = rest;
        if shift == 63 && byte > 1 {
            return Err(Error::UnsupportedFolderSettings);
        }
        value |= u64::from(byte & 0x7f) << shift;
        if byte < 128 {
            return Ok(value);
        }
    }
    Err(Error::UnsupportedFolderSettings)
}

pub(crate) fn fields(mut bytes: &[u8]) -> Result<Vec<Field<'_>>, Error> {
    let mut result = Vec::new();
    while !bytes.is_empty() {
        if result.len() >= MAX_FIELDS {
            return Err(Error::UnsupportedFolderSettings);
        }
        let start = bytes;
        let tag = varint(&mut bytes)?;
        let number = tag >> 3;
        if number == 0 || number > 0x1fff_ffff {
            return Err(Error::UnsupportedFolderSettings);
        }
        let wire_type = (tag & 7) as u8;
        let value = match wire_type {
            0 => {
                let before = bytes;
                varint(&mut bytes)?;
                &before[..before.len() - bytes.len()]
            }
            1 | 2 | 5 => {
                let length = match wire_type {
                    1 => 8,
                    5 => 4,
                    _ => usize::try_from(varint(&mut bytes)?)
                        .map_err(|_| Error::UnsupportedFolderSettings)?,
                };
                let value = bytes
                    .get(..length)
                    .ok_or(Error::UnsupportedFolderSettings)?;
                bytes = &bytes[length..];
                value
            }
            _ => return Err(Error::UnsupportedFolderSettings),
        };
        result.push(Field {
            number,
            wire_type,
            value,
            raw: &start[..start.len() - bytes.len()],
        });
    }
    Ok(result)
}

pub(crate) fn write_varint(mut value: u64, output: &mut Vec<u8>) {
    while value >= 128 {
        output.push(value as u8 | 0x80);
        value >>= 7;
    }
    output.push(value as u8);
}

pub(crate) fn message(number: u64, value: &[u8], output: &mut Vec<u8>) {
    write_varint(number << 3 | 2, output);
    write_varint(value.len() as u64, output);
    output.extend_from_slice(value);
}

pub(crate) fn integer_wrapper(number: u64, value: u64, output: &mut Vec<u8>) {
    let mut wrapper = vec![8];
    write_varint(value, &mut wrapper);
    message(number, &wrapper, output);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    /// A blob with a status field, a guild-position field and one folder carrying an
    /// unknown field, so a save can be checked for collateral damage.
    fn blob(version: u64, entries: &[Vec<u8>]) -> String {
        let mut wire = vec![10, 2, 24, version as u8];
        message(11, &[10, 3, b'o', b'f', b'f'], &mut wire);
        let mut subtree = Vec::new();
        message(2, &7u64.to_le_bytes(), &mut subtree);
        for entry in entries {
            message(1, entry, &mut subtree);
        }
        message(14, &subtree, &mut wire);
        STANDARD.encode(wire)
    }

    fn entry(id: Option<u64>, guilds: &[u64], name: Option<&str>, color: Option<u32>) -> Vec<u8> {
        let mut entry = Vec::new();
        let ids: Vec<u8> = guilds.iter().flat_map(|id| id.to_le_bytes()).collect();
        message(1, &ids, &mut entry);
        if let Some(id) = id {
            integer_wrapper(2, id, &mut entry);
        }
        if let Some(name) = name {
            let mut wrapper = Vec::new();
            message(1, name.as_bytes(), &mut wrapper);
            message(3, &wrapper, &mut entry);
        }
        if let Some(color) = color {
            integer_wrapper(4, color.into(), &mut entry);
        }
        entry
    }

    fn envelope(settings: &str) -> serde_json::Value {
        json!({ "settings": settings, "out_of_date": false })
    }

    #[tokio::test]
    async fn folders_are_read_from_the_settings_blob() {
        let settings = blob(
            9,
            &[
                entry(None, &[1], None, None),
                entry(Some(5), &[2, 3], Some("Projects"), Some(0x5865f2)),
            ],
        );
        let (http, fake) = client(vec![response(200, envelope(&settings), &[])]);
        let layout = http.guild_folder_layout().await.unwrap();
        assert_eq!(layout.version, 9);
        assert_eq!(
            layout.folders,
            vec![
                GuildFolderEntry {
                    id: None,
                    guild_ids: vec![1],
                    name: None,
                    color: None,
                },
                GuildFolderEntry {
                    id: Some(5),
                    guild_ids: vec![2, 3],
                    name: Some("Projects".into()),
                    color: Some(0x0058_65f2),
                },
            ]
        );
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/users/@me/settings-proto/1"
        );
    }

    #[tokio::test]
    async fn a_save_splices_only_the_entries_and_keeps_every_other_setting() {
        let settings = blob(9, &[entry(None, &[1], None, None)]);
        let (http, fake) = client(vec![
            response(200, envelope(&settings), &[]),
            response(200, envelope(&settings), &[]),
            response(200, envelope(&settings), &[]),
        ]);
        let base = http.guild_folder_layout().await.unwrap();
        let next = GuildFolderLayout {
            folders: vec![
                GuildFolderEntry {
                    id: Some(5),
                    guild_ids: vec![1],
                    name: Some("Projects".into()),
                    color: Some(0x0000_ff00),
                },
                GuildFolderEntry {
                    id: None,
                    guild_ids: vec![2],
                    name: None,
                    color: None,
                },
            ],
            version: 9,
        };
        // The response echoes the request, so the save is confirmed only when the
        // re-read matches; here the fake returns the old blob, which must be refused.
        assert!(matches!(
            http.save_guild_folder_layout(&base, next.clone()).await,
            Err(Error::FolderSettingsChanged)
        ));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[2].1.method, "PATCH");
        let body: serde_json::Value =
            serde_json::from_slice(requests[2].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["required_data_version"], 9);
        let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
        // The patch carries the folder subtree only, so the status is untouched by
        // omission, and the guild positions inside the subtree survive verbatim.
        assert!(!patch.windows(5).any(|w| w == [10, 3, b'o', b'f', b'f']));
        assert!(
            patch
                .windows(10)
                .any(|w| w == [18, 8, 7, 0, 0, 0, 0, 0, 0, 0])
        );
        let mut wire = vec![10, 2, 24, 9];
        wire.extend(patch);
        let decoded = decode_layout(
            serde_json::to_vec(&envelope(&STANDARD.encode(&wire)))
                .unwrap()
                .as_slice(),
        )
        .unwrap();
        assert_eq!(decoded.layout.folders, next.folders);
    }

    #[tokio::test]
    async fn a_save_refuses_a_base_that_no_longer_matches() {
        let settings = blob(9, &[entry(Some(5), &[1, 2], Some("Projects"), None)]);
        let (http, fake) = client(vec![response(200, envelope(&settings), &[])]);
        let base = GuildFolderLayout {
            folders: vec![GuildFolderEntry {
                id: Some(5),
                guild_ids: vec![1],
                name: Some("Projects".into()),
                color: None,
            }],
            version: 9,
        };
        assert!(matches!(
            http.save_guild_folder_layout(&base, base.clone()).await,
            Err(Error::FolderSettingsChanged)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_save_rejects_an_invalid_layout_before_the_transport() {
        let (http, fake) = client(vec![]);
        let base = GuildFolderLayout::default();
        for folders in [
            // A folder id of zero.
            vec![GuildFolderEntry {
                id: Some(0),
                guild_ids: vec![1],
                ..GuildFolderEntry::default()
            }],
            // Two entries claiming the same guild.
            vec![
                GuildFolderEntry {
                    id: None,
                    guild_ids: vec![1],
                    ..GuildFolderEntry::default()
                },
                GuildFolderEntry {
                    id: Some(5),
                    guild_ids: vec![1],
                    ..GuildFolderEntry::default()
                },
            ],
            // An id-less entry with two guilds.
            vec![GuildFolderEntry {
                id: None,
                guild_ids: vec![1, 2],
                ..GuildFolderEntry::default()
            }],
            // A colour outside 0xRRGGBB.
            vec![GuildFolderEntry {
                id: Some(5),
                guild_ids: vec![1],
                color: Some(0x0100_0000),
                ..GuildFolderEntry::default()
            }],
            // A name with a newline.
            vec![GuildFolderEntry {
                id: Some(5),
                guild_ids: vec![1],
                name: Some("a\nb".into()),
                ..GuildFolderEntry::default()
            }],
        ] {
            let next = GuildFolderLayout {
                folders,
                version: 0,
            };
            assert!(matches!(
                http.save_guild_folder_layout(&base, next).await,
                Err(Error::InvalidFolderSettings)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_unreadable_blob_is_reported_rather_than_guessed() {
        let (http, _) = client(vec![
            response(
                200,
                json!({ "settings": "not base64!", "out_of_date": false }),
                &[],
            ),
            response(200, json!({ "settings": "", "out_of_date": true }), &[]),
            response(200, json!({ "out_of_date": false }), &[]),
            // No version field at all.
            response(200, envelope(&STANDARD.encode([0u8; 0])), &[]),
            // A field number of zero is not a field.
            response(200, envelope(&STANDARD.encode([0u8])), &[]),
        ]);
        for _ in 0..5 {
            assert!(matches!(
                http.guild_folder_layout().await,
                Err(Error::UnsupportedFolderSettings)
            ));
        }
    }

    #[test]
    fn messy_layouts_are_normalized_instead_of_rejected() {
        let mut entries = Vec::new();
        for id in 1..=300 {
            entries.push(entry(None, &[id], None, None));
        }
        entries.push(entry(Some(5), &[3, 400], Some("Dup\nname"), None));
        entries.push(entry(Some(5), &[401], None, None));
        entries.push(entry(Some(0), &[402], None, None));
        entries.push(entry(None, &[404, 405], None, None));
        entries.push(entry(None, &[], None, None));
        let decoded = decode_layout(
            serde_json::to_vec(&envelope(&blob(3, &entries)))
                .unwrap()
                .as_slice(),
        )
        .unwrap();
        let folders = &decoded.layout.folders;
        assert_eq!(folders.len(), 305);
        // The repeated server keeps its first placement.
        assert_eq!(folders[300].guild_ids, vec![400]);
        assert_eq!(folders[300].name.as_deref(), Some("Dup name"));
        // A repeated folder id and a zero folder id both get a fresh one.
        assert_eq!(folders[301].id, Some(1));
        assert_eq!(folders[302].id, Some(2));
        // An id-less group splits, and an empty id-less entry disappears.
        assert_eq!(folders[303].guild_ids, vec![404]);
        assert_eq!(folders[304].guild_ids, vec![405]);
        assert_eq!(decoded.layout.version, 3);
    }

    #[test]
    fn a_patch_round_trips_through_the_decoder() {
        let decoded = decode_layout(
            serde_json::to_vec(&envelope(&blob(
                4,
                &[entry(Some(5), &[1, 2], Some("Projects"), Some(0x0058_65f2))],
            )))
            .unwrap()
            .as_slice(),
        )
        .unwrap();
        let patch = encode_patch(&decoded, &decoded.layout).unwrap();
        let mut wire = vec![10, 2, 24, 4];
        wire.extend(STANDARD.decode(&patch).unwrap());
        let saved = decode_layout(
            serde_json::to_vec(&envelope(&STANDARD.encode(&wire)))
                .unwrap()
                .as_slice(),
        )
        .unwrap();
        assert_eq!(saved.layout, decoded.layout);
        assert_eq!(saved.other, decoded.other);
    }

    #[test]
    fn a_truncated_blob_is_rejected() {
        let mut wire = vec![10, 2, 24, 4];
        message(14, &[10, 9, 1, 2], &mut wire);
        assert!(
            decode_layout(
                serde_json::to_vec(&envelope(&STANDARD.encode(&wire)))
                    .unwrap()
                    .as_slice()
            )
            .is_err()
        );
        assert!(varint(&mut &[255u8; 10][..]).is_err());
    }
}
