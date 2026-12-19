//! Chromium TLS/HTTP2 transport for Discord hosts, matching the advertised desktop
//! identity (see `pc_identity`) at the handshake layer as well as in headers.
//!
//! The profile follows Serein's recorded desktop session: Chromium 152 with the
//! `trust_anchors` extension removed (Chrome sends it, the recorded Electron did not),
//! paired with that session's user agent (set by the caller, as on every transport).
//! Only Discord's own hosts take the emulated handshake; everything else keeps a plain
//! wreq client with the request's own headers. Discord uploads are streamed through
//! the same client with progress reported as chunks are pulled; the caller's transport
//! remains the fallback for non-Discord uploads and for plain sends.
//!
//! WebSocket upgrades to Discord also take this transport: the wreq upgrade writes its
//! headers with browser casing and order, which the default transports cannot reproduce.
//! The upgraded stream is then driven by the same tungstenite connection as the native
//! transport, with the caller's frame limits.

use crate::native::Conn;
use crate::*;
use std::sync::Arc;
use tokio_tungstenite::tungstenite::protocol::{Role, WebSocketConfig};

fn err(e: impl std::fmt::Display) -> TransportError {
    TransportError::Network {
        message: e.to_string(),
    }
}

fn http_err(e: wreq::Error) -> TransportError {
    if e.is_timeout() {
        TransportError::Timeout
    } else {
        err(e)
    }
}

fn ws_err(e: wreq::Error) -> TransportError {
    http_err(e)
}

/// Chromium 152's handshake for the desktop profile, less `trust_anchors` (recorded as
/// absent from the desktop client's ClientHello). Headers stay off: each transport here
/// sends its own, and the profile's describe a page navigation.
fn emulation() -> wreq::Emulation {
    let platform = match std::env::consts::OS {
        "macos" => wreq_util::Platform::MacOS,
        "windows" => wreq_util::Platform::Windows,
        _ => wreq_util::Platform::Linux,
    };
    let mut emulation = wreq::IntoEmulation::into_emulation(
        wreq_util::Emulation::builder()
            .profile(wreq_util::Profile::Chrome152)
            .platform(platform)
            .headers(false)
            .build(),
    );
    if let Some(tls) = &mut emulation.tls_options {
        tls.trust_anchors = None;
    }
    emulation
}

/// Domains the official client reaches with its browser handshake.
const DISCORD_DOMAINS: [&str; 5] = [
    "discord.com",
    "discord.gg",
    "discord.media",
    "discordapp.com",
    "discordapp.net",
];

fn discord_host(host: &str) -> bool {
    DISCORD_DOMAINS.iter().any(|domain| {
        host.strip_suffix(domain)
            .is_some_and(|rest| rest.is_empty() || rest.ends_with('.'))
    })
}

fn is_discord_url(url: &str) -> bool {
    url.parse::<wreq::Uri>()
        .ok()
        .and_then(|uri| uri.host().map(discord_host))
        .unwrap_or(false)
}

/// The only host whose cookies are kept: the device cookies Discord sets there
/// (`__dcfduid` and friends). A cookie for another site is not this client's to keep.
const COOKIE_HOST: &str = "discord.com";
/// Discord and Cloudflare set a handful; anything past this is not a device profile.
const MAX_COOKIES: usize = 16;
/// Name plus value, the limit browsers apply to one cookie.
const MAX_COOKIE_BYTES: usize = 4096;
/// A saved file larger than this is ignored rather than parsed.
const MAX_COOKIE_FILE_BYTES: u64 = 128 * 1024;
/// Chromium's cap on a cookie's lifetime, in seconds.
const MAX_COOKIE_LIFETIME_SECS: u64 = 400 * 24 * 60 * 60;

