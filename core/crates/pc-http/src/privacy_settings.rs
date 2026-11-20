//! Writing the account's messaging privacy back to `settings-proto/1`.
//!
//! The blob holds every account setting, so a save must never rebuild it. The privacy
//! subtree is spliced into the bytes that were just read, and every field this module
//! does not model — the status, the folders, the game-DM switches, unknown entry fields —
//! is carried through untouched. A save therefore starts with a fresh read, and the
//! caller's base only guards the read-to-write window.
use crate::guild_folders::{
    MAX_GUILDS, MAX_SETTINGS_RESPONSE, fields, integer_wrapper, message, wrapper_integer,
};
use crate::{Error, HttpClient};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use std::collections::HashSet;

/// The privacy subtree is small; a larger one is not a payload this client wrote.
const MAX_PRIVACY_WIRE: usize = 128 * 1024;

/// The two messaging-privacy facts the client can change.
///
/// `filter_requests` is true when message requests from strangers are filtered, which is
/// the same polarity the proto uses for tag 17. `unfiltered_guilds` names the servers
/// whose requests skip the filter.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PrivacySettings {
    pub filter_requests: Option<bool>,
    pub unfiltered_guilds: Vec<u64>,
    /// Discord's data version for the entire settings blob. It moves for every account
    /// setting, so it only guards the read-to-write window and is never a privacy version.
    pub version: u64,
}

impl PrivacySettings {
    /// A shape Discord will accept: at most [`MAX_GUILDS`] distinct non-zero guild ids and
    /// a version that fits the 32-bit field the proto carries.
    pub fn valid(&self) -> bool {
        if self.unfiltered_guilds.len() > MAX_GUILDS || self.version > u32::MAX.into() {
            return false;
        }
        let mut seen = HashSet::new();
        self.unfiltered_guilds
            .iter()
            .all(|id| *id != 0 && seen.insert(*id))
    }
}

/// A decoded blob: the privacy facts plus the bytes a save has to put back.
struct Decoded {
    settings: PrivacySettings,
    /// Privacy-subtree fields other than the two this module writes.
    other: Vec<u8>,
}

impl HttpClient {
    /// The account's messaging privacy, read from the settings blob.
    pub async fn privacy_settings(&self) -> Result<PrivacySettings, Error> {
        let bytes = self.settings_blob_with("GET", None).await?;
        Ok(decode_privacy(&bytes)?.settings)
    }

    /// Replace the messaging privacy, keeping every other account setting.
    ///
    /// `base` is what the caller edited. The save re-reads the blob first and refuses when
    /// the privacy moved since, because the data version also moves for unrelated settings
    /// and cannot detect a concurrent privacy edit on its own.
    pub async fn save_privacy_settings(
        &self,
        base: &PrivacySettings,
        next: PrivacySettings,
    ) -> Result<PrivacySettings, Error> {
        if !next.valid() {
            return Err(Error::InvalidPrivacySettings);
        }
        let current = decode_privacy(&self.settings_blob_with("GET", None).await?)?;
        if current.settings.filter_requests != base.filter_requests
            || current.settings.unfiltered_guilds != base.unfiltered_guilds
        {
            return Err(Error::PrivacySettingsChanged);
        }
        let patch = encode_patch(&current, &next)?;
        let body = serde_json::json!({
            "settings": patch,
            "required_data_version": current.settings.version,
        });
        let bytes = self
            .settings_blob_with("PATCH", Some(body.to_string().into_bytes()))
            .await?;
        let saved = decode_privacy(&bytes)
            .map_err(|_| Error::PrivacySettingsChanged)?
            .settings;
        if saved.filter_requests != next.filter_requests
            || saved.unfiltered_guilds != next.unfiltered_guilds
        {
            return Err(Error::PrivacySettingsChanged);
        }
        Ok(saved)
    }
}

