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
#[derive(uniffi::Object)]
pub struct PaneClient {
    _config: ClientConfig,
    sink: Arc<dyn EventSink>,
    http: Arc<dyn HttpTransport>,
    _ws: Arc<dyn WsTransport>,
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
            http,
            _ws: ws,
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
            .send(HttpRequest {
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
