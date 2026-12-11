//! The client identity PaneCord presents to Discord.
//!
//! Discord takes a description of the client in two places: the Gateway's
//! `identify.d.properties` object and the base64 `X-Super-Properties` header on REST. Both
//! are built here from the desktop-client profile below, so the login calls, every REST
//! request and the Gateway identify describe one and the same client.
//!
//! The profile follows Serein's recorded desktop session (0.0.423 on macOS, recorded
//! 2026-11-19; <https://github.com/ViceVerse-cz/Serein>, `client_core::fingerprint`):
//! `browser: "Discord Client"`, the Electron and Chromium versions that session carried,
//! and the web `client_build_number` Discord itself serves on <https://discord.com/app>.
//! Host facts (OS version, architecture, locale, timezone) are read from this machine; a
//! value that cannot be read is left empty or out rather than guessed. The build number is
//! the one field that moves daily, so the fallback in this file is only a floor:
//! [`adopt_build_number`] takes the current one from the `/app` page at launch, as the
//! official client does.
//!
//! Unofficial and live-unverified. Serein's own notes record that how the service weighs
//! any of these fields is undocumented, and that an earlier identity without them coincided
//! with account restrictions without proving cause. This crate only describes the client;
//! which transport actually carries a request is decided elsewhere (the Swift client
//! factory normally hands Discord traffic to the Chromium transport, with URLSession as
//! fallback carriage — see `pc-transport`), and no comment here identifies the path a
//! given launch took. The per-session diagnostics record the transport kind instead.

use std::sync::LazyLock;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, RwLock};

/// The presented profile's version. Tokens are issued under the identity in force at
/// sign-in; when this changes, a stored token was issued to the previous profile, and
/// the app asks for a fresh sign-in rather than presenting it as the new client (see
/// `AppSession`). Version 1 was the self-described `PaneCord` identity; 2 is the
/// desktop profile below.
pub const PROFILE_VERSION: u32 = 2;

/// The application name the desktop profile reports as `browser`.
pub const BROWSER: &str = "Discord Client";

/// The Electron version of the recorded desktop session (2026-11-19).
const ELECTRON_VERSION: &str = "44.10.2";
/// The Chromium version paired with [`ELECTRON_VERSION`] in that session.
const CHROMIUM_VERSION: &str = "152.0.7977.169";
/// The macOS native build number in that recording. Only macOS sends one.
const MACOS_NATIVE_BUILD_NUMBER: u64 = 98_981;
/// The web build this launch reports until the `/app` page names a newer one. Read from
/// <https://discord.com/app> on 2026-12-10; it rises by roughly a thousand a day.
const FALLBACK_BUILD_NUMBER: u64 = 690_964;

static BUILD_NUMBER: AtomicU64 = AtomicU64::new(FALLBACK_BUILD_NUMBER);

/// The web build reported as `client_build_number`.
pub fn client_build_number() -> u64 {
    BUILD_NUMBER.load(Ordering::Relaxed)
}

/// Adopts the `BUILD_NUMBER` in the text of Discord's `/app` page, the document the desktop
/// client loads at every start and takes its web build from. Builds only count up: an
/// older, missing or implausible number is refused and the previous one stays.
pub fn adopt_build_number(page: &str) -> bool {
    let number = page
        .split_once("\"BUILD_NUMBER\":\"")
        .and_then(|(_, rest)| rest.split_once('"'))
        .map(|(digits, _)| digits)
        .filter(|digits| digits.len() <= 8 && digits.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|digits| digits.parse::<u64>().ok())
        .filter(|number| *number >= FALLBACK_BUILD_NUMBER);
    if let Some(number) = number {
        BUILD_NUMBER.fetch_max(number, Ordering::Relaxed);
    }
    number.is_some()
}

/// The recorded session's desktop host version, per platform, from Discord's platform
/// manifests. A macOS version is not a Windows or Linux one, so the mapping stays
/// explicit. This is the floor [`desktop_version`] reports until the update manifest
/// names a newer one.
fn recorded_desktop_version() -> &'static str {
    match std::env::consts::OS {
        "windows" => "1.0.9269",
        "macos" => "0.0.423",
        _ => "1.0.170",
    }
}

static ADOPTED_DESKTOP_VERSION: LazyLock<RwLock<String>> =
    LazyLock::new(|| RwLock::new(recorded_desktop_version().to_owned()));

/// The desktop host version reported as `client_version`: the recorded session's,
/// adopted upward from Discord's update manifest when it names a newer one.
pub fn desktop_version() -> String {
    ADOPTED_DESKTOP_VERSION
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

/// The update-manifest platform token for this host.
pub fn update_platform() -> &'static str {
    match std::env::consts::OS {
        "macos" => "osx",
        "windows" => "win",
        _ => "linux",
    }
}

