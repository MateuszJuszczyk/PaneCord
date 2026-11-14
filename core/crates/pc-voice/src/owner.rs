//! Cancellation-safe discovery boundary. The caller must poll discovery outside
//! the control heartbeat loop and route Join, Leave and DAVE events itself.
use crate::{
    Input,
    control::{Command, Event},
    driver::{self, Datagram},
};
use std::{sync::Arc, time::Duration};
use tokio::task::JoinHandle;

pub struct DiscoveryOwner {
    socket: Arc<dyn Datagram>,
    tags: Option<(u64, u64)>,
    task: Option<JoinHandle<Result<crate::packet::DiscoveryResponse, driver::DriverError>>>,
}
impl DiscoveryOwner {
    pub fn new(socket: Arc<dyn Datagram>) -> Self {
        Self {
            socket,
            tags: None,
            task: None,
        }
    }
    pub fn event(&mut self, event: &Event) {
        match event {
            Event::Discover {
                generation,
                socket_epoch,
                peer,
                ssrc,
            } => {
                if self.tags.is_some_and(|(g, e)| {
                    *generation < g || (*generation == g && *socket_epoch <= e)
                }) {
                    return;
                }
                self.cancel();
                self.tags = Some((*generation, *socket_epoch));
                let socket = self.socket.clone();
                let peer = *peer;
                let ssrc = *ssrc;
                self.task = Some(tokio::spawn(async move {
                    driver::discover(socket.as_ref(), peer, ssrc, Duration::from_secs(10)).await
                }));
            }
            Event::Leave { .. } | Event::Failed(_) => self.cancel(),
            _ => {}
        }
    }
    pub fn cancel(&mut self) {
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
    /// Wait only in a separate select branch, never inline in Control's loop.
    pub async fn result(&mut self) -> Option<Command> {
        let (generation, socket_epoch) = self.tags?;
        let result = self.task.as_mut()?.await;
        self.task = None;
        match result {
            Ok(Ok(result)) => Some(Command::Signal(Input::Discovered {
                generation,
                socket_epoch,
                address: result.address.to_string(),
                port: result.port,
            })),
            Ok(Err(_)) => Some(Command::Signal(Input::Abort(crate::Failure::Protocol))),
            Err(_) => None,
        }
    }
}
impl Drop for DiscoveryOwner {
    fn drop(&mut self) {
        self.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::TransportError;
    use std::net::SocketAddr;
    struct Pending;
    #[async_trait::async_trait]
    impl Datagram for Pending {
        async fn send_to(&self, data: &[u8], _: SocketAddr) -> Result<usize, TransportError> {
            Ok(data.len())
        }
        async fn recv_from(&self, _: &mut [u8]) -> Result<(usize, SocketAddr), TransportError> {
            std::future::pending().await
        }
    }
    #[tokio::test(start_paused = true)]
    async fn cancellation_and_stale_events() {
        let mut owner = DiscoveryOwner::new(Arc::new(Pending));
        let event = |generation, socket_epoch| Event::Discover {
            generation,
            socket_epoch,
            peer: "127.0.0.1:1234".parse().unwrap(),
            ssrc: 1,
        };
        owner.event(&event(2, 2));
        assert!(
            tokio::time::timeout(Duration::from_millis(1), owner.result())
                .await
                .is_err()
        );
        assert!(owner.task.is_some());
        owner.event(&event(1, 9));
        assert_eq!(owner.tags, Some((2, 2)));
        owner.event(&Event::Leave { guild: 1 });
        assert!(owner.result().await.is_none());
    }
}

/// Composes discovery and encrypted UDP lifetime without owning native DAVE or
/// the main gateway. The caller forwards Control events serially and selects
/// discovery_result/receive independently of Control's heartbeat task.
pub struct TransportOwner {
    socket: Arc<dyn Datagram>,
    discovery: DiscoveryOwner,
    generation: Option<u64>,
    guild: Option<u64>,
    tags: Option<(u64, u64)>,
    endpoint: Option<(std::net::SocketAddr, u32)>,
    discovered: bool,
    key: Option<(crate::Mode, crate::TransportKey)>,
    dave_epoch: Option<u64>,
    dave_ready: bool,
    phase: crate::Phase,
    keys: Option<crate::media::MediaKeys>,
    media: Option<crate::media::MediaSession>,
    retiring: Option<crate::media::MediaSession>,
    abort: bool,
    poisoned: bool,
    closed: bool,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OwnerError {
    NotReady,
    Stale,
    Poisoned,
    Media(crate::media::Error),
}
impl TransportOwner {
    pub fn new(socket: Arc<dyn Datagram>) -> Self {
        Self {
            discovery: DiscoveryOwner::new(socket.clone()),
            socket,
            generation: None,
            guild: None,
            tags: None,
            endpoint: None,
            discovered: false,
            key: None,
            dave_epoch: None,
            dave_ready: false,
            phase: crate::Phase::Idle,
            keys: Some(crate::media::MediaKeys::new()),
            media: None,
            retiring: None,
            abort: false,
            poisoned: false,
            closed: false,
        }
    }
    fn retire(&mut self) {
        if let Some(mut media) = self.media.take() {
            media.stop();
            // No new media can be started before the previous retire has joined.
            debug_assert!(self.retiring.is_none());
            self.retiring = Some(media);
        }
    }
    fn close(&mut self) {
        self.discovery.cancel();
        self.discovered = false;
        self.key = None;
        self.dave_ready = false;
        self.closed = true;
        self.retire();
    }
    fn advance(&mut self, generation: u64) {
        self.close();
        self.generation = Some(generation);
        self.guild = None;
        self.tags = None;
        self.endpoint = None;
        self.dave_epoch = None;
        self.phase = crate::Phase::Joining;
        self.closed = false;
    }
    fn enabled(&self) -> bool {
        !self.closed && !self.poisoned && self.dave_ready && self.phase == crate::Phase::Ready
    }
    fn gate(&mut self) {
        let enabled = self.enabled();
        if let Some(media) = self.media.as_mut() {
            media.set_enabled(enabled);
        }
    }
    /// Join/Leave and native-DAVE signaling remain caller boundaries. This method
    /// starts no network work inline; pending discovery is independently owned.
    pub fn event(&mut self, event: &Event) {
        match event {
            Event::Join { generation, target } => {
                if self.generation.is_none_or(|g| *generation > g) {
                    self.advance(*generation);
                    self.guild = Some(target.guild);
                }
            }
            Event::Discover {
                generation,
                socket_epoch,
                peer,
                ssrc,
            } => {
                if self.generation.is_some_and(|g| *generation < g) {
                    return;
                }
                if self.generation.is_none_or(|g| *generation > g) {
                    self.advance(*generation);
                }
                if self.closed
                    || self
                        .tags
                        .is_some_and(|tags| (*generation, *socket_epoch) <= tags)
                {
                    return;
                }
                self.retire();
                self.key = None;
                self.discovered = false;
                self.dave_ready = false;
                self.tags = Some((*generation, *socket_epoch));
                self.endpoint = Some((*peer, *ssrc));
                self.discovery.event(event);
            }
            Event::Key {
                generation,
                socket_epoch,
                mode,
                key,
            } => {
                if self.closed
                    || self.tags != Some((*generation, *socket_epoch))
                    || !self.discovered
                {
                    return;
                }
                if self
                    .key
                    .as_ref()
                    .is_some_and(|(m, k)| m == mode && k == key)
                {
                    return;
                }
                self.retire();
                self.key = Some((*mode, key.clone()));
            }
            Event::InitDave {
                generation,
                dave_epoch,
                ..
            } => {
                if self.closed
                    || self.generation != Some(*generation)
                    || self.dave_epoch.is_some_and(|e| *dave_epoch <= e)
                {
                    return;
                }
                self.dave_epoch = Some(*dave_epoch);
                self.dave_ready = false;
                self.phase = crate::Phase::Dave;
            }
            Event::State { generation, phase }
                if self.generation == Some(*generation) && !self.closed =>
            {
                self.phase = *phase;
                if matches!(phase, crate::Phase::Idle | crate::Phase::Failed) {
                    self.close();
                }
            }
            Event::Leave { guild } if self.guild.is_none_or(|g| g == *guild) => self.close(),
            Event::Failed(_) | Event::TransportFault(_) => self.close(),
            _ => {}
        }
        self.gate();
    }
    /// The native adapter alone can assert readiness for the active DAVE epoch.
    /// Forward the returned command to Control; actual Phase::Ready is still required.
    pub fn dave_state(&mut self, generation: u64, dave_epoch: u64, ready: bool) -> Option<Command> {
        if self.closed || self.generation != Some(generation) || self.dave_epoch != Some(dave_epoch)
        {
            return None;
        }
        self.dave_ready = ready;
        if !ready {
            self.phase = crate::Phase::Dave;
        }
        self.gate();
        Some(Command::Signal(if ready {
            Input::DaveReady {
                generation,
                dave_epoch,
            }
        } else {
            Input::DaveLost {
                generation,
                dave_epoch,
            }
        }))
    }
    pub async fn discovery_result(&mut self) -> Option<Command> {
        let result = self.discovery.result().await?;
        if self.closed {
            return None;
        }
        match &result {
            Command::Signal(Input::Discovered {
                generation,
                socket_epoch,
                ..
            }) if self.tags == Some((*generation, *socket_epoch)) => self.discovered = true,
            Command::Signal(Input::Abort(_)) => self.close(),
            _ => return None,
        }
        Some(result)
    }
    async fn finish_retiring(&mut self) -> Result<(), OwnerError> {
        if let Some(media) = self.retiring.as_mut() {
            // The task remains in a field if this future is cancelled.
            match media.finish().await {
                Ok(keys) => self.keys = Some(keys),
                Err(error) => {
                    self.poisoned = true;
                    self.abort = true;
                    return Err(OwnerError::Media(error));
                }
            }
            self.retiring = None;
        }
        Ok(())
    }
    /// Caller supplies authenticated SSRC mapping and an explicit counter convention.
    /// Send key/mode/endpoint must match the already accepted Control events.
    pub async fn configure_media(
        &mut self,
        config: crate::media::Config,
    ) -> Result<(), OwnerError> {
        if self.poisoned {
            return Err(OwnerError::Poisoned);
        }
        if self.closed || !self.discovered || self.generation != Some(config.epoch.generation) {
            return Err(OwnerError::NotReady);
        }
        if self.endpoint != Some((config.peer, config.local_ssrc))
            || self.key.as_ref() != Some(&(config.mode, config.send_key.clone()))
        {
            return Err(OwnerError::Stale);
        }
        if self.media.is_some() {
            return Err(OwnerError::NotReady);
        }
        self.finish_retiring().await?;
        let keys = self.keys.take().ok_or(OwnerError::Poisoned)?;
        match crate::media::MediaSession::start(self.socket.clone(), config, keys) {
            Ok(mut media) => {
                media.set_enabled(self.enabled());
                self.media = Some(media);
                Ok(())
            }
            Err((error, keys)) => {
                self.keys = Some(keys);
                self.abort = true;
                self.close();
                Err(OwnerError::Media(error))
            }
        }
    }
    pub fn send(&mut self, frame: crate::media::Frame) -> Result<(), OwnerError> {
        if !self.enabled() {
            return Err(OwnerError::NotReady);
        }
        let result = self.media.as_ref().ok_or(OwnerError::NotReady)?.send(frame);
        if let Err(error) = result
            && matches!(
                error,
                crate::media::Error::Transport
                    | crate::media::Error::Crypto
                    | crate::media::Error::Exhausted
                    | crate::media::Error::ReceiveOverflow
                    | crate::media::Error::Closed
            )
        {
            self.abort = true;
            self.close();
        }
        result.map_err(OwnerError::Media)
    }
    pub async fn receive(&mut self) -> Result<crate::media::Frame, OwnerError> {
        if !self.enabled() {
            return Err(OwnerError::NotReady);
        }
        let result = self
            .media
            .as_mut()
            .ok_or(OwnerError::NotReady)?
            .receive()
            .await;
        match result {
            Ok(frame) => Ok(frame),
            Err(crate::media::Error::NotReady) => Err(OwnerError::NotReady),
            Err(error) => {
                self.abort = true;
                self.close();
                Err(OwnerError::Media(error))
            }
        }
    }
    /// Poll even when capture/playback is suspended. A failed UDP worker requires
    /// Control abort and main-gateway Leave by the outer session owner.
    pub fn take_abort(&mut self) -> Option<Command> {
        if self.media.as_ref().and_then(|m| m.failure()).is_some() {
            self.abort = true;
            self.close();
        }
        std::mem::take(&mut self.abort)
            .then_some(Command::Signal(Input::Abort(crate::Failure::Protocol)))
    }
    pub async fn shutdown(&mut self) -> Result<(), OwnerError> {
        self.close();
        self.finish_retiring().await
    }
}

#[cfg(test)]
mod lifecycle_tests {
    use super::*;
    use crate::{Mode, Phase, Target, TransportKey, aead::CounterEncoding, media};
    use pc_transport::TransportError;
    use std::{
        net::SocketAddr,
        sync::{
            Mutex,
            atomic::{AtomicBool, Ordering},
        },
    };
    use tokio::sync::{Notify, mpsc};