#[derive(Clone, PartialEq, serde::Serialize, serde::Deserialize)]
struct SavedCookie {
    name: String,
    value: String,
    path: String,
    /// Unix seconds; a session cookie has none and is never saved.
    expires: Option<u64>,
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
struct SavedCookies {
    cookies: Vec<SavedCookie>,
}

#[derive(Default)]
struct CookieState {
    cookies: Vec<SavedCookie>,
    /// The persistent cookies as the file last held them.
    saved: Vec<SavedCookie>,
}

/// The device cookie store, kept across launches when a file is given, as a browser
/// profile keeps it. Without it every launch is a new device with no history; how the
/// service weighs that is unverified. Session cookies stay in memory; persistent ones
/// are saved to the given file. These are device identifiers Discord itself set, not
/// credentials.
struct DeviceCookies {
    state: std::sync::Mutex<CookieState>,
    file: Option<std::path::PathBuf>,
    writing: std::sync::Mutex<()>,
    #[cfg(test)]
    after_snapshot: std::sync::Mutex<Option<Box<dyn FnOnce() + Send>>>,
}

impl DeviceCookies {
    fn load(file: Option<std::path::PathBuf>) -> Arc<Self> {
        let saved = file
            .as_ref()
            .and_then(|path| std::fs::read(path).ok())
            .filter(|bytes| (bytes.len() as u64) <= MAX_COOKIE_FILE_BYTES)
            .and_then(|bytes| serde_json::from_slice::<SavedCookies>(&bytes).ok())
            .map(|saved| saved.cookies)
            .unwrap_or_default();
        let now = unix_now();
        let cookies: Vec<SavedCookie> = saved
            .into_iter()
            .filter(|cookie| valid_cookie(cookie) && cookie.expires.is_some_and(|at| at > now))
            .take(MAX_COOKIES)
            .collect();
        Arc::new(Self {
            state: std::sync::Mutex::new(CookieState {
                saved: cookies.clone(),
                cookies,
            }),
            file,
            writing: std::sync::Mutex::new(()),
            #[cfg(test)]
            after_snapshot: std::sync::Mutex::new(None),
        })
    }

    fn save(&self) {
        let Some(file) = self.file.clone() else {
            return;
        };
        let _guard = self.writing.lock().unwrap_or_else(|e| e.into_inner());
        let persistent = {
            let Ok(state) = self.state.lock() else {
                return;
            };
            let current: Vec<SavedCookie> = state
                .cookies
                .iter()
                .filter(|cookie| cookie.expires.is_some())
                .cloned()
                .collect();
            if current == state.saved {
                return;
            }
            current
        };
        #[cfg(test)]
        if let Some(hook) = self.after_snapshot.lock().ok().and_then(|mut h| h.take()) {
            hook();
        }
        let Ok(bytes) = serde_json::to_vec(&SavedCookies {
            cookies: persistent.clone(),
        }) else {
            return;
        };
        if (bytes.len() as u64) > MAX_COOKIE_FILE_BYTES {
            return;
        }
        if let Some(parent) = file.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let temp_name = {
            static SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let name = file
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("device_cookies.json");
            let seq = SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            format!(".{name}.tmp-{}-{seq}", std::process::id())
        };
        let temp = file.with_file_name(temp_name);
        let write = (|| -> std::io::Result<()> {
            use std::io::Write as _;
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt as _;
                options.mode(0o600);
            }
            let mut handle = options.open(&temp)?;
            handle.write_all(&bytes)?;
            handle.sync_all()?;
            drop(handle);
            std::fs::rename(&temp, &file)
        })();
        if write.is_ok() {
            if let Ok(mut state) = self.state.lock() {
                state.saved = persistent;
            }
        } else {
            let _ = std::fs::remove_file(&temp);
        }
    }
}

fn unix_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs())
}

fn valid_cookie(cookie: &SavedCookie) -> bool {
    let token = |text: &str| {
        !text.is_empty()
            && text
                .bytes()
                .all(|b| b.is_ascii_graphic() && !matches!(b, b';' | b',' | b'"' | b'\\'))
    };
    token(&cookie.name)
        && token(&cookie.value)
        && cookie.name.len() + cookie.value.len() <= MAX_COOKIE_BYTES
}

fn is_cookie_host(uri: &wreq::Uri) -> bool {
    uri.scheme_str() == Some("https")
        && uri
            .host()
            .is_some_and(|host| host.eq_ignore_ascii_case(COOKIE_HOST))
}

