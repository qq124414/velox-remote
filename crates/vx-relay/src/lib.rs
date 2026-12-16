use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::Result;
use parking_lot::RwLock;
use quinn::crypto::rustls::QuicServerConfig;
use rand::RngCore;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use socket2::{Domain, Protocol, Socket, Type};
use tokio::net::UdpSocket;
use tokio::sync::mpsc;
use vx_protocol::messages::DirectoryEntry;
use vx_protocol::{
    decode_framed, encode_framed, RelayDatagramHeader, RelayPush, RelayRequest, RelayResponse,
    ALPN_VELOX, MAX_CONTROL_MESSAGE_BYTES,
};

const STUN_MAGIC_COOKIE: u32 = 0x2112_A442;
const STUN_BINDING_REQUEST: u16 = 0x0001;
const STUN_BINDING_SUCCESS: u16 = 0x0101;
const ATTR_XOR_MAPPED_ADDRESS: u16 = 0x0020;

#[derive(Debug, Clone)]
pub struct RelayConfig {
    pub control_addr: SocketAddr,
    pub udp_addr: SocketAddr,
    pub device_ttl: Duration,
    pub session_ttl: Duration,
}

impl Default for RelayConfig {
    fn default() -> Self {
        Self {
            control_addr: "[::]:47990".parse().unwrap(),
            udp_addr: "[::]:47991".parse().unwrap(),
            device_ttl: Duration::from_secs(90),
            session_ttl: Duration::from_secs(300),
        }
    }
}

#[derive(Debug, Clone)]
struct RelaySession {
    peers: [Option<SocketAddr>; 2],
    last_active: Instant,
}

#[derive(Default)]
struct RelayState {
    directory: RwLock<HashMap<String, (DirectoryEntry, Instant)>>,
    sessions: RwLock<HashMap<u64, RelaySession>>,
    host_push_tx: RwLock<HashMap<String, mpsc::UnboundedSender<RelayPush>>>,
}

/// Running instance of the Velox Remote signaling directory, RFC 5389 STUN responder,
/// coordinated UDP hole-punch broker, WOL LAN relay, and zero-copy UDP session relay server.
pub struct RelayServer {
    control_addr: SocketAddr,
    udp_addr: SocketAddr,
    stop: Arc<AtomicBool>,
    endpoint: quinn::Endpoint,
    tasks: Vec<tokio::task::JoinHandle<()>>,
}

