//! Single-URL edits to FrecencyUserSettings.favorite_gifs (field 2).
use crate::emoji_frecency::FRECENCY_SETTINGS_ROUTE;
use crate::guild_folders::{MAX_SETTINGS_RESPONSE, fields, message, write_varint};
use crate::{Error, HttpClient};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::Deserialize;
use std::collections::BTreeMap;
use url::Url;

const MAX_SUBTREE: usize = 512 * 1024;
const MAX_ENTRIES: usize = 2048;
const DISPLAY_LIMIT: usize = 100;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GifFavorite {
    pub url: String,
    pub source: String,
    pub width: u32,
    pub height: u32,
}

pub struct GifFavorites {
    pub entries: Vec<GifFavorite>,
    pub version: u32,
}

pub(crate) fn media_format(raw: &str) -> Option<u32> {
    let url = checked_url(raw)?;
    let host = url.host_str()?;
    let discord_media = matches!(
        host,
        "cdn.discordapp.com"
            | "media.discordapp.net"
            | "images-ext-1.discordapp.net"
            | "images-ext-2.discordapp.net"
    ) && (url.path().starts_with("/attachments/")
        || url.path().starts_with("/external/"));
    if !discord_media
        && !matches!(
            host,
            "static.klipy.com"
                | "static1.klipy.com"
                | "static2.klipy.com"
                | "media.tenor.com"
                | "c.tenor.com"
                | "media.giphy.com"
        )
    {
        return None;
    }
    match url.path().rsplit_once('.')?.1.to_ascii_lowercase().as_str() {
        "gif" | "webp" | "png" | "jpg" | "jpeg" => Some(1),
        "mp4" | "mov" | "webm" => Some(2),
        _ => None,
    }
}

fn checked_url(raw: &str) -> Option<Url> {
    if raw.len() > 2000
        || !raw
            .bytes()
            .all(|b| b.is_ascii_graphic() && !matches!(b, b'\\' | b'<' | b'>'))
    {
        return None;
    }
    let url = Url::parse(raw).ok()?;
    (url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none()
        && url.fragment().is_none()
        && url.path().len() > 1)
        .then_some(url)
}

/// Discord can key a favorite by the page it came from. The picker sends this link as
/// message text. Only the separately validated media source can be requested for a preview.
fn shareable(raw: &str) -> bool {
    checked_url(raw).is_some_and(|url| url.domain().is_some_and(|host| host.contains('.')))
}

#[derive(Deserialize)]
struct Envelope {
    settings: String,
    #[serde(default)]
    out_of_date: bool,
}

#[derive(Debug)]
struct Entry {
    item: GifFavorite,
    format: u32,
    order: u32,
    raw: Vec<u8>,
}

fn uint(field: &crate::guild_folders::Field<'_>) -> Result<u32, Error> {
    u32::try_from(field.integer()?).map_err(|_| Error::UnsupportedGifFavorites)
}

fn entry(bytes: &[u8], raw: &[u8]) -> Result<Entry, Error> {
    let mut key = None;
    let mut value = None;
    for f in fields(bytes)? {
        match f.number {
            1 if key.is_none() => {
                key = Some(
                    std::str::from_utf8(f.message()?)
                        .map_err(|_| Error::UnsupportedGifFavorites)?,
                )
            }
            2 if value.is_none() => value = Some(f.message()?),
            1 | 2 => return Err(Error::UnsupportedGifFavorites),
            _ => {}
        }
    }
    let mut item = GifFavorite {
        url: key
            .filter(|s| !s.is_empty())
            .ok_or(Error::UnsupportedGifFavorites)?
            .into(),
        ..Default::default()
    };
    let (mut format, mut order, mut seen) = (0, 0, 0u8);
    for f in fields(value.unwrap_or_default())? {
        if (1..=5).contains(&f.number) {
            let bit = 1 << f.number;
            if seen & bit != 0 {
                return Err(Error::UnsupportedGifFavorites);
            }
            seen |= bit;
        }
        match f.number {
            1 => format = uint(&f)?,
            2 => {
                item.source = std::str::from_utf8(f.message()?)
                    .map_err(|_| Error::UnsupportedGifFavorites)?
                    .into()
            }
            3 => item.width = uint(&f)?,
            4 => item.height = uint(&f)?,
            5 => order = uint(&f)?,
            _ => {}
        }
    }
    Ok(Entry {
        item,
        format,
        order,
        raw: raw.to_vec(),
    })
}

struct Catalog {
    version: u32,
    subtree: Vec<u8>,
    entries: BTreeMap<String, Entry>,
    other: Vec<u8>,
}

