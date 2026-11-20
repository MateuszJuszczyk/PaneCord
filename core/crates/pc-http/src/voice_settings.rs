//! Reading and writing the account's voice idle timeout in `settings-proto/1`.
//!
//! The blob holds every account setting, so a save must never rebuild it. The
//! `voice_and_video` subtree is spliced into the bytes that were just read, and every field
//! this module does not model — the other voice switches, the status, the folders, unknown
//! entry fields — is carried through untouched.
use crate::guild_folders::{
    MAX_SETTINGS_RESPONSE, fields, integer_wrapper, message, wrapper_integer,
};
use crate::{Error, HttpClient};
use base64::{Engine as _, engine::general_purpose::STANDARD};

/// Seconds Discord accepts for the account's voice idle timeout. The app offers whole
/// minutes, so the low end is one minute and the high end one hour.
pub const IDLE_TIMEOUT_SECS: std::ops::RangeInclusive<u32> = 60..=3600;

/// The voice subtree is small; a larger one is not a payload this client wrote.
const MAX_VOICE_WIRE: usize = 128 * 1024;

/// The one voice fact this client can change.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct VoiceSettings {
    /// Seconds of inactivity after which Discord disconnects the account from voice, or nil
    /// when the account has never set one.
    pub idle_timeout: Option<u32>,
    /// Discord's data version for the entire settings blob. It moves for every account
    /// setting, so it only guards the read-to-write window and is never a voice version.
    pub version: u64,
}

impl VoiceSettings {
    /// A shape Discord will accept: a version that fits the 32-bit field the proto carries
    /// and a timeout inside the range the client offers.
    pub fn valid(&self) -> bool {
        self.version <= u32::MAX.into()
            && self
                .idle_timeout
                .is_none_or(|seconds| IDLE_TIMEOUT_SECS.contains(&seconds))
    }
}

/// A decoded blob: the voice facts plus the bytes a save has to put back.
struct Decoded {
    settings: VoiceSettings,
    /// `voice_and_video` fields other than the timeout this module writes.
    other: Vec<u8>,
}

impl HttpClient {
    /// The account's voice settings, read from the settings blob.
    pub async fn voice_settings(&self) -> Result<VoiceSettings, Error> {
        let bytes = self.settings_blob_with("GET", None).await?;
        Ok(decode_voice(&bytes)?.settings)
    }

    /// Replace the voice idle timeout, keeping every other account setting.
    ///
    /// `base` is the timeout the caller read. The save re-reads the blob first and refuses
    /// when the timeout moved since, so a stale edit cannot overwrite a change made on
    /// another device. The response is decoded and compared, so a write Discord silently
    /// ignored is reported rather than assumed to have landed.
    pub async fn set_voice_idle_timeout(
        &self,
        base: Option<u32>,
        seconds: u32,
    ) -> Result<VoiceSettings, Error> {
        if !IDLE_TIMEOUT_SECS.contains(&seconds) {
            return Err(Error::InvalidVoiceSettings);
        }
        let current = decode_voice(&self.settings_blob_with("GET", None).await?)?;
        if current.settings.idle_timeout != base {
            return Err(Error::VoiceSettingsChanged);
        }
        if current.settings.idle_timeout == Some(seconds) {
            return Ok(current.settings);
        }
        let patch = encode_patch(&current, seconds)?;
        let body = serde_json::json!({
            "settings": patch,
            "required_data_version": current.settings.version,
        });
        let bytes = self
            .settings_blob_with("PATCH", Some(body.to_string().into_bytes()))
            .await?;
        let saved = decode_voice(&bytes)
            .map_err(|_| Error::VoiceSettingsChanged)?
            .settings;
        if saved.idle_timeout != Some(seconds) {
            return Err(Error::VoiceSettingsChanged);
        }
        Ok(saved)
    }
}

