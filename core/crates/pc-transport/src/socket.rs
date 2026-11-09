use crate::{TransportError, WsConn, WsFrame};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use tokio::{
    sync::{mpsc, oneshot},
    task::JoinHandle,
};
type Outbound = (WsFrame, oneshot::Sender<Result<(), TransportError>>);
#[derive(Clone)]
pub struct GatewaySender(mpsc::Sender<Outbound>);
impl GatewaySender {
    pub async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
        let (tx, rx) = oneshot::channel();
        self.0
            .send((frame, tx))
            .await
            .map_err(|_| TransportError::Cancelled)?;
        rx.await.unwrap_or(Err(TransportError::Cancelled))
    }
}
pub struct GatewaySocket {
    inbound: mpsc::Receiver<Result<WsFrame, TransportError>>,
    outbound: mpsc::Sender<Outbound>,
    conn: Arc<dyn WsConn>,
    reader: JoinHandle<()>,
    writer: JoinHandle<()>,
    closed: AtomicBool,
}
impl GatewaySocket {
    pub fn spawn(conn: Arc<dyn WsConn>, rt: &tokio::runtime::Handle) -> Self {
        let (tx, inbound) = mpsc::channel(256);
        let (outbound, mut rx) = mpsc::channel::<Outbound>(64);
        let read_conn = conn.clone();
        let reader = rt.spawn(async move {
            loop {
                let result = read_conn.receive().await;
                let terminal = result.is_err();
                if tx.send(result).await.is_err() || terminal {
                    break;
                }
            }
        });
        let write_conn = conn.clone();
        let writer = rt.spawn(async move {
            let mut failure: Option<TransportError> = None;
            while let Some((frame, ack)) = rx.recv().await {
                let result = match &failure {
                    Some(e) => Err(e.clone()),
                    None => write_conn.send(frame).await,
                };
                if let Err(e) = &result {
                    failure = Some(e.clone());
                }
                let _ = ack.send(result);
            }
        });
        Self {
            inbound,
            outbound,
            conn,
            reader,
            writer,
            closed: AtomicBool::new(false),
        }
    }
    pub async fn recv(&mut self) -> Option<Result<WsFrame, TransportError>> {
        self.inbound.recv().await
    }
    pub async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
        self.sender().send(frame).await
    }
    pub fn sender(&self) -> GatewaySender {
        GatewaySender(self.outbound.clone())
    }
    pub fn close(&self, code: u16, reason: &str) {
        if !self.closed.swap(true, Ordering::SeqCst) {
            self.conn.close(code, reason);
            self.reader.abort();
            self.writer.abort();
        }
    }
}
impl Drop for GatewaySocket {
    fn drop(&mut self) {
        self.close(4000, "socket dropped");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        collections::VecDeque,
        sync::{Mutex, atomic::AtomicUsize},
    };
    struct Fake {
        script: Mutex<VecDeque<Result<WsFrame, TransportError>>>,
        sent: Mutex<Vec<WsFrame>>,
        reads: AtomicUsize,
        closes: AtomicUsize,
    }
    #[async_trait::async_trait]
    impl WsConn for Fake {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.reads.fetch_add(1, Ordering::SeqCst);
            match self.script.lock().unwrap().pop_front() {
                Some(v) => v,
                None => Ok(WsFrame::Text("extra".into())),
            }
        }
        async fn send(&self, f: WsFrame) -> Result<(), TransportError> {
            self.sent.lock().unwrap().push(f);
            Ok(())
        }
        fn close(&self, _: u16, _: &str) {
            self.closes.fetch_add(1, Ordering::SeqCst);
        }
    }
    fn fake(script: Vec<Result<WsFrame, TransportError>>) -> Arc<Fake> {
        Arc::new(Fake {
            script: Mutex::new(script.into()),
            sent: Mutex::new(vec![]),
            reads: AtomicUsize::new(0),
            closes: AtomicUsize::new(0),
        })
    }
    #[tokio::test]
    async fn ordering_and_terminal() {
        let end = TransportError::Closed {
            code: 4004,
            reason: "bye".into(),
        };
        let mut script: Vec<_> = (0..1000)
            .map(|i| Ok(WsFrame::Text(i.to_string())))
            .collect();
        script.push(Err(end.clone()));
        let f = fake(script);
        let mut socket = GatewaySocket::spawn(f.clone(), &tokio::runtime::Handle::current());
        for i in 0..1000 {
            assert_eq!(socket.recv().await, Some(Ok(WsFrame::Text(i.to_string()))));
        }
        assert_eq!(socket.recv().await, Some(Err(end)));
        assert_eq!(socket.recv().await, None);
        for i in 0..100 {
            let frame = WsFrame::Text(i.to_string());
            socket.send(frame.clone()).await.unwrap();
            assert_eq!(f.sent.lock().unwrap()[i], frame);
        }
    }
    #[tokio::test]
    async fn bounded_and_close() {
        let f = fake(vec![]);
        let socket = GatewaySocket::spawn(f.clone(), &tokio::runtime::Handle::current());
        for _ in 0..300 {
            tokio::task::yield_now().await;
        }
        assert_eq!(f.reads.load(Ordering::SeqCst), 257);
        socket.close(1000, "");
        socket.close(1000, "");
        tokio::task::yield_now().await;
        assert_eq!(f.closes.load(Ordering::SeqCst), 1);
        assert!(socket.reader.is_finished());
        assert!(socket.writer.is_finished());
    }
}
