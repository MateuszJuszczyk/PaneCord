use super::*;
use crate::{
    constants::{RTP_PROFILE_TYPE, RTP_VERSION, STEREO_FRAME_SIZE, VOICE_PACKET_MAX},
    driver::{
        camera::{Camera, CameraMedia, CameraTransport, H264_PAYLOAD_TYPE},
        scheduler::Scheduler,
        tasks::mixer::Mixer,
        CryptoMode, CryptoState,
    },
};
use discortp::{rtp::MutableRtpPacket, MutablePacket};
use futures::StreamExt;
use openmls::prelude::{tls_codec::Serialize as _, *};
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;
use opus2::{Channels, Decoder};
use serde_json::{json, Value};
use serenity_voice_model::payload::{DaveExecuteTransition, DavePrepareTransition};
use std::{
    io::ErrorKind,
    net::UdpSocket,
    num::{NonZeroU64, Wrapping},
};
use tokio::{net::TcpListener, time::timeout};
use tokio_tungstenite::WebSocketStream;
use url::Url;

const AUDIO_SSRC: u32 = 70;
const VIDEO_SSRC: u32 = 71;
const CHANNEL: u64 = 3;

fn prepare_group() -> (davey::DaveSession, davey::DaveSession, Vec<u8>) {
    let version = NonZeroU16::new(davey::DAVE_PROTOCOL_VERSION).unwrap();
    let mut publisher = davey::DaveSession::new(version, 1, CHANNEL, None).unwrap();
    let mut viewer = davey::DaveSession::new(version, 2, CHANNEL, None).unwrap();
    let signer = SignatureKeyPair::new(SignatureScheme::ECDSA_SECP256R1_SHA256).unwrap();
    let external_sender = ExternalSender::new(
        signer.public().to_vec().into(),
        BasicCredential::new(b"local voice test".to_vec()).into(),
    )
    .tls_serialize_detached()
    .unwrap();
    publisher.set_external_sender(&external_sender).unwrap();
    viewer.set_external_sender(&external_sender).unwrap();

    let provider = OpenMlsRustCrypto::default();
    let key_package = viewer.create_key_package().unwrap();
    let key_package = KeyPackageIn::tls_deserialize_exact_bytes(&key_package)
        .unwrap()
        .validate(provider.crypto(), ProtocolVersion::Mls10)
        .unwrap();
    let group = publisher.group().unwrap();
    let proposal = ExternalProposal::new_add::<OpenMlsRustCrypto>(
        key_package,
        group.group_id().clone(),
        group.epoch(),
        &signer,
        SenderExtensionIndex::new(0),
    )
    .unwrap()
    .tls_serialize_detached()
    .unwrap();
    let proposals = VLBytes::new(proposal).tls_serialize_detached().unwrap();
    let result = publisher
        .process_proposals(
            davey::ProposalsOperationType::APPEND,
            &proposals,
            Some(&[1, 2]),
        )
        .unwrap()
        .unwrap();
    viewer.process_welcome(&result.welcome.unwrap()).unwrap();
    (publisher, viewer, result.commit)
}

