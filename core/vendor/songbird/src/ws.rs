use crate::{
    error::JsonError,
    model::{deserialize_binary_event, Event},
};

use bytes::Bytes;
use futures::{SinkExt, StreamExt, TryStreamExt};
use serenity_voice_model::{serialize_binary_event, BinaryError};
use tokio::{
    net::TcpStream,
    time::{timeout, Duration},
};
#[cfg(feature = "tungstenite")]
use tokio_tungstenite::{
    tungstenite::{
        error::Error as TungsteniteError,
        protocol::{CloseFrame, WebSocketConfig as Config},
        Message,
    },
    MaybeTlsStream, WebSocketStream,
};
#[cfg(feature = "tws")]
use tokio_websockets::{
    CloseCode, Error as TwsError, Limits, MaybeTlsStream, Message, WebSocketStream,
};
use tracing::{debug, instrument};
use url::Url;

pub struct WsStream(
    WebSocketStream<MaybeTlsStream<TcpStream>>,
    #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
    pub(crate)  Option<std::sync::Arc<crate::driver::camera::CameraMedia>>,
    #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
    pub(crate)  Option<std::sync::Arc<std::sync::atomic::AtomicI64>>,
);

impl WsStream {
    #[instrument]
    pub(crate) async fn connect(url: Url) -> Result<Self> {
        #[cfg(feature = "panecord-require-dave")]
        let max_size = Some(1024 * 1024);
        #[cfg(not(feature = "panecord-require-dave"))]
        let max_size = None;
        #[cfg(feature = "tungstenite")]
        let (stream, _) = tokio_tungstenite::connect_async_with_config::<Url>(
            url,
            Some(
                Config::default()
                    .max_message_size(max_size)
                    .max_frame_size(max_size),
            ),
            true,
        )
        .await?;
        #[cfg(feature = "tws")]
        let (stream, _) = tokio_websockets::ClientBuilder::new()
            .limits(Limits::unlimited().max_payload_len(max_size))
            .uri(url.as_str())
            .unwrap() // Any valid URL is a valid URI.
            .connect()
            .await?;

        Ok(Self(
            stream,
            #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
            None,
            #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
            None,
        ))
    }

    pub(crate) async fn recv_event(&mut self) -> Result<Option<Event>> {
        const TIMEOUT: Duration = Duration::from_millis(500);

        let ws_message = match timeout(TIMEOUT, self.0.next()).await {
            Ok(Some(Ok(v))) => Some(v),
            Ok(Some(Err(e))) => return Err(e.into()),
            Ok(None) => return Err(Error::WsClosed(None)),
            Err(_) => None,
        };

        self.decode(ws_message)
    }

    pub(crate) async fn recv_event_no_timeout(&mut self) -> Result<Option<Event>> {
        let message = self.0.try_next().await?.ok_or(Error::WsClosed(None))?;
        self.decode(Some(message))
    }

