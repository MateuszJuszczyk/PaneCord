//! The HTTP and WebSocket transports under the FFI bridge.
//!
//! The Swift factory uses Chromium for Discord REST, uploads and WebSockets,
//! with URLSession for other uploads. Other HTTP requests use the plain client.
//! The whole pair uses URLSession if the proxy cannot be expressed as a URL or
//! Chromium construction fails. With no manual proxy, wreq uses system settings
//! and environment variables but does not evaluate PAC. Voice media travels
//! separately. The native transports also serve tests and non-desktop builds.
//!
//! Responses are collected through a shared bounded buffer, which enforces
//! the operation budget while reading (after decompression), with or without a
//! Content-Length.
use std::sync::Arc;

/// Upper bound for one collected HTTP response body, enforced during the read.
/// REST answers here are JSON metadata; media bytes take other paths. The bound
/// is a fallback for operations without a smaller parser budget.
pub const MAX_HTTP_BODY_BYTES: usize = 64 * 1024 * 1024;

#[cfg(any(feature = "native", test))]
fn append_body_chunk_limited(
    body: &mut Vec<u8>,
    chunk: &[u8],
    limit: usize,
) -> Result<(), TransportError> {
    if chunk.len() > limit.saturating_sub(body.len()) {
        return Err(TransportError::TooLarge);
    }
    body.extend_from_slice(chunk);
    Ok(())
}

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
    /// Maximum decompressed response size in bytes. This never raises the global cap.
    pub response_limit: Option<u32>,
}

impl HttpRequest {
    pub fn body_limit(&self) -> usize {
        self.response_limit.map_or(MAX_HTTP_BODY_BYTES, |n| {
            (n as usize).min(MAX_HTTP_BODY_BYTES)
        })
    }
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
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_body_at_the_budget_passes_and_one_byte_over_is_refused() {
        let mut body = Vec::new();
        append_body_chunk_limited(&mut body, &[1, 2, 3], 3).unwrap();
        assert_eq!(body, vec![1, 2, 3]);
        assert_eq!(
            append_body_chunk_limited(&mut body, &[4], 3),
            Err(TransportError::TooLarge)
        );
        // The refused chunk changed nothing.
        assert_eq!(body, vec![1, 2, 3]);
        // A single chunk larger than the whole budget is refused too.
        let mut empty = Vec::new();
        assert_eq!(
            append_body_chunk_limited(&mut empty, &[0; 4], 3),
            Err(TransportError::TooLarge)
        );
        assert!(empty.is_empty());
    }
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
