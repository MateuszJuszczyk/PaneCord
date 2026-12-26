//! Native sign-in: the unauthenticated REST calls Discord's own login page makes.
//!
//! This is the alternative to the QR remote-auth session in `lib.rs`. It sends the same form
//! the web page sends, under the same identity the session is then used with (see
//! `pc_identity`), so the session is issued to the client that presents it. Before the first
//! submit it also asks what the login page asks: the current web build from `/app`, the
//! experiments answer that carries Discord's own `x-fingerprint`, and the location metadata.
//! Every call is one attempt: nothing is retried, and a challenge is only ever answered by
//! the user.
//!
//! Passwords, codes and tickets are never logged and never copied into an error. Failures are
//! fixed labels, never remote text.
//!
//! Trust boundary: the password and any second-factor code cross this process to
//! Discord's login endpoint over TLS and nowhere else. They are not stored, not
//! persisted across attempts, and a challenge (captcha, MFA) is only ever answered
//! by the user. The QR method in `lib.rs` never sees a password; the hosted
//! WebView sign-in in the Swift app is a third, separate path whose credential
//! handling is a product decision, not something this module relies on.

use pc_transport::{Http, HttpHeader, HttpRequest};
use serde_json::{Value, json};
use std::sync::Arc;

/// Login answers are small; the cap also bounds a hostile or broken response.
pub const MAX_LOGIN_BYTES: usize = 64 * 1024;
/// A ticket longer than this is not one Discord issued.
const MAX_TICKET: usize = 4096;
/// The longest login identifier (an email address or a phone number) this client will send.
const MAX_LOGIN: usize = 256;
/// The longest password this client will send. Discord's own ceiling is lower.
const MAX_PASSWORD: usize = 1024;
const API: &str = "https://discord.com/api/v9";
const LOGIN_PAGE: &str = "https://discord.com/login";
const TIMEOUT_MS: u32 = 30_000;
/// `X-Context-Properties` for a request made by the login page: base64 of
/// `{"location":"/login"}`.
const LOGIN_CONTEXT: &str = "eyJsb2NhdGlvbiI6Ii9sb2dpbiJ9";

/// The identity headers every sign-in call carries: the desktop profile's user agent and
/// super-properties, locale, timezone and client hints. Shared with the QR ticket exchange
/// in `lib.rs`, so a session is issued under the identity it is then used with.
pub(crate) fn identity_headers() -> Vec<HttpHeader> {
    let mut headers = vec![
        HttpHeader {
            name: "User-Agent".into(),
            value: pc_identity::user_agent(),
        },
        HttpHeader {
            name: "X-Super-Properties".into(),
            value: pc_identity::Identity::new().super_properties(),
        },
        HttpHeader {
            name: "X-Discord-Locale".into(),
            value: pc_identity::discord_locale().into(),
        },
        HttpHeader {
            name: "X-Discord-Timezone".into(),
            value: pc_identity::timezone().into(),
        },
        HttpHeader {
            name: "Accept-Language".into(),
            value: pc_identity::accept_language(),
        },
    ];
    headers.extend(
        pc_identity::client_hints()
            .into_iter()
            .map(|(name, value)| HttpHeader {
                name: name.into(),
                value,
            }),
    );
    headers.push(HttpHeader {
        name: "priority".into(),
        value: "u=1, i".into(),
    });
    if let Some(installation) = pc_identity::installation_id() {
        headers.push(HttpHeader {
            name: "X-Installation-ID".into(),
            value: installation,
        });
    }
    headers
}

/// What the login page asks before its first submit, asked once per [`LoginClient`]:
/// whether the web build has been read from `/app`, and Discord's own pre-login
/// fingerprint (`Some(None)` after an attempt that got none, so a failure is not asked
/// for again on every request).
#[derive(Default)]
struct Prepare {
    build_read: tokio::sync::OnceCell<()>,
    installation_read: tokio::sync::OnceCell<()>,
    version_read: tokio::sync::OnceCell<()>,
    fingerprint: tokio::sync::Mutex<Option<Option<String>>>,
}

/// The second factor a challenge offers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MfaMethod {
    Totp,
    Sms,
    Backup,
}
impl MfaMethod {
    fn route(self) -> &'static str {
        match self {
            Self::Totp => "/auth/mfa/totp",
            Self::Sms => "/auth/mfa/sms",
            Self::Backup => "/auth/mfa/backup",
        }
    }
    /// The code as Discord's own form submits it: digits for the app and the phone, lower-case
    /// alphanumerics for a backup code. `None` when it cannot be a valid one, so a typo never
    /// leaves the machine.
    fn normalize(self, code: &str) -> Option<String> {
        let code: String = match self {
            Self::Totp | Self::Sms => code.chars().filter(char::is_ascii_digit).collect(),
            Self::Backup => code
                .chars()
                .filter(char::is_ascii_alphanumeric)
                .map(|c| c.to_ascii_lowercase())
                .collect(),
        };
        let length = if self == Self::Backup { 8 } else { 6 };
        (code.len() == length).then_some(code)
    }
}