async fn recv_json(peer: &mut WebSocketStream<tokio::net::TcpStream>) -> Value {
    let frame = timeout(Duration::from_secs(2), peer.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    serde_json::from_str(frame.to_text().unwrap()).unwrap()
}

async fn assert_publisher_signals(peer: &mut WebSocketStream<tokio::net::TcpStream>) {
    assert_eq!(
        recv_json(peer).await,
        json!({"op":5,"d":{"delay":0,"speaking":2,"ssrc":AUDIO_SSRC}})
    );
    let video = recv_json(peer).await;
    assert_eq!(video["op"], 12);
    assert_eq!(video["d"]["audio_ssrc"], AUDIO_SSRC);
    assert_eq!(video["d"]["video_ssrc"], VIDEO_SSRC);
    assert_eq!(video["d"]["streams"][0]["active"], true);
}

#[tokio::test]
async fn soundshare_signals_and_sends_stereo_opus_until_transition() {
    for mode in [CryptoMode::Aes256Gcm, CryptoMode::XChaCha20Poly1305] {
        exchange_soundshare(mode).await;
    }
}

async fn exchange_soundshare(mode: CryptoMode) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let peer = tokio::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        tokio_tungstenite::accept_async(socket).await.unwrap()
    });
    let mut ws = WsStream::connect(Url::parse(&format!("ws://{address}")).unwrap())
        .await
        .unwrap();
    let mut peer = peer.await.unwrap();

    let receiver = UdpSocket::bind("127.0.0.1:0").unwrap();
    receiver
        .set_read_timeout(Some(Duration::from_secs(2)))
        .unwrap();
    let sender = UdpSocket::bind("127.0.0.1:0").unwrap();
    sender.connect(receiver.local_addr().unwrap()).unwrap();
    sender.set_nonblocking(true).unwrap();
    let (publisher, mut viewer, commit) = prepare_group();
    let camera = Arc::new(CameraMedia::new(Some(true)));
    camera.observe(
        2,
        &json!({"ssrc":AUDIO_SSRC,"streams":[{"ssrc":VIDEO_SSRC}]}),
    );
    camera.observe(4, &json!({"video_codec":"H264"}));
    let handle = Camera::screen(true);
    let (ws_tx, ws_rx) = flume::unbounded();
    let (mut mixer, _listeners) = Mixer::mock(tokio::runtime::Handle::current(), false);
    let mut conn = mixer.conn_active.take().unwrap();
    conn.cipher = mode.cipher_from_key(&[7; 32]).unwrap();
    *conn.crypto_state.lock().unwrap() = match mode {
        CryptoMode::Aes256Gcm => CryptoState::Aes256Gcm(Wrapping(42)),
        CryptoMode::XChaCha20Poly1305 => CryptoState::XChaCha20Poly1305(Wrapping(42)),
    };
    *conn.dave_session.write().unwrap() = Some(publisher);
    conn.udp_tx = sender;
    conn.screen_publisher = Some(camera.clone());
    camera.install(CameraTransport {
        socket: conn.udp_tx.try_clone().unwrap(),
        cipher: conn.cipher.clone(),
        nonce: conn.crypto_state.clone(),
        dave: conn.dave_session.clone(),
        version: conn.dave_protocol_version.clone(),
        ws: ws_tx.downgrade(),
    });
    handle.attach(camera.clone());
    ws.1 = Some(camera.clone());
    let mut aux = AuxNetwork::new(
        ws_rx,
        ws,
        AUDIO_SSRC,
        5000.0,
        0,
        ConnectionInfo {
            channel_id: NonZeroU64::new(CHANNEL).unwrap().into(),
            endpoint: address.to_string(),
            guild_id: NonZeroU64::new(CHANNEL).unwrap().into(),
            session_id: String::new(),
            token: String::new(),
            user_id: NonZeroU64::new(1).unwrap().into(),
        },
        conn.dave_session.clone(),
        conn.dave_protocol_version.clone(),
        #[cfg(feature = "receive")]
        Arc::new(SsrcTracker::default()),
    );
    let mut packet = [0; VOICE_PACKET_MAX];
    let mut rtp = MutableRtpPacket::new(&mut packet).unwrap();
    rtp.set_version(RTP_VERSION);
    rtp.set_payload_type(RTP_PROFILE_TYPE);
    mixer.handle_message(MixerMessage::SetConn(conn, AUDIO_SSRC), &mut packet);
    assert!(mixer.has_media_source());
    assert!(mixer.tracks.is_empty());
    assert_eq!(handle.screen_audio_epoch(), None);
    assert_eq!(mixer.mix_and_build_packet(&mut packet).unwrap(), 0);

    let interconnect = mixer.interconnect.clone();
    aux.process_ws(
        &interconnect,
        GatewayEvent::DaveMlsAnnounceCommitTransition(
            serenity_voice_model::payload::DaveMlsAnnounceCommitTransition {
                transition_id: 0,
                commit_message: commit,
            },
        ),
    )
    .await
    .unwrap();
    assert_publisher_signals(&mut peer).await;
    let epoch = handle.screen_audio_epoch().unwrap();
    let tone: [i16; STEREO_FRAME_SIZE] = std::array::from_fn(|index| {
        let hz = if index % 2 == 0 { 440.0 } else { 997.0 };
        let t = (index / 2) as f32 / 48_000.0;
        (10_000.0 * (std::f32::consts::TAU * hz * t).sin()) as i16
    });
    assert!(handle.enqueue_screen_audio(epoch, &tone));
    let length = mixer.mix_and_build_packet(&mut packet).unwrap();
    assert!(length > 40);
    mixer.send_packet(&packet[..length]).unwrap();
    let mut received = [0; VOICE_PACKET_MAX];
    let len = receiver.recv(&mut received).unwrap();
    assert_eq!(len, length);
    assert_eq!(&received[..2], &[0x90, 120]);
    assert_eq!(
        &received[8..16],
        &[0, 0, 0, AUDIO_SSRC as u8, 0xbe, 0xde, 0, 1]
    );
    assert_eq!(&received[len - 4..len], &42u32.to_be_bytes());
    let cipher = &mixer.conn_active.as_ref().unwrap().cipher;
    let mut tampered = received;
    tampered[13] ^= 1;
    assert!(cipher
        .decrypt_pkt_in_place(&mut MutableRtpPacket::new(&mut tampered[..len]).unwrap(), 4)
        .is_err());
    let mut wire = MutableRtpPacket::new(&mut received[..len]).unwrap();
    let (_, trailer) = cipher.decrypt_pkt_in_place(&mut wire, 4).unwrap();
    let body = &wire.payload_mut()[..len - 12 - trailer];
    assert_eq!(&body[4..8], &[0x90, 0x04, 0, 0]);
    assert!(body.ends_with(&[0xfa, 0xfa]));
    let opus = viewer
        .decrypt(1, davey::MediaType::AUDIO, &body[8..])
        .unwrap();
    let mut decoder = Decoder::new(48_000, Channels::Stereo).unwrap();
    let mut pcm = [0; STEREO_FRAME_SIZE];
    assert_eq!(
        decoder.decode(&opus, &mut pcm, false).unwrap(),
        STEREO_FRAME_SIZE / 2
    );
    for channel in 0..2 {
        assert!(pcm[channel..]
            .iter()
            .step_by(2)
            .any(|&sample| sample.abs() > 2000));
    }
    let tone_energy = |channel: usize, hz: f32| {
        let (sin, cos) = pcm[channel..].iter().step_by(2).enumerate().fold(
            (0.0, 0.0),
            |(sin, cos), (index, &sample)| {
                let phase = std::f32::consts::TAU * hz * index as f32 / 48_000.0;
                let (s, c) = phase.sin_cos();
                (sin + f32::from(sample) * s, cos + f32::from(sample) * c)
            },
        );
        sin * sin + cos * cos
    };
    assert!(tone_energy(0, 440.0) > 4.0 * tone_energy(0, 997.0));
    assert!(tone_energy(1, 997.0) > 4.0 * tone_energy(1, 440.0));

    let frame = [0, 0, 0, 1, 0x65, 0x88, 0x80];
    assert_eq!(
        camera
            .send(&frame, |ssrc, encrypted| {
                let mut packet = vec![0x80, H264_PAYLOAD_TYPE, 0, 1, 0, 0, 0, 0];
                packet.extend_from_slice(&ssrc.to_be_bytes());
                packet.extend_from_slice(encrypted);
                Some(vec![packet])
            })
            .unwrap(),
        1
    );
    let len = receiver.recv(&mut received).unwrap();
    assert_eq!(&received[len - 4..len], &43u32.to_be_bytes());

    assert!(handle.enqueue_screen_audio(epoch, &tone));
    let stale_len = mixer.mix_and_build_packet(&mut packet).unwrap();
    assert!(stale_len > 0);
    assert!(handle.enqueue_screen_audio(epoch, &tone));
    aux.process_ws(
        &interconnect,
        GatewayEvent::DavePrepareTransition(DavePrepareTransition {
            protocol_version: davey::DAVE_PROTOCOL_VERSION,
            transition_id: 7,
        }),
    )
    .await
    .unwrap();
    assert_eq!(handle.screen_audio_epoch(), None);
    assert!(!handle.enqueue_screen_audio(epoch, &tone));
    aux.process_ws(
        &interconnect,
        GatewayEvent::DaveExecuteTransition(DaveExecuteTransition { transition_id: 7 }),
    )
    .await
    .unwrap();
    assert_publisher_signals(&mut peer).await;
    assert_ne!(handle.screen_audio_epoch(), Some(epoch));
    mixer.send_packet(&packet[..stale_len]).unwrap();
    receiver.set_nonblocking(true).unwrap();
    assert_eq!(
        receiver.recv(&mut received).unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    assert_eq!(mixer.mix_and_build_packet(&mut packet).unwrap(), 0);

    // Exercise promotion from Songbird's idle scheduler with a publisher and no track.
    let scheduler = Scheduler::default();
    let (scheduled_tx, scheduled_rx) = flume::unbounded();
    scheduler.new_mixer(
        &crate::Config::default(),
        Interconnect {
            mixer: scheduled_tx.clone(),
            ..interconnect
        },
        scheduled_rx,
    );
    scheduled_tx
        .send(MixerMessage::SetConn(
            mixer.conn_active.take().unwrap(),
            AUDIO_SSRC,
        ))
        .unwrap();
    assert!(handle.enqueue_screen_audio(handle.screen_audio_epoch().unwrap(), &tone));
    let receiver = tokio::net::UdpSocket::from_std(receiver).unwrap();
    let sent = timeout(Duration::from_secs(2), receiver.recv(&mut received))
        .await
        .unwrap()
        .unwrap();
    assert!(sent > 40);
    assert_eq!(&received[..2], &[0x90, 120]);
    scheduled_tx.send(MixerMessage::Poison).unwrap();
}

