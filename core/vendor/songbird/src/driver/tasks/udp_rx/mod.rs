mod decode_sizes;
mod playout_buffer;
mod ssrc_state;

use self::{decode_sizes::*, playout_buffer::*, ssrc_state::*};

use super::message::*;
use crate::driver::{CryptoMode, DecodeMode};
use crate::{
    constants::*,
    driver::crypto::Cipher,
    events::{context_data::VoiceTick, internal_data::*, CoreContext},
    Config,
};
use bytes::BytesMut;
use discortp::{
    demux::{self, DemuxedMut},
    rtp::RtpPacket,
};
#[cfg(feature = "panecord-require-dave")]
use discortp::rtcp::report::MutableReceiverReportPacket;
use discortp::{MutablePacket, Packet};
use flume::Receiver;
use std::sync::{
    atomic::{AtomicU16, Ordering},
    RwLock,
};
use std::{
    collections::{HashMap, HashSet},
    num::Wrapping,
    sync::Arc,
    time::Duration,
};
use tokio::{net::UdpSocket, select, time::Instant};
use tracing::{error, instrument, trace, warn};

type RtpSequence = Wrapping<u16>;
type RtpTimestamp = Wrapping<u32>;
type RtpSsrc = u32;

struct UdpRx {
    cipher: Cipher,
    crypto_mode: CryptoMode,
    decoder_map: HashMap<RtpSsrc, SsrcState>,
    config: Config,
    rx: Receiver<UdpRxMessage>,
    ssrc_signalling: Arc<SsrcTracker>,
    udp_socket: UdpSocket,
    dave_session: Arc<RwLock<Option<davey::DaveSession>>>,
    dave_protocol_version: Arc<AtomicU16>,
    #[cfg(feature = "panecord-require-dave")]
    camera: Option<Arc<crate::driver::camera::CameraMedia>>,
}

impl UdpRx {
    #[instrument(skip(self))]
    async fn run(&mut self, interconnect: &mut Interconnect) {
        let mut cleanup_time = Instant::now();
        let mut playout_time = Instant::now() + TIMESTEP_LENGTH;
        let mut byte_dest: Option<BytesMut> = None;

        loop {
            if byte_dest.is_none() {
                byte_dest = Some(BytesMut::zeroed(VOICE_PACKET_MAX));
            }

            select! {
                Ok((len, _addr)) = self.udp_socket.recv_from(byte_dest.as_mut().unwrap()) => {
                    let mut pkt = byte_dest.take().unwrap();
                    pkt.truncate(len);

                    self.process_udp_message(interconnect, pkt).await;
                },
                msg = self.rx.recv_async() => {
                    match msg {
                        Ok(UdpRxMessage::ReplaceInterconnect(i)) => {
                            *interconnect = i;
                        },
                        Ok(UdpRxMessage::SetConfig(new_config)) => {
                            if let DecodeMode::Decode(old_config) = &mut self.config.decode_mode {
                                if *old_config != new_config {
                                    *old_config = new_config;
                                    self.decoder_map.values_mut().for_each(|v| v.reconfigure_decoder(new_config));
                                }
                            }
                        },
                        Err(flume::RecvError::Disconnected) => break,
                    }
                },
                () = tokio::time::sleep_until(playout_time) => {
                    let mut tick = VoiceTick {
                        speaking: HashMap::new(),
                        silent: HashSet::new(),
                    };

                    // A reused SSRC starts a fresh decoder, even when the previous
                    // sender still has frames queued in its jitter buffer.
                    self.decoder_map.retain(|&ssrc, state| {
                        state.has_source(self.ssrc_signalling.source(ssrc).as_ref())
                    });
                    for (ssrc, state) in &mut self.decoder_map {
                        match state.get_voice_tick(&self.config) {
                            Ok(Some(data)) => {
                                tick.speaking.insert(*ssrc, data);
                            },
                            Ok(None) => {
                                tick.silent.insert(*ssrc);
                            },
                            Err(e) => {
                                warn!("Decode error for SSRC {ssrc}: {e:?}");
                                tick.silent.insert(*ssrc);
                            },
                        }
                    }

                    playout_time += TIMESTEP_LENGTH;

                    drop(interconnect.events.send(EventMessage::FireCoreEvent(CoreContext::VoiceTick(tick))));
                },
                () = tokio::time::sleep_until(cleanup_time) => {
                    // periodic cleanup.
                    let now = Instant::now();

                    // now remove all dead ssrcs.
                    self.decoder_map.retain(|_, v| v.prune_time > now);

                    cleanup_time = now + Duration::from_secs(5);
                },
            }
        }
    }