fn decode_voice(bytes: &[u8]) -> Result<Decoded, Error> {
    if bytes.len() > MAX_SETTINGS_RESPONSE {
        return Err(Error::UnsupportedVoiceSettings);
    }
    let response: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|_| Error::UnsupportedVoiceSettings)?;
    if response
        .get("out_of_date")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
    {
        return Err(Error::UnsupportedVoiceSettings);
    }
    let encoded = response
        .get("settings")
        .and_then(serde_json::Value::as_str)
        .ok_or(Error::UnsupportedVoiceSettings)?;
    let wire = STANDARD
        .decode(encoded)
        .map_err(|_| Error::UnsupportedVoiceSettings)?;
    let mut settings = VoiceSettings::default();
    let mut other = Vec::new();
    let mut version_seen = false;
    let mut voice_seen = false;
    for field in fields(&wire)? {
        match field.number {
            1 => {
                if version_seen {
                    return Err(Error::UnsupportedVoiceSettings);
                }
                version_seen = true;
                for version in fields(field.message()?)? {
                    if version.number == 3 {
                        settings.version = version.integer()?;
                    }
                }
            }
            5 => {
                if voice_seen {
                    return Err(Error::UnsupportedVoiceSettings);
                }
                voice_seen = true;
                let value = field.message()?;
                if value.len() > MAX_VOICE_WIRE {
                    return Err(Error::UnsupportedVoiceSettings);
                }
                for entry in fields(value)? {
                    if entry.number == 6 {
                        // A well-formed value outside the range is ignored rather than
                        // failing the read, so an account Discord set elsewhere still opens.
                        let seconds = u32::try_from(wrapper_integer(entry.message()?)?)
                            .ok()
                            .filter(|seconds| IDLE_TIMEOUT_SECS.contains(seconds));
                        settings.idle_timeout = seconds;
                    } else {
                        other.extend_from_slice(entry.raw);
                    }
                }
            }
            _ => {}
        }
    }
    if !version_seen {
        return Err(Error::UnsupportedVoiceSettings);
    }
    if !settings.valid() {
        return Err(Error::UnsupportedVoiceSettings);
    }
    Ok(Decoded { settings, other })
}