fn decode_privacy(bytes: &[u8]) -> Result<Decoded, Error> {
    if bytes.len() > MAX_SETTINGS_RESPONSE {
        return Err(Error::UnsupportedPrivacySettings);
    }
    let response: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|_| Error::UnsupportedPrivacySettings)?;
    if response
        .get("out_of_date")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
    {
        return Err(Error::UnsupportedPrivacySettings);
    }
    let encoded = response
        .get("settings")
        .and_then(serde_json::Value::as_str)
        .ok_or(Error::UnsupportedPrivacySettings)?;
    let wire = STANDARD
        .decode(encoded)
        .map_err(|_| Error::UnsupportedPrivacySettings)?;
    let mut settings = PrivacySettings::default();
    let mut other = Vec::new();
    let mut version_seen = false;
    let mut privacy_seen = false;
    for field in fields(&wire)? {
        match field.number {
            1 => {
                if version_seen {
                    return Err(Error::UnsupportedPrivacySettings);
                }
                version_seen = true;
                for version in fields(field.message()?)? {
                    if version.number == 3 {
                        settings.version = version.integer()?;
                    }
                }
            }
            8 => {
                if privacy_seen {
                    return Err(Error::UnsupportedPrivacySettings);
                }
                privacy_seen = true;
                let value = field.message()?;
                if value.len() > MAX_PRIVACY_WIRE {
                    return Err(Error::UnsupportedPrivacySettings);
                }
                for entry in fields(value)? {
                    match entry.number {
                        16 => {
                            // Discord writes this packed, but accepts both encodings.
                            let packed = if entry.wire_type == 1 {
                                entry.value
                            } else {
                                entry.message()?
                            };
                            if !packed.len().is_multiple_of(8)
                                || settings.unfiltered_guilds.len() + packed.len() / 8 > MAX_GUILDS
                            {
                                return Err(Error::UnsupportedPrivacySettings);
                            }
                            for id in packed.as_chunks::<8>().0 {
                                settings.unfiltered_guilds.push(u64::from_le_bytes(*id));
                            }
                        }
                        17 => {
                            settings.filter_requests =
                                Some(wrapper_integer(entry.message()?)? != 0);
                        }
                        _ => other.extend_from_slice(entry.raw),
                    }
                }
            }
            _ => {}
        }
    }
    if !version_seen {
        return Err(Error::UnsupportedPrivacySettings);
    }
    // The proto is not trusted to have written them sorted or distinct.
    settings.unfiltered_guilds.retain(|id| *id != 0);
    settings.unfiltered_guilds.sort_unstable();
    settings.unfiltered_guilds.dedup();
    if !settings.valid() {
        return Err(Error::UnsupportedPrivacySettings);
    }
    Ok(Decoded { settings, other })
}