    async fn process_udp_message(&mut self, interconnect: &Interconnect, mut packet: BytesMut) {
        // NOTE: errors here (and in general for UDP) are not fatal to the connection.
        // Panics should be avoided due to adversarial nature of rx'd packets,
        // but correct handling should not prompt a reconnect.
        //
        // For simplicity, if the event task fails then we nominate the mixing thread
        // to rebuild their context etc. (hence, the `let _ =` statements.), as it will
        // try to make contact every 20ms.
        let crypto_mode = self.crypto_mode;

        // The parsed view of a feedback-only RTCP packet exposes no bytes.
        #[cfg(feature = "panecord-require-dave")]
        let rtcp_range = packet.get(1).is_some_and(|kind| (200..=206).contains(kind));
        #[cfg(feature = "panecord-require-dave")]
        let raw = if self.camera.is_some() && rtcp_range {
            packet.to_vec()
        } else {
            Vec::new()
        };
        match demux::demux_mut(packet.as_mut()) {
            DemuxedMut::Rtp(mut rtp) => {
                #[cfg(feature = "panecord-require-dave")]
                if let discortp::rtp::RtpType::Dynamic(payload_type) = rtp.get_payload_type() {
                    if rtp.get_version() == RTP_VERSION
                        && crate::driver::camera::supports(payload_type)
                    {
                        let Some(camera) = &self.camera else {
                            return;
                        };
                        let Ok((start, tail)) = self.cipher.decrypt_rtp_in_place(&mut rtp) else {
                            return;
                        };
                        let payload = rtp.payload();
                        let Some(body) = payload.get(start..payload.len().saturating_sub(tail))
                        else {
                            return;
                        };
                        let body = if rtp.get_padding() != 0 {
                            let Some(padding) = body.last().copied().filter(|&n| n != 0) else {
                                return;
                            };
                            let Some(end) = body.len().checked_sub(usize::from(padding)) else {
                                return;
                            };
                            &body[..end]
                        } else {
                            body
                        };
                        if !body.is_empty() {
                            camera.receive(
                                payload_type,
                                rtp.get_ssrc(),
                                rtp.get_sequence().into(),
                                rtp.get_timestamp().into(),
                                rtp.get_marker() != 0,
                                body,
                            );
                        }
                        return;
                    }
                }
                // A video codec this client never offered must not reach the voice decoder.
                #[cfg(feature = "panecord-require-dave")]
                if self.camera.is_some()
                    && matches!(rtp.get_payload_type(), discortp::rtp::RtpType::Dynamic(pt)
                        if !crate::driver::camera::is_audio(pt))
                {
                    return;
                }
                if !rtp_valid(&rtp.to_immutable()) {
                    error!("Illegal RTP message received.");
                    return;
                }

                let ssrc = rtp.get_ssrc();
                let source = self.ssrc_signalling.source(ssrc);
                let mut packet_data = if self.config.decode_mode.should_decrypt() {
                    let out = self.cipher.decrypt_rtp_in_place(&mut rtp).and_then(|(start, tail)| {
                        if rtp.get_padding() != 0 {
                            let body = rtp.payload().len().saturating_sub(tail);
                            if body <= start {
                                return Err(super::error::Error::IllegalVoicePacket);
                            }
                            Ok((start, tail + usize::from(rtp.payload()[body - 1])))
                        } else {
                            Ok((start, tail))
                        }
                    });

                    if let Err(ref e) = out {
                        warn!("RTP decryption failed: {:?}", e);
                    }

                    out.ok()
                } else {
                    None
                };

                #[cfg(feature = "panecord-require-dave")]
                if self.config.decode_mode.should_decrypt() && (packet_data.is_none() || source.is_none()) {
                    return;
                }
                if let Some((rtp_body_start, rtp_body_tail)) = packet_data {
                    let payload = rtp.payload_mut();
                    let body_end = payload.len().saturating_sub(rtp_body_tail);
                    let Some(body) = payload.get_mut(rtp_body_start..body_end) else {
                        return;
                    };
                    let body_length = body.len();

                    // If the packet is transport-decrypted, DAVE is enabled, and the packet
                    // looks encrypted: https://daveprotocol.com/#protocol-frame-check
                    // The packet must be at least 11 bytes consisting of:
                    // - 8 byte truncated AES128-GCM authentication tag
                    // - 1 byte protocol supplemental data size
                    // - 2 byte magic marker
                    #[cfg(feature = "panecord-require-dave")]
                    if !dave_frame_allowed(self.dave_protocol_version.load(Ordering::Acquire), true, body)
                    {
                        return;
                    }
                    if (cfg!(feature = "panecord-require-dave") || self.dave_protocol_version.load(Ordering::Relaxed) != 0)
                        && body_length >= 11
                        && body[body_length - DAVE_MAGIC_MARKER.len()..body_length]
                            == DAVE_MAGIC_MARKER
                    {
                        // Silently drop encrypted packets if it's not possible to decrypt them for
                        // one reason or another; otherwise there'd be error logs for trying to decode
                        // Opus
                        let Some(user_id) = source.as_ref() else {
                            return;
                        };
                        let Some(ref mut dave_session) = *self.dave_session.write().unwrap() else {
                            return;
                        };

                        if !dave_session.is_ready() {
                            return;
                        }

                        let result = dave_session.decrypt(user_id.0, davey::MediaType::AUDIO, body);

                        match result {
                            Ok(decrypted_body) => {
                                packet_data = Some((
                                    rtp_body_start,
                                    rtp_body_tail + (body.len() - decrypted_body.len()),
                                ));
                                body[..decrypted_body.len()].copy_from_slice(&decrypted_body);
                            },
                            Err(davey::errors::DecryptError::NoDecryptorForUser)
                            | Err(davey::errors::DecryptError::DecryptionFailed(
                                davey::errors::DecryptorDecryptError::NoValidCryptorFound {
                                    ..
                                },
                            )) => {
                                // Silently drop encrypted packets for users whose ratchets are not configured yet.
                                return;
                            },
                            Err(e) => {
                                error!(error = ?e, "DAVE decryption failed");
                                return;
                            },
                        }
                    }
                }

                let rtp = rtp.to_immutable();
                let (rtp_body_start, rtp_body_tail) = packet_data.unwrap_or_else(|| {
                    (
                        crypto_mode.payload_prefix_len(),
                        crypto_mode.payload_suffix_len(),
                    )
                });

                let entry = self.decoder_map.entry(ssrc).or_insert_with(|| {
                    SsrcState::new(&rtp, source.clone(), &self.config)
                });
                if !entry.has_source(source.as_ref()) {
                    *entry = SsrcState::new(&rtp, source, &self.config);
                }

                // Only do this on RTP, rather than RTCP -- this pins decoder state liveness
                // to *speech* rather than just presence.
                entry.refresh_timer(self.config.decode_state_timeout.into());

                let store_pkt = StoredPacket {
                    packet: packet.freeze(),
                    decrypted: packet_data.is_some(),
                    payload_offset: rtp_body_start,
                    payload_end_pad: rtp_body_tail,
                };
                let packet = store_pkt.packet.clone();
                entry.store_packet(store_pkt, &self.config);

                drop(interconnect.events.send(EventMessage::FireCoreEvent(
                    CoreContext::RtpPacket(InternalRtpPacket {
                        packet,
                        payload_offset: rtp_body_start,
                        payload_end_pad: rtp_body_tail,
                    }),
                )));
            },
            DemuxedMut::Rtcp(mut rtcp) => {
                // Read video feedback from a copy, as one opaque compound: the
                // parsed view below cannot decrypt a packet that leads with feedback.
                #[cfg(feature = "panecord-require-dave")]
                if let Some(camera) = &self.camera {
                    let mut copy = raw;
                    if let Some(mut view) = MutableReceiverReportPacket::new(&mut copy) {
                        if let Ok((_, tail)) = self.cipher.decrypt_pkt_in_place(&mut view, 0) {
                            let end = copy.len().saturating_sub(tail);
                            copy.truncate(end);
                            camera.receive_rtcp(copy);
                        }
                    }
                }
                let packet_data = if self.config.decode_mode.should_decrypt() {
                    let out = self.cipher.decrypt_rtcp_in_place(&mut rtcp);

                    if let Err(ref e) = out {
                        warn!("RTCP decryption failed: {:?}", e);
                    }

                    out.ok()
                } else {
                    None
                };

                let (start, tail) = packet_data.unwrap_or_else(|| {
                    (
                        crypto_mode.payload_prefix_len(),
                        crypto_mode.payload_suffix_len(),
                    )
                });

                drop(interconnect.events.send(EventMessage::FireCoreEvent(
                    CoreContext::RtcpPacket(InternalRtcpPacket {
                        packet: packet.freeze(),
                        payload_offset: start,
                        payload_end_pad: tail,
                    }),
                )));
            },
            DemuxedMut::FailedParse(t) => {
                warn!("Failed to parse message of type {:?}.", t);
            },
            DemuxedMut::TooSmall => {
                warn!("Illegal UDP packet from voice server.");
            },
        }
    }
}