impl RelayServer {
    pub async fn start(config: RelayConfig) -> Result<Self> {
        let state = Arc::new(RelayState::default());
        let stop = Arc::new(AtomicBool::new(false));

        // 1. Bind dual-stack UDP socket for STUN binding responses + zero-copy packet relay
        let std_udp = bind_udp(config.udp_addr)?;
        let udp_addr = std_udp.local_addr()?;
        let udp_sock = Arc::new(UdpSocket::from_std(std_udp)?);

        // 2. Bind QUIC signaling & directory server
        let std_ctrl = bind_udp(config.control_addr)?;
        let control_addr = std_ctrl.local_addr()?;
        let server_cfg = build_relay_server_config()?;
        let endpoint = quinn::Endpoint::new(
            quinn::EndpointConfig::default(),
            Some(server_cfg),
            std_ctrl,
            Arc::new(quinn::TokioRuntime),
        )?;

        let mut tasks = Vec::new();

        // Task A: UDP STUN responder + zero-copy RelayEnvelope forwarder
        {
            let sock = Arc::clone(&udp_sock);
            let st = Arc::clone(&state);
            let stp = Arc::clone(&stop);
            tasks.push(tokio::spawn(async move {
                let mut buf = vec![0u8; 2048];
                while !stp.load(Ordering::Relaxed) {
                    let Ok((n, from)) = sock.recv_from(&mut buf).await else {
                        continue;
                    };
                    let pkt = &buf[..n];

                    // RFC 5389 STUN Binding Request -> reply XOR-MAPPED-ADDRESS
                    if let Some(tx_id) = parse_stun_binding_request(pkt) {
                        let resp = build_stun_binding_response(tx_id, from);
                        let _ = sock.send_to(&resp, from).await;
                        continue;
                    }

                    // Zero-copy RelayEnvelope bind / forward
                    if let Ok((hdr, _payload)) = RelayDatagramHeader::parse(pkt) {
                        let token = hdr.session_token.get();
                        let flags = hdr.flags.get();
                        let mut forward_to = None;

                        {
                            let mut sessions = st.sessions.write();
                            let session = sessions.entry(token).or_insert_with(|| RelaySession {
                                peers: [None, None],
                                last_active: Instant::now(),
                            });
                            session.last_active = Instant::now();

                            if session.peers[0] == Some(from) {
                                forward_to = session.peers[1];
                            } else if session.peers[1] == Some(from) {
                                forward_to = session.peers[0];
                            } else if session.peers[0].is_none() {
                                session.peers[0] = Some(from);
                                forward_to = session.peers[1];
                            } else if session.peers[1].is_none() {
                                session.peers[1] = Some(from);
                                forward_to = session.peers[0];
                            }
                        }

                        if (flags & RelayDatagramHeader::FLAG_BIND) != 0 {
                            let ack = RelayDatagramHeader::encode(
                                token,
                                RelayDatagramHeader::FLAG_BIND,
                                b"OK",
                            );
                            let _ = sock.send_to(&ack, from).await;
                        } else if (flags & RelayDatagramHeader::FLAG_DATA) != 0 {
                            if let Some(dst) = forward_to {
                                let _ = sock.send_to(pkt, dst).await;
                            }
                        }
                    }
                }
            }));
        }

        // Task B: QUIC signaling, directory & persistent host push notification accept loop
        {
            let ep = endpoint.clone();
            let st = Arc::clone(&state);
            let stp = Arc::clone(&stop);
            let relay_udp_port = udp_addr.port();
            let ttl_secs = config.device_ttl.as_secs() as u32;

            tasks.push(tokio::spawn(async move {
                while !stp.load(Ordering::Relaxed) {
                    let Some(incoming) = ep.accept().await else {
                        break;
                    };
                    let st_c = Arc::clone(&st);
                    tokio::spawn(async move {
                        let Ok(conn) = incoming.await else {
                            return;
                        };
                        let peer_addr = conn.remote_address();
                        let (push_tx, mut push_rx) = mpsc::unbounded_channel::<RelayPush>();
                        let push_conn = conn.clone();
                        let push_writer = tokio::spawn(async move {
                            while let Some(push) = push_rx.recv().await {
                                let Ok(framed) = encode_framed(&push) else {
                                    continue;
                                };
                                let Ok(mut uni) = push_conn.open_uni().await else {
                                    break;
                                };
                                if uni.write_all(&framed).await.is_err() {
                                    break;
                                }
                                let _ = uni.finish();
                            }
                        });

                        let mut registered_device_id: Option<String> = None;

                        while let Ok((mut send, mut recv)) = conn.accept_bi().await {
                            let (resp, maybe_reg_id) = handle_signaling_stream(
                                &st_c,
                                peer_addr,
                                relay_udp_port,
                                ttl_secs,
                                &push_tx,
                                &mut recv,
                            )
                            .await;
                            if let Some(id) = maybe_reg_id {
                                registered_device_id = Some(id);
                            }
                            if let Ok(framed) = encode_framed(&resp) {
                                let _ = send.write_all(&framed).await;
                                let _ = send.finish();
                            }
                        }

                        push_writer.abort();
                        if let Some(id) = registered_device_id {
                            st_c.host_push_tx.write().remove(&id);
                        }
                    });
                }
            }));
        }

        // Task C: Periodic TTL sweeper for stale directory devices & idle relay sessions
        {
            let st = Arc::clone(&state);
            let stp = Arc::clone(&stop);
            let dev_ttl = config.device_ttl;
            let ses_ttl = config.session_ttl;
            tasks.push(tokio::spawn(async move {
                let mut interval = tokio::time::interval(Duration::from_secs(15));
                while !stp.load(Ordering::Relaxed) {
                    interval.tick().await;
                    let now = Instant::now();
                    st.directory
                        .write()
                        .retain(|_, (_, seen)| now.saturating_duration_since(*seen) <= dev_ttl);
                    st.sessions
                        .write()
                        .retain(|_, ses| now.saturating_duration_since(ses.last_active) <= ses_ttl);
                }
            }));
        }

        Ok(Self {
            control_addr,
            udp_addr,
            stop,
            endpoint,
            tasks,
        })
    }