/// The second step Discord asked for after a correct password.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MfaChallenge {
    pub ticket: String,
    pub instance: Option<String>,
    pub totp: bool,
    pub sms: bool,
    pub backup: bool,
}
impl MfaChallenge {
    pub fn allows(&self, method: MfaMethod) -> bool {
        match method {
            MfaMethod::Totp => self.totp,
            MfaMethod::Sms => self.sms,
            MfaMethod::Backup => self.backup,
        }
    }
    /// Whether any method this client can answer is offered.
    pub fn is_answerable(&self) -> bool {
        self.totp || self.sms || self.backup
    }
}

/// The hCaptcha challenge a refused answer carried. Only these four fields are read from it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CaptchaChallenge {
    pub sitekey: String,
    pub rqdata: Option<String>,
    pub rqtoken: Option<String>,
    pub session_id: Option<String>,
}

/// A passcode the person solved for a [`CaptchaChallenge`], sent once with the retried submit.
#[derive(Clone, PartialEq, Eq)]
pub struct CaptchaAnswer {
    pub key: String,
    pub rqtoken: Option<String>,
    pub session_id: Option<String>,
}
impl std::fmt::Debug for CaptchaAnswer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CaptchaAnswer").finish_non_exhaustive()
    }
}
impl CaptchaAnswer {
    fn is_valid(&self) -> bool {
        let clean = |value: &str, max: usize| {
            !value.is_empty() && value.len() <= max && !value.chars().any(char::is_control)
        };
        clean(&self.key, 8 * 1024)
            && self.rqtoken.as_deref().is_none_or(|v| clean(v, 2048))
            && self.session_id.as_deref().is_none_or(|v| clean(v, 2048))
    }
}

/// What one password submit produced.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LoginStep {
    Token(String),
    Mfa(MfaChallenge),
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum LoginError {
    #[error("login or password is invalid")]
    InvalidLogin,
    /// Discord emailed a link that approves this location; signing in works after it is opened.
    #[error("new login location")]
    NewLocation,
    #[error("password reset required")]
    PasswordReset,
    #[error("code not accepted")]
    InvalidCode,
    /// The MFA ticket ran out; the password step has to be repeated.
    #[error("sign-in took too long")]
    TicketExpired,
    /// The account only allows a security key or passkey, which this client cannot present.
    #[error("unsupported second factor")]
    UnsupportedMfa,
    /// Discord wants an account step first, such as a new password.
    #[error("account step required")]
    RequiredAction,
    /// Discord asked for a verification the person has to complete; the challenge says which.
    #[error("verification required")]
    CaptchaRequired(CaptchaChallenge),
    #[error("sign-in restricted")]
    Restricted,
    #[error("request blocked")]
    Blocked,
    /// Seconds Discord asked to wait.
    #[error("rate limited for {0} seconds")]
    RateLimited(u32),
    #[error("network error")]
    Network,
    #[error("discord answered with HTTP {0}")]
    Rejected(u16),
    #[error("unexpected sign-in response")]
    Protocol,
}

/// Upper bound on server-supplied sign-in wait intervals (7 days).
pub(crate) const MAX_RETRY_SECONDS: f64 = 7.0 * 24.0 * 60.0 * 60.0;

/// The longest positive server wait wins, including on a non-JSON rejection.
pub(crate) fn retry_seconds(headers: &[HttpHeader], bytes: &[u8]) -> u32 {
    let json = if bytes.len() <= MAX_LOGIN_BYTES {
        serde_json::from_slice::<Value>(bytes).ok()
    } else {
        None
    };
    headers
        .iter()
        .filter(|h| {
            h.name.eq_ignore_ascii_case("retry-after")
                || h.name.eq_ignore_ascii_case("x-ratelimit-reset-after")
        })
        .filter_map(|h| h.value.trim().parse::<f64>().ok())
        .chain(
            json.as_ref()
                .and_then(|v| v.get("retry_after"))
                .and_then(Value::as_f64),
        )
        .filter(|s| s.is_finite())
        .fold(1.0_f64, f64::max)
        .min(MAX_RETRY_SECONDS)
        .ceil() as u32
}

/// The status, response body and content type of a sign-in response.
struct Answer {
    status: u16,
    bytes: Vec<u8>,
    /// Cloudflare answers a blocked client with a page, not the API's JSON.
    page: bool,
}

/// The unauthenticated sign-in client. It holds no token: every call here is anonymous.
pub struct LoginClient {
    http: Arc<dyn Http>,
    prepare: Arc<Prepare>,
}
impl LoginClient {
    pub fn new(http: Arc<dyn Http>) -> Self {
        Self {
            http,
            prepare: Arc::new(Prepare::default()),
        }
    }