#[instrument(skip(interconnect, rx, cipher, camera))]
pub(crate) async fn runner(
    mut interconnect: Interconnect,
    rx: Receiver<UdpRxMessage>,
    cipher: Cipher,
    crypto_mode: CryptoMode,
    config: Config,
    udp_socket: UdpSocket,
    ssrc_signalling: Arc<SsrcTracker>,
    dave_session: Arc<RwLock<Option<davey::DaveSession>>>,
    dave_protocol_version: Arc<AtomicU16>,
    #[cfg(feature = "panecord-require-dave")] camera: Option<
        Arc<crate::driver::camera::CameraMedia>,
    >,
) {
    trace!("UDP receive handle started.");

    let mut state = UdpRx {
        cipher,
        crypto_mode,
        decoder_map: HashMap::new(),
        config,
        rx,
        ssrc_signalling,
        udp_socket,
        dave_session,
        dave_protocol_version,
        #[cfg(feature = "panecord-require-dave")]
        camera,
    };

    state.run(&mut interconnect).await;

    trace!("UDP receive handle stopped.");
}

#[inline]
fn rtp_valid(packet: &RtpPacket<'_>) -> bool {
    packet.get_version() == RTP_VERSION && packet.get_payload_type() == RTP_PROFILE_TYPE
}

