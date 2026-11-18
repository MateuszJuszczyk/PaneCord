//! Bounded, transport-independent voice gateway v8 codec.
use crate::{Effect, Input, Mode, Secret};
use serde_json::{Value, json};
use std::fmt;
pub const MAX_TEXT_FRAME: usize = 65536;
pub const MAX_MODES: usize = 64;
pub const MAX_MODE_LENGTH: usize = 128;
pub const MAX_ADDRESS_LENGTH: usize = 255;
pub const MAX_CREDENTIAL_LENGTH: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WireError {
    FrameTooLarge,
    InvalidJson,
    InvalidEnvelope,
    MalformedKnown,
    LimitExceeded,
    UnsupportedEffect,
}
impl fmt::Display for WireError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "voice wire: {self:?}")
    }
}
impl std::error::Error for WireError {}
pub use crate::TransportKey;
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Hello {
        interval_ms: u64,
    },
    Ready {
        ssrc: u32,
        ip: String,
        port: u16,
        modes: Vec<String>,
    },
    Description {
        mode: String,
        key: TransportKey,
        dave_version: Option<u16>,
    },
    Ack {
        nonce: u64,
    },
    Resumed,
    Speaking {
        user_id: u64,
        ssrc: u32,
        speaking: u64,
    },
    /// Video SSRC and RTP ports announced by the server.
    Video {
        ssrc: u32,
        port: u16,
        rtcp_port: u16,
    },
    /// Video bitrate the server wants the client to send.
    MediaSinkWants {
        bitrate: u32,
    },
    /// An opcode this codec does not act on, or a known opcode whose payload
    /// carried nothing usable. Neither fails the session.
    Unknown {
        opcode: u64,
    },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Message {
    pub sequence: Option<u64>,
    pub event: Event,
}
fn number(v: Option<&Value>) -> Result<u64, WireError> {
    v.and_then(Value::as_u64).ok_or(WireError::MalformedKnown)
}
fn narrow<T: TryFrom<u64>>(v: Option<&Value>) -> Result<T, WireError> {
    T::try_from(number(v)?).map_err(|_| WireError::MalformedKnown)
}
/// Read a field whose absence is not an error. Advisory payloads use this so a
/// partial frame is ignored instead of failing the session.
fn optional<T: TryFrom<u64>>(v: Option<&Value>) -> Option<T> {
    T::try_from(v?.as_u64()?).ok()
}
fn string(v: Option<&Value>, max: usize) -> Result<String, WireError> {
    let s = v.and_then(Value::as_str).ok_or(WireError::MalformedKnown)?;
    if s.is_empty() {
        return Err(WireError::MalformedKnown);
    }
    if s.len() > max {
        return Err(WireError::LimitExceeded);
    }
    Ok(s.to_owned())
}
pub fn decode_text(text: &str) -> Result<Message, WireError> {
    if text.len() > MAX_TEXT_FRAME {
        return Err(WireError::FrameTooLarge);
    }
    let root: Value = serde_json::from_str(text).map_err(|_| WireError::InvalidJson)?;
    let obj = root.as_object().ok_or(WireError::InvalidEnvelope)?;
    let op = obj
        .get("op")
        .and_then(Value::as_u64)
        .ok_or(WireError::InvalidEnvelope)?;
    let sequence = match obj.get("seq") {
        None | Some(Value::Null) => None,
        Some(v) => Some(v.as_u64().ok_or(WireError::InvalidEnvelope)?),
    };
    let d = obj.get("d");
    let event = match op {
        8 => Event::Hello {
            interval_ms: number(d.and_then(|v| v.get("heartbeat_interval")))?,
        },
        2 => {
            let data = d.ok_or(WireError::MalformedKnown)?;
            let list = data
                .get("modes")
                .and_then(Value::as_array)
                .ok_or(WireError::MalformedKnown)?;
            if list.len() > MAX_MODES {
                return Err(WireError::LimitExceeded);
            }
            let modes = list
                .iter()
                .map(|v| string(Some(v), MAX_MODE_LENGTH))
                .collect::<Result<_, _>>()?;
            Event::Ready {
                ssrc: narrow(data.get("ssrc"))?,
                ip: string(data.get("ip"), MAX_ADDRESS_LENGTH)?,
                port: narrow(data.get("port"))?,
                modes,
            }
        }
        4 => {
            let data = d.ok_or(WireError::MalformedKnown)?;
            let list = data
                .get("secret_key")
                .and_then(Value::as_array)
                .ok_or(WireError::MalformedKnown)?;
            if list.len() != 32 {
                return Err(WireError::MalformedKnown);
            }
            let mut key = [0; 32];
            for (dst, value) in key.iter_mut().zip(list) {
                *dst = narrow(Some(value))?;
            }
            let dave_version = match data.get("dave_protocol_version") {
                None => None,
                Some(v) => Some(narrow(Some(v))?),
            };
            Event::Description {
                mode: string(data.get("mode"), MAX_MODE_LENGTH)?,
                key: TransportKey(key),
                dave_version,
            }
        }
        5 => {
            let data = d.ok_or(WireError::MalformedKnown)?;
            let user_id = string(data.get("user_id"), 20)?
                .parse::<u64>()
                .map_err(|_| WireError::MalformedKnown)?;
            let ssrc = narrow(data.get("ssrc"))?;
            if user_id == 0 || ssrc == 0 {
                return Err(WireError::MalformedKnown);
            }
            Event::Speaking {
                user_id,
                ssrc,
                speaking: number(data.get("speaking"))?,
            }
        }
        6 => Event::Ack {
            nonce: number(d.and_then(|v| v.get("t")))?,
        },
        9 => {
            if !matches!(d, Some(Value::Null)) {
                return Err(WireError::MalformedKnown);
            }
            Event::Resumed
        }
        12 => match (
            optional::<u32>(d.and_then(|v| v.get("ssrc"))),
            optional::<u16>(d.and_then(|v| v.get("port"))),
        ) {
            (Some(ssrc), Some(port)) if ssrc != 0 && port != 0 => Event::Video {
                ssrc,
                port,
                rtcp_port: optional(d.and_then(|v| v.get("rtcp_port"))).unwrap_or(0),
            },
            _ => Event::Unknown { opcode: op },
        },
        15 => match optional::<u32>(d.and_then(|v| v.get("any"))) {
            Some(bitrate) => Event::MediaSinkWants { bitrate },
            None => Event::Unknown { opcode: op },
        },
        _ => Event::Unknown { opcode: op },
    };
    Ok(Message { sequence, event })
}
/// Caller supplies the tags captured for the socket. Ready and Description require
/// explicit driver policy, because the coordinator cannot represent all their fields.
impl Message {
    pub fn coordinator_inputs(&self, generation: u64, socket_epoch: u64) -> Vec<Input> {
        let mut out = Vec::new();
        if let Some(seq) = self.sequence {
            out.push(Input::Sequence {
                generation,
                socket_epoch,
                seq,
            });
        }
        match self.event.clone() {
            Event::Hello { interval_ms } => out.push(Input::Hello {
                generation,
                socket_epoch,
                interval_ms,
            }),
            Event::Ack { nonce } => out.push(Input::Ack {
                generation,
                socket_epoch,
                nonce,
            }),
            Event::Resumed => out.push(Input::Resumed {
                generation,
                socket_epoch,
            }),
            Event::Video {
                ssrc,
                port,
                rtcp_port,
            } => out.push(Input::Video {
                generation,
                socket_epoch,
                ssrc,
                port,
                rtcp_port,
            }),
            Event::MediaSinkWants { bitrate } => out.push(Input::MediaSinkWants {
                generation,
                socket_epoch,
                bitrate,
            }),
            _ => {}
        }
        out
    }
}
/// Pass validated fixed-size key material without text conversion.
pub fn description_input(
    generation: u64,
    socket_epoch: u64,
    mode: Mode,
    key: &TransportKey,
    dave_version: u16,
) -> Input {
    Input::Description {
        generation,
        socket_epoch,
        mode,
        key: key.clone(),
        dave_version,
    }
}
fn mode_name(mode: Mode) -> &'static str {
    match mode {
        Mode::Aes256GcmRtpSize => "aead_aes256_gcm_rtpsize",
        Mode::XChaCha20Poly1305RtpSize => "aead_xchacha20_poly1305_rtpsize",
    }
}
fn credential(s: &Secret) -> Result<&str, WireError> {
    let s = s.expose();
    if s.is_empty() || s.len() > MAX_CREDENTIAL_LENGTH {
        Err(WireError::LimitExceeded)
    } else {
        Ok(s)
    }
}
pub fn encode_effect(effect: &Effect, max_dave_protocol_version: u16) -> Result<String, WireError> {
    let value = match effect {
        Effect::Identify {
            target,
            session,
            token,
            video,
            ..
        } => {
            json!({"op":0,"d":{"server_id":target.guild.to_string(),"user_id":target.user.to_string(),"session_id":credential(session)?,"token":credential(token)?,"max_dave_protocol_version":max_dave_protocol_version,"video":video}})
        }
        Effect::Resume {
            guild,
            session,
            token,
            seq_ack,
            ..
        } => {
            json!({"op":7,"d":{"server_id":guild.to_string(),"session_id":credential(session)?,"token":credential(token)?,"seq_ack":seq_ack.map_or(-1_i128, i128::from)}})
        }
        Effect::Heartbeat { nonce, seq_ack, .. } => {
            json!({"op":3,"d":{"t":nonce,"seq_ack":seq_ack.map_or(-1_i128, i128::from)}})
        }
        Effect::SelectProtocol {
            mode,
            address,
            port,
            ..
        } => {
            if address.is_empty() || address.len() > MAX_ADDRESS_LENGTH {
                return Err(WireError::LimitExceeded);
            }
            json!({"op":1,"d":{"protocol":"udp","data":{"address":address,"port":port,"mode":mode_name(*mode)}}})
        }
        _ => return Err(WireError::UnsupportedEffect),
    };
    let encoded = value.to_string();
    if encoded.len() > MAX_TEXT_FRAME {
        return Err(WireError::FrameTooLarge);
    }
    Ok(encoded)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Target;
    #[test]
    fn exact_outgoing_payloads() {
        let target = Target {
            guild: 1,
            channel: 2,
            user: 3,
            stage: false,
        };
        let session = Secret::new("session-secret");
        let token = Secret::new("token-secret");
        let identify = Effect::Identify {
            generation: 9,
            socket_epoch: 4,
            target,
            session: session.clone(),
            token: token.clone(),
            video: false,
        };
        let resume = Effect::Resume {
            generation: 9,
            socket_epoch: 4,
            guild: 1,
            session,
            token,
            seq_ack: Some(7),
        };
        let heartbeat = Effect::Heartbeat {
            generation: 9,
            socket_epoch: 4,
            nonce: 42,
            seq_ack: None,
        };
        let select = Effect::SelectProtocol {
            generation: 9,
            socket_epoch: 4,
            mode: Mode::Aes256GcmRtpSize,
            address: "127.0.0.1".into(),
            port: 5,
        };
        for (effect, expected) in [
            (
                &identify,
                json!({"op":0,"d":{"server_id":"1","user_id":"3","session_id":"session-secret","token":"token-secret","max_dave_protocol_version":1,"video":false}}),
            ),
            (
                &resume,
                json!({"op":7,"d":{"server_id":"1","session_id":"session-secret","token":"token-secret","seq_ack":7}}),
            ),
            (&heartbeat, json!({"op":3,"d":{"t":42,"seq_ack":-1}})),
            (
                &select,
                json!({"op":1,"d":{"protocol":"udp","data":{"address":"127.0.0.1","port":5,"mode":"aead_aes256_gcm_rtpsize"}}}),
            ),
        ] {
            assert_eq!(
                serde_json::from_str::<Value>(&encode_effect(effect, 1).unwrap()).unwrap(),
                expected
            );
        }
        assert!(!format!("{identify:?} {resume:?}").contains("session-secret"));
        assert!(!format!("{identify:?} {resume:?}").contains("token-secret"));
    }
    #[test]
    fn decode_events_and_redaction() {
        assert_eq!(
            decode_text(r#"{"op":8,"d":{"heartbeat_interval":123},"seq":7}"#)
                .unwrap()
                .coordinator_inputs(1, 2),
            vec![
                Input::Sequence {
                    generation: 1,
                    socket_epoch: 2,
                    seq: 7
                },
                Input::Hello {
                    generation: 1,
                    socket_epoch: 2,
                    interval_ms: 123
                }
            ]
        );
        assert!(matches!(
            decode_text(r#"{"op":2,"d":{"ssrc":1,"ip":"::1","port":100,"modes":["x"]}}"#)
                .unwrap()
                .event,
            Event::Ready { port: 100, .. }
        ));
        assert_eq!(
            decode_text(r#"{"op":6,"d":{"t":3}}"#).unwrap().event,
            Event::Ack { nonce: 3 }
        );
        assert_eq!(
            decode_text(r#"{"op":9,"d":null}"#).unwrap().event,
            Event::Resumed
        );
        assert_eq!(
            decode_text(r#"{"op":999,"d":{"token":"secret"},"seq":0}"#)
                .unwrap()
                .event,
            Event::Unknown { opcode: 999 }
        );
        let doc =
            json!({"op":4,"d":{"mode":"x","secret_key":vec![255;32],"dave_protocol_version":1}})
                .to_string();
        let message = decode_text(&doc).unwrap();
        assert!(!format!("{message:?}").contains("255"));
        if let Event::Description { key, .. } = message.event {
            assert_eq!(key.0, [255; 32]);
            let input = description_input(1, 2, Mode::Aes256GcmRtpSize, &key, 1);
            assert!(
                matches!(input, Input::Description { key: TransportKey(bytes), .. } if bytes == [255; 32])
            );
        } else {
            panic!()
        }
    }
    #[test]
    fn bounds_and_malformed() {
        assert_eq!(
            decode_text(&" ".repeat(MAX_TEXT_FRAME + 1)),
            Err(WireError::FrameTooLarge)
        );
        assert_eq!(decode_text("{secret"), Err(WireError::InvalidJson));
        assert_eq!(
            decode_text(r#"{"op":8,"d":{"heartbeat_interval":"secret"}}"#),
            Err(WireError::MalformedKnown)
        );
        assert_eq!(
            decode_text(r#"{"op":9,"d":{}}"#),
            Err(WireError::MalformedKnown)
        );
        for key in [
            json!(vec![0; 31]),
            json!(vec![256; 32]),
            json!(vec![-1; 32]),
            json!(vec![1.5; 32]),
        ] {
            assert_eq!(
                decode_text(&json!({"op":4,"d":{"mode":"x","secret_key":key}}).to_string()),
                Err(WireError::MalformedKnown)
            );
        }
        assert_eq!(
            decode_text(
                &json!({"op":2,"d":{"ssrc":1,"ip":"x","port":1,"modes":vec!["x";MAX_MODES+1]}})
                    .to_string()
            ),
            Err(WireError::LimitExceeded)
        );
        assert_eq!(decode_text(&json!({"op":2,"d":{"ssrc":1,"ip":"x".repeat(MAX_ADDRESS_LENGTH+1),"port":1,"modes":[]}}).to_string()), Err(WireError::LimitExceeded));
    }
}

#[cfg(test)]
mod video_tests {
    use super::*;
    use crate::Target;

    fn identify(video: bool) -> String {
        encode_effect(
            &Effect::Identify {
                generation: 1,
                socket_epoch: 2,
                target: Target {
                    guild: 1,
                    channel: 2,
                    user: 3,
                    stage: false,
                },
                session: Secret::new("session-secret"),
                token: Secret::new("token-secret"),
                video,
            },
            1,
        )
        .unwrap()
    }

    #[test]
    fn identify_requests_video_only_when_asked() {
        assert_eq!(
            identify(true),
            r#"{"d":{"max_dave_protocol_version":1,"server_id":"1","session_id":"session-secret","token":"token-secret","user_id":"3","video":true},"op":0}"#
        );
        assert_eq!(
            identify(false),
            r#"{"d":{"max_dave_protocol_version":1,"server_id":"1","session_id":"session-secret","token":"token-secret","user_id":"3","video":false},"op":0}"#
        );
    }

    #[test]
    fn video_and_sink_wants_opcodes_become_inputs() {
        let message =
            decode_text(r#"{"op":12,"seq":5,"d":{"ssrc":77,"port":50000,"rtcp_port":50001}}"#)
                .unwrap();
        assert_eq!(
            message.event,
            Event::Video {
                ssrc: 77,
                port: 50000,
                rtcp_port: 50001
            }
        );
        assert_eq!(
            message.coordinator_inputs(1, 2),
            vec![
                Input::Sequence {
                    generation: 1,
                    socket_epoch: 2,
                    seq: 5
                },
                Input::Video {
                    generation: 1,
                    socket_epoch: 2,
                    ssrc: 77,
                    port: 50000,
                    rtcp_port: 50001
                }
            ]
        );
        // The RTCP port is advisory; its absence still yields the SSRC and RTP port.
        assert_eq!(
            decode_text(r#"{"op":12,"d":{"ssrc":77,"port":50000}}"#)
                .unwrap()
                .event,
            Event::Video {
                ssrc: 77,
                port: 50000,
                rtcp_port: 0
            }
        );
        let message = decode_text(r#"{"op":15,"d":{"any":2500}}"#).unwrap();
        assert_eq!(message.event, Event::MediaSinkWants { bitrate: 2500 });
        assert_eq!(
            message.coordinator_inputs(1, 2),
            vec![Input::MediaSinkWants {
                generation: 1,
                socket_epoch: 2,
                bitrate: 2500
            }]
        );
    }

    #[test]
    fn partial_video_payloads_are_ignored_without_failing_the_frame() {
        for text in [
            r#"{"op":12}"#,
            r#"{"op":12,"d":{}}"#,
            r#"{"op":12,"d":{"ssrc":0,"port":50000}}"#,
            r#"{"op":12,"d":{"ssrc":77,"port":0}}"#,
            r#"{"op":12,"d":{"ssrc":77}}"#,
            r#"{"op":12,"d":{"port":50000}}"#,
            r#"{"op":12,"d":{"ssrc":"77","port":50000}}"#,
            r#"{"op":12,"d":{"ssrc":77,"port":70000}}"#,
            r#"{"op":15}"#,
            r#"{"op":15,"d":{}}"#,
            r#"{"op":15,"d":{"any":-1}}"#,
            r#"{"op":15,"d":{"any":"2500"}}"#,
        ] {
            let message = decode_text(text).expect("a partial payload must not fail the frame");
            assert!(matches!(message.event, Event::Unknown { .. }), "{text}");
            assert!(message.coordinator_inputs(1, 2).is_empty(), "{text}");
        }
    }
}

#[cfg(test)]
mod speaking_tests {
    use super::*;

    #[test]
    fn speaking_maps_user_to_ssrc_and_rejects_invalid_identifiers() {
        let message =
            decode_text(r#"{"op":5,"seq":7,"d":{"user_id":"42","ssrc":123,"speaking":1}}"#)
                .unwrap();
        assert_eq!(message.sequence, Some(7));
        assert_eq!(
            message.event,
            Event::Speaking {
                user_id: 42,
                ssrc: 123,
                speaking: 1
            }
        );
        assert!(decode_text(r#"{"op":5,"d":{"user_id":"42","ssrc":0,"speaking":1}}"#).is_err());
        assert!(
            decode_text(r#"{"op":5,"d":{"user_id":"invalid","ssrc":123,"speaking":1}}"#).is_err()
        );
    }
}