/// RFC 6265 path matching.
fn cookie_path_matches(request: &str, cookie: &str) -> bool {
    request == cookie
        || request.starts_with(cookie)
            && (cookie.ends_with('/') || request[cookie.len()..].starts_with('/'))
}

/// RFC 6265 default path for a cookie that names none: the request path up to its last `/`.
fn cookie_default_path(request: &str) -> &str {
    match request.rfind('/') {
        Some(end) if end > 0 && request.starts_with('/') => &request[..end],
        _ => "/",
    }
}

impl wreq::cookie::CookieStore for DeviceCookies {
    fn set_cookies(
        &self,
        headers: &mut dyn Iterator<Item = &wreq::header::HeaderValue>,
        uri: &wreq::Uri,
    ) {
        use wreq::cookie::IntoCookie as _;
        if !is_cookie_host(uri) {
            return;
        }
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let before = self.file.is_some().then(|| {
            state
                .cookies
                .iter()
                .filter(|cookie| cookie.expires.is_some())
                .cloned()
                .collect::<Vec<_>>()
        });
        let now = unix_now();
        state
            .cookies
            .retain(|cookie| cookie.expires.is_none_or(|at| at > now));
        for header in headers {
            let Some(cookie) = header.to_str().ok().and_then(<&str>::into_cookie) else {
                continue;
            };
            if cookie
                .domain()
                .is_some_and(|domain| !domain.eq_ignore_ascii_case(COOKIE_HOST))
            {
                continue;
            }
            let expires = match (cookie.max_age(), cookie.expires()) {
                (Some(age), _) => {
                    Some(now.saturating_add(age.as_secs().min(MAX_COOKIE_LIFETIME_SECS)))
                }
                (None, Some(at)) => Some(
                    at.duration_since(std::time::UNIX_EPOCH)
                        .map_or(0, |at| at.as_secs())
                        .min(now.saturating_add(MAX_COOKIE_LIFETIME_SECS)),
                ),
                (None, None) => None,
            };
            let path = cookie
                .path()
                .filter(|path| path.starts_with('/'))
                .unwrap_or_else(|| cookie_default_path(uri.path()));
            let previous = state
                .cookies
                .iter()
                .position(|kept| kept.name == cookie.name() && kept.path == path);
            // An expiry in the past is how a server deletes a cookie.
            if expires.is_some_and(|at| at <= now) {
                if let Some(at) = previous {
                    state.cookies.remove(at);
                }
                continue;
            }
            let entry = SavedCookie {
                name: cookie.name().to_owned(),
                value: cookie.value().to_owned(),
                path: path.to_owned(),
                expires,
            };
            if !valid_cookie(&entry) {
                continue;
            }
            if let Some(kept) = previous
                .and_then(|at| state.cookies.get_mut(at))
                .filter(|kept| kept.value == entry.value)
            {
                *kept = entry;
                continue;
            }
            if let Some(at) = previous {
                state.cookies.remove(at);
            } else if state.cookies.len() >= MAX_COOKIES {
                let oldest = state
                    .cookies
                    .iter()
                    .position(|kept| kept.expires.is_none())
                    .unwrap_or(0);
                state.cookies.remove(oldest);
            }
            state.cookies.push(entry);
        }
        let stale = if let Some(before) = before {
            let persistent: Vec<SavedCookie> = state
                .cookies
                .iter()
                .filter(|cookie| cookie.expires.is_some())
                .cloned()
                .collect();
            persistent != before || persistent != state.saved
        } else {
            false
        };
        drop(state);
        if stale {
            self.save();
        }
    }

