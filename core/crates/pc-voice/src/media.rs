//! Bounded RTP-size UDP transport. DAVE, device audio and readiness belong to the caller.
use std::{collections::BTreeMap, net::SocketAddr, sync::Arc, time::Duration};

use crate::{
    Mode, TransportKey,
    aead::{self, CounterEncoding, Receiver, SenderOwner},
    driver::Datagram,
    packet,
};
use tokio::{
    sync::{mpsc, oneshot, watch},
    task::JoinHandle,
};

pub const QUEUE_CAPACITY: usize = 32;
pub const MAX_RECEIVERS: usize = 64;
const SEND_TIMEOUT: Duration = Duration::from_secs(1);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Epoch {
    pub generation: u64,
    pub key_epoch: u64,
}

/// Never log packet contents: authenticated RTP still contains private media.
pub struct Frame {
    pub epoch: Epoch,
    pub packet: Vec<u8>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Configuration,
    NotReady,
    Install(aead::InstallError),
    Stale,
    Size,
    QueueFull,
    Closed,
    Transport,
    Crypto,
    Exhausted,
    ReceiveOverflow,
}

/// Key/replay history must survive transport replacement. No key eviction.
#[derive(Default)]
pub struct MediaKeys {
    sender: Box<SenderOwner>,
    received: Vec<TransportKey>,
    last_epoch: Option<Epoch>,
}
impl MediaKeys {
    pub fn new() -> Self {
        Self::default()
    }
}

pub struct ReceiveKey {
    pub ssrc: u32,
    pub key: TransportKey,
}
pub struct Config {
    pub epoch: Epoch,
    pub peer: SocketAddr,
    pub local_ssrc: u32,
    pub mode: Mode,
    pub encoding: CounterEncoding,
    pub send_key: TransportKey,
    pub receive_keys: Vec<ReceiveKey>,
}

