//! QR (remote-auth) sign-in and its trust boundary.
//!
//! This module generates an RSA keypair in-process; the private key never leaves
//! it. The official app scans the QR code, Discord issues a ticket, and the
//! resulting session token comes back encrypted to that keypair — so for this
//! method no password ever enters the process. The password+MFA method
//! (`login`) and the hosted WebView page (Swift) are separate boundaries with
//! separate risks; neither is exercised by this module.
//!
//! Discord's documented OAuth2 issues app/bot tokens with scoped grants; it does
//! not issue a signed-in user's session token. Features that need the user's own
//! session therefore have no supported OAuth2 substitute, and nothing here assumes
//! otherwise.

use base64::{
    Engine,
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
};
use pc_transport::{GatewaySocket, Http, HttpHeader, HttpRequest, WsConnector, WsFrame};
use rsa::{Oaep, RsaPrivateKey, RsaPublicKey, pkcs8::EncodePublicKey};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{sync::Arc, time::Duration};
use tokio::{
    sync::{mpsc, watch},
    time::{Instant, sleep_until},
};

pub mod login;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthEvent {
    QrCode { url: String },
    PendingApproval { username: String },
}
#[derive(Debug, thiserror::Error)]
pub enum AuthError {
    #[error("authentication cancelled")]
    Cancelled,
    #[error("authentication rate limited")]
    RateLimited(u32),
    #[error("authentication timed out")]
    Timeout,
    #[error("captcha required for remote authentication")]
    CaptchaRequired,
    #[error("remote authentication protocol error")]
    Protocol,
    #[error("remote authentication transport error")]
    Transport,
    #[error("remote authentication exchange failed (HTTP {0})")]
    Exchange(u16),
}
fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str, AuthError> {
    v.get(key)
        .and_then(Value::as_str)
        .ok_or(AuthError::Protocol)
}
fn decrypt(key: &RsaPrivateKey, value: &str) -> Result<Vec<u8>, AuthError> {
    let data = STANDARD
        .decode(value)
        .or_else(|_| URL_SAFE_NO_PAD.decode(value))
        .map_err(|_| AuthError::Protocol)?;
    key.decrypt(Oaep::new::<Sha256>(), &data)
        .map_err(|_| AuthError::Protocol)
}
fn nonce_proof(nonce: &[u8]) -> Value {
    json!({"op":"nonce_proof","nonce":URL_SAFE_NO_PAD.encode(nonce)})
}
async fn send(socket: &GatewaySocket, value: Value) -> Result<(), AuthError> {
    socket
        .send(WsFrame::Text(value.to_string()))
        .await
        .map_err(|_| AuthError::Transport)
}