    fn cookies(&self, uri: &wreq::Uri, version: wreq::Version) -> wreq::cookie::Cookies {
        if !is_cookie_host(uri) {
            return wreq::cookie::Cookies::Empty;
        }
        let Ok(state) = self.state.lock() else {
            return wreq::cookie::Cookies::Empty;
        };
        let now = unix_now();
        let path = uri.path();
        let mut matching = state
            .cookies
            .iter()
            .filter(|cookie| cookie.expires.is_none_or(|at| at > now))
            .filter(|cookie| cookie_path_matches(path, &cookie.path))
            .collect::<Vec<_>>();
        matching.sort_by_key(|cookie| std::cmp::Reverse(cookie.path.len()));
        let pairs = matching
            .into_iter()
            .map(|cookie| format!("{}={}", cookie.name, cookie.value));
        // Chromium sends one field per cookie over HTTP/2 and HTTP/3, one joined before.
        if matches!(version, wreq::Version::HTTP_2 | wreq::Version::HTTP_3) {
            let fields = pairs
                .filter_map(|pair| wreq::header::HeaderValue::from_str(&pair).ok())
                .collect::<Vec<_>>();
            if fields.is_empty() {
                return wreq::cookie::Cookies::Empty;
            }
            return wreq::cookie::Cookies::Uncompressed(fields);
        }
        let joined = pairs.collect::<Vec<_>>().join("; ");
        if joined.is_empty() {
            return wreq::cookie::Cookies::Empty;
        }
        wreq::header::HeaderValue::from_str(&joined).map_or(
            wreq::cookie::Cookies::Empty,
            wreq::cookie::Cookies::Compressed,
        )
    }
}

fn client(
    emulated: bool,
    proxy: Option<&str>,
    cookies: Option<Arc<DeviceCookies>>,
) -> Result<wreq::Client, TransportError> {
    let mut builder = wreq::Client::builder()
        .redirect(wreq::redirect::Policy::none())
        .retry(wreq::retry::Policy::never());
    if emulated {
        builder = builder.emulation(emulation());
        if let Some(store) = cookies {
            builder = builder.cookie_provider(store);
        }
    }
    if let Some(proxy) = proxy {
        builder = builder.proxy(wreq::Proxy::all(proxy).map_err(err)?);
    }
    builder.build().map_err(err)
}

async fn collect_response(r: wreq::Response, limit: usize) -> Result<HttpResponse, TransportError> {
    let status = r.status().as_u16();
    let headers = r
        .headers()
        .iter()
        .map(|(n, v)| HttpHeader {
            name: n.to_string(),
            value: String::from_utf8_lossy(v.as_bytes()).into_owned(),
        })
        .collect();
    // Collect chunk by chunk so the body budget bites during the read, after
    // decompression, instead of after the whole answer is already in memory.
    let mut body = Vec::new();
    use futures_util::TryStreamExt as _;
    let mut chunks = r.bytes_stream();
    while let Some(chunk) = chunks.try_next().await.map_err(http_err)? {
        append_body_chunk_limited(&mut body, &chunk, limit)?;
    }
    Ok(HttpResponse {
        status,
        headers,
        body,
    })
}

/// Upload chunk size for streamed bodies: large enough that progress updates stay
/// rare, small enough that the bar moves during a long send.
const UPLOAD_CHUNK_BYTES: usize = 64 * 1024;

/// A streamed upload body reporting bytes supplied to HTTP (not a remote receipt) to
/// `progress` as each chunk is pulled.
fn upload_stream(
    body: Vec<u8>,
    progress: BodyProgress,
) -> impl futures_util::stream::TryStream<Ok = Vec<u8>, Error = std::io::Error> {
    futures_util::stream::try_unfold((body, 0usize, 0u64), move |(body, offset, sent)| {
        let progress = progress.clone();
        async move {
            if offset >= body.len() {
                return Ok::<_, std::io::Error>(None);
            }
            let end = (offset + UPLOAD_CHUNK_BYTES).min(body.len());
            let chunk = body[offset..end].to_vec();
            let sent = sent + chunk.len() as u64;
            progress(sent);
            Ok(Some((chunk, (body, end, sent))))
        }
    })
}

/// HTTP transport whose Discord traffic rides the Chromium handshake, uploads
/// included (streamed with progress). `fallback` (when given) still carries
/// non-Discord uploads.
pub struct ChromiumHttp {
    emulated: wreq::Client,
    plain: wreq::Client,
    fallback: Option<Arc<dyn Http>>,
}