    /// Reads the current web build from Discord's `/app` page once, before the identity
    /// is first sent, so it does not report a build Discord has since replaced. The
    /// request carries a page load's headers and no credential. Best effort and bounded:
    /// a failure keeps the built-in build number.
    pub async fn ensure_build_number(&self) {
        self.prepare
            .build_read
            .get_or_init(|| async move {
                // Tests stay offline and keep the built-in number.
                #[cfg(not(test))]
                {
                    let http = self.http.clone();
                    let fetch = async {
                        let response = http
                            .send(HttpRequest {
                                method: "GET".into(),
                                url: "https://discord.com/app".into(),
                                headers: vec![
                                    HttpHeader {
                                        name: "User-Agent".into(),
                                        value: pc_identity::user_agent(),
                                    },
                                    HttpHeader {
                                        name: "Accept".into(),
                                        value: "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7".into(),
                                    },
                                    HttpHeader {
                                        name: "Accept-Language".into(),
                                        value: pc_identity::accept_language(),
                                    },
                                    HttpHeader {
                                        name: "sec-fetch-dest".into(),
                                        value: "document".into(),
                                    },
                                    HttpHeader {
                                        name: "sec-fetch-mode".into(),
                                        value: "navigate".into(),
                                    },
                                    HttpHeader {
                                        name: "sec-fetch-site".into(),
                                        value: "none".into(),
                                    },
                                    HttpHeader {
                                        name: "upgrade-insecure-requests".into(),
                                        value: "1".into(),
                                    },
                                    HttpHeader {
                                        name: "priority".into(),
                                        value: "u=0, i".into(),
                                    },
                                ],
                                body: None,
                                timeout_ms: Some(5000),
                                response_limit: None,
                            })
                            .await
                            .ok()?;
                        if !(200..300).contains(&response.status)
                            || response.body.len() > 1024 * 1024
                        {
                            return None;
                        }
                        Some(pc_identity::adopt_build_number(&String::from_utf8_lossy(
                            &response.body,
                        )))
                    };
                    let _ = tokio::time::timeout(std::time::Duration::from_secs(5), fetch).await;
                }
            })
            .await;
    }

    /// Reads the current desktop version from Discord's update manifest once, as the
    /// desktop client does at launch, so the reported `client_version` does not lag
    /// the recorded session forever. Best effort and bounded; the recorded version
    /// stays when the manifest cannot be read or names nothing newer.
    pub async fn ensure_desktop_version(&self) {
        self.prepare
            .version_read
            .get_or_init(|| async move {
                // Tests stay offline and keep the recorded version.
                #[cfg(not(test))]
                {
                    let http = self.http.clone();
                    let fetch = async {
                        let response = http
                            .send(HttpRequest {
                                method: "GET".into(),
                                url: format!(
                                    "https://discord.com/api/updates/stable?platform={}",
                                    pc_identity::update_platform()
                                ),
                                headers: vec![HttpHeader {
                                    name: "User-Agent".into(),
                                    value: pc_identity::user_agent(),
                                }],
                                body: None,
                                timeout_ms: Some(5000),
                                response_limit: None,
                            })
                            .await
                            .ok()?;
                        if !(200..300).contains(&response.status) || response.body.len() > 64 * 1024
                        {
                            return None;
                        }
                        Some(pc_identity::adopt_desktop_version(
                            &String::from_utf8_lossy(&response.body),
                        ))
                    };
                    let _ = tokio::time::timeout(std::time::Duration::from_secs(5), fetch).await;
                }
            })
            .await;
    }

    /// Asks Discord once for this device's installation ID and keeps it. Unofficial:
    /// the desktop sign-in reads it from an unauthenticated
    /// `GET /apex/experiments?surface=2`. Best effort and bounded; sign-in works
    /// without it, and a later launch asks again. Returns the known ID, if any.
    pub async fn ensure_installation(&self) -> Option<String> {
        if let Some(id) = pc_identity::installation_id() {
            return Some(id);
        }
        self.prepare
            .installation_read
            .get_or_init(|| async move {
                // Tests stay offline and keep no installation ID.
                #[cfg(not(test))]
                {
                    let http = self.http.clone();
                    let mut headers = identity_headers();
                    headers.push(HttpHeader {
                        name: "Referer".into(),
                        value: "https://discord.com/channels/@me".into(),
                    });
                    let fetch = async {
                        let response = http
                            .send(HttpRequest {
                                method: "GET".into(),
                                url: format!("{API}/apex/experiments?surface=2"),
                                headers,
                                body: None,
                                timeout_ms: Some(5000),
                                response_limit: None,
                            })
                            .await
                            .ok()?;
                        if !(200..300).contains(&response.status)
                            || response.body.len() > 512 * 1024
                        {
                            return None;
                        }
                        let body: Value = serde_json::from_slice(&response.body).ok()?;
                        let id = body.get("installation")?.as_str()?;
                        pc_identity::set_installation_id(id).then(|| id.to_owned())
                    };
                    let _ = tokio::time::timeout(std::time::Duration::from_secs(5), fetch).await;
                }
            })
            .await;
        pc_identity::installation_id()
    }

