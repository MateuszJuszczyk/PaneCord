pub mod error;

#[cfg(feature = "receive")]
use super::tasks::udp_rx;
use super::{
    crypto::Cipher,
    tasks::{
        message::*,
        ws::{self as ws_task, AuxNetwork},
    },
    Config,
    CryptoMode,
};
use crate::{
    constants::*,
    model::{
        payload::{Identify, Resume, SelectProtocol},
        Event as GatewayEvent,
        ProtocolData,
    },
    ws::WsStream,
    ConnectionInfo,
};
use discortp::discord::{IpDiscoveryPacket, IpDiscoveryType, MutableIpDiscoveryPacket};
use error::{Error, Result};
use flume::Sender;
use serenity_voice_model::payload::DaveMlsKeyPackage;
use socket2::Socket;
use std::sync::{atomic::AtomicU16, Arc, RwLock};
use std::{net::IpAddr, num::NonZeroU16, str::FromStr};
use tokio::{net::UdpSocket, spawn, time::timeout};
use tracing::{debug, info, instrument};
use url::Url;

const MAX_BUFFERED_EVENTS: usize = 256;

pub(crate) struct Connection {
    pub(crate) info: ConnectionInfo,
    pub(crate) ssrc: u32,
    pub(crate) ws: Sender<WsMessage>,
    #[cfg(feature = "receive")]
    ssrc_tracker: Arc<SsrcTracker>,
    #[cfg(feature = "panecord-require-dave")]
    camera: Option<Arc<super::camera::CameraMedia>>,
    #[cfg(feature = "panecord-require-dave")]
    sequence: Option<Arc<std::sync::atomic::AtomicI64>>,
}

impl Connection {
    pub(crate) async fn new(
        info: ConnectionInfo,
        interconnect: &Interconnect,
        config: &Config,
        idx: usize,
    ) -> Result<Connection> {
        if let Some(t) = config.driver_timeout {
            timeout(
                t.into(),
                Connection::new_inner(info, interconnect, config, idx),
            )
            .await?
        } else {
            Connection::new_inner(info, interconnect, config, idx).await
        }
    }

