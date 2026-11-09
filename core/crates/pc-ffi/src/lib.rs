use std::sync::Arc;
use tokio::sync::mpsc;

uniffi::setup_scaffolding!();

#[derive(Clone, uniffi::Record)]
pub struct HttpHeader {
    pub name: String,
    pub value: String,
}
#[derive(uniffi::Record)]
pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<HttpHeader>,
    pub body: Option<Vec<u8>>,
}
#[derive(uniffi::Record)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
}
#[derive(uniffi::Record)]
pub struct ClientConfig {
    pub locale: String,
    pub cache_dir: String,
}
#[derive(Clone, uniffi::Enum)]
pub enum ConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
}
#[derive(Clone, uniffi::Enum)]
pub enum LogLevel {
    Debug,
    Info,
    Warn,
    Error,
}
#[derive(uniffi::Enum)]
pub enum StoreChange {
    ConnectionStateChanged { state: ConnectionState },
    Ready,
    GuildsChanged,
    ChannelsChanged { guild_id: u64 },
    MessagesChanged { channel_id: u64 },
    Log { level: LogLevel, message: String },
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum TransportError {
    #[error("network: {message}")]
    Network { message: String },
    #[error("closed")]
    Closed,
    #[error("unexpected: {message}")]
    Unexpected { message: String },
}
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Unexpected {
            message: error.to_string(),
        }
    }
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("not implemented")]
    NotImplemented,
    #[error("transport: {message}")]
    Transport { message: String },
    #[error("invalid state: {message}")]
    InvalidState { message: String },
}
#[uniffi::export(foreign)]
pub trait EventSink: Send + Sync {
    fn on_change(&self, change: StoreChange);
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError>;
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait WsConnection: Send + Sync {
    async fn send_text(&self, text: String) -> Result<(), TransportError>;
    async fn send_binary(&self, data: Vec<u8>) -> Result<(), TransportError>;
    fn close(&self, code: u16, reason: String);
}
#[derive(uniffi::Object)]
pub struct WsConnectionHandle {
    pub connection: Arc<dyn WsConnection>,
}
#[uniffi::export]
impl WsConnectionHandle {
    #[uniffi::constructor]
    pub fn new(connection: Arc<dyn WsConnection>) -> Arc<Self> {
        Arc::new(Self { connection })
    }
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait WsTransport: Send + Sync {
    async fn connect(
        &self,
        url: String,
        headers: Vec<HttpHeader>,
        listener: Arc<WsListener>,
    ) -> Result<Arc<WsConnectionHandle>, TransportError>;
}

pub enum WsEvent {
    Text(String),
    Binary(Vec<u8>),
    Close(u16, String),
    Error(String),
}
#[derive(uniffi::Object)]
pub struct WsListener {
    sender: mpsc::UnboundedSender<WsEvent>,
}
impl WsListener {
    pub fn channel() -> (Arc<Self>, mpsc::UnboundedReceiver<WsEvent>) {
        let (sender, receiver) = mpsc::unbounded_channel();
        (Arc::new(Self { sender }), receiver)
    }
}
#[uniffi::export]
impl WsListener {
    pub fn on_text(&self, text: String) {
        let _ = self.sender.send(WsEvent::Text(text));
    }
    pub fn on_binary(&self, data: Vec<u8>) {
        let _ = self.sender.send(WsEvent::Binary(data));
    }
    pub fn on_close(&self, code: u16, reason: String) {
        let _ = self.sender.send(WsEvent::Close(code, reason));
    }
    pub fn on_error(&self, message: String) {
        let _ = self.sender.send(WsEvent::Error(message));
    }
}
pub struct ForeignHttp(pub Arc<dyn HttpTransport>);
pub struct ForeignWs(pub Arc<dyn WsTransport>);
struct ForeignSink(Arc<WsConnectionHandle>);
impl From<pc_transport::HttpHeader> for HttpHeader {
    fn from(h: pc_transport::HttpHeader) -> Self {
        Self {
            name: h.name,
            value: h.value,
        }
    }
}
impl From<HttpHeader> for pc_transport::HttpHeader {
    fn from(h: HttpHeader) -> Self {
        Self {
            name: h.name,
            value: h.value,
        }
    }
}
#[async_trait::async_trait]
impl pc_transport::Http for ForeignHttp {
    async fn send(
        &self,
        req: pc_transport::HttpRequest,
    ) -> Result<pc_transport::HttpResponse, pc_transport::TransportError> {
        let r = self
            .0
            .send(HttpRequest {
                method: req.method,
                url: req.url,
                headers: req.headers.into_iter().map(Into::into).collect(),
                body: req.body,
            })
            .await
            .map_err(|e| pc_transport::TransportError(e.to_string()))?;
        Ok(pc_transport::HttpResponse {
            status: r.status,
            headers: r.headers.into_iter().map(Into::into).collect(),
            body: r.body,
        })
    }
}
#[async_trait::async_trait]
impl pc_transport::WsSink for ForeignSink {
    async fn send(&self, msg: pc_transport::WsMessage) -> Result<(), pc_transport::TransportError> {
        match msg {
            pc_transport::WsMessage::Text(s) => self.0.connection.send_text(s).await,
            pc_transport::WsMessage::Binary(b) => self.0.connection.send_binary(b).await,
        }
        .map_err(|e| pc_transport::TransportError(e.to_string()))
    }
    fn close(&self, code: u16, reason: &str) {
        self.0.connection.close(code, reason.to_owned());
    }
}
#[async_trait::async_trait]
impl pc_transport::WsConnector for ForeignWs {
    async fn connect(
        &self,
        url: &str,
        headers: &[pc_transport::HttpHeader],
    ) -> Result<
        (
            Arc<dyn pc_transport::WsSink>,
            mpsc::UnboundedReceiver<pc_transport::WsEvent>,
        ),
        pc_transport::TransportError,
    > {
        let (listener, mut rx) = WsListener::channel();
        let handle = self
            .0
            .connect(
                url.to_owned(),
                headers.iter().cloned().map(Into::into).collect(),
                listener,
            )
            .await
            .map_err(|e| pc_transport::TransportError(e.to_string()))?;
        let (tx, out) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            while let Some(event) = rx.recv().await {
                let event = match event {
                    WsEvent::Text(s) => {
                        pc_transport::WsEvent::Message(pc_transport::WsMessage::Text(s))
                    }
                    WsEvent::Binary(b) => {
                        pc_transport::WsEvent::Message(pc_transport::WsMessage::Binary(b))
                    }
                    WsEvent::Close(code, reason) => pc_transport::WsEvent::Closed { code, reason },
                    WsEvent::Error(e) => pc_transport::WsEvent::Error(e),
                };
                if tx.send(event).is_err() {
                    break;
                }
            }
        });
        Ok((Arc::new(ForeignSink(handle)), out))
    }
}
#[derive(uniffi::Object)]
pub struct PaneClient {
    _config: ClientConfig,
    sink: Arc<dyn EventSink>,
    http: Arc<dyn pc_transport::Http>,
    _ws: Arc<dyn pc_transport::WsConnector>,
}
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    #[uniffi::constructor]
    pub fn new(
        config: ClientConfig,
        sink: Arc<dyn EventSink>,
        http: Arc<dyn HttpTransport>,
        ws: Arc<dyn WsTransport>,
    ) -> Arc<Self> {
        Arc::new(Self {
            _config: config,
            sink,
            http: Arc::new(ForeignHttp(http)),
            _ws: Arc::new(ForeignWs(ws)),
        })
    }
    pub fn version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_owned()
    }
    pub async fn debug_http_status(&self, url: String) -> Result<u16, CoreError> {
        self.sink.on_change(StoreChange::Log {
            level: LogLevel::Debug,
            message: format!("GET {url}"),
        });
        self.http
            .send(pc_transport::HttpRequest {
                method: "GET".into(),
                url,
                headers: vec![],
                body: None,
            })
            .await
            .map(|response| response.status)
            .map_err(|error| CoreError::Transport {
                message: error.to_string(),
            })
    }
    pub async fn login(&self, _login: String, _password: String) -> Result<(), CoreError> {
        Err(CoreError::NotImplemented)
    }
    pub async fn connect(&self, _token: String) -> Result<(), CoreError> {
        Err(CoreError::NotImplemented)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    #[derive(Default)]
    struct Sink(Mutex<Vec<StoreChange>>);
    impl EventSink for Sink {
        fn on_change(&self, change: StoreChange) {
            self.0.lock().unwrap().push(change);
        }
    }
    struct Http;
    #[async_trait::async_trait]
    impl HttpTransport for Http {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    struct Ws;
    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: Arc<WsListener>,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Err(TransportError::Closed)
        }
    }
    #[tokio::test]
    async fn client_status() {
        let sink = Arc::new(Sink::default());
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            sink.clone(),
            Arc::new(Http),
            Arc::new(Ws),
        );
        assert!(!client.version().is_empty());
        assert_eq!(
            client
                .debug_http_status("https://example.com".into())
                .await
                .unwrap(),
            204
        );
        assert!(
            sink.0
                .lock()
                .unwrap()
                .iter()
                .any(|change| matches!(change, StoreChange::Log { .. }))
        );
    }
}