    /// What the login page asks before its first submit, as the desktop client sends it:
    /// the experiments, whose answer carries the fingerprint later requests send, then the
    /// location metadata (read and dropped). The fingerprint is issued by Discord and
    /// never made up; sign-in proceeds without it. Asked once per client.
    pub(crate) async fn prepare_fingerprint(&self) -> Option<String> {
        self.ensure_build_number().await;
        self.ensure_desktop_version().await;
        let mut slot = self.prepare.fingerprint.lock().await;
        if let Some(known) = &*slot {
            return known.clone();
        }
        let mut fetch_headers = identity_headers();
        fetch_headers.push(HttpHeader {
            name: "Referer".into(),
            value: LOGIN_PAGE.into(),
        });
        fetch_headers.push(HttpHeader {
            name: "X-Context-Properties".into(),
            value: LOGIN_CONTEXT.into(),
        });
        let fetch = async {
            let response = self
                .http
                .send(HttpRequest {
                    method: "GET".into(),
                    url: format!("{API}/experiments?with_guild_experiments=true"),
                    headers: fetch_headers,
                    body: None,
                    timeout_ms: Some(10_000),
                    response_limit: None,
                })
                .await
                .ok()?;
            if !(200..300).contains(&response.status) || response.body.len() > 512 * 1024 {
                return None;
            }
            let body: Value = serde_json::from_slice(&response.body).ok()?;
            let fingerprint = body.get("fingerprint")?.as_str()?;
            let valid = (1..=256).contains(&fingerprint.len())
                && fingerprint.bytes().all(|b| b.is_ascii_graphic());
            valid.then(|| fingerprint.to_owned())
        };
        let fingerprint = tokio::time::timeout(std::time::Duration::from_secs(10), fetch)
            .await
            .ok()
            .flatten();
        let mut metadata_headers = identity_headers();
        metadata_headers.push(HttpHeader {
            name: "Referer".into(),
            value: LOGIN_PAGE.into(),
        });
        if let Some(fingerprint) = &fingerprint {
            metadata_headers.push(HttpHeader {
                name: "X-Fingerprint".into(),
                value: fingerprint.clone(),
            });
        }
        let metadata = self.http.send(HttpRequest {
            method: "GET".into(),
            url: format!("{API}/auth/location-metadata"),
            headers: metadata_headers,
            body: None,
            timeout_ms: Some(5000),
            response_limit: None,
        });
        let _ = tokio::time::timeout(std::time::Duration::from_secs(5), metadata).await;
        // The device's installation ID, asked once; later requests carry it.
        let _ = self.ensure_installation().await;
        *slot = Some(fingerprint.clone());
        fingerprint
    }

    async fn post(
        &self,
        path: &str,
        body: &Value,
        captcha: Option<&CaptchaAnswer>,
    ) -> Result<Answer, LoginError> {
        // A malformed passcode is refused before anything leaves the machine, preparatory
        // requests included.
        if let Some(answer) = captcha
            && !answer.is_valid()
        {
            return Err(LoginError::Protocol);
        }
        let fingerprint = self.prepare_fingerprint().await;
        let mut headers = identity_headers();
        headers.push(HttpHeader {
            name: "Content-Type".into(),
            value: "application/json".into(),
        });
        headers.push(HttpHeader {
            name: "Referer".into(),
            value: LOGIN_PAGE.into(),
        });
        headers.push(HttpHeader {
            name: "Origin".into(),
            value: "https://discord.com".into(),
        });
        if let Some(fingerprint) = fingerprint {
            headers.push(HttpHeader {
                name: "X-Fingerprint".into(),
                value: fingerprint,
            });
        }
        if let Some(answer) = captcha {
            headers.push(HttpHeader {
                name: "X-Captcha-Key".into(),
                value: answer.key.clone(),
            });
            for (name, value) in [
                ("X-Captcha-Rqtoken", &answer.rqtoken),
                ("X-Captcha-Session-Id", &answer.session_id),
            ] {
                if let Some(value) = value {
                    headers.push(HttpHeader {
                        name: name.into(),
                        value: value.clone(),
                    });
                }
            }
        }
        let request = HttpRequest {
            method: "POST".into(),
            url: format!("{API}{path}"),
            headers,
            body: Some(body.to_string().into_bytes()),
            timeout_ms: Some(TIMEOUT_MS),
            response_limit: None,
        };
        let response = self
            .http
            .send(request)
            .await
            .map_err(|_| LoginError::Network)?;
        if response.status == 429 {
            return Err(LoginError::RateLimited(retry_seconds(
                &response.headers,
                &response.body,
            )));
        }
        if response.body.len() > MAX_LOGIN_BYTES {
            return Err(LoginError::Protocol);
        }
        let page = response
            .headers
            .iter()
            .find(|header| header.name.eq_ignore_ascii_case("content-type"))
            .is_some_and(|header| {
                header.value.starts_with("text/html") || header.value.starts_with("text/plain")
            });
        Ok(Answer {
            status: response.status,
            bytes: response.body,
            page,
        })
    }

    /// Submits the login form once. A correct password either returns the token or names the
    /// second step Discord wants.
    pub async fn login(&self, login: &str, password: &str) -> Result<LoginStep, LoginError> {
        self.login_with_captcha(login, password, None).await
    }

    /// [`login`](Self::login), replayed with the passcode the person solved for a challenge.
    pub async fn login_with_captcha(
        &self,
        login: &str,
        password: &str,
        captcha: Option<&CaptchaAnswer>,
    ) -> Result<LoginStep, LoginError> {
        if login.is_empty()
            || login.len() > MAX_LOGIN
            || login.chars().any(char::is_control)
            || password.is_empty()
            || password.len() > MAX_PASSWORD
        {
            return Err(LoginError::InvalidLogin);
        }
        let answer = self
            .post(
                "/auth/login",
                &json!({
                    "login": login,
                    "password": password,
                    "undelete": false,
                    "login_source": Value::Null,
                    "gift_code_sku_id": Value::Null,
                }),
                captcha,
            )
            .await?;
        if let Some(challenge) = captcha_challenge(&answer) {
            return Err(LoginError::CaptchaRequired(challenge));
        }
        granted(&answer)
    }

