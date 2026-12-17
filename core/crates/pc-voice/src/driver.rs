//! Transport boundaries for a voice session. These primitives do not establish
//! media readiness or implement a session driver by themselves.
use std::{fmt, net::SocketAddr, time::Duration};

pub const MAX_DISCOVERY_TIME: Duration = Duration::from_secs(10);
pub const MAX_FOREIGN_DATAGRAMS: usize = 16;

use crate::packet::{self, DiscoveryResponse};
use crate::video::{self, VideoReceiver};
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
        || endpoint.contains(['#', '@', '\\'])
    {
        return Err(DriverError::Endpoint);
    }
    let raw = if let Some(rest) = endpoint.strip_prefix("wss://") {
        if rest.is_empty() {
            return Err(DriverError::Endpoint);
        }
        endpoint.to_owned()
    } else if endpoint.contains("://") {
        return Err(DriverError::Endpoint);
    } else {
        format!("wss://{endpoint}")
    };
    let without_scheme = endpoint.strip_prefix("wss://").unwrap_or(endpoint);
    let raw_path = without_scheme
        .split_once('?')
        .map_or(without_scheme, |(before_q, _)| before_q)
        .split_once('/')
        .map_or("", |(_, path)| path);
    if raw_path
        .split('/')
        .any(|segment| segment == ".." || segment == ".")
    {
        return Err(DriverError::Endpoint);
    }
    let mut url = Url::parse(&raw).map_err(|_| DriverError::Endpoint)?;
    if url.scheme() != "wss"
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || url.port() == Some(0)
    {
        return Err(DriverError::Endpoint);
    }
    let host = url.host_str().ok_or(DriverError::Endpoint)?;
    if !(host.ends_with(".discord.media") || host.ends_with(".discord.gg")) {
        return Err(DriverError::Endpoint);
    }
    let mut kept: Vec<(String, String)> = Vec::new();
    for (key, value) in url.query_pairs() {
        let lower = key.to_ascii_lowercase();
        if matches!(
            lower.as_str(),
            "token" | "authorization" | "auth" | "session_id"
        ) {
            return Err(DriverError::Endpoint);
        }
        if lower != "v" {
            kept.push((key.into_owned(), value.into_owned()));
        }
    }
    {
        let mut pairs = url.query_pairs_mut();
        pairs.clear();
        for (key, value) in kept {
            pairs.append_pair(&key, &value);
        }
        pairs.append_pair("v", "8");
    }
    Ok(url)
}

/// Safe diagnostic category for why `voice_url` rejected an endpoint, omitting the host label.
pub fn voice_url_rejection(endpoint: &str) -> String {
    if endpoint.is_empty() {
        return "empty".into();
    }
    if endpoint.len() > 255 {
        return "too-long".into();
    }
    if endpoint
        .bytes()
        .any(|b| b.is_ascii_whitespace() || b.is_ascii_control())
    {
        return "whitespace-or-control".into();
    }
    if endpoint.contains(['#', '@', '\\']) {
        return "disallowed-char".into();
    }
    if endpoint.contains("://") && !endpoint.starts_with("wss://") {
        return "non-wss-scheme".into();
    }
    let raw = if endpoint.starts_with("wss://") {
        endpoint.to_owned()
    } else {
        format!("wss://{endpoint}")
    };
    let Ok(url) = Url::parse(&raw) else {
        return "url-parse".into();
    };
    if !url.username().is_empty() || url.password().is_some() {
        return "userinfo".into();
    }
    if url.port() == Some(0) {
        return "port-zero".into();
    }
    let Some(host) = url.host_str() else {
        return "missing-host".into();
    };
    if !(host.ends_with(".discord.media") || host.ends_with(".discord.gg")) {
        let parts: Vec<&str> = host.split('.').collect();
        let suffix = if parts.len() >= 2 {
            format!("{}.{}", parts[parts.len() - 2], parts[parts.len() - 1])
        } else {
            "single-label".into()
        };
        let safe_suffix: String = suffix
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '.' || *c == '-')
            .take(32)
            .collect();
        return format!("untrusted-suffix({safe_suffix})");
    }
    let without_scheme = endpoint.strip_prefix("wss://").unwrap_or(endpoint);
    let raw_path = without_scheme
        .split_once('?')
        .map_or(without_scheme, |(before_q, _)| before_q)
        .split_once('/')
        .map_or("", |(_, path)| path);
    if raw_path
        .split('/')
        .any(|segment| segment == ".." || segment == ".")
    {
        return "dot-segment".into();
    }
    "disallowed-query".into()
}

