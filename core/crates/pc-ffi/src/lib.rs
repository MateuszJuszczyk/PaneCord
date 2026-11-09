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
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Resuming,
    Reconnecting,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Badge {
    pub channel_or_guild: u64,
    pub unread: bool,
    pub mentions: u32,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MessageView {
    pub id: u64,
    pub channel_id: u64,
    pub author_id: u64,
    pub author_name: String,
    pub content: String,
    pub timestamp_ms: i64,
    pub edited: bool,
    pub nonce: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MessageOp {
    Upsert { message: MessageView },
    Remove { id: u64 },
    PendingResolved { nonce: String, message: MessageView },
    PendingFailed { nonce: String, error: String },
    WindowReplaced,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Change {
    Reset,
    Connection { state: ConnectionState },
    GuildListInvalidated,
    ChannelListInvalidated { guild: Option<u64> },
    Badges { entries: Vec<Badge> },
    Messages { channel: u64, ops: Vec<MessageOp> },
    Typing { channel: u64, users: Vec<u64> },
    TokenRefreshed { token: String },
    SessionInvalid { reason: String },
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChangeBatch {
    pub epoch: u32,
    pub seq: u64,
    pub changes: Vec<Change>,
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
    hub: Arc<pc_store::ChangeHub>,
    http: Arc<dyn pc_transport::Http>,
    _ws: Arc<dyn pc_transport::WsConnector>,
}
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    #[uniffi::constructor]
    pub fn new(
        config: ClientConfig,
        http: Arc<dyn HttpTransport>,
        ws: Arc<dyn WsTransport>,
    ) -> Arc<Self> {
        Arc::new(Self {
            _config: config,
            hub: Arc::new(pc_store::ChangeHub::default()),
            http: Arc::new(ForeignHttp(http)),
            _ws: Arc::new(ForeignWs(ws)),
        })
    }
    pub fn start(&self, _token: String) {
        // TODO: start the gateway.
        self.hub.push(pc_store::Change::Connection {
            state: pc_store::ConnectionState::Connecting,
        });
        self.hub.push(pc_store::Change::Connection {
            state: pc_store::ConnectionState::Disconnected,
        });
    }
    pub async fn next_changes(&self) -> Option<ChangeBatch> {
        let hub = self.hub.clone();
        rt().spawn(async move { hub.next().await.map(Into::into) })
            .await
            .ok()
            .flatten()
    }
    pub async fn shutdown(&self, _logout: bool) {
        let hub = self.hub.clone();
        let _ = rt().spawn(async move { hub.shutdown() }).await;
    }
    pub fn system_event(&self, event: SystemEvent) {
        tracing::info!(?event, "system event");
    }
    pub fn version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_owned()
    }
    pub async fn debug_http_status(&self, url: String) -> Result<u16, CoreError> {
        let http = self.http.clone();
        rt().spawn(async move {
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
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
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
        client.start("token".into());
        assert!(matches!(
            client.next_changes().await.unwrap().changes[0],
            Change::Connection { .. }
        ));
        client.shutdown(false).await;
        assert!(client.next_changes().await.is_none());
    }
}

#[derive(Debug, uniffi::Enum)]
pub enum SystemEvent {
    DidWake,
    WillSleep,
    NetworkChanged,
    AppActive,
}

#[uniffi::export]
pub fn init_logging(dir: String) {
    static GUARD: OnceLock<tracing_appender::non_blocking::WorkerGuard> = OnceLock::new();
    GUARD.get_or_init(|| {
        let appender = tracing_appender::rolling::daily(dir, "panecord.log");
        let (writer, guard) = tracing_appender::non_blocking(appender);
        let _ = tracing_subscriber::fmt().with_writer(writer).try_init();
        guard
    });
}
impl From<pc_store::Badge> for Badge {
    fn from(v: pc_store::Badge) -> Self {
        Self {
            channel_or_guild: v.channel_or_guild,
            unread: v.unread,
            mentions: v.mentions,
        }
    }
}
impl From<pc_store::MessageView> for MessageView {
    fn from(v: pc_store::MessageView) -> Self {
        Self {
            id: v.id,
            channel_id: v.channel_id,
            author_id: v.author_id,
            author_name: v.author_name,
            content: v.content,
            timestamp_ms: v.timestamp_ms,
            edited: v.edited,
            nonce: v.nonce,
        }
    }
}
impl From<pc_store::ChangeBatch> for ChangeBatch {
    fn from(v: pc_store::ChangeBatch) -> Self {
        Self {
            epoch: v.epoch,
            seq: v.seq,
            changes: v.changes.into_iter().map(Into::into).collect(),
        }
    }
}
impl From<pc_store::ConnectionState> for ConnectionState {
    fn from(v: pc_store::ConnectionState) -> Self {
        match v {
            pc_store::ConnectionState::Disconnected => Self::Disconnected,
            pc_store::ConnectionState::Connecting => Self::Connecting,
            pc_store::ConnectionState::Connected => Self::Connected,
            pc_store::ConnectionState::Resuming => Self::Resuming,
            pc_store::ConnectionState::Reconnecting => Self::Reconnecting,
        }
    }
}
impl From<pc_store::MessageOp> for MessageOp {
    fn from(v: pc_store::MessageOp) -> Self {
        match v {
            pc_store::MessageOp::Upsert { message } => Self::Upsert {
                message: message.into(),
            },
            pc_store::MessageOp::Remove { id } => Self::Remove { id },
            pc_store::MessageOp::PendingResolved { nonce, message } => Self::PendingResolved {
                nonce,
                message: message.into(),
            },
            pc_store::MessageOp::PendingFailed { nonce, error } => {
                Self::PendingFailed { nonce, error }
            }
            pc_store::MessageOp::WindowReplaced => Self::WindowReplaced,
        }
    }
}
impl From<pc_store::Change> for Change {
    fn from(v: pc_store::Change) -> Self {
        match v {
            pc_store::Change::Reset => Self::Reset,
            pc_store::Change::Connection { state } => Self::Connection {
                state: state.into(),
            },
            pc_store::Change::GuildListInvalidated => Self::GuildListInvalidated,
            pc_store::Change::ChannelListInvalidated { guild } => {
                Self::ChannelListInvalidated { guild }
            }
            pc_store::Change::Badges { entries } => Self::Badges {
                entries: entries.into_iter().map(Into::into).collect(),
            },
            pc_store::Change::Messages { channel, ops } => Self::Messages {
                channel,
                ops: ops.into_iter().map(Into::into).collect(),
            },
            pc_store::Change::Typing { channel, users } => Self::Typing { channel, users },
            pc_store::Change::TokenRefreshed { token } => Self::TokenRefreshed { token },
            pc_store::Change::SessionInvalid { reason } => Self::SessionInvalid { reason },
        }
    }
}