    /// Submits one second-factor code for the ticket the password step returned.
    pub async fn mfa(
        &self,
        challenge: &MfaChallenge,
        method: MfaMethod,
        code: &str,
    ) -> Result<String, LoginError> {
        if !challenge.allows(method) {
            return Err(LoginError::UnsupportedMfa);
        }
        let code = method.normalize(code).ok_or(LoginError::InvalidCode)?;
        let answer = self
            .post(
                method.route(),
                &json!({
                    "code": code,
                    "ticket": challenge.ticket,
                    "login_instance_id": challenge.instance,
                    "login_source": Value::Null,
                    "gift_code_sku_id": Value::Null,
                }),
                None,
            )
            .await?;
        match granted(&answer)? {
            LoginStep::Token(token) => Ok(token),
            // A second challenge after a solved one is not answered again.
            LoginStep::Mfa(_) => Err(LoginError::Protocol),
        }
    }

    /// Asks Discord to text the account's phone a code for this ticket.
    pub async fn send_sms(&self, challenge: &MfaChallenge) -> Result<(), LoginError> {
        if !challenge.sms {
            return Err(LoginError::UnsupportedMfa);
        }
        let answer = self
            .post(
                "/auth/mfa/sms/send",
                &json!({ "ticket": challenge.ticket }),
                None,
            )
            .await?;
        rejected(&answer)
    }
}

/// The challenge the answer asks the person to complete. A rate limit is never answered with
/// one, and an answer without a sitekey cannot be shown, so it falls through to the plain label.
fn captcha_challenge(answer: &Answer) -> Option<CaptchaChallenge> {
    if (200..300).contains(&answer.status) || answer.page || answer.status == 429 {
        return None;
    }
    let body = serde_json::from_slice::<Value>(&answer.bytes).ok()?;
    let field = |name: &str, max: usize| {
        body.get(name)
            .and_then(Value::as_str)
            .filter(|value| value.len() <= max && !value.chars().any(char::is_control))
            .map(str::to_owned)
    };
    if body.get("captcha_key").is_none() && body.get("captcha_sitekey").is_none() {
        return None;
    }
    Some(CaptchaChallenge {
        sitekey: field("captcha_sitekey", 128)?,
        rqdata: field("captcha_rqdata", 4096),
        rqtoken: field("captcha_rqtoken", 2048),
        session_id: field("captcha_session_id", 512),
    })
}

/// Maps a refused answer to its fixed label; `Ok` for a 2xx. Only the fields that decide the
/// label are read, so a refusal's other contents are not copied anywhere.
fn rejected(answer: &Answer) -> Result<(), LoginError> {
    if (200..300).contains(&answer.status) {
        return Ok(());
    }
    let body: Value = if answer.page {
        Value::Null
    } else {
        serde_json::from_slice(&answer.bytes).unwrap_or(Value::Null)
    };
    if answer.page {
        return Err(LoginError::Blocked);
    }
    match body.get("code").and_then(Value::as_u64) {
        Some(60008) => return Err(LoginError::InvalidCode),
        // An MFA ticket or session Discord no longer accepts.
        Some(60006 | 60009) => return Err(LoginError::TicketExpired),
        _ => {}
    }
    if body.get("suspended_user_token").is_some()
        || body.get("required_actions").is_some()
        || matches!(
            body.get("code").and_then(Value::as_u64),
            Some(20013 | 40002 | 40007)
        )
        || matches!(answer.status, 401 | 403)
    {
        return Err(LoginError::Restricted);
    }
    if answer.status != 400 {
        return Err(LoginError::Rejected(answer.status));
    }
    // The form's field errors carry a code beside the localized text.
    Err(match field_code(body.get("errors"), 0) {
        Some("ACCOUNT_LOGIN_VERIFICATION_EMAIL") => LoginError::NewLocation,
        Some("ACCOUNT_COMPROMISED_RESET_PASSWORD") => LoginError::PasswordReset,
        Some("INVALID_TOTP_CODE" | "INVALID_CODE") => LoginError::InvalidCode,
        Some("INVALID_LOGIN") => LoginError::InvalidLogin,
        // Any other refusal says nothing about the password.
        _ => LoginError::Rejected(answer.status),
    })
}

/// The first `_errors[].code` under a form-error object, at most four fields deep.
fn field_code(errors: Option<&Value>, depth: u8) -> Option<&str> {
    let fields = errors?.as_object()?;
    if let Some(code) = fields
        .get("_errors")
        .and_then(Value::as_array)
        .and_then(|list| list.iter().find_map(|error| error.get("code")?.as_str()))
    {
        return Some(code);
    }
    if depth == 4 {
        return None;
    }
    fields
        .values()
        .take(16)
        .find_map(|field| field_code(Some(field), depth + 1))
}