/// Runs one remote-auth session. Dropping or cancelling it closes its socket.
pub async fn run(
    ws: Arc<dyn WsConnector>,
    http: Arc<dyn Http>,
    events: mpsc::Sender<AuthEvent>,
    mut stop: watch::Receiver<bool>,
) -> Result<String, AuthError> {
    if *stop.borrow() {
        return Err(AuthError::Cancelled);
    }
    let key = tokio::task::spawn_blocking(|| RsaPrivateKey::new(&mut rand::thread_rng(), 2048))
        .await
        .map_err(|_| AuthError::Protocol)?
        .map_err(|_| AuthError::Protocol)?;
    let public = RsaPublicKey::from(&key)
        .to_public_key_der()
        .map_err(|_| AuthError::Protocol)?;
    let fingerprint = URL_SAFE_NO_PAD.encode(Sha256::digest(public.as_bytes()));
    // The socket upgrade carries the desktop identity, as the Gateway's does.
    let headers: Vec<HttpHeader> = pc_identity::websocket_headers()
        .into_iter()
        .map(|(name, value)| HttpHeader {
            name: name.to_owned(),
            value,
        })
        .collect();
    let sign_in = login::LoginClient::new(http.clone());
    let conn = tokio::select! { c = ws.connect("wss://remote-auth-gateway.discord.gg/?v=2", &headers, 65536) => c.map_err(|_| AuthError::Transport)?, _ = stop.changed() => return Err(AuthError::Cancelled) };
    let mut socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
    let session = async {
        let mut deadline = Instant::now() + Duration::from_secs(30);
        let mut heartbeat = deadline;
        let mut interval = Duration::from_secs(30);
        let mut awaiting_ack = false;
        let mut stage = 0;
        loop {
            tokio::select! {
                _ = stop.changed() => return Err(AuthError::Cancelled),
                _ = sleep_until(deadline) => return Err(AuthError::Timeout),
                _ = sleep_until(heartbeat), if stage > 0 => {
                    if awaiting_ack { return Err(AuthError::Timeout); }
                    send(&socket, json!({"op":"heartbeat"})).await?;
                    awaiting_ack = true; heartbeat = Instant::now() + interval;
                },
                frame = socket.recv() => {
                    let frame = frame.ok_or(AuthError::Transport)?.map_err(|_| AuthError::Transport)?;
                    let text = match frame { WsFrame::Text(s) if s.len() <= 65536 => s, _ => return Err(AuthError::Protocol) };
                    let v: Value = serde_json::from_str(&text).map_err(|_| AuthError::Protocol)?;
                    match field(&v,"op")? {
                        "hello" if stage == 0 => {
                            let ms = v["timeout_ms"].as_u64().filter(|v| *v > 0 && *v <= 3_600_000).ok_or(AuthError::Protocol)?;
                            let hb = v["heartbeat_interval"].as_u64().filter(|v| *v > 0 && *v <= 3_600_000).ok_or(AuthError::Protocol)?;
                            deadline = Instant::now() + Duration::from_millis(ms); interval = Duration::from_millis(hb); heartbeat = Instant::now() + interval;
                            send(&socket,json!({"op":"init","encoded_public_key":STANDARD.encode(public.as_bytes())})).await?; stage = 1;
                        },
                        "heartbeat_ack" => awaiting_ack = false,
                        "nonce_proof" if stage == 1 => { let nonce = decrypt(&key,field(&v,"encrypted_nonce")?)?; send(&socket,nonce_proof(&nonce)).await?; stage = 2; },
                        "pending_remote_init" if stage == 2 => { if field(&v,"fingerprint")? != fingerprint { return Err(AuthError::Protocol); } events.send(AuthEvent::QrCode { url: format!("https://discord.com/ra/{fingerprint}") }).await.map_err(|_| AuthError::Cancelled)?; stage = 3; },
                        "pending_ticket" if stage == 3 => { let data = decrypt(&key,field(&v,"encrypted_user_payload")?)?; let data = String::from_utf8(data).map_err(|_| AuthError::Protocol)?; let username = data.splitn(4, ':').nth(3).filter(|s| !s.is_empty()).ok_or(AuthError::Protocol)?.to_owned(); events.send(AuthEvent::PendingApproval { username }).await.map_err(|_| AuthError::Cancelled)?; stage = 4; },
                        "pending_login" if stage == 4 => {
                            let ticket = field(&v,"ticket")?;
                            // The ticket is traded under the identity the session will be
                            // used with, as a password sign-in is issued under it.
                            let pre_login = sign_in.prepare_fingerprint().await;
                            let mut exchange_headers = login::identity_headers();
                            exchange_headers.push(HttpHeader { name: "Content-Type".into(), value: "application/json".into() });
                            exchange_headers.push(HttpHeader { name: "Referer".into(), value: "https://discord.com/login".into() });
                            exchange_headers.push(HttpHeader { name: "Origin".into(), value: "https://discord.com".into() });
                            if let Some(pre_login) = pre_login { exchange_headers.push(HttpHeader { name: "X-Fingerprint".into(), value: pre_login }); }
                            let req = HttpRequest { method: "POST".into(), url: "https://discord.com/api/v9/users/@me/remote-auth/login".into(), headers: exchange_headers, body: Some(json!({"ticket":ticket}).to_string().into_bytes()), timeout_ms: Some(30000), response_limit: None };
                            let response = tokio::select! { r = http.send(req) => r.map_err(|_| AuthError::Transport)?, _ = stop.changed() => return Err(AuthError::Cancelled), _ = sleep_until(deadline) => return Err(AuthError::Timeout) };
                            if response.status == 429 {
                                return Err(AuthError::RateLimited(login::retry_seconds(&response.headers, &response.body)));
                            }
                            if response.body.len() > 65536 { return Err(AuthError::Protocol); }
                            let body: Value = serde_json::from_slice(&response.body).map_err(|_| AuthError::Exchange(response.status))?;
                            if body.get("captcha_key").is_some() || body.get("captcha_sitekey").is_some() { return Err(AuthError::CaptchaRequired); }
                            if !(200..300).contains(&response.status) { return Err(AuthError::Exchange(response.status)); }
                            return String::from_utf8(decrypt(&key,field(&body,"encrypted_token")?)?).map_err(|_| AuthError::Protocol);
                        },
                        "cancel" => return Err(AuthError::Cancelled),
                        _ => return Err(AuthError::Protocol),
                    }
                }
            }
        }
    }.await;
    socket.close(1000, "session ended");
    session
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn nonce_proof_preserves_decrypted_bytes() {
        let nonce = b"nonce from server";
        let proof = nonce_proof(nonce);
        assert_eq!(
            URL_SAFE_NO_PAD
                .decode(proof["nonce"].as_str().unwrap())
                .unwrap(),
            nonce
        );
    }
}

