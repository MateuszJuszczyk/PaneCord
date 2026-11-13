//! Owned voice WebSocket transport pump. The caller still drives the coordinator,
//! heartbeat policy, gateway signals, discovery, DAVE and media readiness.
use crate::{
    Effect,
    driver::{DaveEnvelope, voice_url},
    wire,
};
use pc_transport::{TransportError, WsConn, WsConnector, WsFrame};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::Duration;
use tokio::{
    sync::{mpsc, watch},
    task::JoinHandle,
};

const IO_TIMEOUT: Duration = Duration::from_secs(10);
const QUEUE: usize = 32;
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SessionError {
    Endpoint,
    Connect,
    Send,
    Closed(u16),
    Frame,
    Backpressure,
    Stale,
    Unsupported,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Payload {
    Text(wire::Message),
    Dave(DaveEnvelope),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Received {
    pub generation: u64,
    pub socket_epoch: u64,
    pub payload: Payload,
}

struct Socket {
    connection: Arc<dyn WsConn>,
    closed: AtomicBool,
}
impl Socket {
    fn close(&self) {
        if !self.closed.swap(true, Ordering::AcqRel) {
            self.connection.close(1000, "Voice transport stopped");
        }
    }
}
struct CloseOnDrop(Arc<Socket>);
impl Drop for CloseOnDrop {
    fn drop(&mut self) {
        self.0.close();
    }
}
struct AbortOnDrop(JoinHandle<()>);
impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// A single socket epoch. `connect` requires a cancellation-safe connector.
/// Explicit shutdown joins owned work; Drop closes synchronously and aborts it.
/// Accepted in-flight foreign sends cannot be unsent.
pub struct SocketSession {
    generation: u64,
    socket_epoch: u64,
    max_dave_version: u16,
    socket: Arc<Socket>,
    send: mpsc::Sender<WsFrame>,
    receive: mpsc::Receiver<Payload>,
    failure: watch::Receiver<Option<SessionError>>,
    fail: watch::Sender<Option<SessionError>>,
    stop: watch::Sender<bool>,
    task: Option<JoinHandle<()>>,
    ended: bool,
}
impl SocketSession {
    pub async fn connect(
        connector: Arc<dyn WsConnector>,
        endpoint: &str,
        generation: u64,
        socket_epoch: u64,
        max_dave_version: u16,
    ) -> Result<Self, SessionError> {
        let url = voice_url(endpoint).map_err(|_| SessionError::Endpoint)?;
        let connection = tokio::time::timeout(
            IO_TIMEOUT,
            connector.connect(url.as_str(), &[], wire::MAX_TEXT_FRAME as u32),
        )
        .await
        .map_err(|_| SessionError::Connect)?
        .map_err(|_| SessionError::Connect)?;
        let socket = Arc::new(Socket {
            connection,
            closed: AtomicBool::new(false),
        });
        let (send, mut outgoing) = mpsc::channel(QUEUE);
        let (incoming, receive) = mpsc::channel(QUEUE);
        let (stop, mut stopping) = watch::channel(false);
        let (fail, failure) = watch::channel(None);
        let owned = socket.clone();
        let errors = fail.clone();
        let task = tokio::spawn(async move {
            let _close = CloseOnDrop(owned.clone());
            let writer_socket = owned.clone();
            let mut writer_stop = stopping.clone();
            let writer_errors = errors.clone();
            let mut failed = errors.subscribe();
            let mut writer = AbortOnDrop(tokio::spawn(async move {
                loop {
                    let frame = tokio::select! { biased;
                        _ = writer_stop.changed() => break,
                        frame = outgoing.recv() => match frame { Some(frame) => frame, None => break },
                    };
                    let result = tokio::select! { biased;
                        _ = writer_stop.changed() => break,
                        result = tokio::time::timeout(IO_TIMEOUT, writer_socket.connection.send(frame)) => result,
                    };
                    if !matches!(result, Ok(Ok(()))) {
                        writer_errors.send_replace(Some(SessionError::Send));
                        break;
                    }
                }
            }));
            loop {
                // Receive is never cancelled just to process an outgoing frame. Only
                // terminal shutdown/failure cancels it; the writer is independent.
                let frame = tokio::select! { biased;
                    _ = stopping.changed() => break,
                    _ = failed.changed() => break,
                    frame = owned.connection.receive() => frame,
                };
                let payload = match frame {
                    Ok(WsFrame::Text(text)) => wire::decode_text(&text)
                        .map(Payload::Text)
                        .map_err(|_| SessionError::Frame),
                    Ok(WsFrame::Binary(bytes)) => DaveEnvelope::new(bytes)
                        .map(Payload::Dave)
                        .map_err(|_| SessionError::Frame),
                    Err(TransportError::Closed { code, .. }) => Err(SessionError::Closed(code)),
                    Err(_) => Err(SessionError::Frame),
                };
                match payload {
                    Ok(payload) => {
                        if incoming.try_send(payload).is_err() {
                            errors.send_replace(Some(SessionError::Backpressure));
                            break;
                        }
                    }
                    Err(error) => {
                        errors.send_replace(Some(error));
                        break;
                    }
                }
            }
            owned.close();
            writer.0.abort();
            let _ = (&mut writer.0).await;
        });
        Ok(Self {
            generation,
            socket_epoch,
            max_dave_version,
            socket,
            send,
            receive,
            failure,
            fail,
            stop,
            task: Some(task),
            ended: false,
        })
    }
    fn enqueue(&self, frame: WsFrame) -> Result<(), SessionError> {
        if self.socket.closed.load(Ordering::Acquire) || *self.stop.borrow() {
            return Err(SessionError::Closed(1000));
        }
        self.send.try_send(frame).map_err(|_| {
            self.fail.send_replace(Some(SessionError::Backpressure));
            self.stop.send_replace(true);
            self.socket.close();
            SessionError::Backpressure
        })
    }
    pub fn send_effect(&self, effect: &Effect) -> Result<(), SessionError> {
        let tags = match effect {
            Effect::Identify {
                generation,
                socket_epoch,
                ..
            }
            | Effect::Resume {
                generation,
                socket_epoch,
                ..
            }
            | Effect::Heartbeat {
                generation,
                socket_epoch,
                ..
            }
            | Effect::SelectProtocol {
                generation,
                socket_epoch,
                ..
            } => (*generation, *socket_epoch),
            _ => return Err(SessionError::Unsupported),
        };
        if tags != (self.generation, self.socket_epoch) {
            return Err(SessionError::Stale);
        }
        let text =
            wire::encode_effect(effect, self.max_dave_version).map_err(|_| SessionError::Frame)?;
        self.enqueue(WsFrame::Text(text))
    }
    pub fn send_dave(
        &self,
        generation: u64,
        socket_epoch: u64,
        frame: DaveEnvelope,
    ) -> Result<(), SessionError> {
        if (generation, socket_epoch) != (self.generation, self.socket_epoch) {
            return Err(SessionError::Stale);
        }
        self.enqueue(WsFrame::Binary(frame.as_bytes().to_vec()))
    }
    pub async fn receive(&mut self) -> Option<Result<Received, SessionError>> {
        if self.ended {
            return None;
        }
        if let Some(error) = self.failure.borrow().clone() {
            self.ended = true;
            return Some(Err(error));
        }
        tokio::select! { biased;
            changed = self.failure.changed() => {
                self.ended = true;
                if changed.is_err() { None } else { self.failure.borrow().clone().map(Err) }
            },
            frame = self.receive.recv() => frame.map(|payload| Ok(Received { generation: self.generation, socket_epoch: self.socket_epoch, payload })),
        }
    }
    pub async fn shutdown(mut self) {
        self.stop.send_replace(true);
        self.socket.close();
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}
impl Drop for SocketSession {
    fn drop(&mut self) {
        self.stop.send_replace(true);
        self.socket.close();
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::HttpHeader;
    use std::sync::atomic::AtomicUsize;
    use tokio::sync::{Mutex, Notify};
    struct FakeSocket {
        frames: Mutex<mpsc::Receiver<Result<WsFrame, TransportError>>>,
        closes: AtomicUsize,
        sends: AtomicUsize,
        hold_send: AtomicBool,
        sending: Notify,
        release: Notify,
    }
    #[async_trait::async_trait]
    impl WsConn for FakeSocket {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.frames
                .lock()
                .await
                .recv()
                .await
                .unwrap_or(Err(TransportError::Cancelled))
        }
        async fn send(&self, _: WsFrame) -> Result<(), TransportError> {
            self.sends.fetch_add(1, Ordering::SeqCst);
            self.sending.notify_one();
            if self.hold_send.load(Ordering::Acquire) {
                self.release.notified().await;
            }
            Ok(())
        }
        fn close(&self, _: u16, _: &str) {
            self.closes.fetch_add(1, Ordering::SeqCst);
        }
    }
    struct Connector {
        socket: Arc<FakeSocket>,
        stall: bool,
    }
    #[async_trait::async_trait]
    impl WsConnector for Connector {
        async fn connect(
            &self,
            url: &str,
            headers: &[HttpHeader],
            max: u32,
        ) -> Result<Arc<dyn WsConn>, TransportError> {
            assert_eq!(url, "wss://test.discord.media/?v=8");
            assert!(headers.is_empty());
            assert_eq!(max, wire::MAX_TEXT_FRAME as u32);
            if self.stall {
                std::future::pending().await
            } else {
                Ok(self.socket.clone())
            }
        }
    }
    fn fixture(
        hold: bool,
    ) -> (
        Arc<FakeSocket>,
        mpsc::Sender<Result<WsFrame, TransportError>>,
        Arc<Connector>,
    ) {
        let (tx, rx) = mpsc::channel(64);
        let socket = Arc::new(FakeSocket {
            frames: Mutex::new(rx),
            closes: AtomicUsize::new(0),
            sends: AtomicUsize::new(0),
            hold_send: AtomicBool::new(hold),
            sending: Notify::new(),
            release: Notify::new(),
        });
        let connector = Arc::new(Connector {
            socket: socket.clone(),
            stall: false,
        });
        (socket, tx, connector)
    }
    fn heartbeat(epoch: u64) -> Effect {
        Effect::Heartbeat {
            generation: 1,
            socket_epoch: epoch,
            nonce: 7,
            seq_ack: None,
        }
    }
    #[tokio::test]
    async fn blocked_writer_does_not_swallow_ack_and_shutdown_joins() {
        let (socket, frames, connector) = fixture(true);
        let mut session = SocketSession::connect(connector, "test.discord.media", 1, 2, 0)
            .await
            .unwrap();
        assert_eq!(session.send_effect(&heartbeat(1)), Err(SessionError::Stale));
        session.send_effect(&heartbeat(2)).unwrap();
        socket.sending.notified().await;
        frames
            .send(Ok(WsFrame::Text(r#"{"op":6,"d":{"t":7},"seq":9}"#.into())))
            .await
            .unwrap();
        let event = session.receive().await.unwrap().unwrap();
        assert_eq!((event.generation, event.socket_epoch), (1, 2));
        assert!(matches!(
            event.payload,
            Payload::Text(wire::Message {
                event: wire::Event::Ack { nonce: 7 },
                ..
            })
        ));
        session.shutdown().await;
        assert_eq!(socket.closes.load(Ordering::SeqCst), 1);
        assert_eq!(socket.sends.load(Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn outbound_backpressure_fails_closed_without_additional_sends() {
        let (socket, _frames, connector) = fixture(true);
        let mut session = SocketSession::connect(connector, "test.discord.media", 1, 2, 0)
            .await
            .unwrap();
        session.send_effect(&heartbeat(2)).unwrap();
        socket.sending.notified().await;
        for _ in 0..QUEUE {
            session.send_effect(&heartbeat(2)).unwrap();
        }
        assert_eq!(
            session.send_effect(&heartbeat(2)),
            Err(SessionError::Backpressure)
        );
        assert_eq!(
            session.receive().await.unwrap(),
            Err(SessionError::Backpressure)
        );
        assert_eq!(session.receive().await, None);
        session.shutdown().await;
        assert_eq!(socket.sends.load(Ordering::SeqCst), 1);
        assert_eq!(socket.closes.load(Ordering::SeqCst), 1);
    }
    #[tokio::test(start_paused = true)]
    async fn connect_timeout_and_frame_errors_are_redacted() {
        let (socket, frames, _) = fixture(false);
        let stalled = Arc::new(Connector {
            socket: socket.clone(),
            stall: true,
        });
        assert!(matches!(
            SocketSession::connect(stalled, "test.discord.media", 1, 2, 0).await,
            Err(SessionError::Connect)
        ));
        let connector = Arc::new(Connector {
            socket: socket.clone(),
            stall: false,
        });
        let mut session = SocketSession::connect(connector, "test.discord.media", 1, 2, 0)
            .await
            .unwrap();
        frames
            .send(Ok(WsFrame::Text("{secret-value".into())))
            .await
            .unwrap();
        let failure = session.receive().await.unwrap().unwrap_err();
        assert_eq!(failure, SessionError::Frame);
        assert!(!format!("{failure:?}").contains("secret-value"));
        session.shutdown().await;
        assert_eq!(socket.closes.load(Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn binary_delivery_and_drop_close_the_owned_epoch() {
        let (socket, frames, connector) = fixture(false);
        let mut session = SocketSession::connect(connector, "test.discord.media", 1, 3, 0)
            .await
            .unwrap();
        frames
            .send(Ok(WsFrame::Binary(vec![1, 2, 3])))
            .await
            .unwrap();
        assert!(matches!(
            session.receive().await.unwrap().unwrap().payload,
            Payload::Dave(_)
        ));
        drop(session);
        assert_eq!(socket.closes.load(Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn inbound_overflow_discards_queued_events_and_closes() {
        let (socket, frames, connector) = fixture(false);
        let mut session = SocketSession::connect(connector, "test.discord.media", 1, 2, 0)
            .await
            .unwrap();
        for _ in 0..=QUEUE {
            frames
                .send(Ok(WsFrame::Text(r#"{"op":999}"#.into())))
                .await
                .unwrap();
        }
        session.failure.changed().await.unwrap();
        assert_eq!(
            session.receive().await.unwrap(),
            Err(SessionError::Backpressure)
        );
        assert_eq!(session.receive().await, None);
        session.shutdown().await;
        assert_eq!(socket.closes.load(Ordering::SeqCst), 1);
    }
}