    fn decode(&self, message: Option<Message>) -> Result<Option<Event>> {
        #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
        if let Some(message) = &message {
            let sequenced = self.2.as_ref();
            if let Some(counter) = sequenced {
                #[cfg(feature = "tungstenite")]
                let binary = if let Message::Binary(bytes) = message {
                    Some(bytes.as_ref())
                } else {
                    None
                };
                #[cfg(feature = "tws")]
                let binary = if message.is_binary() {
                    Some(message.as_payload().as_ref())
                } else {
                    None
                };
                if let Some(bytes) = binary {
                    if bytes.len() < 3 {
                        return Err(Error::Binary(BinaryError::InsufficientData));
                    }
                    let event = match deserialize_binary_event(&bytes[2..]) {
                        Ok(event) => Some(event),
                        Err(BinaryError::InvalidOpcode(_)) => None,
                        Err(error) => return Err(error.into()),
                    };
                    counter.store(
                        i64::from(u16::from_be_bytes([bytes[0], bytes[1]])),
                        std::sync::atomic::Ordering::Release,
                    );
                    return Ok(event);
                }
            }
            #[cfg(feature = "tungstenite")]
            let text = if let Message::Text(payload) = message {
                Some(payload.as_str())
            } else {
                None
            };
            #[cfg(feature = "tws")]
            let text = message.as_text();
            if let Some(value) =
                text.and_then(|text| serde_json::from_str::<serde_json::Value>(text).ok())
            {
                let Some(op) = value["op"].as_u64() else {
                    return Ok(None);
                };
                let data = &value["d"];
                if matches!(op, 2 | 4 | 12 | 13 | 14) {
                    if let Some(camera) = &self.1 {
                        camera.observe(op, data);
                        if op == 14
                            && data.get("video_codec").is_some()
                            && !camera.supported_session()
                        {
                            return Err(Error::UnsupportedVideoCodec);
                        }
                    }
                }
                if let Some(counter) = sequenced {
                    let event = if op == 6 {
                        data["t"].as_u64().map(|nonce| {
                            Event::from(serenity_voice_model::payload::HeartbeatAck { nonce })
                        })
                    } else if op == 12 {
                        video_audio_source(data).map(Event::from)
                    } else {
                        // The v4 model requires an envelope with only op and d.
                        // In v8 the sequence can occur on either side of d.
                        let envelope = format!(r#"{{"op":{op},"d":{data}}}"#);
                        match serde_json::from_str::<Event>(&envelope) {
                            Ok(event) => Some(event),
                            Err(error) if matches!(op, 2 | 4 | 8 | 9 | 11 | 13 | 21 | 22 | 24) => {
                                return Err(Error::Json(error.into()));
                            },
                            Err(_) => None,
                        }
                    };
                    if let Some(seq) = value["seq"]
                        .as_i64()
                        .filter(|seq| (0..=u16::MAX as i64).contains(seq))
                    {
                        counter.store(seq, std::sync::atomic::Ordering::Release);
                    }
                    return Ok(event);
                }
            }
        }
        convert_ws_message(message)
    }

    #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
    pub(crate) fn camera(&self) -> Option<&std::sync::Arc<crate::driver::camera::CameraMedia>> {
        self.1.as_ref()
    }

    #[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
    pub(crate) async fn send_value(&mut self, value: &serde_json::Value) -> Result<()> {
        self.0.send(Message::text(value.to_string())).await?;
        Ok(())
    }

    pub(crate) async fn send_json(&mut self, value: &Event) -> Result<()> {
        let res = crate::json::to_string(value);
        let res = res.map(Message::text);
        Ok(res.map_err(Error::from).map(|m| self.0.send(m))?.await?)
    }

    pub(crate) async fn send_binary(&mut self, value: &Event) -> Result<()> {
        let res = serialize_binary_event(value);
        let res = res.map(Message::binary);

        Ok(res.map_err(Error::from).map(|m| self.0.send(m))?.await?)
    }
}

pub type Result<T> = std::result::Result<T, Error>;

#[cfg(all(feature = "driver", feature = "panecord-require-dave"))]
fn video_audio_source(
    data: &serde_json::Value,
) -> Option<serenity_voice_model::payload::ClientConnect> {
    let user_id: serenity_voice_model::id::UserId =
        serde_json::from_value(data.get("user_id")?.clone()).ok()?;
    let audio_ssrc = u32::try_from(data["audio_ssrc"].as_u64()?).ok()?;
    (user_id.0 != 0 && audio_ssrc != 0).then_some(serenity_voice_model::payload::ClientConnect {
        audio_ssrc,
        user_id,
        // The existing model calls opcode 12 ClientConnect and requires this
        // field. Modern VIDEO metadata may omit it.
        video_ssrc: data["video_ssrc"]
            .as_u64()
            .and_then(|ssrc| u32::try_from(ssrc).ok())
            .unwrap_or_default(),
    })
}

#[derive(Debug)]
pub enum Error {
    #[cfg(feature = "panecord-require-dave")]
    DaveRequired,
    #[cfg(feature = "panecord-require-dave")]
    UnsupportedVideoCodec,
    Json(JsonError),

    /// The discord voice gateway does not support or offer zlib compression.
    /// As a result, only text messages are expected.
    UnexpectedBinaryMessage(Bytes),

    #[cfg(feature = "tungstenite")]
    Ws(Box<TungsteniteError>),
    #[cfg(feature = "tws")]
    Ws(TwsError),

    #[cfg(feature = "tungstenite")]
    WsClosed(Option<CloseFrame>),
    #[cfg(feature = "tws")]
    WsClosed(Option<CloseCode>),