fn version_family() -> &'static str {
    match std::env::consts::OS {
        "macos" => "0.0.",
        _ => "1.0.",
    }
}

fn version_key(version: &str) -> Vec<u64> {
    version
        .split('.')
        .map(|part| part.parse::<u64>().unwrap_or(0))
        .collect()
}

/// The `name` in an update-manifest answer (`{"name":"0.0.421",…}`) for this host's
/// family, when it is a plausible version string. Pure, so the adoption rule is testable
/// without moving the stored version.
fn parse_desktop_version(manifest: &str) -> Option<String> {
    let body: serde_json::Value = serde_json::from_str(manifest).ok()?;
    let name = body.get("name")?.as_str()?;
    version_string(name).filter(|version| version.starts_with(version_family()))
}

/// Adopts the desktop version named by Discord's update manifest, as the desktop client
/// does at launch. Versions only count up: a missing, implausible, wrong-family or older
/// version is refused and the recorded one stays — the recorded set (Electron, Chromium,
/// native build) is coherent at that version, so this never downgrades below it.
pub fn adopt_desktop_version(manifest: &str) -> bool {
    let Some(candidate) = parse_desktop_version(manifest) else {
        return false;
    };
    let mut slot = ADOPTED_DESKTOP_VERSION
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if version_key(&candidate) < version_key(&slot) {
        return false;
    }
    *slot = candidate;
    true
}

/// Discord's spelling of the host operating system.
pub fn os_name() -> &'static str {
    match std::env::consts::OS {
        "macos" => "Mac OS X",
        "windows" => "Windows",
        _ => "Linux",
    }
}

/// Discord's spelling of the host architecture.
pub fn os_arch() -> &'static str {
    match std::env::consts::ARCH {
        "x86_64" => "x64",
        "aarch64" => "arm64",
        "x86" => "ia32",
        other => other,
    }
}

/// The platform token inside the user agent, as a Chromium build writes it.
fn platform_token() -> &'static str {
    match std::env::consts::OS {
        "macos" => "Macintosh; Intel Mac OS X 10_15_7",
        "windows" => "Windows NT 10.0; Win64; x64",
        _ => "X11; Linux x86_64",
    }
}

/// The user agent the desktop profile carries on REST, the Gateway upgrade and the
/// remote-auth socket.
pub fn user_agent() -> String {
    format!(
        "Mozilla/5.0 ({}) AppleWebKit/537.36 (KHTML, like Gecko) discord/{} Chrome/{CHROMIUM_VERSION} Electron/{ELECTRON_VERSION} Safari/537.36",
        platform_token(),
        desktop_version()
    )
}

/// The Electron version reported as `browser_version`.
pub fn browser_version() -> &'static str {
    ELECTRON_VERSION
}

/// Chromium client hints paired with the desktop user agent: Electron's brands, which
/// carry no "Google Chrome" entry.
pub fn client_hints() -> [(&'static str, String); 3] {
    let platform = match std::env::consts::OS {
        "macos" => "macOS",
        "windows" => "Windows",
        _ => "Linux",
    };
    [
        (
            "sec-ch-ua",
            "\"Not?A_Brand\";v=\"24\", \"Chromium\";v=\"152\"".to_owned(),
        ),
        ("sec-ch-ua-mobile", "?0".to_owned()),
        ("sec-ch-ua-platform", format!("\"{platform}\"")),
    ]
}

/// A locale in Discord's `xx-YY` spelling, read from the environment.
///
/// `LC_ALL` wins over `LC_MESSAGES`, which wins over `LANG`, as in the C library. A value
/// with no region, or one that is not a locale at all (`C`, `POSIX`), is skipped rather than
/// passed through, because Discord's field is a locale and not a language. With nothing
/// usable the answer is `en-US`, which is what the field means when unset.
pub fn system_locale() -> String {
    ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|name| std::env::var(name).ok())
        .find_map(|value| normalize_locale(&value))
        .unwrap_or_else(|| "en-US".to_owned())
}

/// `pl_PL.UTF-8`, `pl-PL` and `pl_PL@euro` all become `pl-PL`; anything without a two-letter
/// language and a two-letter region becomes `None`.
pub fn normalize_locale(value: &str) -> Option<String> {
    let value = value.split('.').next()?.split('@').next()?;
    let mut parts = value.split(['_', '-']);
    let language = parts.next()?;
    let region = parts.next()?;
    let two_letters = |part: &str| part.len() == 2 && part.bytes().all(|b| b.is_ascii_alphabetic());
    if !two_letters(language) || !two_letters(region) || parts.next().is_some() {
        return None;
    }
    Some(format!(
        "{}-{}",
        language.to_ascii_lowercase(),
        region.to_ascii_uppercase()
    ))
}