    pub(crate) async fn new_inner(
        info: ConnectionInfo,
        interconnect: &Interconnect,
        config: &Config,
        idx: usize,
    ) -> Result<Connection> {
        #[cfg(feature = "panecord-require-dave")]
        let screen = config
            .camera
            .as_ref()
            .and_then(|camera| camera.screen_mode());
        #[cfg(feature = "panecord-require-dave")]
        let version = if config.camera.is_some() {
            8
        } else {
            VOICE_GATEWAY_VERSION
        };
        #[cfg(not(feature = "panecord-require-dave"))]
        let version = VOICE_GATEWAY_VERSION;
        let url = generate_url(&info.endpoint, version)?;

        let mut client = WsStream::connect(url).await?;
        let (ws_msg_tx, ws_msg_rx) = flume::unbounded();

        let mut hello = None;
        let mut ready = None;

        #[cfg(feature = "panecord-require-dave")]
        {
            client.1 = config
                .camera
                .as_ref()
                .map(|camera| {
                    Arc::new(
                        super::camera::CameraMedia::new(screen)
                            .with_quality(camera.video_quality())
                            .with_hevc_receive(camera.hevc_receive()),
                    )
                });
            client.2 = client
                .1
                .as_ref()
                .map(|_| Arc::new(std::sync::atomic::AtomicI64::new(-1)));
        }

        let identify = GatewayEvent::from(Identify {
            server_id: info.guild_id.into(),
            session_id: info.session_id.clone(),
            token: info.token.clone(),
            user_id: info.user_id.into(),
            max_dave_protocol_version: Some(davey::DAVE_PROTOCOL_VERSION),
        });
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = client.camera() {
            let mut data = serde_json::to_value(&identify).expect("voice identify serializes");
            data["d"]["video"] = true.into();
            data["d"]["streams"] = if camera.sends_video() {
                serde_json::json!([{"type":"video","rid":"100","quality":100}])
            } else {
                serde_json::json!([])
            };
            client.send_value(&data).await?;
        } else {
            client.send_json(&identify).await?;
        }
        #[cfg(not(feature = "panecord-require-dave"))]
        client.send_json(&identify).await?;

        loop {
            let Some(value) = client.recv_event().await? else {
                continue;
            };

            match value {
                GatewayEvent::Ready(r) => {
                    ready = Some(r);
                    if hello.is_some() {
                        break;
                    }
                },
                GatewayEvent::Hello(h) => {
                    validate_heartbeat(h.heartbeat_interval)?;
                    hello = Some(h);
                    if ready.is_some() {
                        break;
                    }
                },
                other => {
                    // Discord hold back per-user connection state until after this handshake.
                    // There's no guarantee that will remain the case, so buffer it like all
                    // subsequent steps where we know they *do* send these packets.
                    debug!("Expected ready/hello; got: {:?}", other);
                    buffer_event(&ws_msg_tx, other)?;
                },
            }
        }

        let hello =
            hello.expect("Hello packet expected in connection initialisation, but not found.");
        let ready =
            ready.expect("Ready packet expected in connection initialisation, but not found.");
        if ready.ssrc == 0 || ready.port == 0 {
            return Err(Error::IllegalDiscoveryResponse);
        }

        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = client.camera() {
            if screen == Some(true) && camera.status().0.is_none() {
                return Err(Error::IllegalVideoNegotiation);
            }
            if camera.receives_video() {
                client.send_value(&camera.announcement(false)).await?;
            }
        }

        let chosen_crypto = CryptoMode::negotiate(&ready.modes, Some(config.crypto_mode))?;

        info!(
            "Crypto scheme negotiation -- wanted {:?}. Chose {:?} from modes {:?}.",
            config.crypto_mode, chosen_crypto, ready.modes
        );

        let udp = UdpSocket::bind(if ready.ip.is_ipv4() {
            "0.0.0.0:0"
        } else {
            "[::]:0"
        })
        .await?;

        // Optimisation for non-receive case: set rx buffer size to zero.
        let udp = if cfg!(feature = "receive") {
            udp
        } else {
            let socket = Socket::from(udp.into_std()?);

            // Some operating systems do not allow setting the recv buffer to 0.
            #[cfg(any(target_os = "linux", target_os = "windows"))]
            socket.set_recv_buffer_size(0)?;

            UdpSocket::from_std(socket.into())?
        };

        udp.connect((ready.ip, ready.port)).await?;

        // Follow Discord's IP Discovery procedures, in case NAT tunnelling is needed.
        const DISCOVERY_SIZE: usize = IpDiscoveryPacket::const_packet_size();
        let mut bytes = [0; DISCOVERY_SIZE + 1];
        {
            let mut view = MutableIpDiscoveryPacket::new(&mut bytes[..DISCOVERY_SIZE]).expect(
                "Too few bytes in 'bytes' for IPDiscovery packet.\
                    (Blame: IpDiscoveryPacket::const_packet_size()?)",
            );
            view.set_pkt_type(IpDiscoveryType::Request);
            view.set_length(70);
            view.set_ssrc(ready.ssrc);
        }

        udp.send(&bytes[..DISCOVERY_SIZE]).await?;

        let (len, _addr) = udp.recv_from(&mut bytes).await?;
        {
            if len != DISCOVERY_SIZE {
                return Err(Error::IllegalDiscoveryResponse);
            }
            let view =
                IpDiscoveryPacket::new(&bytes[..len]).ok_or(Error::IllegalDiscoveryResponse)?;

            if view.get_pkt_type() != IpDiscoveryType::Response
                || view.get_length() != 70
                || view.get_ssrc() != ready.ssrc
                || view.get_port() == 0
            {
                return Err(Error::IllegalDiscoveryResponse);
            }

            // We could do something clever like binary search,
            // but possibility of UDP spoofing precludes us from
            // making the assumption we can find a "left edge" of '\0's.
            let nul_byte_index = view
                .get_address_raw()
                .iter()
                .position(|&b| b == 0)
                .ok_or(Error::IllegalIp)?;

            let address_str = std::str::from_utf8(&view.get_address_raw()[..nul_byte_index])
                .map_err(|_| Error::IllegalIp)?;

            let address = IpAddr::from_str(address_str).map_err(|_| Error::IllegalIp)?;

            let select = GatewayEvent::from(SelectProtocol {
                protocol: "udp".into(),
                data: ProtocolData {
                    address,
                    mode: chosen_crypto.to_request_str().into(),
                    port: view.get_port(),
                },
            });
            #[cfg(feature = "panecord-require-dave")]
            if let Some(media) = client.1.as_ref() {
                media.record_encryption_mode(chosen_crypto.to_request_str());
            }
            #[cfg(feature = "panecord-require-dave")]
            if let Some(camera) = client.camera() {
                let mut data =
                    serde_json::to_value(&select).expect("voice protocol selection serializes");
                data["d"]["codecs"] = super::camera::select_codecs(
                    camera.sends_video(),
                    camera.receives_video(),
                    camera.hevc_receive(),
                );
                client.send_value(&data).await?;
            } else {
                client.send_json(&select).await?;
            }
            #[cfg(not(feature = "panecord-require-dave"))]
            client.send_json(&select).await?;
        }

        let (cipher, dave_session, dave_protocol_version) =
            init_cipher(&mut client, &info, chosen_crypto, &ws_msg_tx).await?;
        let dave_session = Arc::new(RwLock::new(dave_session));
        let dave_protocol_version = Arc::new(dave_protocol_version);

        info!("Connected to: {}", info.endpoint);

        info!("WS heartbeat duration {}ms.", hello.heartbeat_interval);

        #[cfg(feature = "receive")]
        let (udp_receiver_msg_tx, udp_receiver_msg_rx) = flume::unbounded();

        // NOTE: This causes the UDP Socket on "receive" to be non-blocking,
        // and the standard to be blocking. A UDP send should only WouldBlock if
        // you're sending more data than the OS can handle (not likely, and
        // at that point you should scale horizontally).
        //
        // If this is a problem for anyone, we can make non-blocking sends
        // queue up a delayed send up to a limit.
        #[cfg(feature = "receive")]
        let (udp_rx, udp_tx) = {
            let udp_tx = udp.into_std()?;
            let udp_rx = UdpSocket::from_std(udp_tx.try_clone()?)?;
            (udp_rx, udp_tx)
        };
        #[cfg(not(feature = "receive"))]
        let udp_tx = udp.into_std()?;

        let ssrc = ready.ssrc;

        let nonce = Arc::new(std::sync::Mutex::new(chosen_crypto.into()));
        #[cfg(feature = "panecord-require-dave")]
        let camera = client.camera().cloned();
        #[cfg(feature = "panecord-require-dave")]
        let sequence = client.2.clone();
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = &camera {
            camera.install(super::camera::CameraTransport {
                socket: udp_tx.try_clone()?,
                cipher: cipher.clone(),
                nonce: nonce.clone(),
                dave: dave_session.clone(),
                version: dave_protocol_version.clone(),
                ws: ws_msg_tx.downgrade(),
            });
        }

        let mix_conn = MixerConnection {
            #[cfg(feature = "receive")]
            cipher: cipher.clone(),
            #[cfg(not(feature = "receive"))]
            cipher,
            dave_session: dave_session.clone(),
            dave_protocol_version: dave_protocol_version.clone(),
            #[cfg(feature = "panecord-require-dave")]
            screen_publisher: camera.clone().filter(|camera| camera.publishes_screen()),
            crypto_state: nonce,
            #[cfg(feature = "receive")]
            udp_rx: udp_receiver_msg_tx,
            udp_tx,
        };

        interconnect
            .mixer
            .send(MixerMessage::Ws(Some(ws_msg_tx.clone())))?;

        interconnect
            .mixer
            .send(MixerMessage::SetConn(mix_conn, ready.ssrc))?;

        #[cfg(feature = "panecord-require-dave")]
        if let (Some(handle), Some(camera)) = (&config.camera, &camera) {
            handle.attach(camera.clone());
        }

        #[cfg(feature = "receive")]
        let ssrc_tracker = Arc::new(SsrcTracker::default());

        let ws_state = AuxNetwork::new(
            ws_msg_rx,
            client,
            ssrc,
            hello.heartbeat_interval,
            idx,
            info.clone(),
            #[cfg(not(feature = "receive"))]
            dave_session,
            #[cfg(not(feature = "receive"))]
            dave_protocol_version,
            #[cfg(feature = "receive")]
            dave_session.clone(),
            #[cfg(feature = "receive")]
            dave_protocol_version.clone(),
            #[cfg(feature = "receive")]
            ssrc_tracker.clone(),
        );

        spawn(ws_task::runner(interconnect.clone(), ws_state));

        #[cfg(feature = "receive")]
        spawn(udp_rx::runner(
            interconnect.clone(),
            udp_receiver_msg_rx,
            cipher,
            chosen_crypto,
            config.clone(),
            udp_rx,
            ssrc_tracker.clone(),
            dave_session,
            dave_protocol_version,
            #[cfg(feature = "panecord-require-dave")]
            camera.clone(),
        ));

        Ok(Connection {
            info,
            ssrc,
            ws: ws_msg_tx,
            #[cfg(feature = "receive")]
            ssrc_tracker,
            #[cfg(feature = "panecord-require-dave")]
            camera,
            #[cfg(feature = "panecord-require-dave")]
            sequence,
        })
    }

