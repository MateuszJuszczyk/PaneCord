use std::sync::Arc;
use tokio::sync::mpsc;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HttpHeader {
    pub name: String,
    pub value: String,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<HttpHeader>,
    pub body: Option<Vec<u8>>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
}
#[derive(Debug, thiserror::Error)]
#[error("{0}")]
pub struct TransportError(pub String);
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WsMessage {
    Text(String),
    Binary(Vec<u8>),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WsEvent {
    Message(WsMessage),
    Closed { code: u16, reason: String },
    Error(String),
}
#[async_trait::async_trait]
pub trait Http: Send + Sync {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError>;
}
#[async_trait::async_trait]
pub trait WsConnector: Send + Sync {
    async fn connect(
        &self,
        url: &str,
        headers: &[HttpHeader],
    ) -> Result<(Arc<dyn WsSink>, mpsc::UnboundedReceiver<WsEvent>), TransportError>;
}
#[async_trait::async_trait]
pub trait WsSink: Send + Sync {
    async fn send(&self, msg: WsMessage) -> Result<(), TransportError>;
    fn close(&self, code: u16, reason: &str);
}

#[cfg(feature = "native")]
mod native {
    use super::*;
    use futures_util::{SinkExt, StreamExt};
    use tokio_tungstenite::tungstenite::{
        client::IntoClientRequest,
        protocol::{CloseFrame, Message, frame::coding::CloseCode},
    };
    fn err(e: impl std::fmt::Display) -> TransportError {
        TransportError(e.to_string())
    }
    #[derive(Default)]
    pub struct NativeHttp(pub reqwest::Client);
    #[async_trait::async_trait]
    impl Http for NativeHttp {
        async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError> {
            let mut builder = self.0.request(req.method.parse().map_err(err)?, &req.url);
            for h in req.headers {
                builder = builder.header(&h.name, &h.value);
            }
            if let Some(body) = req.body {
                builder = builder.body(body);
            }
            let response = builder.send().await.map_err(err)?;
            let status = response.status().as_u16();
            let headers = response
                .headers()
                .iter()
                .map(|(n, v)| HttpHeader {
                    name: n.to_string(),
                    value: String::from_utf8_lossy(v.as_bytes()).into_owned(),
                })
                .collect();
            Ok(HttpResponse {
                status,
                headers,
                body: response.bytes().await.map_err(err)?.to_vec(),
            })
        }
    }
    pub struct NativeWs;
    struct Sink(mpsc::UnboundedSender<Message>);
    #[async_trait::async_trait]
    impl WsSink for Sink {
        async fn send(&self, msg: WsMessage) -> Result<(), TransportError> {
            self.0
                .send(match msg {
                    WsMessage::Text(s) => Message::Text(s.into()),
                    WsMessage::Binary(b) => Message::Binary(b.into()),
                })
                .map_err(err)
        }
        fn close(&self, code: u16, reason: &str) {
            let _ = self.0.send(Message::Close(Some(CloseFrame {
                code: CloseCode::from(code),
                reason: reason.to_owned().into(),
            })));
        }
    }
    #[async_trait::async_trait]
    impl WsConnector for NativeWs {
        async fn connect(
            &self,
            url: &str,
            headers: &[HttpHeader],
        ) -> Result<(Arc<dyn WsSink>, mpsc::UnboundedReceiver<WsEvent>), TransportError> {
            let mut request = url.into_client_request().map_err(err)?;
            for h in headers {
                request.headers_mut().append(
                    tokio_tungstenite::tungstenite::http::header::HeaderName::from_bytes(
                        h.name.as_bytes(),
                    )
                    .map_err(err)?,
                    h.value.parse().map_err(err)?,
                );
            }
            let (socket, _) = tokio_tungstenite::connect_async(request)
                .await
                .map_err(err)?;
            let (mut writer, mut reader) = socket.split();
            let (tx, mut rx) = mpsc::unbounded_channel::<Message>();
            let (events, receiver) = mpsc::unbounded_channel();
            tokio::spawn(async move {
                while let Some(msg) = rx.recv().await {
                    let close = msg.is_close();
                    if writer.send(msg).await.is_err() || close {
                        break;
                    }
                }
            });
            tokio::spawn(async move {
                while let Some(item) = reader.next().await {
                    let event = match item {
                        Ok(Message::Text(s)) => {
                            Some(WsEvent::Message(WsMessage::Text(s.to_string())))
                        }
                        Ok(Message::Binary(b)) => {
                            Some(WsEvent::Message(WsMessage::Binary(b.to_vec())))
                        }
                        Ok(Message::Close(frame)) => {
                            let (code, reason) = frame
                                .map(|f| (u16::from(f.code), f.reason.to_string()))
                                .unwrap_or((1005, String::new()));
                            Some(WsEvent::Closed { code, reason })
                        }
                        Err(e) => Some(WsEvent::Error(e.to_string())),
                        _ => None,
                    };
                    if let Some(event) = event
                        && events.send(event).is_err()
                    {
                        break;
                    }
                }
            });
            Ok((Arc::new(Sink(tx)), receiver))
        }
    }
}
#[cfg(feature = "native")]
pub use native::{NativeHttp, NativeWs};

#[cfg(all(test, feature = "native"))]
mod tests {
    use super::*;
    #[test]
    fn message_types_preserve_payloads() {
        let text = WsMessage::Text("hello".into());
        assert_eq!(WsEvent::Message(text.clone()), WsEvent::Message(text));
        assert_eq!(
            WsMessage::Binary(vec![0, 255]),
            WsMessage::Binary(vec![0, 255])
        );
    }
    #[tokio::test]
    #[ignore]
    async fn gateway_hello() {
        let (sink, mut events) = NativeWs
            .connect("wss://gateway.discord.gg/?v=9&encoding=json", &[])
            .await
            .unwrap();
        match events.recv().await.unwrap() {
            WsEvent::Message(WsMessage::Text(text)) => assert!(text.contains("heartbeat_interval")),
            other => panic!("unexpected event: {other:?}"),
        }
        sink.close(4000, "");
    }
}