/// `Accept-Language` for REST and the WebSocket upgrade: the system locale. The official
/// client lists every OS language with falling weights; this client reads only the one
/// locale the environment names, so it sends that one bare.
pub fn accept_language() -> String {
    system_locale()
}

/// Documented Discord locales (<https://docs.discord.com/developers/reference#locales>).
/// A language-only match takes the first entry of that language.
const DISCORD_LOCALES: [&str; 32] = [
    "en-US", "en-GB", "id", "da", "de", "es-ES", "es-419", "fr", "hr", "it", "lt", "hu", "nl",
    "no", "pl", "pt-BR", "ro", "fi", "sv-SE", "vi", "tr", "cs", "el", "bg", "ru", "uk", "hi", "th",
    "zh-CN", "ja", "zh-TW", "ko",
];

/// `X-Discord-Locale`: the documented Discord locale nearest to the system locale. The
/// desktop profile's `system_locale` stays `xx-YY`; this header carries Discord's own
/// spelling, which is language-only for most languages (`pl-PL` becomes `pl`).
pub fn discord_locale() -> &'static str {
    nearest_discord_locale(&system_locale())
}

fn nearest_discord_locale(tag: &str) -> &'static str {
    let language = tag.split('-').next().unwrap_or_default();
    let traditional = ["Hant", "TW", "HK", "MO"].iter().any(|part| {
        tag.split('-')
            .skip(1)
            .any(|have| have.eq_ignore_ascii_case(part))
    });
    let regional = tag.contains('-');
    let language = match language.to_ascii_lowercase().as_str() {
        "zh" if traditional => return "zh-TW",
        "es" if regional && !tag.eq_ignore_ascii_case("es-ES") => return "es-419",
        "nb" | "nn" => "no".to_owned(),
        other => other.to_owned(),
    };
    DISCORD_LOCALES
        .iter()
        .find(|known| known.eq_ignore_ascii_case(tag))
        .or_else(|| {
            DISCORD_LOCALES
                .iter()
                .find(|known| known.split('-').next() == Some(language.as_str()))
        })
        .copied()
        .unwrap_or("en-US")
}

/// An IANA zone name such as `Europe/Warsaw`: plain subtags only, nothing that could break
/// a header or the hand-built JSON around it.
fn valid_timezone(name: &str) -> bool {
    (1..=64).contains(&name.len())
        && name.split('/').all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'+'))
        })
}

/// `X-Discord-Timezone`: the OS IANA zone. On Unix it is the `/etc/localtime` link (or a
/// clean `TZ`); anywhere else, or unreadable, it is `UTC`.
pub fn timezone() -> &'static str {
    static ZONE: LazyLock<String> = LazyLock::new(read_timezone);
    ZONE.as_str()
}

fn read_timezone() -> String {
    #[cfg(unix)]
    {
        if let Ok(target) = std::fs::read_link("/etc/localtime") {
            let path = target.to_string_lossy();
            for prefix in [
                "/usr/share/zoneinfo/",
                "/var/db/timezone/zoneinfo/",
                "zoneinfo/",
            ] {
                if let Some((_, zone)) = path.rsplit_once(prefix)
                    && valid_timezone(zone)
                {
                    return zone.to_owned();
                }
            }
        }
    }
    if let Ok(tz) = std::env::var("TZ") {
        let zone = tz.strip_prefix(':').unwrap_or(&tz);
        if valid_timezone(zone) {
            return zone.to_owned();
        }
    }
    "UTC".to_owned()
}

/// Whether the window has focus, as last reported by the interface. Reported as
/// `client_app_state`; the desktop client updates it per request.
static FOCUSED: AtomicBool = AtomicBool::new(false);

/// Records whether the main window is focused and in front of the user.
pub fn set_focused(focused: bool) {
    FOCUSED.store(focused, Ordering::Relaxed);
}

fn app_state() -> &'static str {
    if FOCUSED.load(Ordering::Relaxed) {
        "focused"
    } else {
        "unfocused"
    }
}

/// Whether a voice connection is live, as last reported by the voice layer. Reported
/// beside the focus in heartbeat QoS reasons.
static RTC_CONNECTED: AtomicBool = AtomicBool::new(false);

/// Records whether a call is connected.
pub fn set_rtc_connected(connected: bool) {
    RTC_CONNECTED.store(connected, Ordering::Relaxed);
}

/// `(focused, rtc_connected)` as last reported.
pub fn activity() -> (bool, bool) {
    (
        FOCUSED.load(Ordering::Relaxed),
        RTC_CONNECTED.load(Ordering::Relaxed),
    )
}

