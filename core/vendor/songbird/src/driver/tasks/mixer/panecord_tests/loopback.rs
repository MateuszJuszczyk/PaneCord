//! Exercise the real receiver, including jitter buffering and Opus decoding.
//! The two peers share no DAVE state. Only loopback sockets carry media.
use super::{ready_peers, Mixer};
use crate::{
    constants::*,
    driver::{
        camera::{Camera, CameraMedia, CameraTransport, H264_PAYLOAD_TYPE},
        tasks::{message::*, udp_rx},
        CryptoMode, DecodeConfig, DecodeMode,
    },
    events::CoreContext,
    input::{
        codecs::{get_codec_registry, get_probe},
        Input, RawAdapter,
    },
    model::id::UserId,
    tracks::Track,
    Config,
};
use discortp::{rtp::MutableRtpPacket, Packet};
use serde_json::json;
use std::{
    net::UdpSocket,
    sync::{atomic::AtomicU16, Arc, Mutex, RwLock},
    time::Duration,
};
use tokio::time::timeout;

const AUDIO: u32 = 70;
const VIDEO: u32 = 71;
const IDR: &[u8] = &[0, 0, 0, 1, 0x65, 0x88, 0x80];

#[tokio::test]
async fn local_peers_play_voice_and_screen_through_udp_receiver() {
    for mode in [CryptoMode::Aes256Gcm, CryptoMode::XChaCha20Poly1305] {
        for screen in [false, true] {
            timeout(Duration::from_secs(5), exchange(mode, screen))
                .await
                .expect("loopback receiver stalled");
        }
    }
}