#[cfg(feature = "panecord-require-dave")]
fn dave_frame_allowed(version: u16, authenticated: bool, body: &[u8]) -> bool {
    crate::driver::dave_version_supported(version) && authenticated && (body == crate::constants::SILENT_FRAME || (body.len() >= 11 && body[body.len() - DAVE_MAGIC_MARKER.len()..] == DAVE_MAGIC_MARKER))
}
#[cfg(all(test, feature = "panecord-require-dave"))]
mod panecord_tests {
    use super::*;
    #[test]
    fn receive_gate_rejects_plain_opus_and_unauthenticated_envelopes() {
        let mut frame = vec![0; 11];
        let end = frame.len();
        frame[end - DAVE_MAGIC_MARKER.len()..].copy_from_slice(&DAVE_MAGIC_MARKER);
        assert!(dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, true, &frame));
        assert!(!dave_frame_allowed(0, true, &frame));
        assert!(!dave_frame_allowed(u16::MAX, true, &frame));
        assert!(!dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, false, &frame));
        for len in 0..11 { assert!(!dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, true, &frame[..len])); }
        assert!(dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, true, &crate::constants::SILENT_FRAME));
        assert!(!dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, false, &crate::constants::SILENT_FRAME));
        assert!(!dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, true, &[0xf8,0xff,0xff]));
        frame[end-1] ^= 1;
        assert!(!dave_frame_allowed(davey::DAVE_PROTOCOL_VERSION, true, &frame));
    }
}