/// Reads a 2xx login or second-factor answer: the token, or the step it asks for.
fn granted(answer: &Answer) -> Result<LoginStep, LoginError> {
    rejected(answer)?;
    let body: Value = serde_json::from_slice(&answer.bytes).map_err(|_| LoginError::Protocol)?;
    // A step such as `update_password` that only Discord's own page can finish. The session it
    // came with is not used.
    if body
        .get("required_actions")
        .and_then(Value::as_array)
        .is_some_and(|actions| !actions.is_empty())
    {
        return Err(LoginError::RequiredAction);
    }
    if let Some(token) = body.get("token").and_then(Value::as_str) {
        return valid_secret(token)
            .map(|token| LoginStep::Token(token.to_owned()))
            .ok_or(LoginError::Protocol);
    }
    let ticket = body
        .get("ticket")
        .and_then(Value::as_str)
        .filter(|ticket| valid_secret(ticket).is_some())
        .ok_or(LoginError::Protocol)?;
    let instance = body
        .get("login_instance_id")
        .and_then(Value::as_str)
        .filter(|id| valid_secret(id).is_some())
        .map(str::to_owned);
    let flag = |name: &str| body.get(name).and_then(Value::as_bool) == Some(true);
    if body.get("mfa").and_then(Value::as_bool) != Some(true) {
        return Err(LoginError::Protocol);
    }
    let challenge = MfaChallenge {
        ticket: ticket.to_owned(),
        instance,
        totp: flag("totp"),
        sms: flag("sms"),
        backup: flag("backup"),
    };
    if !challenge.is_answerable() {
        return Err(LoginError::UnsupportedMfa);
    }
    Ok(LoginStep::Mfa(challenge))
}