#[async_trait::async_trait]
impl Http for ChromiumHttp {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError> {
        let limit = req.body_limit();
        let client = if is_discord_url(&req.url) {
            &self.emulated
        } else {
            &self.plain
        };
        let mut b = client.request(req.method.parse().map_err(err)?, &req.url);
        if let Some(ms) = req.timeout_ms {
            b = b.timeout(std::time::Duration::from_millis(u64::from(ms)));
        }
        for h in req.headers {
            b = b.header(&h.name, &h.value);
        }
        if let Some(body) = req.body {
            b = b.body(body);
        }
        collect_response(b.send().await.map_err(http_err)?, limit).await
    }

    async fn send_upload(
        &self,
        req: HttpRequest,
        progress: BodyProgress,
    ) -> Result<HttpResponse, TransportError> {
        if !is_discord_url(&req.url) {
            return match &self.fallback {
                Some(fallback) => fallback.send_upload(req, progress).await,
                None => self.send(req).await,
            };
        }
        self.stream_upload(req, progress).await
    }
}

impl ChromiumHttp {
    async fn stream_upload(
        &self,
        req: HttpRequest,
        progress: BodyProgress,
    ) -> Result<HttpResponse, TransportError> {
        let limit = req.body_limit();
        let mut b = self
            .emulated
            .request(req.method.parse().map_err(err)?, &req.url);
        if let Some(ms) = req.timeout_ms {
            b = b.timeout(std::time::Duration::from_millis(u64::from(ms)));
        }
        let has_length = req
            .headers
            .iter()
            .any(|h| h.name.eq_ignore_ascii_case("content-length"));
        for h in &req.headers {
            b = b.header(&h.name, &h.value);
        }
        match req.body {
            Some(body) if !body.is_empty() => {
                if !has_length {
                    b = b.header(wreq::header::CONTENT_LENGTH, body.len() as u64);
                }
                b = b.body(wreq::Body::wrap_stream(upload_stream(body, progress)));
            }
            Some(body) => {
                progress(0);
                b = b.body(body);
            }
            None => {}
        }
        collect_response(b.send().await.map_err(http_err)?, limit).await
    }
}

/// Header names in the order a browser writes its HTTP/1.1 WebSocket upgrade.
const WEBSOCKET_HEADER_ORDER: [&str; 12] = [
    "Host",
    "Connection",
    "Pragma",
    "Cache-Control",
    "User-Agent",
    "Upgrade",
    "Origin",
    "Sec-WebSocket-Version",
    "Accept-Encoding",
    "Accept-Language",
    "Sec-WebSocket-Key",
    "Sec-WebSocket-Extensions",
];

/// WebSocket connector whose upgrade rides the Chromium handshake with browser header
/// casing and order. The upgraded connection is then driven as tungstenite frames with
/// the caller's limits, exactly like the native connector.
pub struct ChromiumWs {
    client: wreq::Client,
}

#[async_trait::async_trait]
impl WsConnector for ChromiumWs {
    async fn connect(
        &self,
        url: &str,
        headers: &[HttpHeader],
        max_message_bytes: u32,
    ) -> Result<Arc<dyn WsConn>, TransportError> {
        let mut map = wreq::header::HeaderMap::new();
        for h in headers {
            map.append(
                wreq::header::HeaderName::from_bytes(h.name.as_bytes()).map_err(err)?,
                h.value.parse().map_err(err)?,
            );
        }
        let mut casing = wreq::header::OrigHeaderMap::new();
        for name in WEBSOCKET_HEADER_ORDER {
            casing.insert(name);
        }
        let socket = self
            .client
            .websocket(url)
            .headers(map)
            .orig_headers(casing)
            .send()
            .await
            .map_err(ws_err)?
            .into_websocket()
            .await
            .map_err(ws_err)?;
        let config = WebSocketConfig::default().max_message_size(Some(max_message_bytes as usize));
        let stream = tokio_tungstenite::WebSocketStream::from_raw_socket(
            socket.into_inner(),
            Role::Client,
            Some(config),
        )
        .await;
        Ok(Arc::new(Conn::new(stream)))
    }
}