impl Catalog {
    fn decode(wire: &[u8]) -> Result<Self, Error> {
        let mut version = None;
        let mut subtree = None;
        for f in fields(wire)? {
            match f.number {
                1 if version.is_none() => {
                    let mut data_version = None;
                    for v in fields(f.message()?)? {
                        if v.number == 3 && data_version.replace(uint(&v)?).is_some() {
                            return Err(Error::UnsupportedGifFavorites);
                        }
                    }
                    version = Some(data_version.unwrap_or_default());
                }
                2 if subtree.is_none() => subtree = Some(f.message()?),
                1 | 2 => return Err(Error::UnsupportedGifFavorites),
                _ => {}
            }
        }
        let subtree = subtree.unwrap_or_default();
        if subtree.len() > MAX_SUBTREE {
            return Err(Error::UnsupportedGifFavorites);
        }
        let mut entries = BTreeMap::new();
        let mut other = Vec::new();
        for f in fields(subtree)? {
            if f.number == 1 {
                let row = entry(f.message()?, f.raw)?;
                if entries.len() >= MAX_ENTRIES
                    || entries.insert(row.item.url.clone(), row).is_some()
                {
                    return Err(Error::UnsupportedGifFavorites);
                }
            } else {
                other.extend_from_slice(f.raw);
            }
        }
        Ok(Self {
            version: version.unwrap_or_default(),
            subtree: subtree.to_vec(),
            entries,
            other,
        })
    }

    fn project(self, preferred: Option<&str>) -> GifFavorites {
        let mut rows: Vec<_> = self.entries.into_values().collect();
        rows.sort_by(|a, b| {
            (Some(b.item.url.as_str()) == preferred)
                .cmp(&(Some(a.item.url.as_str()) == preferred))
                .then_with(|| b.order.cmp(&a.order))
                .then_with(|| a.item.url.cmp(&b.item.url))
        });
        let entries = rows
            .into_iter()
            .filter_map(|row| {
                let mut item = row.item;
                if row.format > 2 || !shareable(&item.url) {
                    return None;
                }
                if item.source.is_empty() {
                    item.source.clone_from(&item.url);
                }
                let format = media_format(&item.source)?;
                (row.format == 0 || row.format == format).then_some(item)
            })
            .take(DISPLAY_LIMIT)
            .collect();
        GifFavorites {
            version: self.version,
            entries,
        }
    }

    fn replace(&mut self, item: &GifFavorite, saved: bool) -> Result<String, Error> {
        let mut subtree = std::mem::take(&mut self.subtree);
        if saved {
            if self.entries.len() >= MAX_ENTRIES {
                return Err(Error::UnsupportedGifFavorites);
            }
            let order = match self.entries.values().map(|e| e.order).max() {
                Some(max) => max.checked_add(1).ok_or(Error::UnsupportedGifFavorites)?,
                None => 0,
            };
            let format = media_format(&item.source).ok_or(Error::UnsupportedGifFavorites)?;
            let mut value = Vec::new();
            write_varint(1 << 3, &mut value);
            write_varint(format.into(), &mut value);
            message(2, item.source.as_bytes(), &mut value);
            for (tag, number) in [(3, item.width), (4, item.height), (5, order)] {
                if number != 0 {
                    write_varint(tag << 3, &mut value);
                    write_varint(number.into(), &mut value);
                }
            }
            let mut encoded = Vec::new();
            message(1, item.url.as_bytes(), &mut encoded);
            message(2, &value, &mut encoded);
            let mut raw = Vec::new();
            message(1, &encoded, &mut raw);
            subtree.extend_from_slice(&raw);
            self.entries.insert(
                item.url.clone(),
                Entry {
                    item: item.clone(),
                    format,
                    order,
                    raw,
                },
            );
        } else {
            let removed = self
                .entries
                .remove(&item.url)
                .ok_or(Error::GifFavoritesChanged)?;
            // Each map key was checked for uniqueness. Splice out that one field and
            // keep the original sequence of all remaining known and unknown fields.
            let mut offset = 0;
            for field in fields(&subtree)? {
                let end = offset + field.raw.len();
                if field.raw == removed.raw {
                    subtree.drain(offset..end);
                    break;
                }
                offset = end;
            }
        }
        if subtree.len() > MAX_SUBTREE {
            return Err(Error::UnsupportedGifFavorites);
        }
        let mut wire = Vec::new();
        message(2, &subtree, &mut wire);
        self.subtree = subtree;
        Ok(STANDARD.encode(wire))
    }