#[tokio::test]
async fn epoch_gap_suppresses_camera_sends_and_screen_audio_queue() {
    let (mut publisher, _viewer, commit) = prepare_group();
    publisher.process_commit(&commit).unwrap();
    let publisher = publisher;
    let camera = Arc::new(CameraMedia::new(Some(true)));
    camera.observe(
        2,
        &json!({"ssrc": AUDIO_SSRC, "streams": [{"ssrc": VIDEO_SSRC}]}),
    );
    camera.observe(4, &json!({"video_codec": "H264"}));
    let (mut mixer, _listeners) = Mixer::mock(tokio::runtime::Handle::current(), false);
    let mut conn = mixer.conn_active.take().unwrap();
    // Camera packets are really UDP-sent; aim them at a bound local socket.
    let receiver = UdpSocket::bind("127.0.0.1:0").unwrap();
    let sender = UdpSocket::bind("127.0.0.1:0").unwrap();
    sender.connect(receiver.local_addr().unwrap()).unwrap();
    conn.udp_tx = sender;
    *conn.dave_session.write().unwrap() = Some(publisher);
    let (ws_tx, _ws_rx) = flume::unbounded();
    camera.install(CameraTransport {
        socket: conn.udp_tx.try_clone().unwrap(),
        cipher: conn.cipher.clone(),
        nonce: conn.crypto_state.clone(),
        dave: conn.dave_session.clone(),
        version: conn.dave_protocol_version.clone(),
        ws: ws_tx.downgrade(),
    });
    mixer.conn_active = Some(conn);
    let handle = Camera::screen(true);
    handle.attach(camera.clone());

    let frame = [0, 0, 0, 1, 0x65, 0x88, 0x80];
    let send = |camera: &Arc<CameraMedia>| {
        camera
            .send(&frame, |ssrc, encrypted| {
                let mut packet = vec![0x80, H264_PAYLOAD_TYPE, 0, 1, 0, 0, 0, 0];
                packet.extend_from_slice(&ssrc.to_be_bytes());
                packet.extend_from_slice(encrypted);
                Some(vec![packet])
            })
            .unwrap()
    };
    camera.record_announcement(true);
    assert_eq!(send(&camera), 1, "a ready group sends camera frames");
    assert!(camera.status().1);
    let epoch = camera.screen_audio_epoch().expect("screen audio armed");
    let tone = [3_i16; STEREO_FRAME_SIZE];
    assert!(handle.enqueue_screen_audio(epoch, &tone));
    assert!(camera.take_screen_audio().is_some());

    // The gap: transition pending and a fresh, unready session. Every
    // sender is suppressed and queued screen audio from before is gone.
    assert!(handle.enqueue_screen_audio(epoch, &tone));
    camera.transition(true);
    assert!(!camera.status().1);
    assert_eq!(send(&camera), 0, "no camera frame leaves during the gap");
    assert_eq!(camera.take_screen_audio(), None, "pre-gap screen audio is discarded");
    assert!(!handle.enqueue_screen_audio(epoch, &tone));
    camera.transition(false);
    let version = NonZeroU16::new(davey::DAVE_PROTOCOL_VERSION).unwrap();
    *mixer
        .conn_active
        .as_ref()
        .unwrap()
        .dave_session
        .write()
        .unwrap() = Some(davey::DaveSession::new(version, 1, CHANNEL, None).unwrap());
    assert_eq!(send(&camera), 0, "an unready successor session still sends nothing");

    // The new group is established: re-announce, then sending resumes.
    let (mut publisher, _viewer, commit) = prepare_group();
    publisher.process_commit(&commit).unwrap();
    let publisher = publisher;
    *mixer
        .conn_active
        .as_ref()
        .unwrap()
        .dave_session
        .write()
        .unwrap() = Some(publisher);
    camera.record_announcement(true);
    assert_eq!(send(&camera), 1);
}