/// Replaces only the timeout field. Existing subtree fields survive, so a timeout change
/// cannot disturb the other voice switches.
fn encode_patch(current: &Decoded, seconds: u32) -> Result<String, Error> {
    if !IDLE_TIMEOUT_SECS.contains(&seconds) {
        return Err(Error::InvalidVoiceSettings);
    }
    let mut subtree = current.other.clone();
    integer_wrapper(6, u64::from(seconds), &mut subtree);
    if subtree.len() > MAX_VOICE_WIRE {
        return Err(Error::InvalidVoiceSettings);
    }
    let mut patch = Vec::new();
    message(5, &subtree, &mut patch);
    Ok(STANDARD.encode(patch))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    /// A blob with a status field, a folder field and a voice subtree carrying another
    /// switch, so a save can be checked for collateral damage.
    fn blob(version: u64, timeout: Option<u32>) -> String {
        let mut wire = vec![10, 2, 24, version as u8];
        message(11, &[10, 3, b'o', b'f', b'f'], &mut wire);
        message(14, &[16, 1], &mut wire);
        let mut subtree = Vec::new();
        integer_wrapper(2, 1, &mut subtree);
        if let Some(seconds) = timeout {
            integer_wrapper(6, u64::from(seconds), &mut subtree);
        }
        message(5, &subtree, &mut wire);
        STANDARD.encode(&wire)
    }

    #[tokio::test]
    async fn a_read_reports_the_timeout_and_its_version() {
        let (client, fake) = client(vec![
            response(200, json!({"settings": blob(7, Some(300))}), &[]),
            response(200, json!({"settings": blob(7, None)}), &[]),
        ]);
        let settings = client.voice_settings().await.unwrap();
        assert_eq!(settings.idle_timeout, Some(300));
        assert_eq!(settings.version, 7);
        // An account that never set one reports nil rather than a default.
        assert_eq!(client.voice_settings().await.unwrap().idle_timeout, None);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/settings-proto/1"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn a_save_reads_first_then_patches_only_the_timeout() {
        let (client, fake) = client(vec![
            response(200, json!({"settings": blob(7, Some(300))}), &[]),
            response(200, json!({"settings": blob(8, Some(900))}), &[]),
        ]);
        let saved = client.set_voice_idle_timeout(Some(300), 900).await.unwrap();
        assert_eq!(saved.idle_timeout, Some(900));
        assert_eq!(saved.version, 8);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(requests[1].1.method, "PATCH");
        let sent: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(sent["required_data_version"], json!(7));
        // The patch names only the voice subtree, and inside it only the timeout.
        let patch = STANDARD.decode(sent["settings"].as_str().unwrap()).unwrap();
        let top = fields(&patch).unwrap();
        assert_eq!(top.len(), 1);
        assert_eq!(top[0].number, 5);
        let subtree = fields(top[0].message().unwrap()).unwrap();
        assert_eq!(
            subtree.iter().map(|f| f.number).collect::<Vec<_>>(),
            [2, 6],
            "the other voice switch survives"
        );
        assert_eq!(wrapper_integer(subtree[1].message().unwrap()).unwrap(), 900);
    }

    #[tokio::test]
    async fn a_save_that_discord_ignores_is_reported() {
        let (client, _fake) = client(vec![
            response(200, json!({"settings": blob(7, Some(300))}), &[]),
            // The response still carries the old value, so the write did not land.
            response(200, json!({"settings": blob(8, Some(300))}), &[]),
        ]);
        assert!(matches!(
            client.set_voice_idle_timeout(Some(300), 900).await,
            Err(Error::VoiceSettingsChanged)
        ));
    }

    #[tokio::test]
    async fn a_stale_base_is_refused_rather_than_overwriting() {
        // The caller read nil, but the account now holds 300: another device set it.
        let (client, fake) = client(vec![response(
            200,
            json!({"settings": blob(7, Some(300))}),
            &[],
        )]);
        assert!(matches!(
            client.set_voice_idle_timeout(None, 900).await,
            Err(Error::VoiceSettingsChanged)
        ));
        assert_eq!(
            fake.requests.lock().unwrap().len(),
            1,
            "only the re-read ran; nothing was written"
        );
    }

    #[tokio::test]
    async fn an_unchanged_value_is_not_patched_again() {
        let (client, fake) = client(vec![response(
            200,
            json!({"settings": blob(7, Some(300))}),
            &[],
        )]);
        let settings = client.set_voice_idle_timeout(Some(300), 300).await.unwrap();
        assert_eq!(settings.idle_timeout, Some(300));
        assert_eq!(fake.requests.lock().unwrap().len(), 1, "only the read ran");
    }

    #[tokio::test]
    async fn a_timeout_outside_the_range_is_refused_before_the_transport() {
        let (client, fake) = client(vec![]);
        for seconds in [0, 59, 3601, u32::MAX] {
            assert!(matches!(
                client.set_voice_idle_timeout(None, seconds).await,
                Err(Error::InvalidVoiceSettings)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_out_of_range_value_on_the_wire_reads_as_unset() {
        // Discord may hold a value this client does not offer; the read ignores it rather
        // than failing, so the rest of the settings still open.
        let (client, _fake) = client(vec![response(
            200,
            json!({"settings": blob(7, Some(30))}),
            &[],
        )]);
        assert_eq!(client.voice_settings().await.unwrap().idle_timeout, None);
    }

    #[tokio::test]
    async fn a_blob_without_a_version_or_with_an_out_of_date_flag_is_refused() {
        let (client, _fake) = client(vec![
            // No field 1 at all, so there is no data version to guard a write with.
            response(200, json!({"settings": STANDARD.encode([16u8, 1])}), &[]),
            response(
                200,
                json!({"settings": blob(7, Some(300)), "out_of_date": true}),
                &[],
            ),
            response(200, json!({"settings": "not base64!"}), &[]),
            response(200, json!({}), &[]),
        ]);
        for _ in 0..4 {
            assert!(matches!(
                client.voice_settings().await,
                Err(Error::UnsupportedVoiceSettings)
            ));
        }
    }

    #[test]
    fn a_version_above_the_wire_field_is_invalid() {
        let settings = VoiceSettings {
            idle_timeout: Some(300),
            version: u32::MAX.into(),
        };
        assert!(settings.valid());
        assert!(
            !VoiceSettings {
                idle_timeout: Some(300),
                version: u32::MAX as u64 + 1,
            }
            .valid()
        );
        assert!(
            !VoiceSettings {
                idle_timeout: Some(30),
                version: 1,
            }
            .valid()
        );
    }
}