    pub fn control_addr(&self) -> SocketAddr {
        self.control_addr
    }

    pub fn udp_addr(&self) -> SocketAddr {
        self.udp_addr
    }

    pub fn shutdown(self) {
        self.stop.store(true, Ordering::Relaxed);
        self.endpoint.close(0u32.into(), b"relay shutdown");
        for t in self.tasks {
            t.abort();
        }
    }
}

async fn handle_signaling_stream(
    state: &RelayState,
    peer_addr: SocketAddr,
    relay_udp_port: u16,
    ttl_secs: u32,
    conn_push_tx: &mpsc::UnboundedSender<RelayPush>,
    recv: &mut quinn::RecvStream,
) -> (RelayResponse, Option<String>) {
    let mut len_buf = [0u8; 4];
    if recv.read_exact(&mut len_buf).await.is_err() {
        return (
            RelayResponse::Error("truncated request header".into()),
            None,
        );
    }
    let len = u32::from_be_bytes(len_buf) as usize;
    if len > MAX_CONTROL_MESSAGE_BYTES {
        return (RelayResponse::Error("request exceeds limit".into()), None);
    }
    let mut body = vec![0u8; len];
    if recv.read_exact(&mut body).await.is_err() {
        return (
            RelayResponse::Error("truncated request payload".into()),
            None,
        );
    }

    let req: RelayRequest = match decode_framed(&body) {
        Ok(r) => r,
        Err(e) => return (RelayResponse::Error(format!("decode error: {e}")), None),
    };

    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64);

    match req {
        RelayRequest::RegisterDevice {
            device_id,
            name,
            os,
            os_code,
            local_addrs,
            reflexive_udp_addr,
            mac_addrs,
            host_port,
            capabilities,
        } => {
            let norm_id: String = device_id.chars().filter(|c| c.is_ascii_digit()).collect();
            if norm_id.len() != 9 {
                return (
                    RelayResponse::Error("device_id must be 9 digits".into()),
                    None,
                );
            }
            let reflexive = reflexive_udp_addr
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| format_socket_ip_port(peer_addr.ip(), host_port));
            let entry = DirectoryEntry {
                device_id: norm_id.clone(),
                name,
                os,
                os_code,
                local_addrs,
                reflexive_addr: Some(reflexive.clone()),
                mac_addrs,
                host_port,
                capabilities,
                last_seen_unix_ms: now_ms,
            };
            state
                .directory
                .write()
                .insert(norm_id.clone(), (entry, Instant::now()));
            state
                .host_push_tx
                .write()
                .insert(norm_id.clone(), conn_push_tx.clone());
            (
                RelayResponse::Registered {
                    reflexive_addr: reflexive,
                    ttl_secs,
                    relay_udp_port,
                },
                Some(norm_id),
            )
        }
        RelayRequest::Heartbeat {
            device_id,
            local_addrs,
            reflexive_udp_addr,
        } => {
            let norm_id: String = device_id.chars().filter(|c| c.is_ascii_digit()).collect();
            if let Some((entry, seen)) = state.directory.write().get_mut(&norm_id) {
                entry.last_seen_unix_ms = now_ms;
                if !local_addrs.is_empty() {
                    entry.local_addrs = local_addrs;
                }
                if let Some(refl) = reflexive_udp_addr.filter(|s| !s.trim().is_empty()) {
                    entry.reflexive_addr = Some(refl);
                }
                *seen = Instant::now();
                state
                    .host_push_tx
                    .write()
                    .insert(norm_id, conn_push_tx.clone());
                (RelayResponse::HeartbeatAck, None)
            } else {
                (RelayResponse::Error("device not registered".into()), None)
            }
        }
        RelayRequest::LookupDevice {
            target_device_id,
            requester_device_id,
            requester_addrs,
            requester_reflexive_addr,
        } => {
            let norm_id: String = target_device_id
                .chars()
                .filter(|c| c.is_ascii_digit())
                .collect();
            let found_entry = state
                .directory
                .read()
                .get(&norm_id)
                .map(|(entry, _)| entry.clone());
            if let Some(entry) = found_entry {
                let token = allocate_token(state);
                let mut punch_addrs = requester_addrs;
                if let Some(r) = requester_reflexive_addr.filter(|s| !s.trim().is_empty()) {
                    if !punch_addrs.contains(&r) {
                        punch_addrs.push(r);
                    }
                }
                // Push simultaneous UDP hole-punch + relay bind trigger to target host!
                let punch_notified = if let Some(tx) = state.host_push_tx.read().get(&norm_id) {
                    tx.send(RelayPush::PunchNotify {
                        requester_device_id,
                        requester_addrs: punch_addrs,
                        relay_token: token,
                        relay_udp_port,
                    })
                    .is_ok()
                } else {
                    false
                };
                (
                    RelayResponse::LookupResult {
                        found: true,
                        entry: Some(entry),
                        relay_token: Some(token),
                        relay_udp_port,
                        punch_notified,
                    },
                    None,
                )
            } else {
                (
                    RelayResponse::LookupResult {
                        found: false,
                        entry: None,
                        relay_token: None,
                        relay_udp_port,
                        punch_notified: false,
                    },
                    None,
                )
            }
        }
        RelayRequest::AllocateRelaySession { .. } => {
            let session_token = allocate_token(state);
            (
                RelayResponse::RelaySessionAllocated {
                    session_token,
                    relay_udp_port,
                },
                None,
            )
        }
        RelayRequest::ListOnlineDevices => {
            let list = state
                .directory
                .read()
                .values()
                .map(|(entry, _)| entry.clone())
                .collect();
            (RelayResponse::OnlineDevices(list), None)
        }
        RelayRequest::SendWolRelay {
            via_peer_device_id,
            mac_address,
            broadcast_addr,
        } => {
            let norm_via: String = via_peer_device_id
                .chars()
                .filter(|c| c.is_ascii_digit())
                .collect();
            let push_map = state.host_push_tx.read();
            let target_tx = if !norm_via.is_empty() {
                push_map.get(&norm_via)
            } else {
                push_map.values().next()
            };
            if let Some(tx) = target_tx {
                let ok = tx
                    .send(RelayPush::WolBroadcast {
                        mac_address,
                        broadcast_addr,
                    })
                    .is_ok();
                (
                    RelayResponse::WolDispatched {
                        dispatched: ok,
                        reason: if ok {
                            "forwarded to LAN relay peer".into()
                        } else {
                            "peer channel closed".into()
                        },
                    },
                    None,
                )
            } else {
                (
                    RelayResponse::WolDispatched {
                        dispatched: false,
                        reason: "no online relay peer found".into(),
                    },
                    None,
                )
            }
        }
    }
}