/// The pair the Chromium factory builds: HTTP first, WebSocket connector second.
pub type ChromiumPair = (Arc<dyn Http>, Arc<dyn WsConnector>);

/// Builds the Chromium HTTP and WebSocket transports, optionally through the given
/// proxy URL (`http://`, `https://` or `socks5://`, credentials embedded). With no
/// proxy URL, wreq's system-proxy support applies (environment/macOS settings; a PAC
/// auto-config URL is not evaluated).
/// `upload_fallback`, when given, still carries non-Discord uploads. When
/// `cookie_file` is given, the device
/// cookies Discord sets are kept (in memory and in that file) across launches and
/// sent with Discord requests, as a browser profile keeps them.
pub fn chromium_clients(
    proxy: Option<&str>,
    upload_fallback: Option<Arc<dyn Http>>,
    cookie_file: Option<std::path::PathBuf>,
) -> Result<ChromiumPair, TransportError> {
    let cookies = DeviceCookies::load(cookie_file);
    let http = Arc::new(ChromiumHttp {
        emulated: client(true, proxy, Some(cookies))?,
        plain: client(false, proxy, None)?,
        fallback: upload_fallback,
    });
    let ws = Arc::new(ChromiumWs {
        client: client(true, proxy, None)?,
    });
    Ok((http, ws))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn streamed_upload_through_manual_proxy_returns_redirect_without_replay() {
        use std::sync::atomic::{AtomicU64, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::time::{Duration, timeout};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let route = format!("http://{}", listener.local_addr().unwrap());
        let http = ChromiumHttp {
            emulated: client(true, Some(&route), None).unwrap(),
            plain: client(false, Some(&route), None).unwrap(),
            fallback: None,
        };
        let size = UPLOAD_CHUNK_BYTES + 1;
        let server = async {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut head = Vec::new();
            while !head.ends_with(b"\r\n\r\n") {
                assert!(head.len() < 8192);
                head.push(socket.read_u8().await.unwrap());
            }
            assert!(
                String::from_utf8(head)
                    .unwrap()
                    .to_lowercase()
                    .contains(&format!("content-length: {size}"))
            );
            let mut body = vec![0; size];
            socket.read_exact(&mut body).await.unwrap();
            assert!(body.iter().all(|&b| b == 7));
            socket.write_all(b"HTTP/1.1 307 Temporary Redirect\r\nLocation: http://target.invalid/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
            drop(listener);
        };
        let sent = Arc::new(AtomicU64::new(0));
        let progress = sent.clone();
        let upload = http.stream_upload(
            HttpRequest {
                method: "PUT".into(),
                url: "http://upload.invalid/".into(),
                headers: vec![],
                body: Some(vec![7; size]),
                timeout_ms: Some(2000),
                response_limit: None,
            },
            Arc::new(move |n| progress.store(n, Ordering::Relaxed)),
        );
        let (_, response) = timeout(Duration::from_secs(5), async {
            tokio::join!(server, upload)
        })
        .await
        .unwrap();
        assert_eq!(response.unwrap().status, 307);
        assert_eq!(sent.load(Ordering::Relaxed), size as u64);
    }

    #[test]
    fn only_discord_hosts_take_the_browser_handshake() {
        for host in ["cdn.discordapp.com", "media.discordapp.net", "discord.com"] {
            assert!(discord_host(host), "{host}");
        }
        for host in [
            "evildiscord.com",
            "discord.com.example",
            "discordapp.net.evil",
            "tenor.com",
        ] {
            assert!(!discord_host(host), "{host}");
        }
    }

    #[test]
    fn emulation_builds_for_this_platform() {
        let _ = emulation();
    }

    #[tokio::test]
    async fn upload_stream_reports_progress_per_chunk() {
        use futures_util::TryStreamExt as _;
        let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = seen.clone();
        let progress: BodyProgress = std::sync::Arc::new(move |sent| {
            recorded.lock().unwrap().push(sent);
        });
        let body = vec![7u8; 200_000];
        let chunks: Vec<Vec<u8>> = upload_stream(body.clone(), progress)
            .try_collect()
            .await
            .unwrap();
        assert_eq!(chunks.concat(), body);
        assert_eq!(
            *seen.lock().unwrap(),
            vec![65_536, 131_072, 196_608, 200_000]
        );
    }

    fn set_cookie(store: &DeviceCookies, uri: &str, header: &str) {
        use wreq::cookie::CookieStore as _;
        let uri = uri.parse::<wreq::Uri>().unwrap();
        let value = wreq::header::HeaderValue::from_str(header).unwrap();
        let mut headers = std::iter::once(&value);
        store.set_cookies(&mut headers, &uri);
    }

    fn cookie_names(store: &DeviceCookies, uri: &str) -> Vec<String> {
        use wreq::cookie::CookieStore as _;
        let uri = uri.parse::<wreq::Uri>().unwrap();
        match store.cookies(&uri, wreq::Version::HTTP_2) {
            wreq::cookie::Cookies::Empty => vec![],
            wreq::cookie::Cookies::Compressed(value) => {
                vec![value.to_str().unwrap().to_owned()]
            }
            wreq::cookie::Cookies::Uncompressed(fields) => fields
                .iter()
                .map(|field| field.to_str().unwrap().to_owned())
                .collect(),
            _ => vec![],
        }
    }

    fn temp_cookie_file(name: &str) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!(
            "panecord-{name}-{}-{:?}.json",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_file(&path);
        path
    }

    #[test]
    fn device_cookies_keep_only_persistent_discord_cookies() {
        let file = temp_cookie_file("cookies-persist");
        let store = DeviceCookies::load(Some(file.clone()));
        set_cookie(
            &store,
            "https://discord.com/api/v9/users/@me",
            "__dcfduid=fixture-device; Max-Age=31536000; Path=/; Domain=discord.com",
        );
        set_cookie(
            &store,
            "https://discord.com/api/v9/users/@me",
            "sessionish=nope; Path=/",
        );
        set_cookie(
            &store,
            "https://evildiscord.com/",
            "__dcfduid=evil; Max-Age=31536000; Path=/",
        );
        let sent = cookie_names(&store, "https://discord.com/api/v9/channels/1");
        assert!(
            sent.iter().any(|pair| pair == "__dcfduid=fixture-device"),
            "{sent:?}"
        );
        assert!(
            sent.iter().any(|pair| pair == "sessionish=nope"),
            "{sent:?}"
        );
        assert!(
            cookie_names(&store, "https://cdn.discordapp.com/x").is_empty(),
            "cookies are not sent off discord.com"
        );
        // Only the persistent cookie reaches the file, and a fresh store reloads it.
        let written = std::fs::read_to_string(&file).expect("cookie file written");
        assert!(written.contains("fixture-device"), "{written}");
        assert!(!written.contains("sessionish"), "{written}");
        let reloaded = DeviceCookies::load(Some(file.clone()));
        assert_eq!(
            cookie_names(&reloaded, "https://discord.com/api/v9/channels/1"),
            vec!["__dcfduid=fixture-device".to_owned()]
        );
        // Deletion is an expiry in the past.
        set_cookie(
            &store,
            "https://discord.com/",
            "__dcfduid=; Max-Age=0; Path=/",
        );
        assert!(
            !cookie_names(&store, "https://discord.com/")
                .iter()
                .any(|pair| pair.starts_with("__dcfduid=")),
            "deleted cookie is gone"
        );
        let _ = std::fs::remove_file(&file);
    }

    #[cfg(unix)]
    #[test]
    fn device_cookies_save_atomically_with_private_mode_and_no_stale_overwrite() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!(
            "panecord-cookies-atomic-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos())
        ));
        let file = dir.join("device_cookies.json");
        let store = DeviceCookies::load(Some(file.clone()));
        let threads: Vec<_> = (0..8)
            .map(|i| {
                let store = store.clone();
                std::thread::spawn(move || {
                    for j in 0..10 {
                        set_cookie(
                            &store,
                            "https://discord.com/api/v9/users/@me",
                            &format!("c{i}=v{j}; Max-Age=31536000; Path=/; Domain=discord.com"),
                        );
                    }
                })
            })
            .collect();
        for t in threads {
            t.join().unwrap();
        }
        let mode = std::fs::metadata(&file).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
        let leftovers: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok().map(|e| e.file_name().to_string_lossy().into_owned()))
            .collect();
        assert_eq!(leftovers, vec!["device_cookies.json"]);
        let disk = std::fs::read_to_string(&file).unwrap();
        let parsed: SavedCookies = serde_json::from_str(&disk).unwrap();
        let in_mem: Vec<_> = store
            .state
            .lock()
            .unwrap()
            .cookies
            .iter()
            .filter(|c| c.expires.is_some())
            .map(|c| (c.name.clone(), c.value.clone()))
            .collect();
        let on_disk: Vec<_> = parsed
            .cookies
            .iter()
            .map(|c| (c.name.clone(), c.value.clone()))
            .collect();
        assert_eq!(on_disk, in_mem);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn device_cookies_aba_toggle_persists_final_state() {
        let dir = std::env::temp_dir().join(format!(
            "panecord-cookies-aba-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos())
        ));
        let file = dir.join("device_cookies.json");
        let store = DeviceCookies::load(Some(file.clone()));
        let fixed_expires = "Wed, 01 Jan 2031 00:00:00 GMT";
        set_cookie(
            &store,
            "https://discord.com/api/v9/users/@me",
            &format!("toggle=A; Expires={fixed_expires}; Path=/; Domain=discord.com"),
        );

        // Deterministically hit the ABA window:
        // 1. Thread 1 transitions A -> B and enters `save()`, taking snapshot B while
        //    `state.saved` is still A.
        // 2. While Thread 1 holds `writing` after dropping `state`, Thread 2 reverts B -> A
        //    with the exact same `Expires=` timestamp.
        // 3. Thread 1 finishes writing B and sets `state.saved = B`.
        // 4. Thread 2 must still enter `save()` and overwrite disk + `state.saved` with A.
        let (revert_tx, revert_rx) = std::sync::mpsc::channel::<std::thread::JoinHandle<()>>();
        let hook_store = store.clone();
        *store.after_snapshot.lock().unwrap() = Some(Box::new(move || {
            let revert_store = hook_store.clone();
            let handle = std::thread::spawn(move || {
                set_cookie(
                    &revert_store,
                    "https://discord.com/api/v9/users/@me",
                    &format!("toggle=A; Expires={fixed_expires}; Path=/; Domain=discord.com"),
                );
            });
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
            while std::time::Instant::now() < deadline {
                let current = hook_store
                    .state
                    .lock()
                    .unwrap()
                    .cookies
                    .iter()
                    .find(|c| c.name == "toggle")
                    .map(|c| c.value.clone());
                if current.as_deref() == Some("A") {
                    break;
                }
                std::thread::yield_now();
            }
            // Give Thread 2 a chance to reach `self.writing.lock()` before Thread 1 releases it.
            std::thread::sleep(std::time::Duration::from_millis(20));
            revert_tx.send(handle).unwrap();
        }));

        set_cookie(
            &store,
            "https://discord.com/api/v9/users/@me",
            &format!("toggle=B; Expires={fixed_expires}; Path=/; Domain=discord.com"),
        );
        revert_rx.recv().unwrap().join().unwrap();

        let disk = std::fs::read_to_string(&file).unwrap();
        let parsed: SavedCookies = serde_json::from_str(&disk).unwrap();
        let state = store.state.lock().unwrap();
        let in_mem: Vec<SavedCookie> = state
            .cookies
            .iter()
            .filter(|c| c.expires.is_some())
            .cloned()
            .collect();
        let tuple = |cookies: &[SavedCookie]| {
            cookies
                .iter()
                .map(|c| (c.name.clone(), c.value.clone(), c.path.clone(), c.expires))
                .collect::<Vec<_>>()
        };
        assert_eq!(in_mem.len(), 1);
        assert_eq!(in_mem[0].value, "A");
        assert_eq!(tuple(&parsed.cookies), tuple(&in_mem));
        assert_eq!(tuple(&state.saved), tuple(&in_mem));
        drop(state);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
