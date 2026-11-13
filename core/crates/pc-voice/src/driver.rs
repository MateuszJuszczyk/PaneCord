//! Transport boundaries for a voice session. These primitives do not establish
//! media readiness or implement a session driver by themselves.
use std::{fmt, net::SocketAddr, time::Duration};

pub const MAX_DISCOVERY_TIME: Duration = Duration::from_secs(10);
pub const MAX_FOREIGN_DATAGRAMS: usize = 16;

use crate::packet::{self, DiscoveryResponse};
use pc_transport::TransportError;
use tokio::time::timeout;
use url::Url;

/// Parse an endpoint received from the main gateway. Only Discord-controlled
/// voice domains are accepted before any credentials can be sent to it.
pub fn voice_url(endpoint: &str) -> Result<Url, DriverError> {
    if endpoint.is_empty()
        || endpoint.len() > 255
        || endpoint
            .bytes()
            .any(|b| b.is_ascii_whitespace() || b.is_ascii_control())
        || endpoint.contains(['/', '?', '#', '@', '\\'])
    {
        return Err(DriverError::Endpoint);
    }
    let mut url = Url::parse(&format!("wss://{endpoint}/")).map_err(|_| DriverError::Endpoint)?;
    let host = url.host_str().ok_or(DriverError::Endpoint)?;
    if !(host.ends_with(".discord.media") || host.ends_with(".discord.gg")) || url.port() == Some(0)
    {
        return Err(DriverError::Endpoint);
    }
    url.query_pairs_mut().append_pair("v", "8");
    Ok(url)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DriverError {
    Endpoint,
    Transport(TransportError),
    Discovery,
    Timeout,
    DaveFrame,
}

/// A datagram socket already bound by the caller. The returned source address
/// must be the actual source of the received datagram, not an assumed peer.
#[async_trait::async_trait]
pub trait Datagram: Send + Sync {
    async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError>;
    async fn recv_from(&self, data: &mut [u8]) -> Result<(usize, SocketAddr), TransportError>;
}

/// One bounded discovery exchange. Dropping the future cancels the exchange;
/// callers must not reuse its socket concurrently with another generation.
pub async fn discover(
    socket: &dyn Datagram,
    peer: SocketAddr,
    ssrc: u32,
    deadline: Duration,
) -> Result<DiscoveryResponse, DriverError> {
    if peer.port() == 0 || deadline.is_zero() {
        return Err(DriverError::Discovery);
    }
    timeout(deadline.min(MAX_DISCOVERY_TIME), async {
        let request = packet::discovery_request(ssrc);
        let written = socket
            .send_to(&request, peer)
            .await
            .map_err(DriverError::Transport)?;
        if written != request.len() {
            return Err(DriverError::Discovery);
        }
        // A full UDP receive buffer prevents an oversized datagram from being
        // mistaken for a valid truncated discovery response.
        let mut response = vec![0; packet::MAX_PACKET_SIZE];
        let mut foreign = 0;
        loop {
            let (length, source) = socket
                .recv_from(&mut response)
                .await
                .map_err(DriverError::Transport)?;
            if length > response.len() {
                return Err(DriverError::Discovery);
            }
            if source != peer {
                foreign += 1;
                if foreign >= MAX_FOREIGN_DATAGRAMS {
                    return Err(DriverError::Discovery);
                }
                continue;
            }
            return packet::discovery_response(&response[..length], ssrc)
                .map_err(|_| DriverError::Discovery);
        }
    })
    .await
    .map_err(|_| DriverError::Timeout)?
}

/// An opaque, ordered binary envelope for the real DAVE adapter. No binary
/// opcode is interpreted here as evidence that media encryption is ready.
#[derive(Clone, PartialEq, Eq)]
pub struct DaveEnvelope(Vec<u8>);
impl fmt::Debug for DaveEnvelope {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DaveEnvelope")
            .field("len", &self.0.len())
            .finish()
    }
}
impl DaveEnvelope {
    pub const MAX_SIZE: usize = 64 * 1024;
    pub fn new(bytes: Vec<u8>) -> Result<Self, DriverError> {
        if bytes.is_empty() || bytes.len() > Self::MAX_SIZE {
            return Err(DriverError::DaveFrame);
        }
        Ok(Self(bytes))
    }
    pub fn as_bytes(&self) -> &[u8] {
        &self.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    struct Fake {
        sent: Mutex<Vec<(Vec<u8>, SocketAddr)>>,
        response: Mutex<Option<(Vec<u8>, SocketAddr)>>,
        partial: bool,
    }
    #[async_trait::async_trait]
    impl Datagram for Fake {
        async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError> {
            self.sent.lock().unwrap().push((data.to_vec(), peer));
            Ok(if self.partial { 1 } else { data.len() })
        }
        async fn recv_from(&self, data: &mut [u8]) -> Result<(usize, SocketAddr), TransportError> {
            let result = self.response.lock().unwrap().take();
            match result {
                Some((bytes, peer)) => {
                    data[..bytes.len()].copy_from_slice(&bytes);
                    Ok((bytes.len(), peer))
                }
                None => std::future::pending().await,
            }
        }
    }
    #[test]
    fn endpoint_rejects_injection_and_untrusted_hosts() {
        assert_eq!(
            voice_url("abc.discord.media:443").unwrap().as_str(),
            "wss://abc.discord.media/?v=8"
        );
        for bad in [
            "evil.test",
            "\tabc.discord.media",
            "abc.\ndiscord.media",
            "discord.media.evil.test",
            "abc.discord.media@evil.test",
            "abc.discord.media/?token=x",
            "wss://abc.discord.media",
            "abc.discord.media#x",
            "abc.discord.media:0",
        ] {
            assert_eq!(voice_url(bad), Err(DriverError::Endpoint));
        }
    }
    #[tokio::test(start_paused = true)]
    async fn discovery_requires_full_send_and_matching_peer_and_ssrc() {
        let peer: SocketAddr = "127.0.0.1:1234".parse().unwrap();
        let mut bytes = vec![0; 74];
        bytes[1] = 2;
        bytes[3] = 70;
        bytes[4..8].copy_from_slice(&42u32.to_be_bytes());
        bytes[8..17].copy_from_slice(b"127.0.0.1");
        bytes[72..].copy_from_slice(&5678u16.to_be_bytes());
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((bytes.clone(), peer))),
            partial: false,
        };
        assert_eq!(
            discover(&fake, peer, 42, Duration::from_secs(1))
                .await
                .unwrap()
                .port,
            5678
        );
        assert_eq!(fake.sent.lock().unwrap()[0].1, peer);
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((bytes.clone(), peer))),
            partial: true,
        };
        assert_eq!(
            discover(&fake, peer, 42, Duration::from_secs(1)).await,
            Err(DriverError::Discovery)
        );
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((bytes.clone(), peer))),
            partial: false,
        };
        assert_eq!(
            discover(&fake, peer, 43, Duration::from_secs(1)).await,
            Err(DriverError::Discovery)
        );
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((bytes, "127.0.0.1:1235".parse().unwrap()))),
            partial: false,
        };
        assert_eq!(
            discover(&fake, peer, 42, Duration::from_millis(1)).await,
            Err(DriverError::Timeout)
        );
    }
    #[test]
    fn dave_envelope_bounds_and_redacted_debug() {
        assert_eq!(DaveEnvelope::new(vec![]), Err(DriverError::DaveFrame));
        assert_eq!(
            DaveEnvelope::new(vec![0; DaveEnvelope::MAX_SIZE + 1]),
            Err(DriverError::DaveFrame)
        );
        let bytes = b"private MLS payload".to_vec();
        let frame = DaveEnvelope::new(bytes.clone()).unwrap();
        assert_eq!(frame.as_bytes(), bytes);
        assert!(!format!("{frame:?}").contains(&format!("{bytes:?}")));
    }
    struct Flood(std::sync::atomic::AtomicUsize);
    #[async_trait::async_trait]
    impl Datagram for Flood {
        async fn send_to(&self, data: &[u8], _: SocketAddr) -> Result<usize, TransportError> {
            Ok(data.len())
        }
        async fn recv_from(&self, _: &mut [u8]) -> Result<(usize, SocketAddr), TransportError> {
            self.0.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            Ok((0, "127.0.0.1:9999".parse().unwrap()))
        }
    }
    #[tokio::test(start_paused = true)]
    async fn discovery_caps_ready_foreign_packet_flood() {
        let flood = Flood(std::sync::atomic::AtomicUsize::new(0));
        assert_eq!(
            discover(
                &flood,
                "127.0.0.1:1234".parse().unwrap(),
                1,
                Duration::from_secs(60)
            )
            .await,
            Err(DriverError::Discovery)
        );
        assert_eq!(
            flood.0.load(std::sync::atomic::Ordering::Relaxed),
            MAX_FOREIGN_DATAGRAMS
        );
    }
}