    #[instrument(skip(self))]
    pub async fn reconnect(&mut self, config: &Config) -> Result<()> {
        if let Some(t) = config.driver_timeout {
            timeout(t.into(), self.reconnect_inner()).await?
        } else {
            self.reconnect_inner().await
        }
    }

    #[instrument(skip(self))]
    pub async fn reconnect_inner(&mut self) -> Result<()> {
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = &self.camera {
            camera.pause(true);
        }
        #[cfg(feature = "panecord-require-dave")]
        let version = if self.sequence.is_some() {
            8
        } else {
            VOICE_GATEWAY_VERSION
        };
        #[cfg(not(feature = "panecord-require-dave"))]
        let version = VOICE_GATEWAY_VERSION;
        let url = generate_url(&self.info.endpoint, version)?;

        // Thread may have died, we want to send to prompt a clean exit
        // (if at all possible) and then proceed as normal.
        let mut client = WsStream::connect(url).await?;
        #[cfg(feature = "panecord-require-dave")]
        {
            client.1 = self.camera.clone();
            client.2 = self.sequence.clone();
        }
        let resume = GatewayEvent::from(Resume {
            server_id: self.info.guild_id.into(),
            session_id: self.info.session_id.clone(),
            token: self.info.token.clone(),
        });
        #[cfg(feature = "panecord-require-dave")]
        if let Some(seq) = &self.sequence {
            let mut payload = serde_json::to_value(&resume).expect("voice resume serializes");
            payload["d"]["seq_ack"] = seq.load(std::sync::atomic::Ordering::Acquire).into();
            client.send_value(&payload).await?;
        } else {
            client.send_json(&resume).await?;
        }
        #[cfg(not(feature = "panecord-require-dave"))]
        client.send_json(&resume).await?;

        let mut hello = None;
        let mut resumed = None;
        let mut buffered = Vec::new();

        loop {
            let Some(value) = client.recv_event().await? else {
                continue;
            };

            match value {
                GatewayEvent::Resumed => {
                    resumed = Some(());
                    if hello.is_some() {
                        break;
                    }
                },
                GatewayEvent::Hello(h) => {
                    validate_heartbeat(h.heartbeat_interval)?;
                    hello = Some(h);
                    if resumed.is_some() {
                        break;
                    }
                },
                other => {
                    // Replay can include MLS messages that require a reply on the new socket.
                    if buffered.len() == MAX_BUFFERED_EVENTS {
                        return Err(Error::AttemptDiscarded);
                    }
                    buffered.push(other);
                },
            }
        }

        let hello =
            hello.expect("Hello packet expected in connection initialisation, but not found.");

        self.ws
            .send(WsMessage::SetKeepalive(hello.heartbeat_interval))?;
        self.ws.send(WsMessage::Ws(Box::new(client), buffered))?;

        info!("Reconnected to: {}", &self.info.endpoint);
        Ok(())
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        #[cfg(feature = "receive")]
        self.ssrc_tracker.close();
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = &self.camera {
            camera.close();
        }
        info!("Disconnected");
    }
}