/// A token, ticket or instance id: printable ASCII within the ticket ceiling.
fn valid_secret(value: &str) -> Option<&str> {
    ((1..=MAX_TICKET).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_graphic()))
        .then_some(value)
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::{HttpResponse, TransportError};
    use std::sync::Mutex;

    /// One scripted answer, plus the requests it was asked for.
    struct Fake {
        answers: Mutex<Vec<HttpResponse>>,
        requests: Mutex<Vec<HttpRequest>>,
    }
    impl Fake {
        fn new(answers: Vec<HttpResponse>) -> Arc<Self> {
            Arc::new(Self {
                answers: Mutex::new(answers),
                requests: Mutex::new(vec![]),
            })
        }
        fn request(&self, index: usize) -> HttpRequest {
            // The first two requests are the login page's tests-free opening asks:
            // experiments (which carries the fingerprint) and location metadata.
            self.requests.lock().unwrap()[index + 2].clone()
        }
        fn body(&self, index: usize) -> Value {
            serde_json::from_slice(self.request(index).body.as_deref().unwrap()).unwrap()
        }
    }
    #[async_trait::async_trait]
    impl Http for Fake {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock().unwrap().push(request);
            let mut answers = self.answers.lock().unwrap();
            if answers.is_empty() {
                return Err(TransportError::Cancelled);
            }
            Ok(answers.remove(0))
        }
    }
    fn answer(status: u16, body: Value) -> HttpResponse {
        HttpResponse {
            status,
            headers: vec![],
            body: serde_json::to_vec(&body).unwrap(),
        }
    }
    fn fixture(answers: Vec<HttpResponse>) -> (LoginClient, Arc<Fake>) {
        // The opening asks every first submit makes, answered before the caller's own.
        let mut queued = vec![
            answer(200, json!({"fingerprint": "fixture-fingerprint"})),
            answer(204, json!({})),
        ];
        queued.extend(answers);
        let fake = Fake::new(queued);
        (LoginClient::new(fake.clone()), fake)
    }
    fn challenge() -> MfaChallenge {
        MfaChallenge {
            ticket: "fixture-ticket".into(),
            instance: Some("fixture-instance".into()),
            totp: true,
            sms: true,
            backup: true,
        }
    }

    #[tokio::test]
    async fn a_correct_password_returns_the_token() {
        let (client, fake) = fixture(vec![answer(200, json!({"token": "fixture-token"}))]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap(),
            LoginStep::Token("fixture-token".into())
        );
        let request = fake.request(0);
        assert_eq!(request.method, "POST");
        assert_eq!(request.url, "https://discord.com/api/v9/auth/login");
        assert_eq!(request.timeout_ms, Some(30_000));
        // The sign-in routes are anonymous: no token is ever attached.
        assert!(
            !request
                .headers
                .iter()
                .any(|header| header.name.eq_ignore_ascii_case("authorization"))
        );
        assert!(
            request
                .headers
                .iter()
                .any(|header| header.name == "Referer" && header.value == LOGIN_PAGE)
        );
        assert!(
            request
                .headers
                .iter()
                .any(|header| header.name == "Origin" && header.value == "https://discord.com")
        );
        // Issued under the identity the session is then used with, and carrying the
        // fingerprint the experiments answer issued for this page load.
        assert!(
            request
                .headers
                .iter()
                .any(|header| header.name == "User-Agent" && header.value.contains("discord/")),
            "{:?}",
            request.headers
        );
        assert!(
            request
                .headers
                .iter()
                .any(|header| header.name == "X-Super-Properties")
        );
        assert!(
            request
                .headers
                .iter()
                .any(|header| header.name == "X-Fingerprint"
                    && header.value == "fixture-fingerprint")
        );
        let body = fake.body(0);
        assert_eq!(body["login"], json!("a@example.com"));
        assert_eq!(body["password"], json!("hunter2"));
        assert_eq!(body["undelete"], json!(false));
        assert_eq!(body["login_source"], Value::Null);
        assert_eq!(body["gift_code_sku_id"], Value::Null);
    }

    #[tokio::test]
    async fn a_second_factor_answer_names_the_methods_it_offers() {
        let (client, _) = fixture(vec![answer(
            200,
            json!({
                "mfa": true,
                "ticket": "fixture-ticket",
                "login_instance_id": "fixture-instance",
                "totp": true,
                "sms": false,
                "backup": true,
            }),
        )]);
        let step = client.login("a@example.com", "hunter2").await.unwrap();
        let LoginStep::Mfa(challenge) = step else {
            panic!("expected a second factor");
        };
        assert_eq!(challenge.ticket, "fixture-ticket");
        assert_eq!(challenge.instance.as_deref(), Some("fixture-instance"));
        assert!(challenge.allows(MfaMethod::Totp));
        assert!(!challenge.allows(MfaMethod::Sms));
        assert!(challenge.allows(MfaMethod::Backup));
    }

    #[tokio::test]
    async fn a_challenge_with_no_answerable_method_is_refused() {
        let (client, _) = fixture(vec![answer(
            200,
            json!({"mfa": true, "ticket": "fixture-ticket"}),
        )]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::UnsupportedMfa
        );
    }

    #[tokio::test]
    async fn a_verification_demand_is_never_a_token() {
        let (client, _) = fixture(vec![answer(
            400,
            json!({"captcha_key": ["fixture"], "captcha_sitekey": "fixture-sitekey"}),
        )]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::CaptchaRequired(CaptchaChallenge {
                sitekey: "fixture-sitekey".into(),
                rqdata: None,
                rqtoken: None,
                session_id: None,
            })
        );
    }

    #[tokio::test]
    async fn a_solved_challenge_is_replayed_in_the_captcha_headers() {
        let (client, fake) = fixture(vec![answer(200, json!({"token": "fixture-token"}))]);
        let solved = CaptchaAnswer {
            key: "P1_passcode".into(),
            rqtoken: Some("rq".into()),
            session_id: Some("session".into()),
        };
        client
            .login_with_captcha("a@example.com", "hunter2", Some(&solved))
            .await
            .unwrap();
        let request = fake.requests.lock().unwrap().pop().unwrap();
        let header = |name: &str| {
            request
                .headers
                .iter()
                .find(|h| h.name == name)
                .map(|h| h.value.as_str())
        };
        assert_eq!(header("X-Captcha-Key"), Some("P1_passcode"));
        assert_eq!(header("X-Captcha-Rqtoken"), Some("rq"));
        assert_eq!(header("X-Captcha-Session-Id"), Some("session"));
    }

    #[tokio::test]
    async fn a_malformed_passcode_never_leaves_the_machine() {
        let (client, fake) = fixture(vec![]);
        let bad = CaptchaAnswer {
            key: "line\nbreak".into(),
            rqtoken: None,
            session_id: None,
        };
        assert_eq!(
            client
                .login_with_captcha("a@example.com", "hunter2", Some(&bad))
                .await
                .unwrap_err(),
            LoginError::Protocol
        );
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_rate_limit_reports_the_wait_it_asked_for() {
        let (client, _) = fixture(vec![HttpResponse {
            status: 429,
            headers: vec![HttpHeader {
                name: "Retry-After".into(),
                value: "12.4".into(),
            }],
            body: serde_json::to_vec(&json!({"retry_after": 30.2})).unwrap(),
        }]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::RateLimited(31)
        );
    }

    #[tokio::test]
    async fn a_field_error_code_decides_the_label() {
        let cases = [
            (
                json!({"errors": {"login": {"_errors": [{"code": "ACCOUNT_LOGIN_VERIFICATION_EMAIL"}]}}}),
                LoginError::NewLocation,
            ),
            (
                json!({"errors": {"password": {"_errors": [{"code": "ACCOUNT_COMPROMISED_RESET_PASSWORD"}]}}}),
                LoginError::PasswordReset,
            ),
            (
                json!({"errors": {"code": {"_errors": [{"code": "INVALID_TOTP_CODE"}]}}}),
                LoginError::InvalidCode,
            ),
            (
                json!({"errors": {"login": {"_errors": [{"code": "INVALID_LOGIN"}]}}}),
                LoginError::InvalidLogin,
            ),
            (json!({}), LoginError::Rejected(400)),
            (
                json!({"captcha_key": ["captcha-required"]}),
                LoginError::Rejected(400),
            ),
            (
                json!({"errors": {"login": {"_errors": [{"code": "SOMETHING_NEW"}]}}}),
                LoginError::Rejected(400),
            ),
        ];
        for (body, expected) in cases {
            let (client, _) = fixture(vec![answer(400, body)]);
            assert_eq!(
                client.login("a@example.com", "hunter2").await.unwrap_err(),
                expected
            );
        }
    }

    #[tokio::test]
    async fn a_refusal_outside_the_form_is_not_read_as_a_bad_password() {
        let (client, _) = fixture(vec![answer(403, json!({"code": 40002}))]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Restricted
        );
        let (client, _) = fixture(vec![answer(500, json!({}))]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Rejected(500)
        );
        let (client, _) = fixture(vec![HttpResponse {
            status: 403,
            headers: vec![HttpHeader {
                name: "Content-Type".into(),
                value: "text/html; charset=UTF-8".into(),
            }],
            body: b"<html>blocked</html>".to_vec(),
        }]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Blocked
        );
    }

    #[tokio::test]
    async fn an_account_step_is_not_a_session() {
        let (client, _) = fixture(vec![answer(
            200,
            json!({"token": "fixture-token", "required_actions": ["update_password"]}),
        )]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::RequiredAction
        );
    }

    #[tokio::test]
    async fn a_second_factor_code_is_normalized_before_it_is_sent() {
        let (client, fake) = fixture(vec![answer(200, json!({"token": "fixture-token"}))]);
        assert_eq!(
            client
                .mfa(&challenge(), MfaMethod::Totp, "123 456")
                .await
                .unwrap(),
            "fixture-token"
        );
        let request = fake.request(0);
        assert_eq!(request.url, "https://discord.com/api/v9/auth/mfa/totp");
        let body = fake.body(0);
        assert_eq!(body["code"], json!("123456"));
        assert_eq!(body["ticket"], json!("fixture-ticket"));
        assert_eq!(body["login_instance_id"], json!("fixture-instance"));

        let (client, fake) = fixture(vec![answer(200, json!({"token": "fixture-token"}))]);
        client
            .mfa(&challenge(), MfaMethod::Backup, "ABCD-1234")
            .await
            .unwrap();
        assert_eq!(fake.body(0)["code"], json!("abcd1234"));
    }

    #[tokio::test]
    async fn a_code_of_the_wrong_shape_never_leaves_the_machine() {
        let (client, fake) = fixture(vec![]);
        assert_eq!(
            client
                .mfa(&challenge(), MfaMethod::Totp, "12345")
                .await
                .unwrap_err(),
            LoginError::InvalidCode
        );
        assert_eq!(
            client
                .mfa(&challenge(), MfaMethod::Backup, "abcd123")
                .await
                .unwrap_err(),
            LoginError::InvalidCode
        );
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_method_the_challenge_does_not_offer_is_refused() {
        let (client, fake) = fixture(vec![]);
        let totp_only = MfaChallenge {
            sms: false,
            ..challenge()
        };
        assert_eq!(
            client
                .mfa(&totp_only, MfaMethod::Sms, "123456")
                .await
                .unwrap_err(),
            LoginError::UnsupportedMfa
        );
        assert_eq!(
            client.send_sms(&totp_only).await.unwrap_err(),
            LoginError::UnsupportedMfa
        );
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_expired_ticket_is_reported_as_such() {
        let (client, _) = fixture(vec![answer(400, json!({"code": 60008}))]);
        assert_eq!(
            client
                .mfa(&challenge(), MfaMethod::Totp, "123456")
                .await
                .unwrap_err(),
            LoginError::InvalidCode
        );
        let (client, _) = fixture(vec![answer(400, json!({"code": 60009}))]);
        assert_eq!(
            client
                .mfa(&challenge(), MfaMethod::Totp, "123456")
                .await
                .unwrap_err(),
            LoginError::TicketExpired
        );
    }

    #[tokio::test]
    async fn asking_for_a_text_message_posts_the_ticket() {
        let (client, fake) = fixture(vec![answer(204, json!({}))]);
        client.send_sms(&challenge()).await.unwrap();
        assert_eq!(
            fake.request(0).url,
            "https://discord.com/api/v9/auth/mfa/sms/send"
        );
        assert_eq!(fake.body(0)["ticket"], json!("fixture-ticket"));
    }

    #[tokio::test]
    async fn an_impossible_form_is_refused_before_transport() {
        let (client, fake) = fixture(vec![]);
        for (login, password) in [
            ("", "hunter2"),
            ("a@example.com", ""),
            ("a\u{0}b", "hunter2"),
            (&"a".repeat(MAX_LOGIN + 1), "hunter2"),
            ("a@example.com", &"p".repeat(MAX_PASSWORD + 1)),
        ] {
            assert_eq!(
                client.login(login, password).await.unwrap_err(),
                LoginError::InvalidLogin
            );
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_oversized_or_unreadable_answer_is_a_protocol_error() {
        let (client, _) = fixture(vec![HttpResponse {
            status: 200,
            headers: vec![],
            body: vec![b' '; MAX_LOGIN_BYTES + 1],
        }]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Protocol
        );
        let (client, _) = fixture(vec![HttpResponse {
            status: 200,
            headers: vec![],
            body: b"not json".to_vec(),
        }]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Protocol
        );
        // A token that is not printable ASCII is not one Discord issued.
        let (client, _) = fixture(vec![answer(200, json!({"token": "a\u{0}b"}))]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Protocol
        );
    }

    #[tokio::test]
    async fn a_transport_failure_is_a_network_error() {
        let (client, _) = fixture(vec![]);
        assert_eq!(
            client.login("a@example.com", "hunter2").await.unwrap_err(),
            LoginError::Network
        );
    }
}