fn allocate_token(state: &RelayState) -> u64 {
    let mut token = rand::rngs::OsRng.next_u64();
    if token == 0 {
        token = 1;
    }
    state.sessions.write().insert(
        token,
        RelaySession {
            peers: [None, None],
            last_active: Instant::now(),
        },
    );
    token
}

fn format_socket_ip_port(ip: IpAddr, port: u16) -> String {
    match ip {
        IpAddr::V4(v4) => format!("{v4}:{port}"),
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                format!("{mapped}:{port}")
            } else {
                format!("[{v6}]:{port}")
            }
        }
    }
}

fn bind_udp(addr: SocketAddr) -> Result<std::net::UdpSocket> {
    let sock = match addr {
        SocketAddr::V6(v6) => match Socket::new(Domain::IPV6, Type::DGRAM, Some(Protocol::UDP)) {
            Ok(s) => {
                let _ = s.set_reuse_address(true);
                if v6.ip().is_unspecified() {
                    let _ = s.set_only_v6(false);
                }
                if s.bind(&SocketAddr::V6(v6).into()).is_ok() {
                    s
                } else {
                    let v4 = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
                    let _ = v4.set_reuse_address(true);
                    v4.bind(
                        &SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), addr.port()).into(),
                    )?;
                    v4
                }
            }
            Err(_) => {
                let v4 = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
                let _ = v4.set_reuse_address(true);
                v4.bind(&SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), addr.port()).into())?;
                v4
            }
        },
        SocketAddr::V4(_) => {
            let v4 = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
            let _ = v4.set_reuse_address(true);
            v4.bind(&addr.into())?;
            v4
        }
    };
    for &step in &[8 * 1024 * 1024, 4 * 1024 * 1024, 1024 * 1024] {
        if sock.set_send_buffer_size(step).is_ok() {
            break;
        }
    }
    for &step in &[8 * 1024 * 1024, 4 * 1024 * 1024, 1024 * 1024] {
        if sock.set_recv_buffer_size(step).is_ok() {
            break;
        }
    }
    sock.set_nonblocking(true)?;
    Ok(sock.into())
}