/// Replaces only the two privacy fields. Existing subtree fields survive, so a filter
/// toggle cannot disturb the status, the folders or the game-DM switches.
fn encode_patch(current: &Decoded, next: &PrivacySettings) -> Result<String, Error> {
    if !next.valid() || next.version != current.settings.version {
        return Err(Error::InvalidPrivacySettings);
    }
    let mut subtree = current.other.clone();
    let packed: Vec<u8> = next
        .unfiltered_guilds
        .iter()
        .flat_map(|id| id.to_le_bytes())
        .collect();
    message(16, &packed, &mut subtree);
    if let Some(filtered) = next.filter_requests {
        integer_wrapper(17, u64::from(filtered), &mut subtree);
    }
    if subtree.len() > MAX_PRIVACY_WIRE {
        return Err(Error::InvalidPrivacySettings);
    }
    let mut patch = Vec::new();
    message(8, &subtree, &mut patch);
    Ok(STANDARD.encode(patch))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    /// A blob with a status field, a folder field and a privacy subtree carrying a
    /// game-DM switch, so a save can be checked for collateral damage.
    fn blob(version: u64, filter: Option<bool>, guilds: &[u64]) -> String {
        let mut wire = vec![10, 2, 24, version as u8];
        message(11, &[10, 3, b'o', b'f', b'f'], &mut wire);
        message(14, &[16, 1], &mut wire);
        let mut subtree = Vec::new();
        integer_wrapper(26, 1, &mut subtree);
        let packed: Vec<u8> = guilds.iter().flat_map(|id| id.to_le_bytes()).collect();
        message(16, &packed, &mut subtree);
        if let Some(filtered) = filter {
            integer_wrapper(17, u64::from(filtered), &mut subtree);
        }
        message(8, &subtree, &mut wire);
        STANDARD.encode(wire)
    }

    fn envelope(settings: &str) -> serde_json::Value {
        json!({ "settings": settings, "out_of_date": false })
    }

    fn decoded(settings: &str) -> PrivacySettings {
        decode_privacy(envelope(settings).to_string().as_bytes())
            .unwrap()
            .settings
    }

    #[test]
    fn reads_the_two_privacy_fields_and_the_version() {
        let settings = decoded(&blob(7, Some(true), &[3, 5]));
        assert_eq!(settings.version, 7);
        assert_eq!(settings.filter_requests, Some(true));
        assert_eq!(settings.unfiltered_guilds, vec![3, 5]);
    }

    #[test]
    fn an_absent_filter_is_none_rather_than_false() {
        let settings = decoded(&blob(1, None, &[]));
        assert_eq!(settings.filter_requests, None);
        assert!(settings.unfiltered_guilds.is_empty());
    }

    #[test]
    fn guild_ids_are_sorted_deduped_and_zero_dropped() {
        let settings = decoded(&blob(1, None, &[9, 0, 4, 9]));
        assert_eq!(settings.unfiltered_guilds, vec![4, 9]);
    }

    #[test]
    fn a_patch_keeps_the_fields_it_does_not_write() {
        let encoded = blob(4, Some(false), &[2]);
        let current = decode_privacy(envelope(&encoded).to_string().as_bytes()).unwrap();
        let next = PrivacySettings {
            filter_requests: Some(true),
            unfiltered_guilds: vec![6],
            version: 4,
        };
        let patch = encode_patch(&current, &next).unwrap();
        let wire = STANDARD.decode(patch).unwrap();
        let outer = fields(&wire).unwrap();
        assert_eq!(outer.len(), 1);
        assert_eq!(outer[0].number, 8);
        let subtree = fields(outer[0].message().unwrap()).unwrap();
        let numbers: Vec<u64> = subtree.iter().map(|f| f.number).collect();
        assert_eq!(numbers, vec![26, 16, 17]);
        assert_eq!(subtree[0].raw, [210, 1, 2, 8, 1]);
        assert_eq!(subtree[1].message().unwrap(), 6u64.to_le_bytes());
        assert_eq!(wrapper_integer(subtree[2].message().unwrap()).unwrap(), 1);
    }

    #[test]
    fn a_patch_omits_the_filter_when_it_is_unknown() {
        let encoded = blob(4, Some(true), &[]);
        let current = decode_privacy(envelope(&encoded).to_string().as_bytes()).unwrap();
        let next = PrivacySettings {
            filter_requests: None,
            unfiltered_guilds: vec![8],
            version: 4,
        };
        let patch = encode_patch(&current, &next).unwrap();
        let wire = STANDARD.decode(patch).unwrap();
        let outer = fields(&wire).unwrap();
        let subtree = fields(outer[0].message().unwrap()).unwrap();
        let numbers: Vec<u64> = subtree.iter().map(|f| f.number).collect();
        assert_eq!(numbers, vec![26, 16]);
    }

    #[test]
    fn a_stale_version_is_refused() {
        let encoded = blob(4, Some(true), &[]);
        let current = decode_privacy(envelope(&encoded).to_string().as_bytes()).unwrap();
        let next = PrivacySettings {
            filter_requests: Some(false),
            unfiltered_guilds: vec![],
            version: 5,
        };
        assert!(matches!(
            encode_patch(&current, &next),
            Err(Error::InvalidPrivacySettings)
        ));
    }

    #[test]
    fn an_invalid_shape_is_refused() {
        let encoded = blob(4, Some(true), &[]);
        let current = decode_privacy(envelope(&encoded).to_string().as_bytes()).unwrap();
        for next in [
            PrivacySettings {
                filter_requests: Some(true),
                unfiltered_guilds: vec![0],
                version: 4,
            },
            PrivacySettings {
                filter_requests: Some(true),
                unfiltered_guilds: vec![3, 3],
                version: 4,
            },
        ] {
            assert!(matches!(
                encode_patch(&current, &next),
                Err(Error::InvalidPrivacySettings)
            ));
        }
    }

    #[test]
    fn an_out_of_date_blob_is_refused() {
        let body = json!({ "settings": blob(1, None, &[]), "out_of_date": true });
        assert!(matches!(
            decode_privacy(body.to_string().as_bytes()),
            Err(Error::UnsupportedPrivacySettings)
        ));
    }

    #[test]
    fn a_blob_without_a_version_is_refused() {
        let mut wire = Vec::new();
        message(8, &[16, 0], &mut wire);
        let body = envelope(&STANDARD.encode(wire));
        assert!(matches!(
            decode_privacy(body.to_string().as_bytes()),
            Err(Error::UnsupportedPrivacySettings)
        ));
    }

    #[tokio::test]
    async fn reading_asks_for_the_settings_blob() {
        let settings = blob(3, Some(true), &[4]);
        let (http, fake) = client(vec![response(200, envelope(&settings), &[])]);
        let read = http.privacy_settings().await.unwrap();
        assert_eq!(read.version, 3);
        assert_eq!(read.filter_requests, Some(true));
        assert_eq!(read.unfiltered_guilds, vec![4]);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/settings-proto/1"
        );
    }

    #[tokio::test]
    async fn saving_reads_then_patches_and_confirms() {
        let before = blob(3, Some(true), &[4]);
        let after = blob(4, Some(false), &[4, 6]);
        let (http, fake) = client(vec![
            response(200, envelope(&before), &[]),
            response(200, envelope(&after), &[]),
        ]);
        let base = PrivacySettings {
            filter_requests: Some(true),
            unfiltered_guilds: vec![4],
            version: 3,
        };
        let next = PrivacySettings {
            filter_requests: Some(false),
            unfiltered_guilds: vec![4, 6],
            version: 3,
        };
        let saved = http.save_privacy_settings(&base, next).await.unwrap();
        assert_eq!(saved.version, 4);
        assert_eq!(saved.filter_requests, Some(false));
        assert_eq!(saved.unfiltered_guilds, vec![4, 6]);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[1].1.method, "PATCH");
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["required_data_version"], 3);
        let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
        let outer = fields(&patch).unwrap();
        assert_eq!(outer.len(), 1);
        assert_eq!(outer[0].number, 8);
        // The status and the folders are untouched by omission.
        assert!(!patch.windows(5).any(|w| w == [10, 3, b'o', b'f', b'f']));
        assert!(!patch.windows(2).any(|w| w == [114, 1]));
    }

    #[tokio::test]
    async fn saving_refuses_when_the_privacy_moved_since_the_read() {
        let before = blob(3, Some(false), &[4]);
        let (http, fake) = client(vec![response(200, envelope(&before), &[])]);
        let base = PrivacySettings {
            filter_requests: Some(true),
            unfiltered_guilds: vec![4],
            version: 3,
        };
        let next = PrivacySettings {
            filter_requests: Some(false),
            unfiltered_guilds: vec![4],
            version: 3,
        };
        assert!(matches!(
            http.save_privacy_settings(&base, next).await,
            Err(Error::PrivacySettingsChanged)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn saving_refuses_an_invalid_shape_without_a_request() {
        let (http, fake) = client(vec![]);
        let base = PrivacySettings::default();
        let next = PrivacySettings {
            filter_requests: Some(true),
            unfiltered_guilds: vec![0],
            version: 1,
        };
        assert!(matches!(
            http.save_privacy_settings(&base, next).await,
            Err(Error::InvalidPrivacySettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn saving_refuses_when_the_response_does_not_confirm() {
        let before = blob(3, Some(true), &[4]);
        let after = blob(4, Some(true), &[4]);
        let (http, fake) = client(vec![
            response(200, envelope(&before), &[]),
            response(200, envelope(&after), &[]),
        ]);
        let base = PrivacySettings {
            filter_requests: Some(true),
            unfiltered_guilds: vec![4],
            version: 3,
        };
        let next = PrivacySettings {
            filter_requests: Some(false),
            unfiltered_guilds: vec![4],
            version: 3,
        };
        assert!(matches!(
            http.save_privacy_settings(&base, next).await,
            Err(Error::PrivacySettingsChanged)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
}