    fn confirmed(&self, saved: &Catalog, changed: &str) -> bool {
        saved.version > self.version
            && self.other == saved.other
            && self.entries.len() == saved.entries.len()
            && self.entries.iter().all(|(k, v)| {
                saved.entries.get(k).is_some_and(|e| {
                    if k == changed {
                        e.item == v.item && e.order == v.order && e.format == v.format
                    } else {
                        e.raw == v.raw
                    }
                })
            })
    }
}

impl HttpClient {
    async fn gif_catalog(&self, method: &str, body: Option<Vec<u8>>) -> Result<Catalog, Error> {
        let response: Envelope = self
            .request_once(method, FRECENCY_SETTINGS_ROUTE.into(), body)
            .await?;
        if response.out_of_date {
            return Err(Error::GifFavoritesChanged);
        }
        if response.settings.len() > MAX_SETTINGS_RESPONSE {
            return Err(Error::UnsupportedGifFavorites);
        }
        let wire = STANDARD
            .decode(response.settings)
            .map_err(|_| Error::UnsupportedGifFavorites)?;
        Catalog::decode(&wire).map_err(|_| Error::UnsupportedGifFavorites)
    }

    pub async fn gif_favorites(&self) -> Result<GifFavorites, Error> {
        Ok(self.gif_catalog("GET", None).await?.project(None))
    }

