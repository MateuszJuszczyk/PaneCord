use crate::*;
use futures_util::{
    SinkExt, StreamExt,
    stream::{SplitSink, SplitStream},
};
use std::sync::atomic::{AtomicBool, Ordering};
use tokio::sync::Mutex;
use tokio_tungstenite::tungstenite::{
    client::IntoClientRequest,
    protocol::{CloseFrame, Message, WebSocketConfig, frame::coding::CloseCode},
};
fn err(e: impl std::fmt::Display) -> TransportError {
    TransportError::Network {
        message: e.to_string(),
    }
}
fn ws_err(e: tokio_tungstenite::tungstenite::Error) -> TransportError {
    match e {
        tokio_tungstenite::tungstenite::Error::Capacity(_) => TransportError::TooLarge,
        e => err(e),
    }
}
fn http_err(e: reqwest::Error) -> TransportError {
    if e.is_timeout() {
        TransportError::Timeout
    } else {
        err(e)
    }
}
pub struct NativeHttp(pub reqwest::Client);

impl Default for NativeHttp {
    fn default() -> Self {
        // Return redirects to the caller without replaying private headers or bodies.
        Self(
            reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .expect("failed to initialize native HTTP client"),
        )
    }
}

#[async_trait::async_trait]
impl Http for NativeHttp {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError> {
        let limit = req.body_limit();
        let mut b = self.0.request(req.method.parse().map_err(err)?, &req.url);
        if let Some(ms) = req.timeout_ms {
            b = b.timeout(std::time::Duration::from_millis(u64::from(ms)));
        }
        for h in req.headers {
            b = b.header(&h.name, &h.value);
        }
        if let Some(body) = req.body {
            b = b.body(body);
        }
        let mut r = b.send().await.map_err(http_err)?;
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
        while let Some(chunk) = r.chunk().await.map_err(http_err)? {
            append_body_chunk_limited(&mut body, &chunk, limit)?;
        }
        Ok(HttpResponse {
            status,
            headers,
            body,
        })
    }
}
pub struct NativeWs;
/// One WebSocket connection over any tungstenite stream (the rustls dialer here, the
/// Chromium dialer in `chromium.rs`), split so reads and writes never block each other.
pub(crate) struct Conn<S> {
    sink: Arc<Mutex<SplitSink<S, Message>>>,
    stream: Mutex<SplitStream<S>>,
    handle: tokio::runtime::Handle,
    closed: AtomicBool,
}
impl<S> Conn<S>
where
    S: futures_util::Stream<Item = Result<Message, tokio_tungstenite::tungstenite::Error>>
        + futures_util::Sink<Message, Error = tokio_tungstenite::tungstenite::Error>
        + Unpin,
{
    pub(crate) fn new(socket: S) -> Self {
        let (sink, stream) = socket.split();
        Self {
            sink: Arc::new(Mutex::new(sink)),
            stream: Mutex::new(stream),
            handle: tokio::runtime::Handle::current(),
            closed: AtomicBool::new(false),
        }
    }
}
#[async_trait::async_trait]
impl<S> WsConn for Conn<S>
where
    S: futures_util::Stream<Item = Result<Message, tokio_tungstenite::tungstenite::Error>>
        + futures_util::Sink<Message, Error = tokio_tungstenite::tungstenite::Error>
        + Unpin
        + Send
        + 'static,
{
    async fn receive(&self) -> Result<WsFrame, TransportError> {
        loop {
            match self.stream.lock().await.next().await {
                Some(Ok(Message::Text(s))) => return Ok(WsFrame::Text(s.to_string())),
                Some(Ok(Message::Binary(b))) => return Ok(WsFrame::Binary(b.to_vec())),
                Some(Ok(Message::Close(f))) => {
                    let (code, reason) = f
                        .map(|f| (u16::from(f.code), f.reason.to_string()))
                        .unwrap_or((1005, String::new()));
                    return Err(TransportError::Closed { code, reason });
                }
                Some(Ok(Message::Ping(_))) => {
                    self.sink.lock().await.flush().await.map_err(ws_err)?;
                }
                Some(Ok(_)) => {}
                Some(Err(e)) => return Err(ws_err(e)),
                None => {
                    return Err(TransportError::Closed {
                        code: 1006,
                        reason: String::new(),
                    });
                }
            }
        }
    }
    async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
        self.sink
            .lock()
            .await
            .send(match frame {
                WsFrame::Text(s) => Message::Text(s.into()),
                WsFrame::Binary(b) => Message::Binary(b.into()),
            })
            .await
            .map_err(ws_err)
    }
    fn close(&self, code: u16, reason: &str) {
        if self.closed.swap(true, Ordering::SeqCst) {
            return;
        }
        if let Ok(guard) = self.sink.clone().try_lock_owned() {
            let msg = Message::Close(Some(CloseFrame {
                code: CloseCode::from(code),
                reason: reason.to_owned().into(),
            }));
            self.handle.spawn(async move {
                let mut guard = guard;
                let _ = guard.send(msg).await;
            });
        }
    }
}
#[async_trait::async_trait]
impl WsConnector for NativeWs {
    async fn connect(
        &self,
        url: &str,
        headers: &[HttpHeader],
        max_message_bytes: u32,
    ) -> Result<Arc<dyn WsConn>, TransportError> {
        let mut req = url.into_client_request().map_err(err)?;
        for h in headers {
            req.headers_mut().append(
                tokio_tungstenite::tungstenite::http::header::HeaderName::from_bytes(
                    h.name.as_bytes(),
                )
                .map_err(err)?,
                h.value.parse().map_err(err)?,
            );
        }
        let config = WebSocketConfig::default().max_message_size(Some(max_message_bytes as usize));
        let (socket, _) = tokio_tungstenite::connect_async_with_config(req, Some(config), false)
            .await
            .map_err(ws_err)?;
        Ok(Arc::new(Conn::new(socket)))
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    #[ignore]
    async fn gateway_hello() {
        let conn = NativeWs
            .connect(
                "wss://gateway.discord.gg/?v=9&encoding=json",
                &[],
                1024 * 1024,
            )
            .await
            .unwrap();
        match conn.receive().await.unwrap() {
            WsFrame::Text(s) => assert!(s.contains("heartbeat_interval")),
            other => panic!("unexpected: {other:?}"),
        }
        conn.close(4000, "");
    }
}