/// Safe structural summary of an endpoint string for logs (no host, path text, or values).
pub fn voice_endpoint_shape(endpoint: &str) -> String {
    let scheme = endpoint.contains("://");
    let after_scheme = endpoint.split_once("://").map_or(endpoint, |(_, r)| r);
    let path = after_scheme.contains('/');
    let query = after_scheme.contains('?');
    format!("scheme={scheme}, path={path}, query={query}")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DriverError {
    Endpoint,
    Transport(TransportError),
    Discovery,
    Timeout,
    DaveFrame,
    Video,
}

/// A datagram socket already bound by the caller. The returned source address
/// must be the actual source of the received datagram, not an assumed peer.
#[async_trait::async_trait]
pub trait Datagram: Send + Sync {
    async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError>;
    async fn recv_from(&self, data: &mut [u8]) -> Result<(usize, SocketAddr), TransportError>;
}

/// Real, cancellation-safe UDP adapter. Own one socket per voice generation.
pub struct UdpDatagram(tokio::net::UdpSocket);
impl UdpDatagram {
    pub async fn bind(address: SocketAddr) -> Result<Self, TransportError> {
        tokio::net::UdpSocket::bind(address)
            .await
            .map(Self)
            .map_err(udp_error)
    }
    pub fn local_addr(&self) -> Result<SocketAddr, TransportError> {
        self.0.local_addr().map_err(udp_error)
    }
}
fn udp_error(error: std::io::Error) -> TransportError {
    TransportError::Network {
        message: error.kind().to_string(),
    }
}
#[async_trait::async_trait]
impl Datagram for UdpDatagram {
    async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError> {
        if data.len() > packet::MAX_PACKET_SIZE {
            return Err(TransportError::TooLarge);
        }
        self.0.send_to(data, peer).await.map_err(udp_error)
    }
    async fn recv_from(&self, data: &mut [u8]) -> Result<(usize, SocketAddr), TransportError> {
        self.0.recv_from(data).await.map_err(udp_error)
    }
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

/// Read one datagram from the voice socket and feed it to the video receiver
/// when it carries the video SSRC. Returns whether a frame completed. A
/// datagram that is not ours is dropped rather than reported as an error, so a
/// caller can keep reading the same socket. `now` is caller-provided monotonic
/// milliseconds, as for `VoiceMachine::step`.
pub async fn receive_video(
    socket: &dyn Datagram,
    receiver: &mut VideoReceiver,
    now: u64,
    buffer: &mut [u8],
) -> Result<bool, DriverError> {
    let (length, _) = socket
        .recv_from(buffer)
        .await
        .map_err(DriverError::Transport)?;
    if length > buffer.len() {
        return Err(DriverError::Video);
    }
    let datagram = &buffer[..length];
    if !video::is_video(datagram, receiver.ssrc()) {
        return Ok(false);
    }
    receiver
        .receive(now, datagram)
        .map_err(|_| DriverError::Video)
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
        assert_eq!(
            voice_url("wss://abc.discord.media:443").unwrap().as_str(),
            "wss://abc.discord.media/?v=8"
        );
        assert_eq!(
            voice_url("abc.discord.media:443/").unwrap().as_str(),
            "wss://abc.discord.media/?v=8"
        );
        assert_eq!(
            voice_url("abc.discord.media:443/rtc/edge")
                .unwrap()
                .as_str(),
            "wss://abc.discord.media/rtc/edge?v=8"
        );
        assert_eq!(
            voice_url("abc.discord.media:443/rtc?e=1&v=4")
                .unwrap()
                .as_str(),
            "wss://abc.discord.media/rtc?e=1&v=8"
        );
        for bad in [
            "evil.test",
            "\tabc.discord.media",
            "abc.\ndiscord.media",
            "discord.media.evil.test",
            "abc.discord.media@evil.test",
            "abc.discord.media/?token=x",
            "ws://abc.discord.media",
            "https://abc.discord.media",
            "abc.discord.media/../other",
            "abc.discord.media\\evil",
            "abc.discord.media#x",
            "abc.discord.media:0",
        ] {
            assert_eq!(voice_url(bad), Err(DriverError::Endpoint), "bad={bad}");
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
    #[tokio::test]
    async fn video_datagrams_are_classified_and_reassembled_off_the_socket() {
        use crate::{
            Mode, TransportKey,
            aead::{CounterEncoding, SenderOwner},
            video::{VideoReceiver, VideoStream, encrypt_packet},
        };
        let key = TransportKey([4; 32]);
        let mut owner = SenderOwner::new();
        owner
            .install(
                1,
                Mode::Aes256GcmRtpSize,
                key.clone(),
                CounterEncoding::LittleEndian,
            )
            .unwrap();
        let sender = owner.sender(1).unwrap();
        let peer: SocketAddr = "127.0.0.1:1234".parse().unwrap();
        let mut stream = VideoStream::new(0x0102_0304, 96);
        let mut packets = Vec::new();
        stream.packetize(&[0x65; 40], &mut packets).unwrap();
        let datagram = encrypt_packet(sender, stream.ssrc, &packets[0]).unwrap();
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((datagram, peer))),
            partial: false,
        };
        let mut receiver = VideoReceiver::new(
            0x0102_0304,
            Mode::Aes256GcmRtpSize,
            key.clone(),
            CounterEncoding::LittleEndian,
        )
        .unwrap();
        let mut buffer = [0; 1500];
        assert!(
            receive_video(&fake, &mut receiver, 0, &mut buffer)
                .await
                .unwrap()
        );
        assert_eq!(receiver.drain().len(), 1);
        // A datagram carrying another SSRC is not ours and is not an error.
        let mut foreign = VideoStream::new(0xdead_beef, 96);
        let mut foreign_packets = Vec::new();
        foreign
            .packetize(&[0x65; 40], &mut foreign_packets)
            .unwrap();
        let foreign_datagram = encrypt_packet(sender, foreign.ssrc, &foreign_packets[0]).unwrap();
        let fake = Fake {
            sent: Mutex::new(vec![]),
            response: Mutex::new(Some((foreign_datagram, peer))),
            partial: false,
        };
        assert!(
            !receive_video(&fake, &mut receiver, 1, &mut buffer)
                .await
                .unwrap()
        );
        assert!(receiver.drain().is_empty());
    }
}

#[cfg(test)]
mod udp_tests {
    use super::*;
    #[tokio::test]
    async fn loopback_discovery_uses_real_socket() {
        let client = UdpDatagram::bind("127.0.0.1:0".parse().unwrap())
            .await
            .unwrap();
        let server = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let peer = server.local_addr().unwrap();
        let task = tokio::spawn(async move {
            let mut request = [0; 74];
            let (n, source) = server.recv_from(&mut request).await.unwrap();
            assert_eq!(&request[..n], &packet::discovery_request(42));
            let mut response = [0; 74];
            response[1] = 2;
            response[3] = 70;
            response[4..8].copy_from_slice(&42u32.to_be_bytes());
            response[8..17].copy_from_slice(b"127.0.0.1");
            response[72..].copy_from_slice(&1234u16.to_be_bytes());
            server.send_to(&response, source).await.unwrap();
        });
        let result = discover(&client, peer, 42, Duration::from_secs(2))
            .await
            .unwrap();
        assert_eq!(result.port, 1234);
        task.await.unwrap();
    }
    #[tokio::test]
    async fn loopback_video_frame_uses_the_real_socket() {
        use crate::{
            Mode, TransportKey,
            aead::{CounterEncoding, Receiver, SenderOwner},
            video::{VideoStream, send_frame},
        };
        let client = UdpDatagram::bind("127.0.0.1:0".parse().unwrap())
            .await
            .unwrap();
        let server = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let peer = server.local_addr().unwrap();
        let key = TransportKey([3; 32]);
        let mut owner = SenderOwner::new();
        owner
            .install(
                1,
                Mode::Aes256GcmRtpSize,
                key.clone(),
                CounterEncoding::LittleEndian,
            )
            .unwrap();
        let sender = owner.sender(1).unwrap();
        let mut stream = VideoStream::new(0x0102_0304, 96);
        let frame = vec![0x65; 40];
        let task = tokio::spawn(async move {
            let mut buffer = [0; 1500];
            let (n, _) = server.recv_from(&mut buffer).await.unwrap();
            buffer[..n].to_vec()
        });
        assert_eq!(
            send_frame(&client, sender, &mut stream, peer, &frame).await,
            Ok(1)
        );
        let datagram = task.await.unwrap();
        let mut receiver =
            Receiver::new(Mode::Aes256GcmRtpSize, key, CounterEncoding::LittleEndian);
        let plain = receiver.decrypt(&datagram).unwrap();
        assert_eq!(packet::parse_rtp(&plain).unwrap().payload, &frame[..]);
    }
}
