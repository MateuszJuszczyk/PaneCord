use std::sync::Arc;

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
    pub timeout_ms: Option<u32>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
}
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TransportError {
    #[error("network: {message}")]
    Network { message: String },
    #[error("timeout")]
    Timeout,
    #[error("cancelled")]
    Cancelled,
    #[error("closed {code}: {reason}")]
    Closed { code: u16, reason: String },
    #[error("message too large")]
    TooLarge,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WsFrame {
    Text(String),
    Binary(Vec<u8>),
}
/// Cumulative body bytes written for one physical HTTP request.
pub type BodyProgress = Arc<dyn Fn(u64) + Send + Sync>;

#[async_trait::async_trait]
pub trait Http: Send + Sync {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError>;
    async fn send_upload(
        &self,
        req: HttpRequest,
        _progress: BodyProgress,
    ) -> Result<HttpResponse, TransportError> {
        self.send(req).await
    }
}
#[async_trait::async_trait]
pub trait WsConnector: Send + Sync {
    async fn connect(
        &self,
        url: &str,
        headers: &[HttpHeader],
        max_message_bytes: u32,
    ) -> Result<Arc<dyn WsConn>, TransportError>;
}
#[async_trait::async_trait]
pub trait WsConn: Send + Sync {
    async fn receive(&self) -> Result<WsFrame, TransportError>;
    async fn send(&self, frame: WsFrame) -> Result<(), TransportError>;
    fn close(&self, code: u16, reason: &str);
}
mod socket;
pub use socket::{GatewaySender, GatewaySocket};
#[cfg(feature = "native")]
mod native;
#[cfg(feature = "native")]
pub use native::{NativeHttp, NativeWs};
#[cfg(feature = "chromium")]
mod chromium;
#[cfg(feature = "chromium")]
pub use chromium::{ChromiumHttp, ChromiumWs, chromium_clients};