    Binary(BinaryError),
}

impl From<JsonError> for Error {
    fn from(e: JsonError) -> Error {
        Error::Json(e)
    }
}

#[cfg(feature = "tungstenite")]
impl From<TungsteniteError> for Error {
    fn from(e: TungsteniteError) -> Error {
        Error::Ws(Box::new(e))
    }
}

#[cfg(feature = "tws")]
impl From<TwsError> for Error {
    fn from(e: TwsError) -> Self {
        Error::Ws(e)
    }
}

impl From<BinaryError> for Error {
    fn from(value: BinaryError) -> Self {
        Error::Binary(value)
    }
}

#[inline]
pub(crate) fn convert_ws_message(message: Option<Message>) -> Result<Option<Event>> {
    #[cfg(feature = "tungstenite")]
    match message {
        Some(Message::Text(ref payload)) => {
            return Ok(serde_json::from_str(payload)
                .map_err(|e| {
                    debug!("Unexpected voice JSON (payload omitted): {e}");
                    e
                })
                .ok())
        },
        Some(Message::Binary(bytes)) => {
            return Ok(deserialize_binary_event(&bytes)
                .map_err(|e| {
                    debug!("Unexpected binary: {e}");
                    e
                })
                .ok());
        },
        Some(Message::Close(frame)) => {
            return Err(Error::WsClosed(frame));
        },
        // Ping/Pong message behaviour is internally handled by tungstenite.
        _ => return Ok(None),
    };

    #[cfg(feature = "tws")]
    match message {
        Some(ref message) if message.is_text() => {
            return if let Some(text) = message.as_text() {
                Ok(serde_json::from_str(text)
                    .map_err(|e| {
                        debug!("Unexpected voice JSON (payload omitted): {e}");
                        e
                    })
                    .ok())
            } else {
                Ok(None)
            };
        },
        Some(message) if message.is_binary() => {
            return Ok(deserialize_binary_event(&message.into_payload())
                .map_err(|e| {
                    debug!("Unexpected binary: {e}");
                    e
                })
                .ok());
        },
        Some(message) if message.is_close() => {
            return Err(Error::WsClosed(message.as_close().map(|(c, _)| c)));
        },
        // ping/pong; will also be internally handled by tokio-websockets.
        _ => return Ok(None),
    };
}

#[cfg(all(
    test,
    feature = "driver",
    feature = "panecord-require-dave",
    feature = "tungstenite"
))]
mod tests {
    use super::*;
    use std::sync::{
        atomic::{AtomicI64, Ordering},
        Arc,
    };
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn v8_reads_binary_sequence_and_object_heartbeat_ack() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let peer = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
            socket
                .send(Message::binary(vec![0xff, 0xff, 25, 1, 2]))
                .await
                .unwrap();
            socket
                .send(Message::text(r#"{"op":6,"d":{"t":42}}"#))
                .await
                .unwrap();
            socket
                .send(Message::text(
                    r#"{"op":11,"seq":0,"d":{"user_ids":["42"]}}"#,
                ))
                .await
                .unwrap();
            socket
                .send(Message::text(
                    r#"{"op":21,"d":{"protocol_version":1,"transition_id":7},"seq":1}"#,
                ))
                .await
                .unwrap();
            socket
                .send(Message::text(
                    r#"{"op":12,"d":{"user_id":"42","audio_ssrc":71,"streams":[]},"seq":2}"#,
                ))
                .await
                .unwrap();
            socket
                .send(Message::text(
                    r#"{"op":12,"d":{"user_id":"42","audio_ssrc":0,"video_ssrc":72},"seq":3}"#,
                ))
                .await
                .unwrap();
        });
        let mut ws = WsStream::connect(Url::parse(&format!("ws://{address}")).unwrap())
            .await
            .unwrap();
        let sequence = Arc::new(AtomicI64::new(-1));
        ws.2 = Some(sequence.clone());
        let Some(Event::DaveMlsExternalSender(sender)) = ws.recv_event_no_timeout().await.unwrap()
        else {
            panic!("expected an external sender");
        };
        assert_eq!(sender.external_sender, [1, 2]);
        assert_eq!(sequence.load(Ordering::Acquire), 65535);
        let Some(Event::HeartbeatAck(ack)) = ws.recv_event_no_timeout().await.unwrap() else {
            panic!("expected a heartbeat acknowledgement");
        };
        assert_eq!(ack.nonce, 42);
        assert_eq!(sequence.load(Ordering::Acquire), 65535);
        assert!(matches!(
            ws.recv_event_no_timeout().await.unwrap(),
            Some(Event::ClientsConnect(_))
        ));
        assert_eq!(sequence.load(Ordering::Acquire), 0);
        assert!(matches!(
            ws.recv_event_no_timeout().await.unwrap(),
            Some(Event::DavePrepareTransition(_))
        ));
        assert_eq!(sequence.load(Ordering::Acquire), 1);
        let Some(Event::ClientConnect(source)) = ws.recv_event_no_timeout().await.unwrap() else {
            panic!("expected the audio source from VIDEO metadata");
        };
        assert_eq!((source.user_id.0, source.audio_ssrc), (42, 71));
        assert_eq!(sequence.load(Ordering::Acquire), 2);
        assert!(ws.recv_event_no_timeout().await.unwrap().is_none());
        assert_eq!(sequence.load(Ordering::Acquire), 3);
        peer.await.unwrap();
    }
}