    struct Socket {
        input: mpsc::Sender<(Vec<u8>, SocketAddr)>,
        output: tokio::sync::Mutex<mpsc::Receiver<(Vec<u8>, SocketAddr)>>,
        packets: Mutex<Vec<Vec<u8>>>,
        sent: Notify,
        short: AtomicBool,
    }
    #[async_trait::async_trait]
    impl Datagram for Socket {
        async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError> {
            if data.len() == 74 && data[1] == 1 {
                let mut response = data.to_vec();
                response[1] = 2;
                response[8..17].copy_from_slice(b"127.0.0.1");
                response[72..74].copy_from_slice(&1234u16.to_be_bytes());
                self.input.try_send((response, peer)).unwrap();
            } else {
                self.packets.lock().unwrap().push(data.to_vec());
                self.sent.notify_one();
                if self.short.load(Ordering::SeqCst) {
                    return Ok(data.len() - 1);
                }
            }
            Ok(data.len())
        }
        async fn recv_from(
            &self,
            buffer: &mut [u8],
        ) -> Result<(usize, SocketAddr), TransportError> {
            let (packet, peer) = self.output.lock().await.recv().await.unwrap();
            let n = packet.len().min(buffer.len());
            buffer[..n].copy_from_slice(&packet[..n]);
            Ok((n, peer))
        }
    }
    fn socket() -> Arc<Socket> {
        let (input, output) = mpsc::channel(32);
        Arc::new(Socket {
            input,
            output: tokio::sync::Mutex::new(output),
            packets: Mutex::new(vec![]),
            sent: Notify::new(),
            short: AtomicBool::new(false),
        })
    }
    async fn discovered(owner: &mut TransportOwner, generation: u64) {
        owner.event(&Event::Join {
            generation,
            target: Target {
                guild: 9,
                channel: 8,
                user: 7,
                stage: false,
            },
        });
        owner.event(&Event::Discover {
            generation,
            socket_epoch: 1,
            peer: "127.0.0.1:1234".parse().unwrap(),
            ssrc: 10,
        });
        assert!(
            matches!(owner.discovery_result().await, Some(Command::Signal(Input::Discovered { generation: g, .. })) if g == generation)
        );
        owner.event(&Event::InitDave {
            generation,
            dave_epoch: 1,
            version: 1,
        });
        owner.event(&Event::Key {
            generation,
            socket_epoch: 1,
            mode: Mode::Aes256GcmRtpSize,
            key: TransportKey([1; 32]),
        });
    }
    fn config(generation: u64) -> media::Config {
        media::Config {
            epoch: media::Epoch {
                generation,
                key_epoch: 1,
            },
            peer: "127.0.0.1:1234".parse().unwrap(),
            local_ssrc: 10,
            mode: Mode::Aes256GcmRtpSize,
            encoding: CounterEncoding::BigEndian,
            send_key: TransportKey([1; 32]),
            receive_keys: vec![media::ReceiveKey {
                ssrc: 20,
                key: TransportKey([2; 32]),
            }],
        }
    }
    fn frame(generation: u64) -> media::Frame {
        media::Frame {
            epoch: media::Epoch {
                generation,
                key_epoch: 1,
            },
            packet: vec![0x80, 0x78, 0, 1, 0, 0, 0, 0, 0, 0, 0, 10, 0xf8, 0xff, 0xfe],
        }
    }
    async fn count(socket: &Socket, expected: usize) {
        while socket.packets.lock().unwrap().len() < expected {
            socket.sent.notified().await;
        }
    }
    fn ready(owner: &mut TransportOwner, epoch: u64) {
        assert!(owner.dave_state(1, epoch, true).is_some());
        owner.event(&Event::State {
            generation: 1,
            phase: Phase::Ready,
        });
    }
    #[tokio::test]
    async fn readiness_resume_rekey_leave_and_history() {
        tokio::time::timeout(Duration::from_secs(2), async {
            let socket = socket();
            let mut owner = TransportOwner::new(socket.clone());
            discovered(&mut owner, 1).await;
            let mut stale = config(1);
            stale.send_key = TransportKey([99; 32]);
            assert_eq!(owner.configure_media(stale).await, Err(OwnerError::Stale));
            owner.configure_media(config(1)).await.unwrap();
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            assert!(owner.dave_state(0, 1, true).is_none());
            assert!(owner.dave_state(1, 1, true).is_some());
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            owner.event(&Event::State {
                generation: 0,
                phase: Phase::Ready,
            });
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            ready(&mut owner, 1);
            // Queue a frame and lose readiness before the worker runs: it must never send.
            owner.send(frame(1)).unwrap();
            owner.event(&Event::State {
                generation: 1,
                phase: Phase::Resuming,
            });
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            owner.event(&Event::State {
                generation: 1,
                phase: Phase::Ready,
            });
            owner.send(frame(1)).unwrap();
            count(&socket, 1).await;
            assert_eq!(&socket.packets.lock().unwrap()[0][31..], &[0, 0, 0, 0]);
            owner.event(&Event::State {
                generation: 1,
                phase: Phase::Resuming,
            });
            owner.event(&Event::State {
                generation: 1,
                phase: Phase::Ready,
            });
            owner.send(frame(1)).unwrap();
            count(&socket, 2).await;
            assert_eq!(&socket.packets.lock().unwrap()[1][31..], &[0, 0, 0, 1]);
            owner.dave_state(1, 1, false);
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            owner.event(&Event::InitDave {
                generation: 1,
                dave_epoch: 2,
                version: 1,
            });
            assert!(owner.dave_state(1, 1, true).is_none());
            ready(&mut owner, 2);
            owner.send(frame(1)).unwrap();
            count(&socket, 3).await;
            assert_eq!(&socket.packets.lock().unwrap()[2][31..], &[0, 0, 0, 2]);
            owner.event(&Event::Leave { guild: 99 }); // Another guild cannot close this owner.
            assert!(owner.enabled());
            owner.event(&Event::Leave { guild: 9 });
            assert_eq!(owner.send(frame(1)), Err(OwnerError::NotReady));
            owner.shutdown().await.unwrap();
            discovered(&mut owner, 2).await;
            assert!(matches!(
                owner.configure_media(config(2)).await,
                Err(OwnerError::Media(media::Error::Install(
                    crate::aead::InstallError::ReusedKey
                )))
            ));
            assert!(matches!(
                owner.take_abort(),
                Some(Command::Signal(Input::Abort(_)))
            ));
            owner.shutdown().await.unwrap();
        })
        .await
        .unwrap();
    }
    #[tokio::test]
    async fn short_datagram_requires_control_abort_and_teardown() {
        tokio::time::timeout(Duration::from_secs(2), async {
            let socket = socket();
            let mut owner = TransportOwner::new(socket.clone());
            discovered(&mut owner, 1).await;
            owner.configure_media(config(1)).await.unwrap();
            ready(&mut owner, 1);
            socket.short.store(true, Ordering::SeqCst);
            owner.send(frame(1)).unwrap();
            assert!(matches!(
                owner.receive().await,
                Err(OwnerError::Media(media::Error::Transport))
            ));
            assert!(!owner.enabled());
            assert!(owner.take_abort().is_some());
            owner.shutdown().await.unwrap();
        })
        .await
        .unwrap();
    }
}