fn generate_url(endpoint: &str, version: u8) -> Result<Url> {
    let raw = if endpoint.starts_with("wss://") {
        endpoint.to_owned()
    } else {
        format!("wss://{endpoint}")
    };
    let mut url = Url::parse(&raw).or(Err(Error::EndpointUrl))?;
    if url.scheme() != "wss" || !url.username().is_empty() || url.password().is_some() {
        return Err(Error::EndpointUrl);
    }
    url.set_fragment(None);
    let kept: Vec<(String, String)> = url
        .query_pairs()
        .filter(|(k, _)| !k.eq_ignore_ascii_case("v"))
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    {
        let mut pairs = url.query_pairs_mut();
        pairs.clear();
        for (k, v) in kept {
            pairs.append_pair(&k, &v);
        }
        pairs.append_pair("v", &version.to_string());
    }
    Ok(url)
}

fn validate_heartbeat(milliseconds: f64) -> Result<()> {
    if (100.0..=120_000.0).contains(&milliseconds) {
        Ok(())
    } else {
        Err(Error::Io(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "Invalid voice heartbeat interval",
        )))
    }
}

fn buffer_event(tx: &Sender<WsMessage>, event: GatewayEvent) -> Result<()> {
    if tx.len() >= MAX_BUFFERED_EVENTS {
        return Err(Error::AttemptDiscarded);
    }
    tx.send(WsMessage::Deliver(event))?;
    Ok(())
}