/// One session owns one socket, one sender and all replay windows. Keep it intact
/// across WebSocket resume. For a fresh key/socket, shutdown and transfer the
/// returned MediaKeys; never start a replacement owner with old key bytes.
/// Reopening receive state with an old key is unsupported: require a fresh key.
pub struct MediaSession {
    epoch: Epoch,
    local_ssrc: u32,
    sends: mpsc::Sender<(u64, Frame)>,
    received: mpsc::Receiver<(u64, Frame)>,
    readiness: watch::Sender<(u64, bool)>,
    failure: watch::Receiver<Option<Error>>,
    stop: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<MediaKeys>>,
}
impl MediaSession {
    /// On failure returns the original owner, preserving its key history.
    pub fn start(
        socket: Arc<dyn Datagram>,
        config: Config,
        mut owner: MediaKeys,
    ) -> Result<Self, (Error, MediaKeys)> {
        if owner.last_epoch.is_some_and(|e| {
            config.epoch.generation < e.generation
                || (config.epoch.generation == e.generation
                    && config.epoch.key_epoch <= e.key_epoch)
        }) {
            return Err((Error::Stale, owner));
        }
        let valid = config.peer.port() != 0
            && config.local_ssrc != 0
            && config.receive_keys.len() <= MAX_RECEIVERS
            && config.receive_keys.iter().all(|r| r.ssrc != 0);
        let mut receivers = BTreeMap::new();
        if !valid {
            return Err((Error::Configuration, owner));
        }
        for key in &config.receive_keys {
            if receivers
                .insert(
                    key.ssrc,
                    Receiver::new(config.mode, key.key.clone(), config.encoding),
                )
                .is_some()
            {
                return Err((Error::Configuration, owner));
            }
        }
        let mut fresh = Vec::new();
        for receive in &config.receive_keys {
            if owner.received.contains(&receive.key) {
                return Err((Error::Install(aead::InstallError::ReusedKey), owner));
            }
            if !fresh.contains(&receive.key) {
                fresh.push(receive.key.clone());
            }
        }
        if owner.received.len() + fresh.len() > aead::KEY_HISTORY_CAPACITY {
            return Err((Error::Install(aead::InstallError::HistoryFull), owner));
        }
        if let Err(error) = owner.sender.install(
            config.epoch.generation,
            config.mode,
            config.send_key.clone(),
            config.encoding,
        ) {
            return Err((Error::Install(error), owner));
        }
        owner.received.extend(fresh);
        owner.last_epoch = Some(config.epoch);
        let (sends, send_rx) = mpsc::channel(QUEUE_CAPACITY);
        let (output, received) = mpsc::channel(QUEUE_CAPACITY);
        let (failed, failure) = watch::channel(None);
        let (stop, stop_rx) = oneshot::channel();
        let (readiness, enabled) = watch::channel((0, true));
        let epoch = config.epoch;
        let local_ssrc = config.local_ssrc;
        let task = tokio::spawn(run(
            socket, config, owner, receivers, send_rx, output, stop_rx, failed, enabled,
        ));
        Ok(Self {
            epoch,
            local_ssrc,
            sends,
            received,
            failure,
            readiness,
            stop: Some(stop),
            task: Some(task),
        })
    }
    /// Suspend without destroying nonce/replay state; old queued frames are fenced.
    pub fn set_enabled(&mut self, enabled: bool) {
        let (revision, previous) = *self.readiness.borrow();
        if previous != enabled {
            if let Some(next) = revision.checked_add(1) {
                self.readiness.send_replace((next, enabled));
                while self.received.try_recv().is_ok() {}
            } else {
                self.stop();
            }
        }
    }
    pub fn send(&self, frame: Frame) -> Result<(), Error> {
        let (revision, enabled) = *self.readiness.borrow();
        if !enabled {
            return Err(Error::NotReady);
        }
        if let Some(error) = *self.failure.borrow() {
            return Err(error);
        }
        if frame.epoch != self.epoch {
            return Err(Error::Stale);
        }
        if frame
            .packet
            .len()
            .checked_add(20)
            .is_none_or(|n| n > packet::MAX_PACKET_SIZE)
        {
            return Err(Error::Size);
        }
        let header = packet::rtp_header(&frame.packet).map_err(|_| Error::Configuration)?;
        packet::parse_rtp(&frame.packet).map_err(|_| Error::Configuration)?;
        if header.ssrc != self.local_ssrc {
            return Err(Error::Configuration);
        }
        self.sends.try_send((revision, frame)).map_err(|e| match e {
            mpsc::error::TrySendError::Full(_) => Error::QueueFull,
            mpsc::error::TrySendError::Closed(_) => Error::Closed,
        })
    }
    pub async fn receive(&mut self) -> Result<Frame, Error> {
        if let Some(error) = *self.failure.borrow() {
            return Err(error);
        }
        if !self.readiness.borrow().1 {
            return Err(Error::NotReady);
        }
        let result = self.received.recv().await;
        // Never play buffered frames after a terminal failure.
        if let Some(error) = *self.failure.borrow() {
            return Err(error);
        }
        let (revision, frame) = result.ok_or(Error::Closed)?;
        if *self.readiness.borrow() != (revision, true) {
            return Err(Error::NotReady);
        }
        Ok(frame)
    }
    pub fn failure(&self) -> Option<Error> {
        *self.failure.borrow()
    }
    pub fn stop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        self.readiness.send_modify(|(_, enabled)| *enabled = false);
    }
    /// Cancellation-safe while the caller keeps this session in its owner.
    pub async fn finish(&mut self) -> Result<MediaKeys, Error> {
        self.stop();
        let result = self
            .task
            .as_mut()
            .ok_or(Error::Closed)?
            .await
            .map_err(|_| Error::Closed);
        self.task.take();
        result
    }
    pub async fn shutdown(mut self) -> Result<MediaKeys, Error> {
        self.finish().await
    }
}
impl Drop for MediaSession {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn run(
    socket: Arc<dyn Datagram>,
    config: Config,
    mut owner: MediaKeys,
    mut receivers: BTreeMap<u32, Receiver>,
    mut sends: mpsc::Receiver<(u64, Frame)>,
    output: mpsc::Sender<(u64, Frame)>,
    mut stop: oneshot::Receiver<()>,
    failed: watch::Sender<Option<Error>>,
    mut enabled: watch::Receiver<(u64, bool)>,
) -> MediaKeys {
    let mut buffer = vec![0; packet::MAX_PACKET_SIZE + 1];
    let failure = loop {
        // Fair select and explicit yield prevent a packet flood monopolizing the runtime.
        tokio::select! {
            _ = &mut stop => break None,
            frame = sends.recv() => {
                let Some((revision, frame)) = frame else { break None };
                if *enabled.borrow_and_update() != (revision, true) { continue; }
                if frame.epoch != config.epoch { continue; }
                let Ok(header) = packet::rtp_header(&frame.packet) else { continue };
                if header.ssrc != config.local_ssrc { continue; }
                let encrypted = match owner.sender.sender(config.epoch.generation).expect("installed sender").encrypt(&frame.packet) {
                    Ok(packet) => packet,
                    Err(aead::Error::Exhausted) => break Some(Error::Exhausted),
                    Err(_) => break Some(Error::Crypto),
                };
                let sent = tokio::select! {
                    _ = &mut stop => break None,
                    _ = enabled.changed() => continue,
                    result = tokio::time::timeout(SEND_TIMEOUT, socket.send_to(&encrypted, config.peer)) => result,
                };
                if !matches!(sent, Ok(Ok(n)) if n == encrypted.len()) { break Some(Error::Transport); }
            }
            received = socket.recv_from(&mut buffer) => {
                let (n, peer) = match received { Ok(value) => value, Err(_) => break Some(Error::Transport) };
                if peer != config.peer || n > packet::MAX_PACKET_SIZE { tokio::task::yield_now().await; continue; }
                let Ok(header) = packet::rtp_header(&buffer[..n]) else { tokio::task::yield_now().await; continue };
                let Some(receiver) = receivers.get_mut(&header.ssrc) else { tokio::task::yield_now().await; continue };
                let (revision, ready) = *enabled.borrow();
                if let Ok(packet) = receiver.decrypt(&buffer[..n])
                    && ready && output.try_send((revision, Frame { epoch: config.epoch, packet })).is_err() { break Some(Error::ReceiveOverflow); }
            }
        }
        tokio::task::yield_now().await;
    };
    failed.send_replace(failure.or(Some(Error::Closed)));
    owner
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::driver::UdpDatagram;
    use pc_transport::TransportError;
    use tokio::sync::{Mutex, Notify};

    fn epoch() -> Epoch {
        Epoch {
            generation: 1,
            key_epoch: 1,
        }
    }
    fn rtp(ssrc: u32, sequence: u16) -> Vec<u8> {
        let mut result = vec![0x80, 0x78];
        result.extend_from_slice(&sequence.to_be_bytes());
        result.extend_from_slice(&0u32.to_be_bytes());
        result.extend_from_slice(&ssrc.to_be_bytes());
        result.extend_from_slice(&[0xf8, 0xff, 0xfe]);
        result
    }
    fn config(peer: SocketAddr, local: u32, remote: u32, tx: u8, rx: u8) -> Config {
        Config {
            epoch: epoch(),
            peer,
            local_ssrc: local,
            mode: Mode::Aes256GcmRtpSize,
            encoding: CounterEncoding::BigEndian,
            send_key: TransportKey([tx; 32]),
            receive_keys: vec![ReceiveKey {
                ssrc: remote,
                key: TransportKey([rx; 32]),
            }],
        }
    }
    fn start(socket: Arc<dyn Datagram>, c: Config) -> MediaSession {
        MediaSession::start(socket, c, MediaKeys::new()).unwrap_or_else(|_| panic!("start failed"))
    }
    #[tokio::test]
    async fn bidirectional_loopback_and_key_history_survive_shutdown() {
        tokio::time::timeout(Duration::from_secs(3), async {
            let a = Arc::new(
                UdpDatagram::bind("127.0.0.1:0".parse().unwrap())
                    .await
                    .unwrap(),
            );
            let b = Arc::new(
                UdpDatagram::bind("127.0.0.1:0".parse().unwrap())
                    .await
                    .unwrap(),
            );
            let a_addr = a.local_addr().unwrap();
            let b_addr = b.local_addr().unwrap();
            let mut sa = start(a.clone(), config(b_addr, 10, 20, 1, 2));
            let mut sb = start(b, config(a_addr, 20, 10, 2, 1));
            sa.send(Frame {
                epoch: epoch(),
                packet: rtp(10, 1),
            })
            .unwrap();
            sb.send(Frame {
                epoch: epoch(),
                packet: rtp(20, 1),
            })
            .unwrap();
            assert_eq!(sa.receive().await.unwrap().packet, rtp(20, 1));
            assert_eq!(sb.receive().await.unwrap().packet, rtp(10, 1));
            // A WebSocket resume leaves this owner alive, and the next nonce advances.
            sa.send(Frame {
                epoch: epoch(),
                packet: rtp(10, 2),
            })
            .unwrap();
            assert_eq!(sb.receive().await.unwrap().packet, rtp(10, 2));
            let history = sa.shutdown().await.unwrap();
            sb.shutdown().await.unwrap();
            let mut next = config(b_addr, 10, 20, 1, 3);
            next.epoch.key_epoch = 2;
            let (error, history) = MediaSession::start(a.clone(), next, history)
                .err()
                .expect("reuse rejected");
            assert_eq!(error, Error::Install(aead::InstallError::ReusedKey));
            let mut next = config(b_addr, 10, 20, 3, 2);
            next.epoch.key_epoch = 2;
            let (error, history) = MediaSession::start(a.clone(), next, history)
                .err()
                .expect("old receiver key rejected");
            assert_eq!(error, Error::Install(aead::InstallError::ReusedKey));
            let mut next = config(b_addr, 10, 20, 3, 4);
            next.epoch.key_epoch = 2;
            MediaSession::start(a, next, history)
                .unwrap_or_else(|_| panic!("fresh key rejected"))
                .shutdown()
                .await
                .unwrap();
        })
        .await
        .unwrap();
    }

    struct Fake {
        inbound: Mutex<mpsc::Receiver<(Vec<u8>, SocketAddr)>>,
        blocked: bool,
        sending: Notify,
    }
    #[async_trait::async_trait]
    impl Datagram for Fake {
        async fn send_to(&self, data: &[u8], _: SocketAddr) -> Result<usize, TransportError> {
            self.sending.notify_one();
            if self.blocked {
                std::future::pending::<()>().await;
            }
            Ok(data.len())
        }
        async fn recv_from(
            &self,
            buffer: &mut [u8],
        ) -> Result<(usize, SocketAddr), TransportError> {
            let (data, peer) = self
                .inbound
                .lock()
                .await
                .recv()
                .await
                .ok_or(TransportError::Cancelled)?;
            let n = data.len().min(buffer.len());
            buffer[..n].copy_from_slice(&data[..n]);
            Ok((n, peer))
        }
    }
    fn fake(blocked: bool) -> (Arc<Fake>, mpsc::Sender<(Vec<u8>, SocketAddr)>) {
        let (tx, rx) = mpsc::channel(128);
        (
            Arc::new(Fake {
                inbound: Mutex::new(rx),
                blocked,
                sending: Notify::new(),
            }),
            tx,
        )
    }
    fn encryptor() -> SenderOwner {
        let mut o = SenderOwner::new();
        o.install(
            1,
            Mode::Aes256GcmRtpSize,
            TransportKey([2; 32]),
            CounterEncoding::BigEndian,
        )
        .unwrap();
        o
    }
    fn encrypt(o: &mut SenderOwner, ssrc: u32, sequence: u16) -> Vec<u8> {
        o.sender(1).unwrap().encrypt(&rtp(ssrc, sequence)).unwrap()
    }
    #[tokio::test]
    async fn rejects_untrusted_replay_and_truncated_packets_before_delivery() {
        let (socket, input) = fake(false);
        let peer: SocketAddr = "127.0.0.1:1234".parse().unwrap();
        let mut session = start(socket, config(peer, 10, 20, 1, 2));
        let mut sender = encryptor();
        let good = encrypt(&mut sender, 20, 1);
        input
            .send((good.clone(), "127.0.0.1:4321".parse().unwrap()))
            .await
            .unwrap();
        let mut tampered = good.clone();
        tampered[12] ^= 1;
        input.send((tampered, peer)).await.unwrap();
        input
            .send((encrypt(&mut sender, 30, 2), peer))
            .await
            .unwrap();
        input
            .send((vec![0; packet::MAX_PACKET_SIZE + 2], peer))
            .await
            .unwrap();
        input.send((good.clone(), peer)).await.unwrap();
        input.send((good, peer)).await.unwrap();
        input
            .send((encrypt(&mut sender, 20, 3), peer))
            .await
            .unwrap();
        assert_eq!(session.receive().await.unwrap().packet, rtp(20, 1));
        assert_eq!(session.receive().await.unwrap().packet, rtp(20, 3));
        assert!(session.received.try_recv().is_err());
        session.shutdown().await.unwrap();
    }
    #[tokio::test]
    async fn bounded_send_stale_and_shutdown_interrupts_blocked_io() {
        let (socket, _input) = fake(true);
        let peer = "127.0.0.1:1234".parse().unwrap();
        let session = start(socket.clone(), config(peer, 10, 20, 1, 2));
        let stale = Epoch {
            generation: 0,
            key_epoch: 1,
        };
        assert_eq!(
            session.send(Frame {
                epoch: stale,
                packet: rtp(10, 1)
            }),
            Err(Error::Stale)
        );
        assert_eq!(
            session.send(Frame {
                epoch: epoch(),
                packet: rtp(99, 1)
            }),
            Err(Error::Configuration)
        );
        for i in 0..QUEUE_CAPACITY {
            session
                .send(Frame {
                    epoch: epoch(),
                    packet: rtp(10, i as u16),
                })
                .unwrap();
        }
        assert_eq!(
            session.send(Frame {
                epoch: epoch(),
                packet: rtp(10, 99)
            }),
            Err(Error::QueueFull)
        );
        socket.sending.notified().await;
        tokio::time::timeout(Duration::from_secs(1), session.shutdown())
            .await
            .unwrap()
            .unwrap();
    }
    #[tokio::test]
    async fn receive_overflow_is_terminal_and_does_not_play_backlog() {
        let (socket, input) = fake(false);
        let peer = "127.0.0.1:1234".parse().unwrap();
        let mut session = start(socket, config(peer, 10, 20, 1, 2));
        let mut sender = encryptor();
        for i in 0..=QUEUE_CAPACITY {
            input
                .send((encrypt(&mut sender, 20, i as u16), peer))
                .await
                .unwrap();
        }
        session.failure.wait_for(|e| e.is_some()).await.unwrap();
        assert_eq!(session.failure(), Some(Error::ReceiveOverflow));
        assert!(matches!(
            session.receive().await,
            Err(Error::ReceiveOverflow)
        ));
        session.shutdown().await.unwrap();
    }
    #[tokio::test]
    async fn drop_releases_socket_worker() {
        let (socket, _input) = fake(true);
        let weak = Arc::downgrade(&socket);
        let session = start(
            socket,
            config("127.0.0.1:1234".parse().unwrap(), 10, 20, 1, 2),
        );
        session
            .send(Frame {
                epoch: epoch(),
                packet: rtp(10, 1),
            })
            .unwrap();
        drop(session);
        tokio::task::yield_now().await;
        assert!(weak.upgrade().is_none());
    }
}