    pub async fn set_gif_favorite(
        &self,
        base: u32,
        item: &GifFavorite,
        saved: bool,
    ) -> Result<GifFavorites, Error> {
        if !shareable(&item.url) || (saved && media_format(&item.source).is_none()) {
            return Err(Error::UnsupportedGifFavorites);
        }
        let mut current = self.gif_catalog("GET", None).await?;
        if current.version != base {
            return Err(Error::GifFavoritesChanged);
        }
        let preferred = saved.then_some(item.url.as_str());
        if current.entries.contains_key(&item.url) == saved {
            let projection = current.project(preferred);
            if saved && !projection.entries.iter().any(|entry| entry.url == item.url) {
                return Err(Error::UnsupportedGifFavorites);
            }
            return Ok(projection);
        }
        let patch = current.replace(item, saved)?;
        let body = serde_json::json!({"required_data_version": base, "settings": patch});
        let response = self
            .gif_catalog("PATCH", Some(body.to_string().into_bytes()))
            .await?;
        if !current.confirmed(&response, &item.url) {
            return Err(Error::GifFavoritesChanged);
        }
        Ok(response.project(preferred))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::{Value, json};

    fn media(id: usize) -> GifFavorite {
        GifFavorite {
            url: format!("https://tenor.com/view/wave-{id}"),
            source: format!("https://media.tenor.com/wave-{id}.gif"),
            width: 320,
            height: 160,
        }
    }

    fn row(item: &GifFavorite, format: u32, order: u32) -> Vec<u8> {
        let mut value = Vec::new();
        message(2, item.source.as_bytes(), &mut value);
        for (tag, n) in [(1, format), (3, item.width), (4, item.height), (5, order)] {
            write_varint(tag << 3, &mut value);
            write_varint(n.into(), &mut value);
        }
        message(16, b"future value", &mut value);
        let mut entry = Vec::new();
        message(1, item.url.as_bytes(), &mut entry);
        message(2, &value, &mut entry);
        message(17, b"future entry", &mut entry);
        let mut raw = Vec::new();
        message(1, &entry, &mut raw);
        raw
    }

    fn envelope(version: u8, subtree: &[u8]) -> Value {
        let mut wire = vec![10, 2, 24, version];
        message(2, subtree, &mut wire);
        message(6, b"emoji message ranking", &mut wire);
        message(13, b"emoji reaction ranking", &mut wire);
        json!({"settings": STANDARD.encode(wire)})
    }

    #[tokio::test]
    async fn single_url_add_and_remove_preserve_hidden_entries_and_fields() {
        let mut base = vec![16, 1]; // hide_tooltip
        message(30, b"future GIF setting", &mut base);
        for i in 0..103 {
            base.extend(row(&media(i), 1, i as u32));
        }
        let mut video = media(103);
        video.source = "https://media.tenor.com/old.mp4".into();
        base.extend(row(&video, 2, 103));
        let unknown = row(&media(104), 88, 104);
        base.extend(unknown);
        let add = media(200);
        let mut added = base.clone();
        added.extend(row(&add, 1, 105));
        let (client, transport) = client(vec![
            response(200, envelope(7, &base), &[]),
            response(200, envelope(7, &base), &[]),
            response(200, envelope(8, &added), &[]),
            response(200, envelope(8, &added), &[]),
            response(200, envelope(9, &base), &[]),
        ]);
        let list = client.gif_favorites().await.unwrap();
        assert_eq!(list.entries.len(), 100);
        assert_eq!(list.entries.first(), Some(&video));
        let saved = client
            .set_gif_favorite(list.version, &add, true)
            .await
            .unwrap();
        assert_eq!(saved.entries.first(), Some(&add));
        let removed = client
            .set_gif_favorite(saved.version, &add, false)
            .await
            .unwrap();
        assert_eq!(removed.entries, list.entries);
        let requests = transport.requests.lock().unwrap();
        assert_eq!(
            requests
                .iter()
                .map(|(_, r)| r.method.as_str())
                .collect::<Vec<_>>(),
            ["GET", "GET", "PATCH", "GET", "PATCH"]
        );
        for (index, version) in [(2, 7), (4, 8)] {
            let req = &requests[index].1;
            assert!(req.url.ends_with(FRECENCY_SETTINGS_ROUTE));
            let body: Value = serde_json::from_slice(req.body.as_ref().unwrap()).unwrap();
            assert_eq!(body["required_data_version"], version);
            let wire = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
            let top = fields(&wire).unwrap();
            assert_eq!(top.len(), 1);
            assert_eq!(top[0].number, 2);
            if index == 2 {
                assert!(top[0].message().unwrap().starts_with(&base));
            } else {
                assert_eq!(top[0].message().unwrap(), base);
            }
            let sent = Catalog::decode(&wire).unwrap();
            let with_version = STANDARD
                .decode(envelope(1, &base)["settings"].as_str().unwrap())
                .unwrap();
            let old = Catalog::decode(&with_version).unwrap();
            assert_eq!(sent.other, old.other);
            assert_eq!(
                sent.entries.len(),
                old.entries.len() + usize::from(index == 2)
            );
            for (key, entry) in old.entries {
                assert_eq!(sent.entries[&key].raw, entry.raw);
            }
            if index == 2 {
                assert_eq!(sent.entries[&add.url].order, 105);
            }
        }
    }

    #[tokio::test]
    async fn stale_reads_and_unconfirmed_writes_never_retry() {
        let add = media(1);
        let base = row(&media(0), 1, 0);
        let added = [base.clone(), row(&add, 1, 1)].concat();
        for reply in [
            response(200, envelope(7, &added), &[]),
            response(200, envelope(8, &row(&add, 1, 1)), &[]), // unchanged favorite missing
            response(200, envelope(8, &base), &[]),            // new favorite missing
            response(
                200,
                envelope(8, &[added.clone(), vec![16, 1]].concat()),
                &[],
            ), // tooltip changed
            response(200, json!({"out_of_date":true,"settings":""}), &[]),
            response(409, json!({}), &[]),
            response(429, json!({"retry_after":0.001}), &[]),
        ] {
            let (client, transport) = client(vec![response(200, envelope(7, &base), &[]), reply]);
            assert!(client.set_gif_favorite(7, &add, true).await.is_err());
            assert_eq!(transport.requests.lock().unwrap().len(), 2);
        }
        let (client, transport) = client(vec![response(200, envelope(8, &base), &[])]);
        assert!(matches!(
            client.set_gif_favorite(7, &add, true).await,
            Err(Error::GifFavoritesChanged)
        ));
        assert_eq!(transport.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn malformed_map_and_unsupported_source_prevent_mutation() {
        let add = media(0);
        let duplicate = [row(&add, 1, 0), row(&add, 1, 1)].concat();
        for invalid in [duplicate, vec![10, 5, 0], vec![0; MAX_SUBTREE + 1]] {
            let (client, transport) = client(vec![response(200, envelope(7, &invalid), &[])]);
            assert!(client.set_gif_favorite(7, &add, false).await.is_err());
            assert_eq!(transport.requests.lock().unwrap().len(), 1);
        }
        let existing = row(&add, 79, 0);
        let (client, transport) = client(vec![response(200, envelope(7, &existing), &[])]);
        assert!(client.set_gif_favorite(7, &add, true).await.is_err());
        assert_eq!(transport.requests.lock().unwrap().len(), 1);
        let (client, transport) = crate::tests::client(vec![]);
        let mut unsafe_source = add;
        unsafe_source.source = "https://example.com/image.gif".into();
        assert!(
            client
                .set_gif_favorite(7, &unsafe_source, true)
                .await
                .is_err()
        );
        assert!(transport.requests.lock().unwrap().is_empty());
    }
}