#[inline]
async fn init_cipher(
    client: &mut WsStream,
    info: &ConnectionInfo,
    mode: CryptoMode,
    tx: &Sender<WsMessage>,
) -> Result<(Cipher, Option<davey::DaveSession>, AtomicU16)> {
    loop {
        let Some(value) = client.recv_event().await? else {
            continue;
        };

        match value {
            GatewayEvent::SessionDescription(desc) => {
                #[cfg(feature = "panecord-require-dave")]
                if client
                    .camera()
                    .is_some_and(|camera| !camera.supported_session())
                {
                    return Err(Error::IllegalVideoNegotiation);
                }
                if desc.mode != mode.to_request_str() {
                    return Err(Error::CryptoModeInvalid);
                }

                #[cfg(feature = "panecord-require-dave")]
                if !crate::driver::dave_version_supported(desc.dave_protocol_version) {
                    return Err(Error::CryptoModeInvalid);
                }

                let dave_session =
                    if let Some(version) = NonZeroU16::new(desc.dave_protocol_version) {
                        let mut session = davey::DaveSession::new(
                            version,
                            info.user_id.0.into(),
                            info.channel_id.0.into(),
                            None,
                        )
                        .map_err(Error::DaveInitializationError)?;

                        client
                            .send_binary(&GatewayEvent::DaveMlsKeyPackage(DaveMlsKeyPackage {
                                key_package: session
                                    .create_key_package()
                                    .map_err(Error::DaveCreateKeyPackageError)?,
                            }))
                            .await?;

                        Some(session)
                    } else {
                        None
                    };

                return Ok((
                    mode.cipher_from_key(&desc.secret_key)
                        .map_err(|_| Error::CryptoInvalidLength)?,
                    dave_session,
                    AtomicU16::new(desc.dave_protocol_version),
                ));
            },
            other => {
                // Discord can and will send user-specific payload packets during this time
                // which are needed to map SSRCs to `UserId`s.
                buffer_event(tx, other)?;
            },
        }
    }
}