fn unix_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| {
            elapsed.as_millis().min(u64::MAX as u128) as u64
        })
}

/// How long a heartbeat session outlives the last moment the app was in use.
const HEARTBEAT_SESSION_IDLE: std::time::Duration = std::time::Duration::from_secs(30 * 60);

#[derive(Default)]
struct HeartbeatSessions {
    /// `(id, started_ms, last used)`.
    session: Option<(String, u64, std::time::Instant)>,
}

impl HeartbeatSessions {
    /// The session at `now`, starting one while the app is in use and expiring one
    /// after thirty idle minutes.
    fn current(
        &mut self,
        now: std::time::Instant,
        started_ms: u64,
        in_use: bool,
    ) -> Option<(String, u64)> {
        let expired = matches!(
            &self.session,
            Some((_, _, used)) if now.duration_since(*used) >= HEARTBEAT_SESSION_IDLE
        );
        if expired {
            self.session = None;
        }
        if in_use {
            match &mut self.session {
                Some((_, _, used)) => *used = now,
                None => {
                    self.session = Some((uuid([0xff; 16]), started_ms, now));
                }
            }
        }
        self.session
            .as_ref()
            .map(|(id, started, _)| (id.clone(), *started))
    }
}

static HEARTBEAT_SESSION: LazyLock<Mutex<HeartbeatSessions>> =
    LazyLock::new(|| Mutex::new(HeartbeatSessions::default()));

/// The official client's "time spent" session: its ID and start in Unix milliseconds,
/// reported as `client_heartbeat_session_id` on REST (while one exists) and announced
/// to the Gateway in opcode 41. One starts while the window is focused or a call is
/// connected and ends after thirty idle minutes. It lives in memory only.
pub fn heartbeat_session() -> Option<(String, u64)> {
    let (focused, rtc_connected) = activity();
    HEARTBEAT_SESSION
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .current(
            std::time::Instant::now(),
            unix_ms(),
            focused || rtc_connected,
        )
}

/// Discord's installation ID for this device, once known. Sent as `X-Installation-ID`
/// on REST and as `installation_id` in the Gateway identify. It is issued by Discord
/// (from the unauthenticated `/apex/experiments` answer) and never made up here;
/// without one, both are left out.
static INSTALLATION: LazyLock<RwLock<Option<String>>> = LazyLock::new(|| RwLock::new(None));

/// The installation ID Discord issued this device, once known.
pub fn installation_id() -> Option<String> {
    INSTALLATION
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

/// Keeps `id` as this device's installation ID when it is a plausible header value.
pub fn set_installation_id(id: &str) -> bool {
    let valid = (1..=256).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_graphic());
    if valid && let Ok(mut slot) = INSTALLATION.write() {
        *slot = Some(id.to_owned());
    }
    valid
}

/// Headers the browser transport puts on a WebSocket upgrade to Discord: the desktop user
/// agent from discord.com's origin, no cache. The header order and casing a browser writes
/// cannot be reproduced through the transports here; the names and values are the same.
pub fn websocket_headers() -> Vec<(&'static str, String)> {
    vec![
        ("User-Agent", user_agent()),
        ("Origin", "https://discord.com".to_owned()),
        ("Accept-Language", accept_language()),
        ("Cache-Control", "no-cache".to_owned()),
        ("Pragma", "no-cache".to_owned()),
    ]
}

/// A version-4 UUID made once per launch, as Discord's own clients make one per start.
///
/// The value is stable for the life of the process, so a reconnect resumes under the same
/// launch rather than looking like a new start.
pub fn launch_id() -> &'static str {
    static ID: LazyLock<String> = LazyLock::new(|| uuid([0xff; 16]));
    &ID
}

/// The launch's second UUID. The official client sets some of its bits when it detects a
/// client mod; these are the ones it leaves clear otherwise, reported as
/// `launch_signature`.
fn launch_signature() -> &'static str {
    const UNMODIFIED: [u8; 16] = [
        0xff, 0x7f, 0xef, 0xef, 0xf7, 0xef, 0xf7, 0xff, 0xdf, 0x7e, 0xff, 0xbf, 0xfe, 0xff, 0xf7,
        0xff,
    ];
    static SIGNATURE: LazyLock<String> = LazyLock::new(|| uuid(UNMODIFIED));
    &SIGNATURE
}

/// A random version-4 UUID keeping only the bits set in `mask`.
fn uuid(mask: [u8; 16]) -> String {
    let mut bytes: [u8; 16] = rand::random();
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex: String = bytes
        .iter()
        .zip(mask)
        .map(|(byte, mask)| format!("{:02x}", byte & mask))
        .collect();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..]
    )
}