async fn exchange(mode: CryptoMode, screen: bool) {
    let (publisher, viewer) = ready_peers();
    let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
    let sender = UdpSocket::bind("127.0.0.1:0").unwrap();
    sender.connect(socket.local_addr().unwrap()).unwrap();
    socket.connect(sender.local_addr().unwrap()).unwrap();
    socket.set_nonblocking(true).unwrap();
    let tone: [i16; STEREO_FRAME_SIZE] = std::array::from_fn(|i| {
        let cycles = if i % 2 == 0 { 9.0 } else { 20.0 };
        (10000.0 * (std::f32::consts::TAU * cycles * (i / 2) as f32 / MONO_FRAME_SIZE as f32).sin())
            as i16
    });
    let (mut mixer, (_core, events, _udp)) = Mixer::mock(tokio::runtime::Handle::current(), false);
    let install_microphone = |mixer: &mut Mixer, leading_silence: usize| {
        let bytes: Vec<_> = std::iter::repeat_n(0i16, leading_silence * STEREO_FRAME_SIZE)
            .chain(tone.iter().copied().cycle().take(10 * STEREO_FRAME_SIZE))
            .flat_map(|pcm| (f32::from(pcm) / 32768.0).to_le_bytes())
            .collect();
        let input: Input = RawAdapter::new(std::io::Cursor::new(bytes), 48_000, 2).into();
        let Input::Live(input, _) = input else {
            unreachable!()
        };
        let parsed = input.promote(get_codec_registry(), get_probe()).unwrap();
        let (handle, context) = Track::from(Input::Live(parsed, None)).into_context();
        mixer.handle_message(MixerMessage::SetTrack(Some(Box::new(context))), &mut []);
        handle
    };
    let _track = (!screen).then(|| install_microphone(&mut mixer, 0));
    let mut conn = mixer.conn_active.take().unwrap();
    let (ws, _messages) = flume::unbounded();
    let cipher = mode.cipher_from_key(&[7; 32]).unwrap();
    conn.udp_tx = sender;
    conn.cipher = cipher.clone();
    *conn.crypto_state.lock().unwrap() = mode.into();
    *conn.dave_session.write().unwrap() = Some(publisher);
    let camera = Arc::new(CameraMedia::new(screen.then_some(true)));
    camera.observe(2, &json!({"ssrc":AUDIO,"streams":[{"ssrc":VIDEO}]}));
    camera.observe(4, &json!({"video_codec":"H264"}));
    camera.install(CameraTransport {
        socket: conn.udp_tx.try_clone().unwrap(),
        cipher: cipher.clone(),
        nonce: conn.crypto_state.clone(),
        dave: conn.dave_session.clone(),
        version: conn.dave_protocol_version.clone(),
        ws: ws.downgrade(),
    });
    let screen_source = Camera::screen(true);
    if screen {
        conn.screen_publisher = Some(camera.clone());
        screen_source.attach(camera.clone());
        camera.record_announcement(true);
    }
    let mut packet = [0; VOICE_PACKET_MAX];
    mixer.handle_message(MixerMessage::SetConn(conn, AUDIO), &mut packet);
    let sources = Arc::new(SsrcTracker::default());
    sources.bind(UserId(1), AUDIO);
    let dave = Arc::new(RwLock::new(Some(viewer)));
    let version = Arc::new(AtomicU16::new(davey::DAVE_PROTOCOL_VERSION));
    let remote = Arc::new(CameraMedia::new(screen.then_some(false)));
    remote.observe(4, &json!({"video_codec":"H264"}));
    remote.observe(12, &json!({"user_id":"1","video_ssrc":VIDEO}));
    remote.install(CameraTransport {
        socket: socket.try_clone().unwrap(),
        cipher: cipher.clone(),
        nonce: Arc::new(Mutex::new(mode.into())),
        dave: dave.clone(),
        version: version.clone(),
        ws: ws.downgrade(),
    });
    let (stop, commands) = flume::unbounded();
    let rx = tokio::spawn(udp_rx::runner(
        mixer.interconnect.clone(),
        commands,
        cipher,
        mode,
        Config::default().decode_mode(DecodeMode::Decode(DecodeConfig::default())),
        tokio::net::UdpSocket::from_std(socket).unwrap(),
        sources.clone(),
        dave,
        version,
        Some(remote.clone()),
    ));

    let mut build = |mixer: &mut Mixer, index: u16| {
        if screen {
            let epoch = screen_source.screen_audio_epoch().unwrap();
            assert!(screen_source.enqueue_screen_audio(epoch, &tone));
        }
        let mut rtp = MutableRtpPacket::new(&mut packet).unwrap();
        rtp.set_version(RTP_VERSION);
        rtp.set_payload_type(RTP_PROFILE_TYPE);
        rtp.set_sequence(65530u16.wrapping_add(index).into());
        rtp.set_timestamp((u32::from(index) * MONO_FRAME_SIZE as u32).into());
        let len = mixer.mix_and_build_packet(&mut packet).unwrap();
        assert!(len > 0);
        packet[..len].to_vec()
    };

    // An SSRC reused across a rejoin must not play even one old buffered frame.
    for index in 0..3 {
        let bytes = build(&mut mixer, index);
        mixer.send_packet(&bytes).unwrap();
        loop {
            if let EventMessage::FireCoreEvent(CoreContext::RtpPacket(_)) =
                events.recv_async().await.unwrap()
            {
                break;
            }
        }
    }
    sources.unbind(UserId(1));
    sources.bind(UserId(1), AUDIO);
    // One small Annex B unit in a single NAL packet, through the same UDP socket.
    assert_eq!(
        camera
            .send(IDR, |ssrc, encrypted| {
                let mut rtp = vec![0x80, 0x80 | H264_PAYLOAD_TYPE, 0, 1, 0, 0, 0, 0];
                rtp.extend_from_slice(&ssrc.to_be_bytes());
                rtp.extend_from_slice(encrypted.strip_prefix(&[0, 0, 0, 1])?);
                Some(vec![rtp])
            })
            .unwrap(),
        1
    );
    let packets: Vec<_> = (3..8).map(|i| build(&mut mixer, i)).collect();
    let mut damaged = packets[0].clone();
    damaged[12] ^= 1;
    mixer.send_packet(&damaged).unwrap();
    for index in [0, 2, 1, 3, 4] {
        mixer.send_packet(&packets[index]).unwrap();
    }
    read_batch(&events, 3, screen, Phase::Active).await;
    let (generation, mut frames) = remote.drain();
    assert_eq!(frames.len(), 1);
    let frame = frames.pop().unwrap();
    assert!(frame.marker);
    assert_eq!((frame.ssrc, frame.user), (VIDEO, 1));
    let unit = [&IDR[..4], frame.payload.as_slice()].concat();
    assert_eq!(
        remote
            .decrypt(generation, frame.user, VIDEO, frame.codec, &unit)
            .as_deref(),
        Some(IDR)
    );

    if !screen {
        mixer.handle_message(MixerMessage::SetMute(true), &mut []);
        mixer.handle_message(MixerMessage::SetTrack(None), &mut []);
        for i in 8..13 {
            let silence = build(&mut mixer, i);
            mixer.send_packet(&silence).unwrap();
        }
        assert_eq!(
            mixer
                .mix_and_build_packet(&mut [0; VOICE_PACKET_MAX])
                .unwrap(),
            0
        );
        read_batch(&events, 8, false, Phase::Muted).await;
        mixer.handle_message(MixerMessage::SetMute(false), &mut []);
        let _fresh = install_microphone(&mut mixer, 1);
        for i in 13..18 {
            let fresh = build(&mut mixer, i);
            mixer.send_packet(&fresh).unwrap();
        }
        read_batch(&events, 13, false, Phase::Resumed).await;
    }
    drop(stop);
    rx.await.unwrap();
}