#[allow(deprecated)]
fn build_relay_server_config() -> Result<quinn::ServerConfig> {
    let key_pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)?;
    let params = rcgen::CertificateParams::new(vec![
        "velox.local".to_string(),
        "relay.velox.local".to_string(),
        "localhost".to_string(),
    ])?;
    let cert = params.self_signed(&key_pair)?;
    let cert_der = CertificateDer::from(cert.der().to_vec());
    let key_der = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_pair.serialize_der()));

    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut crypto = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(vec![cert_der], key_der)?;
    crypto.alpn_protocols = vec![ALPN_VELOX.to_vec()];

    let quic = QuicServerConfig::try_from(crypto)?;
    Ok(quinn::ServerConfig::with_crypto(Arc::new(quic)))
}

fn parse_stun_binding_request(buf: &[u8]) -> Option<[u8; 12]> {
    if buf.len() < 20 {
        return None;
    }
    let msg_type = u16::from_be_bytes([buf[0], buf[1]]);
    let cookie = u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]]);
    if msg_type != STUN_BINDING_REQUEST || cookie != STUN_MAGIC_COOKIE {
        return None;
    }
    let mut tx_id = [0u8; 12];
    tx_id.copy_from_slice(&buf[8..20]);
    Some(tx_id)
}

fn build_stun_binding_response(tx_id: [u8; 12], peer: SocketAddr) -> Vec<u8> {
    let cookie_bytes = STUN_MAGIC_COOKIE.to_be_bytes();
    let xport = peer.port() ^ ((STUN_MAGIC_COOKIE >> 16) as u16);

    let mut attr_val = Vec::with_capacity(20);
    attr_val.push(0x00);
    match peer.ip() {
        IpAddr::V4(v4) => {
            attr_val.push(0x01);
            attr_val.extend_from_slice(&xport.to_be_bytes());
            for (i, oct) in v4.octets().iter().enumerate() {
                attr_val.push(oct ^ cookie_bytes[i]);
            }
        }
        IpAddr::V6(v6) => {
            attr_val.push(0x02);
            attr_val.extend_from_slice(&xport.to_be_bytes());
            let mut mask = [0u8; 16];
            mask[0..4].copy_from_slice(&cookie_bytes);
            mask[4..16].copy_from_slice(&tx_id);
            for (i, oct) in v6.octets().iter().enumerate() {
                attr_val.push(oct ^ mask[i]);
            }
        }
    }

    let attr_total = 4 + attr_val.len();
    let mut out = Vec::with_capacity(20 + attr_total);
    out.extend_from_slice(&STUN_BINDING_SUCCESS.to_be_bytes());
    out.extend_from_slice(&(attr_total as u16).to_be_bytes());
    out.extend_from_slice(&cookie_bytes);
    out.extend_from_slice(&tx_id);
    out.extend_from_slice(&ATTR_XOR_MAPPED_ADDRESS.to_be_bytes());
    out.extend_from_slice(&(attr_val.len() as u16).to_be_bytes());
    out.extend_from_slice(&attr_val);
    out
}