struct OsInfo {
    /// Electron's system version: the product version on macOS, the kernel release on
    /// Linux, empty where it cannot be read.
    version: String,
    /// The first part of the Darwin release on macOS; `None` elsewhere.
    sdk: Option<String>,
}

static OS_INFO: LazyLock<OsInfo> = LazyLock::new(read_os_info);

/// A version string made only of the characters version numbers use.
fn version_string(value: &str) -> Option<String> {
    let value = value.trim();
    ((1..=64).contains(&value.len())
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'+' | b'_')))
    .then(|| value.to_owned())
}

#[cfg(target_os = "macos")]
fn read_os_info() -> OsInfo {
    // The plist names its value right after the key; no parser needed for one string.
    let product = std::fs::read_to_string("/System/Library/CoreServices/SystemVersion.plist")
        .ok()
        .and_then(|plist| {
            let after = plist.split("<key>ProductVersion</key>").nth(1)?;
            let start = after.find("<string>")? + "<string>".len();
            let end = after[start..].find("</string>")?;
            version_string(&after[start..start + end])
        });
    let darwin = std::process::Command::new("/usr/sbin/sysctl")
        .args(["-n", "kern.osrelease"])
        .stdin(std::process::Stdio::null())
        .output()
        .ok()
        .filter(|output| output.status.success() && output.stdout.len() <= 512)
        .and_then(|output| version_string(&String::from_utf8_lossy(&output.stdout)));
    OsInfo {
        version: product.unwrap_or_default(),
        sdk: darwin.and_then(|release| release.split('.').next().map(str::to_owned)),
    }
}

#[cfg(not(target_os = "macos"))]
fn read_os_info() -> OsInfo {
    #[cfg(target_os = "linux")]
    let version = std::fs::read_to_string("/proc/sys/kernel/osrelease")
        .ok()
        .and_then(|release| version_string(&release));
    #[cfg(not(target_os = "linux"))]
    let version: Option<String> = None;
    OsInfo {
        version: version.unwrap_or_default(),
        sdk: None,
    }
}

/// Where in the interface a message create started.
///
/// Discord's client sends this as `X-Context-Properties`, standard base64 of
/// `{"location":"…"}`. Unofficial: the header is not in the documented API, and how the
/// service uses it is unknown. PaneCord sends it because a message created from the composer
/// and one created by forwarding are different actions, and the header is the only place the
/// request says which.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MessageContext {
    /// Typed into a channel's composer.
    ChatInput,
    /// Forwarded from another message.
    Forwarding,
}

impl MessageContext {
    /// The `location` value Discord's client uses.
    pub fn location(self) -> &'static str {
        match self {
            Self::ChatInput => "chat_input",
            Self::Forwarding => "forwarding",
        }
    }

    /// The `X-Context-Properties` header value.
    pub fn header(self) -> String {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD
            .encode(format!("{{\"location\":\"{}\"}}", self.location()))
    }
}

/// What this launch tells Discord about itself. The profile's constants (versions, build
/// numbers) are module-level; this carries only what is read from the machine or made per
/// launch.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Identity {
    /// Discord's spelling of the host operating system.
    pub os: &'static str,
    /// Discord's spelling of the host architecture.
    pub os_arch: &'static str,
    /// The system locale in `xx-YY` spelling.
    pub system_locale: String,
    /// A version-4 UUID for this launch.
    pub launch_id: String,
}

impl Default for Identity {
    fn default() -> Self {
        Self::new()
    }
}

impl Identity {
    /// Reads the machine's identity. Every field is available on every platform.
    pub fn new() -> Self {
        Self {
            os: os_name(),
            os_arch: os_arch(),
            system_locale: system_locale(),
            launch_id: launch_id().to_owned(),
        }
    }

    /// The desktop profile's fields, before the per-transport additions. The web client's
    /// `device` and referrer fields are not part of it.
    fn base_properties(&self) -> serde_json::Map<String, serde_json::Value> {
        let mut map = serde_json::Map::new();
        let mut put = |key: &str, value: serde_json::Value| {
            map.insert(key.to_owned(), value);
        };
        put("os", serde_json::json!(self.os));
        put("browser", serde_json::json!(BROWSER));
        put("release_channel", serde_json::json!("stable"));
        put("client_version", serde_json::json!(desktop_version()));
        put("os_version", serde_json::json!(OS_INFO.version));
        put("os_version_is_release", serde_json::json!(true));
        if let Some(sdk) = &OS_INFO.sdk {
            put("os_sdk_version", serde_json::json!(sdk));
        }
        put("os_arch", serde_json::json!(self.os_arch));
        put("app_arch", serde_json::json!(self.os_arch));
        put("system_locale", serde_json::json!(self.system_locale));
        put("has_client_mods", serde_json::json!(false));
        put("client_launch_id", serde_json::json!(self.launch_id));
        put("browser_user_agent", serde_json::json!(user_agent()));
        put("browser_version", serde_json::json!(browser_version()));
        put(
            "client_build_number",
            serde_json::json!(client_build_number()),
        );
        if cfg!(target_os = "macos") {
            put(
                "native_build_number",
                serde_json::json!(MACOS_NATIVE_BUILD_NUMBER),
            );
        }
        put("client_event_source", serde_json::Value::Null);
        put("launch_signature", serde_json::json!(launch_signature()));
        map
    }