#[cfg(test)]
mod protocol_tests {
    use super::*;
    use pc_transport::{HttpResponse, TransportError, WsConn};
    use rsa::pkcs8::DecodePublicKey;
    use std::sync::Mutex;
    struct Peer {
        input: tokio::sync::Mutex<mpsc::Receiver<WsFrame>>,
        send: mpsc::Sender<WsFrame>,
        key: Mutex<Option<RsaPublicKey>>,
        corrupt: bool,
    }
    impl Peer {
        async fn packet(&self, v: Value) {
            self.send.send(WsFrame::Text(v.to_string())).await.unwrap();
        }
        fn encrypted(&self, data: &[u8]) -> String {
            STANDARD.encode(
                self.key
                    .lock()
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .encrypt(&mut rand::thread_rng(), Oaep::new::<Sha256>(), data)
                    .unwrap(),
            )
        }
    }
    #[async_trait::async_trait]
    impl WsConn for Peer {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.input
                .lock()
                .await
                .recv()
                .await
                .ok_or(TransportError::Cancelled)
        }
        async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
            let WsFrame::Text(text) = frame else {
                panic!("expected JSON")
            };
            let v: Value = serde_json::from_str(&text).unwrap();
            match v["op"].as_str().unwrap() {
                "init" => {
                    let der = STANDARD
                        .decode(v["encoded_public_key"].as_str().unwrap())
                        .unwrap();
                    *self.key.lock().unwrap() =
                        Some(RsaPublicKey::from_public_key_der(&der).unwrap());
                    self.packet(json!({"op":"nonce_proof","encrypted_nonce":self.encrypted(b"challenge bytes")})).await;
                }
                "nonce_proof" => {
                    assert_eq!(v["nonce"], URL_SAFE_NO_PAD.encode(b"challenge bytes"));
                    let der = self
                        .key
                        .lock()
                        .unwrap()
                        .as_ref()
                        .unwrap()
                        .to_public_key_der()
                        .unwrap();
                    let fingerprint = if self.corrupt {
                        "invalid".into()
                    } else {
                        URL_SAFE_NO_PAD.encode(Sha256::digest(der.as_bytes()))
                    };
                    self.packet(json!({"op":"pending_remote_init","fingerprint":fingerprint}))
                        .await;
                    self.packet(json!({"op":"pending_ticket","encrypted_user_payload":self.encrypted(b"1:0:0:fixture")})).await;
                    self.packet(json!({"op":"pending_login","ticket":"fixture-ticket"}))
                        .await;
                }
                "heartbeat" => self.packet(json!({"op":"heartbeat_ack"})).await,
                _ => panic!("unexpected opcode"),
            }
            Ok(())
        }
        fn close(&self, _: u16, _: &str) {}
    }
    struct Connector(Arc<Peer>);
    #[async_trait::async_trait]
    impl WsConnector for Connector {
        async fn connect(
            &self,
            url: &str,
            headers: &[HttpHeader],
            limit: u32,
        ) -> Result<Arc<dyn WsConn>, TransportError> {
            assert_eq!(url, "wss://remote-auth-gateway.discord.gg/?v=2");
            assert!(
                headers
                    .iter()
                    .any(|h| h.name == "Origin" && h.value == "https://discord.com")
            );
            assert_eq!(limit, 65536);
            self.0
                .packet(json!({"op":"hello","heartbeat_interval":10000,"timeout_ms":30000}))
                .await;
            Ok(self.0.clone())
        }
    }
    struct Exchange {
        peer: Arc<Peer>,
        captcha: bool,
    }
    #[async_trait::async_trait]
    impl Http for Exchange {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // The login page's opening requests, before the ticket exchange.
            if request.url.contains("/experiments?") {
                assert_eq!(request.method, "GET");
                return Ok(HttpResponse {
                    status: 200,
                    headers: vec![],
                    body: serde_json::to_vec(&json!({"fingerprint": "fixture-fingerprint"}))
                        .unwrap(),
                });
            }
            if request.url.ends_with("/auth/location-metadata") {
                return Ok(HttpResponse {
                    status: 204,
                    headers: vec![],
                    body: vec![],
                });
            }
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/users/@me/remote-auth/login"
            );
            assert_eq!(request.method, "POST");
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "User-Agent" && h.value.contains("discord/")),
                "the exchange carries the identity the session is used with"
            );
            let body: Value = serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
            assert_eq!(body["ticket"], "fixture-ticket");
            let (status, body) = if self.captcha {
                (400, json!({"captcha_sitekey":"fixture-sitekey"}))
            } else {
                (
                    200,
                    json!({"encrypted_token":self.peer.encrypted(b"fixture-token")}),
                )
            };
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: serde_json::to_vec(&body).unwrap(),
            })
        }
    }
    async fn scenario(corrupt: bool, captcha: bool) -> (Result<String, AuthError>, Vec<AuthEvent>) {
        let (send, input) = mpsc::channel(16);
        let peer = Arc::new(Peer {
            input: tokio::sync::Mutex::new(input),
            send,
            key: Mutex::new(None),
            corrupt,
        });
        let (events, mut received) = mpsc::channel(4);
        let (_stop, receiver) = watch::channel(false);
        let result = run(
            Arc::new(Connector(peer.clone())),
            Arc::new(Exchange { peer, captcha }),
            events,
            receiver,
        )
        .await;
        let mut all = vec![];
        while let Some(event) = received.recv().await {
            all.push(event);
        }
        (result, all)
    }
    #[tokio::test]
    async fn encrypted_handshake_ticket_and_token_round_trip() {
        let (result, events) = scenario(false, false).await;
        assert_eq!(result.unwrap(), "fixture-token");
        assert!(matches!(events[0], AuthEvent::QrCode { .. }));
        assert_eq!(
            events[1],
            AuthEvent::PendingApproval {
                username: "fixture".into()
            }
        );
    }
    #[tokio::test]
    async fn fingerprint_mismatch_never_emits_qr() {
        let (result, events) = scenario(true, false).await;
        assert!(matches!(result, Err(AuthError::Protocol)));
        assert!(events.is_empty());
    }
    #[test]
    fn authentication_wait_honors_the_longest_server_deadline() {
        let headers = vec![
            HttpHeader {
                name: "Retry-After".into(),
                value: " 45.1 ".into(),
            },
            HttpHeader {
                name: "X-RateLimit-Reset-After".into(),
                value: "90".into(),
            },
        ];
        assert_eq!(login::retry_seconds(&headers, b"not-json"), 90);
        assert_eq!(
            login::retry_seconds(&headers, br#"{"retry_after":90123.1}"#),
            90124
        );
        assert_eq!(
            login::retry_seconds(&headers, br#"{"retry_after":1e12}"#),
            login::MAX_RETRY_SECONDS as u32
        );
        assert_eq!(login::retry_seconds(&[], b""), 1);
    }
    #[tokio::test]
    async fn captcha_does_not_become_a_token() {
        assert!(matches!(
            scenario(false, true).await.0,
            Err(AuthError::CaptchaRequired)
        ));
    }
    #[tokio::test]
    async fn already_cancelled_session_never_connects() {
        let (send, input) = mpsc::channel(1);
        let peer = Arc::new(Peer {
            input: tokio::sync::Mutex::new(input),
            send,
            key: Mutex::new(None),
            corrupt: false,
        });
        let (events, _) = mpsc::channel(1);
        let (_stop, receiver) = watch::channel(true);
        assert!(matches!(
            run(
                Arc::new(Connector(peer.clone())),
                Arc::new(Exchange {
                    peer,
                    captcha: false
                }),
                events,
                receiver
            )
            .await,
            Err(AuthError::Cancelled)
        ));
    }
}
