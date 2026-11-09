use std::sync::{Arc, OnceLock};
static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
fn rt() -> &'static tokio::runtime::Runtime {
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(3)
            .thread_name("panecord-core")
            .enable_all()
            .build()
            .unwrap()
    })
}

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
    pub timeout_ms: Option<u32>,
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
#[derive(uniffi::Enum)]
pub enum WsFrame {
    Text { text: String },
    Binary { data: Vec<u8> },
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum TransportError {
    #[error("network: {message}")]
    Network { message: String },
    #[error("timeout")]
    Timeout,
    #[error("cancelled")]
    Cancelled,
    #[error("closed {code}: {reason}")]
    Closed { code: u16, reason: String },
    #[error("too large")]
    TooLarge,
}
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Network {
            message: e.to_string(),
        }
    }
}
impl From<TransportError> for pc_transport::TransportError {
    fn from(e: TransportError) -> Self {
        match e {
            TransportError::Network { message } => Self::Network { message },
            TransportError::Timeout => Self::Timeout,
            TransportError::Cancelled => Self::Cancelled,
            TransportError::Closed { code, reason } => Self::Closed { code, reason },
            TransportError::TooLarge => Self::TooLarge,
        }
    }
}
impl From<pc_transport::TransportError> for TransportError {
    fn from(e: pc_transport::TransportError) -> Self {
        match e {
            pc_transport::TransportError::Network { message } => Self::Network { message },
            pc_transport::TransportError::Timeout => Self::Timeout,
            pc_transport::TransportError::Cancelled => Self::Cancelled,
            pc_transport::TransportError::Closed { code, reason } => Self::Closed { code, reason },
            pc_transport::TransportError::TooLarge => Self::TooLarge,
        }
    }
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("http {status}: {message}")]
    Http {
        status: u16,
        code: Option<u32>,
        message: String,
    },
    #[error("rate limited")]
    RateLimited { retry_after_ms: u64, global: bool },
    #[error("captcha required")]
    CaptchaRequired {
        sitekey: String,
        rqdata: Option<String>,
        rqtoken: Option<String>,
    },
    #[error("auth invalid")]
    AuthInvalid,
    #[error("network: {message}")]
    Network { message: String },
    #[error("cancelled")]
    Cancelled,
    #[error("invalid state: {message}")]
    InvalidState { message: String },
    #[error("not implemented")]
    NotImplemented,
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
    async fn receive(&self) -> Result<WsFrame, TransportError>;
    async fn send(&self, frame: WsFrame) -> Result<(), TransportError>;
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
        max_message_bytes: u32,
    ) -> Result<Arc<WsConnectionHandle>, TransportError>;
}

pub struct ForeignHttp(pub Arc<dyn HttpTransport>);
pub struct ForeignWs(pub Arc<dyn WsTransport>);
struct ForeignConn(Arc<dyn WsConnection>);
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
                timeout_ms: req.timeout_ms,
            })
            .await
            .map_err(pc_transport::TransportError::from)?;
        Ok(pc_transport::HttpResponse {
            status: r.status,
            headers: r.headers.into_iter().map(Into::into).collect(),
            body: r.body,
        })
    }
}
#[async_trait::async_trait]
impl pc_transport::WsConn for ForeignConn {
    async fn receive(&self) -> Result<pc_transport::WsFrame, pc_transport::TransportError> {
        Ok(match self.0.receive().await? {
            WsFrame::Text { text } => pc_transport::WsFrame::Text(text),
            WsFrame::Binary { data } => pc_transport::WsFrame::Binary(data),
        })
    }
    async fn send(&self, frame: pc_transport::WsFrame) -> Result<(), pc_transport::TransportError> {
        self.0
            .send(match frame {
                pc_transport::WsFrame::Text(text) => WsFrame::Text { text },
                pc_transport::WsFrame::Binary(data) => WsFrame::Binary { data },
            })
            .await
            .map_err(Into::into)
    }
    fn close(&self, code: u16, reason: &str) {
        self.0.close(code, reason.to_owned());
    }
}
#[async_trait::async_trait]
impl pc_transport::WsConnector for ForeignWs {
    async fn connect(
        &self,
        url: &str,
        headers: &[pc_transport::HttpHeader],
        max_message_bytes: u32,
    ) -> Result<Arc<dyn pc_transport::WsConn>, pc_transport::TransportError> {
        let h = self
            .0
            .connect(
                url.to_owned(),
                headers.iter().cloned().map(Into::into).collect(),
                max_message_bytes,
            )
            .await?;
        Ok(Arc::new(ForeignConn(h.connection.clone())))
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
        let sink = self.sink.clone();
        let http = self.http.clone();
        rt().spawn(async move {
            sink.on_change(StoreChange::Log {
                level: LogLevel::Debug,
                message: format!("GET {url}"),
            });
            http.send(pc_transport::HttpRequest {
                method: "GET".into(),
                url,
                headers: vec![],
                body: None,
                timeout_ms: None,
            })
            .await
            .map(|r| r.status)
            .map_err(|e| CoreError::Network {
                message: e.to_string(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn login(&self, _login: String, _password: String) -> Result<(), CoreError> {
        rt().spawn(async move { Err(CoreError::NotImplemented) })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn connect(&self, _token: String) -> Result<(), CoreError> {
        rt().spawn(async move { Err(CoreError::NotImplemented) })
            .await
            .map_err(|_| CoreError::Cancelled)?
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
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Err(TransportError::Closed {
                code: 1006,
                reason: "fake".into(),
            })
        }
    }
    struct Script(std::sync::Mutex<std::collections::VecDeque<WsFrame>>);
    #[async_trait::async_trait]
    impl WsConnection for Script {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.0
                .lock()
                .unwrap()
                .pop_front()
                .ok_or(TransportError::Cancelled)
        }
        async fn send(&self, _: WsFrame) -> Result<(), TransportError> {
            Ok(())
        }
        fn close(&self, _: u16, _: String) {}
    }
    struct ScriptTransport;
    #[async_trait::async_trait]
    impl WsTransport for ScriptTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Ok(WsConnectionHandle::new(Arc::new(Script(
                std::sync::Mutex::new(
                    [
                        WsFrame::Text { text: "one".into() },
                        WsFrame::Binary { data: vec![2] },
                    ]
                    .into(),
                ),
            ))))
        }
    }
    #[tokio::test]
    async fn foreign_socket_order() {
        use pc_transport::WsConnector;
        let conn = ForeignWs(Arc::new(ScriptTransport))
            .connect("ws://test", &[], 1024)
            .await
            .unwrap();
        let mut socket =
            pc_transport::GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        assert_eq!(
            socket.recv().await.unwrap().unwrap(),
            pc_transport::WsFrame::Text("one".into())
        );
        assert_eq!(
            socket.recv().await.unwrap().unwrap(),
            pc_transport::WsFrame::Binary(vec![2])
        );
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