    /// The REST `X-Super-Properties` payload. The heartbeat session is named only while
    /// one exists, as the recorded client omits it outside such a session.
    pub fn properties(&self) -> serde_json::Value {
        let mut map = self.base_properties();
        if let Some((session, _)) = heartbeat_session() {
            map.insert(
                "client_heartbeat_session_id".to_owned(),
                serde_json::json!(session),
            );
        }
        map.insert(
            "client_app_state".to_owned(),
            serde_json::json!(app_state()),
        );
        serde_json::Value::Object(map)
    }

    /// The Gateway `identify.d.properties` object, as the desktop client sends it when it
    /// connects after its first screen rather than from its early fast-connect script. Both
    /// recorded identifies named no heartbeat session, though one existed.
    pub fn identify_properties(&self) -> serde_json::Value {
        let mut map = self.base_properties();
        map.insert(
            "client_heartbeat_session_id".to_owned(),
            serde_json::Value::Null,
        );
        map.insert(
            "client_app_state".to_owned(),
            serde_json::json!(app_state()),
        );
        map.insert("is_fast_connect".to_owned(), serde_json::json!(false));
        map.insert(
            "gateway_connect_reasons".to_owned(),
            serde_json::json!("AppSkeleton"),
        );
        if let Some(installation) = installation_id() {
            map.insert(
                "installation_id".to_owned(),
                serde_json::json!(installation),
            );
        }
        serde_json::Value::Object(map)
    }