enum Phase {
    Active,
    Muted,
    Resumed,
}

async fn read_batch(
    events: &flume::Receiver<EventMessage>,
    start: u16,
    screen: bool,
    phase: Phase,
) {
    let muted = matches!(phase, Phase::Muted);
    let mut next = start;
    let mut accepted = 0;
    while next < start + 5 {
        match events.recv_async().await.unwrap() {
            EventMessage::FireCoreEvent(CoreContext::RtpPacket(_)) => accepted += 1,
            EventMessage::FireCoreEvent(CoreContext::VoiceTick(tick)) => {
                let Some(data) = tick.speaking.get(&AUDIO) else {
                    continue;
                };
                assert_eq!(data.user_id, Some(UserId(1)));
                let packet = data.packet.as_ref().unwrap();
                let rtp = packet.rtp();
                assert_eq!(u16::from(rtp.get_sequence()), 65530u16.wrapping_add(next));
                assert_eq!(rtp.get_extension() != 0, screen);
                let payload = rtp.payload();
                let opus = &payload[packet.payload_offset..payload.len() - packet.payload_end_pad];
                assert_eq!(opus == SILENT_FRAME, muted);
                let pcm = data.decoded_voice.as_ref().unwrap();
                assert_eq!(pcm.len(), STEREO_FRAME_SIZE);
                // Opus overlaps the first silence packet with prior audio. The
                // new track starts with a full silent frame after the pause.
                if (muted && next > start) || (matches!(phase, Phase::Resumed) && next == start) {
                    let peak = pcm.iter().map(|s| s.unsigned_abs()).max().unwrap();
                    assert!(peak < 100, "stale audio at tick {next}: peak {peak}");
                } else if !muted && next >= start + 3 {
                    for (channel, cycles) in [(0, 9.0), (1, 20.0)] {
                        // Tone magnitude at 450 Hz on the left and 1 kHz on the right.
                        // A channel swap, silence or noise must not count as a pass.
                        let (mut sin, mut cos) = (0.0, 0.0);
                        for (i, &sample) in pcm[channel..].iter().step_by(2).enumerate() {
                            let phase =
                                std::f32::consts::TAU * cycles * i as f32 / MONO_FRAME_SIZE as f32;
                            sin += phase.sin() * f32::from(sample);
                            cos += phase.cos() * f32::from(sample);
                        }
                        let magnitude = 2.0 * sin.hypot(cos) / MONO_FRAME_SIZE as f32;
                        assert!(
                            magnitude > 3000.0,
                            "missing tone {channel} at {next} (screen {screen}): {magnitude}"
                        );
                    }
                }
                next += 1;
            },
            _ => {},
        }
    }
    assert_eq!(accepted, 5);
}