    /// The `X-Super-Properties` header: standard base64 of [`Self::properties`].
    pub fn super_properties(&self) -> String {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD.encode(self.properties().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_operating_system_uses_discords_spelling() {
        let expected = match std::env::consts::OS {
            "macos" => "Mac OS X",
            "windows" => "Windows",
            _ => "Linux",
        };
        assert_eq!(os_name(), expected);
    }

    #[test]
    fn the_architecture_uses_discords_spelling() {
        let expected = match std::env::consts::ARCH {
            "x86_64" => "x64",
            "aarch64" => "arm64",
            "x86" => "ia32",
            other => other,
        };
        assert_eq!(os_arch(), expected);
    }

    #[test]
    fn a_locale_normalizes_to_discords_spelling() {
        for (input, expected) in [
            ("pl_PL.UTF-8", Some("pl-PL")),
            ("pl-PL", Some("pl-PL")),
            ("pl_PL@euro", Some("pl-PL")),
            ("de_DE.UTF-8", Some("de-DE")),
            ("en_US", Some("en-US")),
            ("en-GB", Some("en-GB")),
            ("EN_gb", Some("en-GB")),
        ] {
            assert_eq!(normalize_locale(input).as_deref(), expected, "for {input}");
        }
    }

    #[test]
    fn a_value_that_is_not_a_locale_is_rejected() {
        for input in [
            "C",
            "POSIX",
            "",
            "pl",
            "polish_PL",
            "pl_POLAND",
            "pl_PL_extra",
        ] {
            assert_eq!(normalize_locale(input), None, "for {input}");
        }
    }

    #[test]
    fn the_system_locale_is_always_a_locale() {
        let locale = system_locale();
        assert_eq!(locale.len(), 5, "{locale}");
        assert_eq!(locale.as_bytes()[2], b'-', "{locale}");
        assert!(locale[..2].bytes().all(|b| b.is_ascii_lowercase()));
        assert!(locale[3..].bytes().all(|b| b.is_ascii_uppercase()));
    }

    #[test]
    fn a_locale_maps_to_a_documented_discord_locale() {
        for (tag, expected) in [
            ("pl-PL", "pl"),
            ("cs-CZ", "cs"),
            ("en-GB", "en-GB"),
            ("en-AU", "en-US"),
            ("pt-PT", "pt-BR"),
            ("es-MX", "es-419"),
            ("zh-Hant-HK", "zh-TW"),
            ("zh-SG", "zh-CN"),
            ("nb-NO", "no"),
        ] {
            assert_eq!(nearest_discord_locale(tag), expected, "{tag}");
        }
    }

    #[test]
    fn the_timezone_is_a_plain_zone_name() {
        let zone = timezone();
        assert!(valid_timezone(zone), "{zone}");
        assert!(!valid_timezone("Europe/War\"saw"));
        assert!(!valid_timezone("/etc/localtime"));
        assert!(!valid_timezone(""));
    }

    #[test]
    fn the_launch_id_is_a_version_4_uuid() {
        let id = launch_id();
        assert_eq!(id.len(), 36, "{id}");
        let groups: Vec<&str> = id.split('-').collect();
        assert_eq!(
            groups.iter().map(|group| group.len()).collect::<Vec<_>>(),
            vec![8, 4, 4, 4, 12]
        );
        assert!(id.chars().all(|c| c == '-' || c.is_ascii_hexdigit()));
        assert_eq!(&id[14..15], "4", "not a version 4 uuid: {id}");
        assert!(matches!(&id[19..20], "8" | "9" | "a" | "b"));
    }

    #[test]
    fn the_launch_id_is_stable_within_one_launch() {
        assert_eq!(launch_id(), launch_id());
        assert_eq!(launch_signature(), launch_signature());
        assert_eq!(launch_signature().len(), 36);
    }

    #[test]
    fn focus_is_reported_as_app_state() {
        set_focused(true);
        assert_eq!(app_state(), "focused");
        set_focused(false);
        assert_eq!(app_state(), "unfocused");
    }

    #[test]
    fn the_properties_carry_every_desktop_field() {
        let identity = Identity::new();
        let properties = identity.properties();
        for key in [
            "os",
            "browser",
            "release_channel",
            "client_version",
            "os_version",
            "os_version_is_release",
            "os_arch",
            "app_arch",
            "system_locale",
            "has_client_mods",
            "client_launch_id",
            "browser_user_agent",
            "browser_version",
            "client_build_number",
            "client_event_source",
            "launch_signature",
            "client_app_state",
        ] {
            assert!(properties.get(key).is_some(), "missing {key}");
        }
        assert_eq!(properties["browser"], BROWSER);
        assert_eq!(properties["browser"], "Discord Client");
        assert_eq!(properties["client_version"], desktop_version());
        assert!(
            properties["client_build_number"]
                .as_u64()
                .is_some_and(|n| { n >= FALLBACK_BUILD_NUMBER }),
            "{properties}"
        );
        assert_eq!(properties["client_launch_id"], identity.launch_id);
        assert_eq!(properties["has_client_mods"], false);
        assert!(
            properties.get("device").is_none(),
            "desktop profile has no device"
        );
        if let Some(session) = properties.get("client_heartbeat_session_id") {
            assert!(
                session.is_string(),
                "heartbeat session names its id: {session}"
            );
        }
    }

    #[test]
    fn a_heartbeat_session_starts_in_use_and_expires_idle() {
        let mut sessions = HeartbeatSessions::default();
        let at = std::time::Instant::now();
        assert_eq!(sessions.current(at, 1000, false), None);
        let (id, started) = sessions.current(at, 1000, true).expect("starts in use");
        assert_eq!(started, 1000);
        assert_eq!(id.len(), 36);
        // Still the same session while idle inside the window, and refreshed by use.
        let later = at + std::time::Duration::from_secs(60);
        assert_eq!(
            sessions.current(later, 2000, false),
            Some((id.clone(), 1000))
        );
        assert_eq!(
            sessions.current(later, 2000, true),
            Some((id.clone(), 1000))
        );
        // Thirty idle minutes after the last use, it is gone; new use starts a new one.
        let expired = later + HEARTBEAT_SESSION_IDLE;
        assert_eq!(sessions.current(expired, 3000, false), None);
        let (new_id, new_started) = sessions.current(expired, 3000, true).expect("restarts");
        assert_eq!(new_started, 3000);
        assert_ne!(new_id, id);
    }

    #[test]
    fn an_installation_id_is_kept_only_when_plausible() {
        assert!(set_installation_id("fixture-installation"));
        assert_eq!(installation_id().as_deref(), Some("fixture-installation"));
        assert!(!set_installation_id("has spaces"));
        assert!(!set_installation_id(""));
        assert_eq!(installation_id().as_deref(), Some("fixture-installation"));
    }

    #[test]
    fn the_identify_properties_add_the_connect_fields() {
        let identity = Identity::new();
        let properties = identity.identify_properties();
        assert!(properties["client_heartbeat_session_id"].is_null());
        assert_eq!(properties["is_fast_connect"], false);
        assert_eq!(properties["gateway_connect_reasons"], "AppSkeleton");
        assert_eq!(properties["browser"], "Discord Client");
    }

    #[test]
    fn the_super_properties_are_base64_of_the_properties() {
        use base64::Engine;
        let identity = Identity::new();
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(identity.super_properties())
            .expect("not base64");
        let parsed: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
        assert_eq!(parsed, identity.properties());
    }

    #[test]
    fn the_identity_describes_the_desktop_profile() {
        let agent = user_agent();
        assert!(agent.starts_with("Mozilla/5.0 ("), "{agent}");
        assert!(
            agent.contains(&format!("discord/{}", desktop_version())),
            "{agent}"
        );
        assert!(
            agent.contains(&format!("Chrome/{CHROMIUM_VERSION}")),
            "{agent}"
        );
        assert!(
            agent.contains(&format!("Electron/{ELECTRON_VERSION}")),
            "{agent}"
        );
        let hints = client_hints();
        assert_eq!(hints[0].0, "sec-ch-ua");
        assert!(
            hints[0].1.contains("\"Chromium\";v=\"152\""),
            "{}",
            hints[0].1
        );
        assert!(!hints[0].1.contains("Google Chrome"), "{}", hints[0].1);
    }

    #[test]
    fn the_websocket_headers_carry_the_desktop_identity() {
        let headers = websocket_headers();
        let get = |name: &str| {
            headers
                .iter()
                .find(|(n, _)| *n == name)
                .map(|(_, v)| v.as_str())
        };
        assert_eq!(get("User-Agent"), Some(user_agent().as_str()));
        assert_eq!(get("Origin"), Some("https://discord.com"));
        assert_eq!(get("Cache-Control"), Some("no-cache"));
    }

    #[test]
    fn build_number_is_adopted_only_from_a_plausible_page() {
        let page = |value: &str| format!(r#"<script>{{"BUILD_NUMBER":{value}}}"#);
        let before = client_build_number();
        for refused in [
            String::new(),
            page("690964"),
            page("\"\""),
            page("\"12\""),
            page("\"-690964\""),
            page("\"690964e9\""),
            page("\"999999999999999999\""),
            page("\"690964"),
        ] {
            assert!(!adopt_build_number(&refused), "{refused}");
            assert_eq!(client_build_number(), before, "{refused}");
        }
        let newer = before + 7;
        assert!(adopt_build_number(&page(&format!("\"{newer}\""))));
        assert_eq!(client_build_number(), newer);
        // An older page answered later does not move the identity back.
        assert!(adopt_build_number(&page(&format!("\"{}\"", before + 1))));
        assert_eq!(client_build_number(), newer);
    }

    #[test]
    fn a_manifest_version_is_parsed_only_for_this_family() {
        let family = version_family();
        let mine = format!(r#"{{"name":"{family}999","url":"https://example.invalid/x.zip"}}"#);
        assert_eq!(
            parse_desktop_version(&mine).as_deref(),
            Some(format!("{family}999").as_str())
        );
        for refused in [
            "",
            "{}",
            r#"{"name":""}"#,
            r#"{"name":"abc"}"#,
            r#"{"name":"0.0.999"}"#,
            r#"{"name":"1.0.999"}"#,
            r#"{"name":"9.9.9"}"#,
            "not json",
        ] {
            let expected =
                if refused.contains(family) && family != "0.0." && refused.contains("1.0.999") {
                    Some("1.0.999")
                } else if refused.contains("0.0.999") && family == "0.0." {
                    Some("0.0.999")
                } else {
                    None
                };
            assert_eq!(
                parse_desktop_version(refused).as_deref(),
                expected,
                "{refused}"
            );
        }
    }

    #[test]
    fn adopting_the_current_manifest_version_keeps_it() {
        let manifest = format!(r#"{{"name":"{}"}}"#, recorded_desktop_version());
        assert!(adopt_desktop_version(&manifest));
        assert_eq!(desktop_version(), recorded_desktop_version());
        assert!(!adopt_desktop_version(r#"{"name":"0.0.1"}"#));
        assert!(!adopt_desktop_version("garbage"));
    }

    #[test]
    fn two_identities_share_the_launch_but_not_the_locale() {
        let first = Identity::new();
        let second = Identity::new();
        assert_eq!(first.launch_id, second.launch_id);
        assert_eq!(first, second);
    }

    #[test]
    fn a_message_context_is_base64_of_its_location() {
        use base64::Engine;
        for (context, location) in [
            (MessageContext::ChatInput, "chat_input"),
            (MessageContext::Forwarding, "forwarding"),
        ] {
            assert_eq!(context.location(), location);
            let decoded = base64::engine::general_purpose::STANDARD
                .decode(context.header())
                .expect("not base64");
            let parsed: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
            assert_eq!(parsed, serde_json::json!({ "location": location }));
        }
    }

    #[test]
    fn the_two_contexts_are_distinct() {
        assert_ne!(
            MessageContext::ChatInput.header(),
            MessageContext::Forwarding.header()
        );
    }
}
