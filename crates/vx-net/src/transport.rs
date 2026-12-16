use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use parking_lot::{Mutex, RwLock};
use tokio::sync::mpsc;
use vx_protocol::{
    compress_lz4, decode_control, decompress_lz4, encode_control, parse_datagram_kind,
    AudioDatagramHeader, ControlMessage, CursorDatagramHeader, DatagramKind, FecConfig, FecEncoder,
    FecOutput, FecReassembler, InputKind, InputPacket, MonitorInfo, PingPongHeader, PliReason,
    PointerDatagramHeader, RelayPush, RelayRequest, RelayResponse, StreamKind,
    MAX_CONTROL_MESSAGE_BYTES, MAX_CURSOR_BGRA_BYTES, MAX_DATAGRAM_MTU, PROTOCOL_VERSION,
    VX_CODEC_AV1, VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_YUV444,
};
use vx_state::{ConnectionState, EngineState, SessionEvent};
use vx_sync::{
    list_directory, read_pull_request, receive_path_stream, send_path_stream, write_pull_request,
    ClipboardBridge, FilePullRequest, TransferControlHandle, TransferDirection, TransferRegistry,
};

use crate::abr::{AbrConfig, AbrController, AbrSample};
use crate::mux_socket::RelayMuxSocket;
use crate::pacer::{FramePacer, PacerConfig};
use crate::relay::RelaySessionClient;
use crate::socket::{
    bind_dual_stack_udp, classify_peer_addr, enumerate_local_ips, TARGET_SOCKET_BUF_BYTES,
};
use crate::tls::{build_client_config, build_server_config};
use crate::wol::send_local_wol;
use crate::{NetError, Result};

/// Host-side callbacks dispatched by `QuicHost`.
#[derive(Default)]
pub struct HostCallbacks {
    pub on_request_keyframe: Option<Arc<dyn Fn() + Send + Sync>>,
    pub on_target_bitrate: Option<Arc<dyn Fn(u32, u32) + Send + Sync>>,
    pub on_configure_display:
        Option<Arc<dyn Fn(u32, u32, u32, u32, bool, bool, bool, bool) + Send + Sync>>,
    pub on_inject_input: Option<Arc<dyn Fn(InputPacket) + Send + Sync>>,
    pub on_clipboard_text: Option<Arc<dyn Fn(String) + Send + Sync>>,
    pub on_audio_packet: Option<Arc<dyn Fn(&[u8], u32, u16, u64, bool) + Send + Sync>>,
    pub on_configure_audio: Option<Arc<dyn Fn(bool, bool) + Send + Sync>>,
    pub on_inject_text: Option<Arc<dyn Fn(String) + Send + Sync>>,
    pub on_clipboard_image: Option<Arc<dyn Fn(&[u8], u32, u32, u32) + Send + Sync>>,
    pub on_clipboard_files: Option<Arc<dyn Fn(Vec<String>) + Send + Sync>>,
    pub on_client_disconnected: Option<Arc<dyn Fn(u32) + Send + Sync>>,
    pub on_power_action: Option<Arc<dyn Fn(u32) + Send + Sync>>,
}

/// Input that is still held by one remote session.  Keeping this per QUIC peer
/// lets an unexpected disconnect release only that peer's keys and buttons.
#[derive(Default)]
struct PeerInputState {
    dispatch_gate: Mutex<()>,
    keys: Mutex<HashSet<u32>>,
    modifiers: Mutex<u32>,
    mouse_buttons: Mutex<u32>,
    gamepads: Mutex<HashMap<u8, InputPacket>>,
    pen_active: Mutex<bool>,
    last_pointer_seq: Mutex<Option<u32>>,
    last_pointer_position: Mutex<Option<(u32, f32, f32)>>,
}

#[derive(Default)]
struct SharedInputState {
    key_owners: Mutex<HashMap<u32, usize>>,
    mouse_button_owners: Mutex<HashMap<u32, usize>>,
}

fn dispatch_peer_input(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    shared: &SharedInputState,
    host_os_code: u32,
    packet: InputPacket,
) {
    let _gate = held.dispatch_gate.lock();
    dispatch_peer_input_locked(callbacks, held, shared, host_os_code, packet);
}

fn dispatch_peer_input_locked(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    shared: &SharedInputState,
    host_os_code: u32,
    packet: InputPacket,
) {
    match packet.kind {
        InputKind::Keyboard => {
            let modifier_codes: [(u32, u32); 4] = if host_os_code == 1 {
                [(1, 0x38), (2, 0x3B), (4, 0x3A), (8, 0x37)]
            } else {
                [(1, 0xA0), (2, 0xA2), (4, 0xA4), (8, 0x5B)]
            };
            let code_modifier = match (host_os_code, packet.code) {
                (1, 0x38 | 0x3C) | (_, 0x10 | 0xA0 | 0xA1) => 1,
                (1, 0x3B | 0x3E) | (_, 0x11 | 0xA2 | 0xA3) => 2,
                (1, 0x3A | 0x3D) | (_, 0x12 | 0xA4 | 0xA5) => 4,
                (1, 0x37 | 0x36) | (_, 0x5B | 0x5C) => 8,
                _ => 0,
            };
            let mut modifiers = held.modifiers.lock();
            let changed_on = packet.modifiers & !*modifiers;
            let changed_off = *modifiers & !packet.modifiers;
            for (bit, code) in modifier_codes {
                if changed_on & bit != 0 && code_modifier != bit {
                    dispatch_keyboard_edge(callbacks, held, shared, code, true);
                }
            }
            let key_changed = {
                let mut keys = held.keys.lock();
                if packet.pressed {
                    keys.insert(packet.code)
                } else {
                    keys.remove(&packet.code)
                }
            };
            if key_changed {
                dispatch_shared_key(callbacks, shared, packet.code, packet.pressed);
            } else if packet.pressed {
                dispatch_repeated_key(callbacks, shared, packet);
            }
            for (bit, code) in modifier_codes {
                if changed_off & bit != 0 && code_modifier != bit {
                    dispatch_keyboard_edge(callbacks, held, shared, code, false);
                }
            }
            *modifiers = packet.modifiers;
        }
        InputKind::MouseButton => {
            let mut buttons = held.mouse_buttons.lock();
            let changed_mask = if packet.pressed {
                packet.code & !*buttons
            } else {
                packet.code & *buttons
            };
            if packet.pressed {
                *buttons |= packet.code;
            } else {
                *buttons &= !packet.code;
            }
            drop(buttons);

            for bit in 0..5 {
                let mask = 1u32 << bit;
                if changed_mask & mask != 0 {
                    dispatch_shared_mouse_button(
                        callbacks,
                        held,
                        shared,
                        InputPacket {
                            code: mask,
                            ..packet
                        },
                    );
                }
            }
            return;
        }
        InputKind::PointerAbs => {
            let seq = packet.modifiers;
            if seq == 0 {
                if let Some(ref callback) = callbacks.on_inject_input {
                    callback(packet);
                }
                return;
            }
            if record_pointer_sequence(held, seq) {
                *held.last_pointer_position.lock() = Some((seq, packet.x, packet.y));
                if let Some(ref callback) = callbacks.on_inject_input {
                    callback(packet);
                }
            }
            return;
        }
        InputKind::PointerRel => {
            if packet.modifiers != 0 {
                record_pointer_sequence(held, packet.modifiers);
            }
        }
        InputKind::Gamepad => {
            let mut pads = held.gamepads.lock();
            if packet.gamepad_buttons != 0
                || packet.lx.abs() > 0.001
                || packet.ly.abs() > 0.001
                || packet.rx.abs() > 0.001
                || packet.ry.abs() > 0.001
                || packet.lt > 0.001
                || packet.rt > 0.001
            {
                pads.insert(packet.gamepad_id, packet);
            } else {
                pads.remove(&packet.gamepad_id);
            }
        }
        InputKind::Pen => {
            *held.pen_active.lock() = packet.pressed;
        }
        _ => {}
    }
    if let Some(ref callback) = callbacks.on_inject_input {
        callback(packet);
    }
}

fn dispatch_positioned_mouse_button(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    packet: InputPacket,
) {
    let seq = packet.modifiers;
    let is_newer = sequence_is_newer(seq, *held.last_pointer_seq.lock());
    let position_to_restore = *held.last_pointer_position.lock();
    if is_newer {
        *held.last_pointer_seq.lock() = Some(seq);
        *held.last_pointer_position.lock() = Some((seq, packet.x, packet.y));
    }

    if let Some(ref callback) = callbacks.on_inject_input {
        callback(packet);
        if !is_newer {
            if let Some((latest_seq, x, y)) = position_to_restore {
                if sequence_is_newer(latest_seq, Some(seq)) {
                    callback(InputPacket {
                        kind: InputKind::PointerAbs,
                        x,
                        y,
                        ..Default::default()
                    });
                }
            }
        }
    }
}

fn dispatch_shared_key(
    callbacks: &Arc<HostCallbacks>,
    shared: &SharedInputState,
    code: u32,
    pressed: bool,
) {
    let mut owners = shared.key_owners.lock();
    let should_inject = if pressed {
        let count = owners.entry(code).or_default();
        *count += 1;
        *count == 1
    } else if let Some(count) = owners.get_mut(&code) {
        *count -= 1;
        if *count == 0 {
            owners.remove(&code);
            true
        } else {
            false
        }
    } else {
        false
    };

    if should_inject {
        if let Some(ref callback) = callbacks.on_inject_input {
            callback(InputPacket {
                kind: InputKind::Keyboard,
                code,
                pressed,
                ..Default::default()
            });
        }
    }
}

fn dispatch_repeated_key(
    callbacks: &Arc<HostCallbacks>,
    shared: &SharedInputState,
    packet: InputPacket,
) {
    let owners = shared.key_owners.lock();
    if owners.contains_key(&packet.code) {
        if let Some(ref callback) = callbacks.on_inject_input {
            callback(packet);
        }
    }
}

fn dispatch_shared_mouse_button(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    shared: &SharedInputState,
    packet: InputPacket,
) {
    let mut owners = shared.mouse_button_owners.lock();
    let should_inject = if packet.pressed {
        let count = owners.entry(packet.code).or_default();
        *count += 1;
        *count == 1
    } else if let Some(count) = owners.get_mut(&packet.code) {
        *count -= 1;
        if *count == 0 {
            owners.remove(&packet.code);
            true
        } else {
            false
        }
    } else {
        false
    };

    if should_inject {
        if packet.tool_flags & INPUT_FLAG_POINTER_POSITION != 0 {
            dispatch_positioned_mouse_button(callbacks, held, packet);
        } else if let Some(ref callback) = callbacks.on_inject_input {
            callback(packet);
        }
    }
}

fn dispatch_keyboard_edge(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    shared: &SharedInputState,
    code: u32,
    pressed: bool,
) {
    let changed = {
        let mut keys = held.keys.lock();
        if pressed {
            keys.insert(code)
        } else {
            keys.remove(&code)
        }
    };
    if changed {
        dispatch_shared_key(callbacks, shared, code, pressed);
    }
}

fn release_peer_inputs(
    callbacks: &Arc<HostCallbacks>,
    held: &PeerInputState,
    shared: &SharedInputState,
) {
    let _gate = held.dispatch_gate.lock();
    let keys = std::mem::take(&mut *held.keys.lock());
    for code in keys {
        dispatch_shared_key(callbacks, shared, code, false);
    }
    *held.modifiers.lock() = 0;
    let buttons = std::mem::replace(&mut *held.mouse_buttons.lock(), 0);
    for bit in 0..5u32 {
        let mask = 1u32 << bit;
        if buttons & mask != 0 {
            dispatch_shared_mouse_button(
                callbacks,
                held,
                shared,
                InputPacket {
                    kind: InputKind::MouseButton,
                    code: mask,
                    pressed: false,
                    ..Default::default()
                },
            );
        }
    }
    let pads = std::mem::take(&mut *held.gamepads.lock());
    for (_, previous) in pads {
        if let Some(ref callback) = callbacks.on_inject_input {
            callback(InputPacket {
                kind: InputKind::Gamepad,
                gamepad_id: previous.gamepad_id,
                ..Default::default()
            });
        }
    }
    if *held.pen_active.lock() {
        if let Some(ref callback) = callbacks.on_inject_input {
            callback(InputPacket {
                kind: InputKind::Pen,
                pressed: false,
                ..Default::default()
            });
        }
    }
}

fn sequence_is_newer(candidate: u32, previous: Option<u32>) -> bool {
    previous.is_none_or(|previous| {
        candidate != previous && candidate.wrapping_sub(previous) < (1u32 << 31)
    })
}

fn record_pointer_sequence(held: &PeerInputState, seq: u32) -> bool {
    let mut last = held.last_pointer_seq.lock();
    if !sequence_is_newer(seq, *last) {
        return false;
    }
    *last = Some(seq);
    true
}

const INPUT_FLAG_POINTER_POSITION: u32 = 1 << 31;

/// Client-side callbacks dispatched by `QuicClient`.
#[derive(Default)]
pub struct ClientCallbacks {
    pub on_video_frame: Option<Arc<dyn Fn(&[u8], u32, u32, u64, u32) + Send + Sync>>,
    pub on_cursor_update:
        Option<Arc<dyn Fn(f32, f32, bool, u64, u32, u32, u32, u32, &[u8]) + Send + Sync>>,
    pub on_audio_packet: Option<Arc<dyn Fn(&[u8], u32, u16, u64, bool) + Send + Sync>>,
    pub on_clipboard_text: Option<Arc<dyn Fn(String) + Send + Sync>>,
    pub on_rumble: Option<Arc<dyn Fn(u8, f32, f32, u32) + Send + Sync>>,
    pub on_clipboard_image: Option<Arc<dyn Fn(&[u8], u32, u32, u32) + Send + Sync>>,
    pub on_clipboard_files: Option<Arc<dyn Fn(Vec<String>) + Send + Sync>>,
}

#[derive(Debug, Clone)]
pub struct RelayConnectHint {
    pub relay_udp_addr: SocketAddr,
    pub relay_token: u64,
}

#[derive(Debug, Clone)]
pub struct ConnectPlan {
    pub direct_candidates: Vec<SocketAddr>,
    pub expected_host_device_id: Option<String>,
    pub relay_hint: Option<RelayConnectHint>,
    pub direct_race_timeout: Duration,
}

impl ConnectPlan {
    pub fn direct(addr: SocketAddr) -> Self {
        Self {
            direct_candidates: vec![addr],
            expected_host_device_id: None,
            relay_hint: None,
            direct_race_timeout: Duration::from_secs(6),
        }
    }
}

fn map_connection_err(err: quinn::ConnectionError) -> NetError {
    if let quinn::ConnectionError::ApplicationClosed(ref close) = err {
        let reason = String::from_utf8_lossy(&close.reason).trim().to_string();
        if close.error_code == 3u32.into() {
            let detail = if reason.is_empty() || reason == "auth failed" {
                "Invalid 6-digit verification PIN".to_string()
            } else {
                reason
            };
            return NetError::AuthFailed(detail);
        }
        if close.error_code == 2u32.into() {
            let detail = if reason.is_empty() {
                "Incompatible protocol version — please update both host and client".to_string()
            } else {
                reason
            };
            return NetError::AuthFailed(detail);
        }
        if close.error_code == 0u32.into() && reason.is_empty() {
            return NetError::Connection(
                "peer closed connection during handshake (ensure host and client are running the same version)"
                    .into(),
            );
        }
    }
    NetError::Connection(err.to_string())
}

fn map_write_err(err: quinn::WriteError) -> NetError {
    match err {
        quinn::WriteError::ConnectionLost(conn_err) => map_connection_err(conn_err),
        other => NetError::Connection(other.to_string()),
    }
}

fn map_read_exact_err(err: quinn::ReadExactError) -> NetError {
    match err {
        quinn::ReadExactError::ReadError(quinn::ReadError::ConnectionLost(conn_err)) => {
            map_connection_err(conn_err)
        }
        other => NetError::Connection(other.to_string()),
    }
}

async fn write_control_msg(send: &mut quinn::SendStream, msg: &ControlMessage) -> Result<()> {
    let framed = encode_control(msg)?;
    send.write_all(&framed).await.map_err(map_write_err)?;
    Ok(())
}

async fn read_control_msg(recv: &mut quinn::RecvStream) -> Result<ControlMessage> {
    let mut len_buf = [0u8; 4];
    recv.read_exact(&mut len_buf)
        .await
        .map_err(map_read_exact_err)?;
    let len = u32::from_be_bytes(len_buf) as usize;
    if len > MAX_CONTROL_MESSAGE_BYTES {
        return Err(NetError::Protocol(
            vx_protocol::ProtocolError::PayloadTooLarge {
                actual: len,
                limit: MAX_CONTROL_MESSAGE_BYTES,
            },
        ));
    }
    let mut payload = vec![0u8; len];
    recv.read_exact(&mut payload)
        .await
        .map_err(map_read_exact_err)?;
    Ok(decode_control(&payload)?)
}

fn route_label(state: ConnectionState) -> &'static str {
    match state {
        ConnectionState::ConnectedLan => "lan",
        ConnectionState::ConnectedIpv6 => "ipv6",
        ConnectionState::ConnectedP2p => "p2p",
        ConnectionState::ConnectedRelay => "relay",
        ConnectionState::Connecting => "connecting",
        ConnectionState::Disconnected => "disconnected",
    }
}

fn unix_ms_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64)
}

#[derive(Clone)]
struct VideoFrameJob {
    nal: Bytes,
    width: u16,
    height: u16,
    pts_us: u64,
    flags: u32,
}

struct ActiveHostPeer {
    peer_uid: u64,
    conn: quinn::Connection,
    ctrl_tx: mpsc::UnboundedSender<ControlMessage>,
    video_tx: mpsc::Sender<VideoFrameJob>,
    sent_cursor_hashes: Mutex<HashSet<u64>>,
    audio_seq: AtomicU32,
    cursor_seq: AtomicU32,
    input_state: Arc<PeerInputState>,
}

/// Real `quinn` QUIC Host server supporting dual-stack `[::]`, `RelayMuxSocket` (direct + STUN +
/// UDP hole-punching + QUIC-over-Relay), multi-client fan-out (collaboration / view-only),
/// persistent `vx-relay` keepalive, RS-FEC pacing, Idle VRR, rich clipboard, and remote FS/file pull.
pub struct QuicHost {
    endpoint: quinn::Endpoint,
    mux_socket: Arc<RelayMuxSocket>,
    local_addr: SocketAddr,
    state: Arc<EngineState>,
    clipboard: Arc<ClipboardBridge>,
    transfers: Arc<TransferRegistry>,
    callbacks: Arc<HostCallbacks>,
    abr: Arc<Mutex<AbrController>>,
    peers: Arc<RwLock<Vec<Arc<ActiveHostPeer>>>>,
    shutdown_flag: Arc<AtomicBool>,
    bg_tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

impl QuicHost {
    pub fn start(
        bind_addr: SocketAddr,
        state: Arc<EngineState>,
        clipboard: Arc<ClipboardBridge>,
        callbacks: Arc<HostCallbacks>,
    ) -> Result<Self> {
        Self::start_with_transfers(
            bind_addr,
            state,
            clipboard,
            TransferRegistry::new(),
            callbacks,
        )
    }

    pub fn start_with_transfers(
        bind_addr: SocketAddr,
        state: Arc<EngineState>,
        clipboard: Arc<ClipboardBridge>,
        transfers: Arc<TransferRegistry>,
        callbacks: Arc<HostCallbacks>,
    ) -> Result<Self> {
        let std_udp = bind_dual_stack_udp(bind_addr, TARGET_SOCKET_BUF_BYTES)?;
        let mux_socket = RelayMuxSocket::from_std(std_udp)?;
        let local_addr = mux_socket.local_addr_cached();
        let server_cfg = build_server_config(&state.identity.device_id())?;
        let endpoint = quinn::Endpoint::new_with_abstract_socket(
            quinn::EndpointConfig::default(),
            Some(server_cfg),
            Arc::clone(&mux_socket) as Arc<dyn quinn::AsyncUdpSocket>,
            Arc::new(quinn::TokioRuntime),
        )?;

        let peers: Arc<RwLock<Vec<Arc<ActiveHostPeer>>>> = Arc::new(RwLock::new(Vec::new()));
        let shutdown_flag = Arc::new(AtomicBool::new(false));
        let abr = Arc::new(Mutex::new(AbrController::new(AbrConfig {
            max_kbps: state.config.max_bitrate_kbps.unwrap_or(150_000),
            ..Default::default()
        })));
        let next_peer_uid = Arc::new(AtomicU64::new(1));

        let mut bg_tasks = Vec::new();

        // Accept incoming QUIC clients concurrently (multi-client fan-out!)
        {
            let accept_ep = endpoint.clone();
            let accept_state = Arc::clone(&state);
            let accept_clip = Arc::clone(&clipboard);
            let accept_tx = Arc::clone(&transfers);
            let accept_peers = Arc::clone(&peers);
            let accept_abr = Arc::clone(&abr);
            let accept_cb = Arc::clone(&callbacks);
            let accept_stop = Arc::clone(&shutdown_flag);
            let uid_gen = Arc::clone(&next_peer_uid);
            let input_owners = Arc::new(SharedInputState::default());
            let accept_input_owners = Arc::clone(&input_owners);

            bg_tasks.push(tokio::spawn(async move {
                while !accept_stop.load(Ordering::Relaxed) {
                    let Some(incoming) = accept_ep.accept().await else {
                        break;
                    };
                    let peer_uid = uid_gen.fetch_add(1, Ordering::Relaxed);
                    let st = Arc::clone(&accept_state);
                    let cl = Arc::clone(&accept_clip);
                    let tr = Arc::clone(&accept_tx);
                    let pr = Arc::clone(&accept_peers);
                    let ab = Arc::clone(&accept_abr);
                    let cb = Arc::clone(&accept_cb);
                    let owners = Arc::clone(&accept_input_owners);
                    tokio::spawn(async move {
                        if let Err(e) =
                            handle_incoming_peer(peer_uid, incoming, st, cl, tr, pr, ab, cb, owners)
                                .await
                        {
                            tracing::debug!("incoming host peer ended: {e}");
                        }
                    });
                }
            }));
        }

        // Background 500ms OS clipboard watcher (text + RGBA8 image) when enabled
        if state.config.enable_os_clipboard.unwrap_or(true) {
            let clip = Arc::clone(&clipboard);
            let pr = Arc::clone(&peers);
            let stp = Arc::clone(&shutdown_flag);
            bg_tasks.push(tokio::spawn(async move {
                let mut ticker = tokio::time::interval(Duration::from_millis(500));
                while !stp.load(Ordering::Relaxed) {
                    ticker.tick().await;
                    if pr.read().is_empty() {
                        continue;
                    }
                    if let Some(txt) = clip.poll_local_os_change() {
                        if let Ok(msg) = clip.encode_outgoing(&txt) {
                            let list = pr.read().clone();
                            for p in list {
                                let _ = p.ctrl_tx.send(msg.clone());
                            }
                        }
                    }
                    if let Some(img) = clip.poll_local_os_image_change() {
                        if let Ok(msg) = clip
                            .encode_outgoing_image(&img.bytes, img.width, img.height, img.format)
                        {
                            let list = pr.read().clone();
                            for p in list {
                                let _ = p.ctrl_tx.send(msg.clone());
                            }
                        }
                    }
                }
            }));
        }

        Ok(Self {
            endpoint,
            mux_socket,
            local_addr,
            state,
            clipboard,
            transfers,
            callbacks,
            abr,
            peers,
            shutdown_flag,
            bg_tasks: Mutex::new(bg_tasks),
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    pub fn mux_socket(&self) -> Arc<RelayMuxSocket> {
        Arc::clone(&self.mux_socket)
    }

    pub fn connected_peer_count(&self) -> usize {
        self.peers.read().len()
    }

    pub fn is_peer_connected(&self) -> bool {
        !self.peers.read().is_empty()
    }

    /// Attach a persistent signaling session to `vx-relay` with live media-socket STUN probing,
    /// 25-second `Heartbeat` keepalives, coordinated `PunchNotify` simultaneous hole punching +
    /// relay route binding, and `WolBroadcast` handling.
    pub fn attach_relay_signaling(&self, relay_ctrl_addr: SocketAddr, mac_addrs: Vec<String>) {
        let mux = Arc::clone(&self.mux_socket);
        let st = Arc::clone(&self.state);
        let stp = Arc::clone(&self.shutdown_flag);
        let bound_port = self.local_addr.port();

        let task = tokio::spawn(async move {
            let caps = VX_CODEC_HEVC | VX_CODEC_AV1 | VX_FRAME_YUV444 | VX_FRAME_HDR10;
            while !stp.load(Ordering::Relaxed) {
                let session = match RelaySessionClient::connect(
                    relay_ctrl_addr,
                    Duration::from_secs(4),
                )
                .await
                {
                    Ok(s) => s,
                    Err(_) => {
                        tokio::time::sleep(Duration::from_secs(5)).await;
                        continue;
                    }
                };

                let mut local_addrs: Vec<String> = enumerate_local_ips()
                    .into_iter()
                    .map(|ip| SocketAddr::new(ip, bound_port).to_string())
                    .collect();
                if local_addrs.is_empty() {
                    local_addrs.push(
                        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), bound_port).to_string(),
                    );
                }

                // Step 1: Initial RegisterDevice to discover relay_udp_port
                let reg_req = RelayRequest::RegisterDevice {
                    device_id: st.identity.device_id(),
                    name: st.identity.device_name(),
                    os: st.identity.os_kind(),
                    os_code: st.local_os_code(),
                    local_addrs: local_addrs.clone(),
                    reflexive_udp_addr: None,
                    mac_addrs: mac_addrs.clone(),
                    host_port: bound_port,
                    capabilities: caps,
                };

                let relay_udp_port = match session.request(&reg_req, Duration::from_secs(4)).await {
                    Ok(RelayResponse::Registered { relay_udp_port, .. }) => relay_udp_port,
                    _ => {
                        tokio::time::sleep(Duration::from_secs(5)).await;
                        continue;
                    }
                };

                let relay_udp_addr = SocketAddr::new(relay_ctrl_addr.ip(), relay_udp_port);

                // Step 2: Live RFC 5389 STUN probe directly on THIS QUIC media socket!
                let mut reflexive = mux
                    .probe_stun(relay_udp_addr, Duration::from_secs(2))
                    .await
                    .ok()
                    .map(|a| a.to_string());

                if reflexive.is_some() {
                    let _ = session
                        .request(
                            &RelayRequest::Heartbeat {
                                device_id: st.identity.device_id(),
                                local_addrs: local_addrs.clone(),
                                reflexive_udp_addr: reflexive.clone(),
                            },
                            Duration::from_secs(3),
                        )
                        .await;
                }

                // Step 3: Listen for server-pushed PunchNotify / WolBroadcast while sending 25s heartbeats
                let mut push_rx = session.take_push_receiver();
                let mut hb_interval = tokio::time::interval(Duration::from_secs(25));
                hb_interval.tick().await; // consume immediate tick

                loop {
                    if stp.load(Ordering::Relaxed) {
                        break;
                    }
                    tokio::select! {
                        _ = hb_interval.tick() => {
                            if let Ok(mapped) = mux.probe_stun(relay_udp_addr, Duration::from_millis(1200)).await {
                                reflexive = Some(mapped.to_string());
                            }
                            let hb = RelayRequest::Heartbeat {
                                device_id: st.identity.device_id(),
                                local_addrs: local_addrs.clone(),
                                reflexive_udp_addr: reflexive.clone(),
                            };
                            if session.request(&hb, Duration::from_secs(4)).await.is_err() {
                                break;
                            }
                        }
                        maybe_push = async {
                            match push_rx.as_mut() {
                                Some(rx) => rx.recv().await,
                                None => std::future::pending().await,
                            }
                        } => {
                            let Some(push) = maybe_push else { break; };
                            match push {
                                RelayPush::PunchNotify {
                                    requester_addrs,
                                    relay_token,
                                    relay_udp_port: push_udp_port,
                                    ..
                                } => {
                                    let udp_dst = SocketAddr::new(relay_ctrl_addr.ip(), push_udp_port);
                                    // Pre-bind relay route so symmetric-NAT fallback works immediately!
                                    let _ = mux.bind_relay_route(udp_dst, relay_token).await;
                                    // Simultaneously fire UDP hole-punch probes to all requester candidates!
                                    for addr_str in requester_addrs {
                                        if let Ok(dst) = addr_str.parse::<SocketAddr>() {
                                            let mux_c = Arc::clone(&mux);
                                            tokio::spawn(async move {
                                                mux_c.send_hole_punch(dst, relay_token).await;
                                            });
                                        }
                                    }
                                }
                                RelayPush::WolBroadcast {
                                    mac_address,
                                    broadcast_addr,
                                } => {
                                    let _ = send_local_wol(&mac_address, broadcast_addr.as_deref());
                                }
                            }
                        }
                    }
                }
                session.close();
                if !stp.load(Ordering::Relaxed) {
                    tokio::time::sleep(Duration::from_secs(3)).await;
                }
            }
        });
        self.bg_tasks.lock().push(task);
    }

    /// Notify Idle VRR detector whether the latest captured frame had visual change.
    pub fn notify_frame_dirty(&self, has_visual_change: bool) {
        let dec = self.abr.lock().notify_activity(has_visual_change);
        if let Some(d) = dec {
            self.state.telemetry.set_idle_vrr_active(d.idle_vrr_active);
            if let Some(ref on_br) = self.callbacks.on_target_bitrate {
                on_br(d.target_kbps, d.target_fps);
            }
        }
    }

    /// Broadcast an encoded video frame (HEVC/AV1/H264 Annex-B NALUs) to ALL connected clients.
    pub fn push_video_frame(
        &self,
        nal: Bytes,
        width: u32,
        height: u32,
        pts_us: u64,
        flags: u32,
    ) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let job = VideoFrameJob {
            nal,
            width: width.min(u16::MAX as u32) as u16,
            height: height.min(u16::MAX as u32) as u16,
            pts_us,
            flags,
        };
        for peer in list {
            let _ = peer.video_tx.try_send(job.clone());
        }
        Ok(())
    }

    /// Broadcast hardware cursor position & deduplicated LZ4 BGRA shape to ALL connected clients.
    #[allow(clippy::too_many_arguments)]
    pub fn push_cursor(
        &self,
        norm_x: f32,
        norm_y: f32,
        visible: bool,
        shape_hash: u64,
        width: u32,
        height: u32,
        hot_x: u32,
        hot_y: u32,
        bgra: &[u8],
    ) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let compressed_opt = if !bgra.is_empty() {
            Some(compress_lz4(bgra))
        } else {
            None
        };

        for peer in list {
            let need_shape = if !bgra.is_empty() && shape_hash != 0 {
                let mut cache = peer.sent_cursor_hashes.lock();
                if cache.len() > 256 {
                    cache.clear();
                }
                cache.insert(shape_hash)
            } else {
                !bgra.is_empty()
            };

            let seq = peer.cursor_seq.fetch_add(1, Ordering::Relaxed);
            if need_shape {
                if let Some(ref compressed) = compressed_opt {
                    if CursorDatagramHeader::SIZE + compressed.len() <= MAX_DATAGRAM_MTU {
                        let dgram = CursorDatagramHeader::encode(
                            seq,
                            norm_x,
                            norm_y,
                            visible,
                            shape_hash,
                            width.min(u16::MAX as u32) as u16,
                            height.min(u16::MAX as u32) as u16,
                            hot_x.min(u16::MAX as u32) as u16,
                            hot_y.min(u16::MAX as u32) as u16,
                            bgra.len() as u32,
                            Some(compressed),
                        );
                        let _ = peer.conn.send_datagram(dgram);
                    } else {
                        let _ = peer.ctrl_tx.send(ControlMessage::CursorShape {
                            norm_x,
                            norm_y,
                            visible,
                            shape_hash,
                            width,
                            height,
                            hot_x,
                            hot_y,
                            uncompressed_len: bgra.len() as u32,
                            lz4_bgra: compressed.clone(),
                        });
                    }
                }
            } else {
                let dgram = CursorDatagramHeader::encode(
                    seq,
                    norm_x,
                    norm_y,
                    visible,
                    shape_hash,
                    width.min(u16::MAX as u32) as u16,
                    height.min(u16::MAX as u32) as u16,
                    hot_x.min(u16::MAX as u32) as u16,
                    hot_y.min(u16::MAX as u32) as u16,
                    0,
                    None,
                );
                let _ = peer.conn.send_datagram(dgram);
            }
        }
        Ok(())
    }

    pub fn push_audio_packet(
        &self,
        opus: &[u8],
        sample_rate: u32,
        channels: u16,
        pts_us: u64,
        is_mic: bool,
    ) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        for peer in list {
            let seq = peer.audio_seq.fetch_add(1, Ordering::Relaxed);
            let dgram =
                AudioDatagramHeader::encode(seq, pts_us, sample_rate, channels, is_mic, opus)?;
            let _ = peer.conn.send_datagram(dgram);
        }
        Ok(())
    }

    pub fn send_rumble(
        &self,
        gamepad_id: u8,
        low_freq: f32,
        high_freq: f32,
        duration_ms: u32,
    ) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let msg = ControlMessage::Rumble {
            gamepad_id,
            low_freq: low_freq.clamp(0.0, 1.0),
            high_freq: high_freq.clamp(0.0, 1.0),
            duration_ms,
        };
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn push_clipboard_text(&self, text: &str) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let msg = self.clipboard.encode_outgoing(text)?;
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn push_clipboard_image(
        &self,
        data: &[u8],
        width: u32,
        height: u32,
        format: u32,
    ) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let msg = self
            .clipboard
            .encode_outgoing_image(data, width, height, format)?;
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn push_clipboard_files(&self, paths: Vec<String>) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let msg = self.clipboard.encode_outgoing_files(paths);
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn set_cursor_captured(&self, captured: bool) -> Result<()> {
        self.state.telemetry.set_host_cursor_captured(captured);
        let list = self.peers.read().clone();
        for peer in list {
            let _ = peer
                .ctrl_tx
                .send(ControlMessage::CursorCaptureChanged { captured });
        }
        Ok(())
    }

    pub fn notify_display_state(&self) -> Result<()> {
        let list = self.peers.read().clone();
        if list.is_empty() {
            return Err(NetError::NotConnected);
        }
        let snap = self.state.telemetry.snapshot();
        let msg = ControlMessage::DisplayStateUpdate {
            monitor_count: snap.monitor_count,
            active_monitor: snap.active_monitor,
            width: snap.remote_width,
            height: snap.remote_height,
            refresh_hz: snap.remote_hz,
            virtual_display: snap.virtual_display_on,
            privacy_blank: snap.privacy_blank_on,
            yuv444: snap.yuv444_on,
            hdr: snap.hdr_on,
        };
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn notify_monitors(&self, monitors: Vec<MonitorInfo>) -> Result<()> {
        self.state.set_monitors_list(monitors.clone());
        let list = self.peers.read().clone();
        let msg = ControlMessage::MonitorsUpdate(monitors);
        for peer in list {
            let _ = peer.ctrl_tx.send(msg.clone());
        }
        Ok(())
    }

    pub fn spawn_push_path(
        &self,
        local_path: PathBuf,
        save_dir_hint: Option<String>,
    ) -> Result<u64> {
        let conn = self
            .peers
            .read()
            .first()
            .map(|p| p.conn.clone())
            .ok_or(NetError::NotConnected)?;
        Ok(spawn_async_push_path(
            conn,
            Arc::clone(&self.state),
            Arc::clone(&self.transfers),
            local_path,
            save_dir_hint,
        ))
    }

    pub async fn send_file(&self, file_path: &Path, save_dir_hint: Option<&str>) -> Result<()> {
        let conn = self
            .peers
            .read()
            .first()
            .map(|p| p.conn.clone())
            .ok_or(NetError::NotConnected)?;
        let (tid, ctrl) = self.transfers.create_transfer(
            TransferDirection::Push,
            file_path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "file".into()),
            file_path.to_string_lossy().into_owned(),
            save_dir_hint.unwrap_or("").to_string(),
            file_path.is_dir(),
        );
        send_path_on_connection(
            &conn,
            &self.state,
            &self.transfers,
            tid,
            ctrl,
            file_path,
            save_dir_hint,
        )
        .await
    }

    pub fn control_transfer(&self, transfer_id: u64, action: u32) -> bool {
        let ok = self.transfers.control(transfer_id, action);
        let list = self.peers.read().clone();
        for peer in list {
            let _ = peer.ctrl_tx.send(ControlMessage::TransferControl {
                transfer_id,
                action,
            });
        }
        ok
    }

    /// Gracefully flush QUIC CONNECTION_CLOSE to peers, then release the underlying OS UDP socket
    /// immediately so the host port can be rebound without `EADDRINUSE`.
    pub async fn shutdown_and_release(&self) {
        self.begin_shutdown();
        tokio::time::sleep(Duration::from_millis(20)).await;
        self.mux_socket.close_socket();
    }

    fn begin_shutdown(&self) {
        self.shutdown_flag.store(true, Ordering::Relaxed);
        let draining = std::mem::take(&mut *self.peers.write());
        for peer in draining {
            let _ = peer.ctrl_tx.send(ControlMessage::Disconnect {
                reason: "host shutdown".into(),
            });
            peer.conn.close(0u32.into(), b"host shutdown");
        }
        for t in self.bg_tasks.lock().drain(..) {
            t.abort();
        }
        self.endpoint.close(0u32.into(), b"host shutdown");
        self.state.telemetry.set_connected_clients(0);
    }

    pub fn shutdown(&self) {
        self.begin_shutdown();
        self.mux_socket.close_socket();
    }
}

impl Drop for QuicHost {
    fn drop(&mut self) {
        self.shutdown();
    }
}

#[allow(clippy::too_many_arguments)]
async fn handle_incoming_peer(
    peer_uid: u64,
    incoming: quinn::Incoming,
    state: Arc<EngineState>,
    clipboard: Arc<ClipboardBridge>,
    transfers: Arc<TransferRegistry>,
    peers_slot: Arc<RwLock<Vec<Arc<ActiveHostPeer>>>>,
    abr: Arc<Mutex<AbrController>>,
    callbacks: Arc<HostCallbacks>,
    input_owners: Arc<SharedInputState>,
) -> Result<()> {
    let conn = incoming.await.map_err(map_connection_err)?;

    let (mut ctrl_send, mut ctrl_recv) = conn.accept_bi().await.map_err(map_connection_err)?;

    let mut kind_byte = [0u8; 1];
    ctrl_recv
        .read_exact(&mut kind_byte)
        .await
        .map_err(map_read_exact_err)?;
    if StreamKind::try_from(kind_byte[0])? != StreamKind::Control {
        conn.close(1u32.into(), b"expected control stream");
        return Err(NetError::Connection("first stream was not control".into()));
    }

    let hello = match read_control_msg(&mut ctrl_recv).await {
        Ok(msg) => msg,
        Err(NetError::Protocol(err)) => {
            conn.close(
                2u32.into(),
                b"incompatible protocol version; update both host and client",
            );
            return Err(NetError::Protocol(err));
        }
        Err(err) => return Err(err),
    };
    let ControlMessage::Hello {
        protocol_version,
        client_device_id,
        verify_pin,
        trust_token,
        capabilities: client_caps,
        ..
    } = hello
    else {
        conn.close(1u32.into(), b"expected hello");
        return Err(NetError::AuthFailed("missing Hello handshake".into()));
    };

    if protocol_version != PROTOCOL_VERSION {
        let _ = write_control_msg(
            &mut ctrl_send,
            &ControlMessage::HelloAck {
                accepted: false,
                reason: format!("unsupported protocol version {protocol_version}"),
                session_id: 0,
                host_device_id: state.identity.device_id(),
                host_name: state.identity.device_name(),
                host_os_code: state.local_os_code(),
                issued_trust_token: None,
                monitor_count: 1,
                active_monitor: 0,
                width: 1920,
                height: 1080,
                refresh_hz: 60,
                supports_yuv444: true,
                supports_hdr10: true,
                supports_hdr_vivid: true,
                supports_virtual_display: true,
                monitors: Vec::new(),
            },
        )
        .await;
        conn.close(2u32.into(), b"version mismatch");
        return Err(NetError::AuthFailed("protocol version mismatch".into()));
    }

    if !state
        .identity
        .authorize_client(&client_device_id, &verify_pin, trust_token.as_deref())
    {
        let reason = "Invalid 6-digit verification PIN".to_string();
        state.push_error(-3, &reason);
        let _ = write_control_msg(
            &mut ctrl_send,
            &ControlMessage::HelloAck {
                accepted: false,
                reason: reason.clone(),
                session_id: 0,
                host_device_id: state.identity.device_id(),
                host_name: state.identity.device_name(),
                host_os_code: state.local_os_code(),
                issued_trust_token: None,
                monitor_count: 1,
                active_monitor: 0,
                width: 0,
                height: 0,
                refresh_hz: 0,
                supports_yuv444: false,
                supports_hdr10: false,
                supports_hdr_vivid: false,
                supports_virtual_display: false,
                monitors: Vec::new(),
            },
        )
        .await;
        let _ = ctrl_send.finish();
        // Give the client time to read HelloAck and close cleanly before sending CONNECTION_CLOSE(3).
        let _ = tokio::time::timeout(Duration::from_millis(250), conn.closed()).await;
        conn.close(3u32.into(), b"auth failed");
        return Err(NetError::AuthFailed(reason));
    }

    let issued_token = state.identity.issue_trust_token(&client_device_id);
    let snap = state.telemetry.snapshot();
    let monitors = state.monitors_list();
    let session_id = unix_ms_now();
    write_control_msg(
        &mut ctrl_send,
        &ControlMessage::HelloAck {
            accepted: true,
            reason: "ok".into(),
            session_id,
            host_device_id: state.identity.device_id(),
            host_name: state.identity.device_name(),
            host_os_code: state.local_os_code(),
            issued_trust_token: issued_token,
            monitor_count: snap.monitor_count.max(1),
            active_monitor: snap.active_monitor,
            width: if snap.remote_width > 0 {
                snap.remote_width
            } else {
                1920
            },
            height: if snap.remote_height > 0 {
                snap.remote_height
            } else {
                1080
            },
            refresh_hz: if snap.remote_hz > 0 {
                snap.remote_hz
            } else {
                60
            },
            supports_yuv444: client_caps.supports_yuv444,
            supports_hdr10: client_caps.supports_hdr,
            supports_hdr_vivid: client_caps.supports_hdr,
            supports_virtual_display: true,
            monitors,
        },
    )
    .await?;

    let conn_state = classify_peer_addr(conn.remote_address());
    // Note: Do NOT mutate `telemetry.connection_state` or emit `ConnectionChanged` on the Host.
    // `connection_state` / `ConnectionChanged` represent outgoing Client sessions; emitting them
    // from `QuicHost` causes the Host UI to pop open a black client streaming window!
    state.push_event(SessionEvent::Info {
        message: format!(
            "Remote controller {} connected ({})",
            client_device_id,
            route_label(conn_state)
        ),
        timestamp_ms: unix_ms_now(),
    });

    let (ctrl_tx, mut ctrl_rx) = mpsc::unbounded_channel::<ControlMessage>();
    let (video_tx, mut video_rx) = mpsc::channel::<VideoFrameJob>(6);
    let fec_parity_pct = Arc::new(AtomicU32::new(25));
    let pacer_fps = Arc::new(AtomicU32::new(if snap.remote_hz > 0 {
        snap.remote_hz
    } else {
        120
    }));

    let peer = Arc::new(ActiveHostPeer {
        peer_uid,
        conn: conn.clone(),
        ctrl_tx: ctrl_tx.clone(),
        video_tx,
        sent_cursor_hashes: Mutex::new(HashSet::new()),
        audio_seq: AtomicU32::new(1),
        cursor_seq: AtomicU32::new(1),
        input_state: Arc::new(PeerInputState::default()),
    });
    let input_state = Arc::clone(&peer.input_state);

    {
        let mut list = peers_slot.write();
        list.push(Arc::clone(&peer));
        state.telemetry.set_connected_clients(list.len() as u32);
    }

    // Auto-match client resolution/Hz & clamp 4:4:4 only for valid landscape desktop/tablet ratios
    // (never force a desktop physical monitor into a portrait phone resolution like 1260x2848).
    if !client_caps.view_only
        && client_caps.auto_match_resolution
        && client_caps.native_width >= 640
        && client_caps.native_height >= 360
        && client_caps.native_width >= client_caps.native_height
        && client_caps.native_width <= 7680
        && client_caps.native_height <= 4320
    {
        let target_hz = client_caps.native_hz.clamp(30, 240);
        let y444 = snap.yuv444_on && client_caps.supports_yuv444;
        let hdr = snap.hdr_on && client_caps.supports_hdr;
        if let Some(ref on_disp) = callbacks.on_configure_display {
            on_disp(
                snap.active_monitor,
                client_caps.native_width,
                client_caps.native_height,
                target_hz,
                snap.virtual_display_on,
                snap.privacy_blank_on,
                y444,
                hdr,
            );
        }
    }

    // Request an immediate IDR keyframe for instant first-frame paint on new client.
    if let Some(ref on_kf) = callbacks.on_request_keyframe {
        on_kf();
    }

    // 1. Control writer task
    let write_task = tokio::spawn(async move {
        while let Some(msg) = ctrl_rx.recv().await {
            if write_control_msg(&mut ctrl_send, &msg).await.is_err() {
                break;
            }
        }
        let _ = ctrl_send.finish();
    });

    // 2. Paced RS-FEC video sender task for this peer
    let video_conn = conn.clone();
    let video_state = Arc::clone(&state);
    let video_parity = Arc::clone(&fec_parity_pct);
    let video_fps = Arc::clone(&pacer_fps);
    let video_task = tokio::spawn(async move {
        let mut fec = match FecEncoder::new(FecConfig::default()) {
            Ok(f) => f,
            Err(_) => return,
        };
        let mut pacer = FramePacer::new(PacerConfig {
            target_fps: video_fps.load(Ordering::Relaxed),
            ..Default::default()
        });
        let mut adaptive_max_payload = vx_protocol::DEFAULT_MAX_SHARD_PAYLOAD;
        while let Some(job) = video_rx.recv().await {
            let ratio = (video_parity.load(Ordering::Relaxed) as f32) / 100.0;
            fec.set_parity_ratio(ratio);
            pacer.set_target_fps(video_fps.load(Ordering::Relaxed));

            let mut attempt = 0u8;
            while attempt < 2 {
                attempt += 1;
                if let Some(max_dgram) = video_conn.max_datagram_size() {
                    let safe_payload = max_dgram
                        .saturating_sub(vx_protocol::VideoShardHeader::SIZE + 16)
                        .clamp(256, adaptive_max_payload);
                    fec.set_max_shard_payload(safe_payload);
                } else {
                    fec.set_max_shard_payload(adaptive_max_payload);
                }

                match fec.encode_frame(&job.nal, job.width, job.height, job.pts_us, job.flags) {
                    Ok((_frame_id, shards)) => {
                        let mut bytes_sent = 0usize;
                        let send_res = pacer
                            .pace_send(&shards, |shard| {
                                bytes_sent += shard.len();
                                video_conn.send_datagram(shard)
                            })
                            .await;
                        match send_res {
                            Ok(()) => {
                                video_state.telemetry.record_video_frame(
                                    bytes_sent,
                                    job.width as u32,
                                    job.height as u32,
                                    false,
                                );
                                break;
                            }
                            Err(quinn::SendDatagramError::TooLarge) => {
                                adaptive_max_payload = fec
                                    .config()
                                    .max_shard_payload
                                    .saturating_sub(96)
                                    .max(256);
                                tracing::warn!(
                                    "QUIC datagram TooLarge; shrinking RS-FEC shard payload to {}B and retrying frame",
                                    adaptive_max_payload
                                );
                                continue;
                            }
                            Err(e) => {
                                tracing::warn!("Video datagram stream ended: {e}");
                                return;
                            }
                        }
                    }
                    Err(e) => {
                        tracing::warn!("FEC encode skipped frame: {e}");
                        break;
                    }
                }
            }
        }
    });

    // 3. Datagram receiver task (pointer input, mic audio, RTT ping->pong)
    let dgram_conn = conn.clone();
    let dgram_cb = Arc::clone(&callbacks);
    let dgram_abr = Arc::clone(&abr);
    let dgram_state = Arc::clone(&state);
    let dgram_view_only = client_caps.view_only;
    let dgram_start = Instant::now();
    let dgram_input = Arc::clone(&input_state);
    let dgram_task = tokio::spawn(async move {
        while let Ok(buf) = dgram_conn.read_datagram().await {
            let Ok(kind) = parse_datagram_kind(&buf) else {
                continue;
            };
            match kind {
                DatagramKind::PointerInput if !dgram_view_only => {
                    wake_idle_vrr(&dgram_abr, &dgram_state, &dgram_cb);
                    if let Ok(hdr) = PointerDatagramHeader::parse(&buf) {
                        let _gate = dgram_input.dispatch_gate.lock();
                        let seq = hdr.seq.get();
                        let is_relative = hdr.is_relative();
                        let is_newer = is_relative || record_pointer_sequence(&dgram_input, seq);
                        if !is_newer {
                            continue;
                        }
                        if !is_relative {
                            *dgram_input.last_pointer_position.lock() =
                                Some((seq, hdr.x(), hdr.y()));
                        }
                        if let Some(ref on_input) = dgram_cb.on_inject_input {
                            let move_pkt = InputPacket {
                                kind: if hdr.is_relative() {
                                    InputKind::PointerRel
                                } else {
                                    InputKind::PointerAbs
                                },
                                x: hdr.x(),
                                y: hdr.y(),
                                code: hdr.button_mask.get(),
                                ..Default::default()
                            };
                            on_input(move_pkt);
                            if hdr.wheel_x().abs() > 1e-4 || hdr.wheel_y().abs() > 1e-4 {
                                on_input(InputPacket {
                                    kind: InputKind::MouseWheel,
                                    x: hdr.wheel_x(),
                                    y: hdr.wheel_y(),
                                    ..Default::default()
                                });
                            }
                        }
                    }
                }
                DatagramKind::AudioPacket if !dgram_view_only => {
                    if let Ok((hdr, opus)) = AudioDatagramHeader::parse(&buf) {
                        if let Some(ref on_audio) = dgram_cb.on_audio_packet {
                            on_audio(
                                opus,
                                hdr.sample_rate.get(),
                                hdr.channels.get(),
                                hdr.pts_us.get(),
                                hdr.is_mic(),
                            );
                        }
                    }
                }
                DatagramKind::Ping => {
                    if let Ok(hdr) = PingPongHeader::parse(&buf) {
                        let pong = PingPongHeader::encode(
                            DatagramKind::Pong,
                            hdr.seq.get(),
                            hdr.client_sent_us.get(),
                            dgram_start.elapsed().as_micros() as u64,
                            hdr.rx_packets.get(),
                            hdr.lost_packets.get(),
                        );
                        let _ = dgram_conn.send_datagram(pong);
                    }
                }
                _ => {}
            }
        }
    });

    // 4. Incoming bidirectional file-transfer (Push) & file-pull (Download) stream acceptor
    let file_conn = conn.clone();
    let file_state = Arc::clone(&state);
    let file_tx = Arc::clone(&transfers);
    let file_task = tokio::spawn(async move {
        while let Ok((mut send, mut recv)) = file_conn.accept_bi().await {
            let st = Arc::clone(&file_state);
            let tr = Arc::clone(&file_tx);
            tokio::spawn(async move {
                let mut kind_buf = [0u8; 1];
                if recv.read_exact(&mut kind_buf).await.is_err() {
                    return;
                }
                match StreamKind::try_from(kind_buf[0]).ok() {
                    Some(StreamKind::FileTransfer) => {
                        handle_incoming_file_stream(st, tr, None, &mut recv, &mut send).await;
                    }
                    Some(StreamKind::FilePull) => {
                        handle_incoming_file_pull(st, tr, &mut recv, &mut send).await;
                    }
                    _ => {}
                }
            });
        }
    });

    // 5. Control stream reader loop
    let view_only = client_caps.view_only;
    while let Ok(msg) = read_control_msg(&mut ctrl_recv).await {
        match msg {
            ControlMessage::RequestKeyframe { .. } => {
                if let Some(ref on_kf) = callbacks.on_request_keyframe {
                    on_kf();
                }
            }
            ControlMessage::ConfigureDisplay {
                monitor_idx,
                width,
                height,
                refresh_hz,
                virtual_display,
                privacy_blank,
                yuv444,
                hdr,
            } if !view_only => {
                let clamped_y444 = yuv444 && client_caps.supports_yuv444;
                let clamped_hdr = hdr && client_caps.supports_hdr;
                let mc = state.telemetry.snapshot().monitor_count.max(1);
                state.telemetry.set_display_config(
                    mc,
                    monitor_idx,
                    width,
                    height,
                    refresh_hz,
                    virtual_display,
                    privacy_blank,
                    clamped_y444,
                    clamped_hdr,
                );
                pacer_fps.store(refresh_hz.clamp(15, 240), Ordering::Relaxed);
                abr.lock().set_desired_fps(refresh_hz);
                if let Some(ref on_disp) = callbacks.on_configure_display {
                    on_disp(
                        monitor_idx,
                        width,
                        height,
                        refresh_hz,
                        virtual_display,
                        privacy_blank,
                        clamped_y444,
                        clamped_hdr,
                    );
                }
                let _ = ctrl_tx.send(ControlMessage::DisplayStateUpdate {
                    monitor_count: mc,
                    active_monitor: monitor_idx,
                    width,
                    height,
                    refresh_hz,
                    virtual_display,
                    privacy_blank,
                    yuv444: clamped_y444,
                    hdr: clamped_hdr,
                });
            }
            ControlMessage::ConfigureAudio {
                mute_host_speakers,
                enable_mic_passthrough,
            } if !view_only => {
                state
                    .telemetry
                    .set_audio_state(mute_host_speakers, enable_mic_passthrough);
                if let Some(ref on_aud_cfg) = callbacks.on_configure_audio {
                    on_aud_cfg(mute_host_speakers, enable_mic_passthrough);
                }
                let _ = ctrl_tx.send(ControlMessage::AudioStateUpdate {
                    host_audio_muted: mute_host_speakers,
                    mic_passthrough_on: enable_mic_passthrough,
                });
            }
            ControlMessage::ReliableInput(pkt) if !view_only => {
                wake_idle_vrr(&abr, &state, &callbacks);
                dispatch_peer_input(
                    &callbacks,
                    &input_state,
                    &input_owners,
                    state.local_os_code(),
                    pkt,
                );
            }
            ControlMessage::TextInput(utf8) if !view_only => {
                wake_idle_vrr(&abr, &state, &callbacks);
                if let Some(ref on_text) = callbacks.on_inject_text {
                    on_text(utf8);
                }
            }
            ControlMessage::ComboKeys {
                key_codes,
                modifiers,
            } if !view_only => {
                wake_idle_vrr(&abr, &state, &callbacks);
                let (shift, ctrl, alt, meta) = if state.local_os_code() == 1 {
                    (0x38, 0x3B, 0x3A, 0x37)
                } else {
                    (0xA0, 0xA2, 0xA4, 0x5B)
                };
                let modifiers_in_order = [(1, shift), (2, ctrl), (4, alt), (8, meta)];
                for (bit, code) in modifiers_in_order {
                    if modifiers & bit != 0 {
                        dispatch_peer_input(
                            &callbacks,
                            &input_state,
                            &input_owners,
                            state.local_os_code(),
                            InputPacket {
                                kind: InputKind::Keyboard,
                                code,
                                pressed: true,
                                ..Default::default()
                            },
                        );
                    }
                }
                for &code in &key_codes {
                    dispatch_peer_input(
                        &callbacks,
                        &input_state,
                        &input_owners,
                        state.local_os_code(),
                        InputPacket {
                            kind: InputKind::Keyboard,
                            code,
                            modifiers,
                            pressed: true,
                            ..Default::default()
                        },
                    );
                }
                for &code in key_codes.iter().rev() {
                    dispatch_peer_input(
                        &callbacks,
                        &input_state,
                        &input_owners,
                        state.local_os_code(),
                        InputPacket {
                            kind: InputKind::Keyboard,
                            code,
                            modifiers,
                            pressed: false,
                            ..Default::default()
                        },
                    );
                }
                for (bit, code) in modifiers_in_order.into_iter().rev() {
                    if modifiers & bit != 0 {
                        dispatch_peer_input(
                            &callbacks,
                            &input_state,
                            &input_owners,
                            state.local_os_code(),
                            InputPacket {
                                kind: InputKind::Keyboard,
                                code,
                                pressed: false,
                                ..Default::default()
                            },
                        );
                    }
                }
            }
            ControlMessage::ClipboardText {
                uncompressed_len,
                lz4_utf8,
                ..
            } if !view_only => {
                if let Ok(Some(text)) = clipboard.apply_remote_payload(uncompressed_len, &lz4_utf8)
                {
                    if let Some(ref on_clip) = callbacks.on_clipboard_text {
                        on_clip(text);
                    }
                }
            }
            ControlMessage::ClipboardImage {
                width,
                height,
                format,
                uncompressed_len,
                lz4_compressed,
                data,
                ..
            } if !view_only => {
                if let Ok(Some(img)) = clipboard.apply_remote_image(
                    width,
                    height,
                    format,
                    uncompressed_len,
                    lz4_compressed,
                    &data,
                ) {
                    if let Some(ref on_img) = callbacks.on_clipboard_image {
                        on_img(&img.bytes, img.width, img.height, img.format);
                    }
                }
            }
            ControlMessage::ClipboardFiles { paths, .. } if !view_only => {
                if clipboard.apply_remote_files(&paths) {
                    state.push_event(SessionEvent::ClipboardFiles {
                        paths: paths.clone(),
                        timestamp_ms: unix_ms_now(),
                    });
                    if let Some(ref on_files) = callbacks.on_clipboard_files {
                        on_files(paths);
                    }
                }
            }
            ControlMessage::FsListRequest { req_id, path } => {
                let tx_reply = ctrl_tx.clone();
                tokio::task::spawn_blocking(move || {
                    let listing = list_directory(&path, req_id);
                    let _ = tx_reply.send(ControlMessage::FsListResponse(listing));
                });
            }
            ControlMessage::TransferControl {
                transfer_id,
                action,
            } => {
                transfers.control(transfer_id, action);
            }
            ControlMessage::PowerActionRequest { action } if !view_only => {
                if let Some(ref on_pwr) = callbacks.on_power_action {
                    on_pwr(action);
                }
            }
            ControlMessage::TelemetryReport {
                rtt_ms,
                packet_loss_pct,
                decode_latency_ms,
                ..
            } => {
                state.telemetry.record_rtt_ms(rtt_ms);
                state.telemetry.record_decode_latency_ms(decode_latency_ms);
                let dec = abr.lock().evaluate(AbrSample {
                    rtt_ms,
                    packet_loss_pct,
                    decode_latency_ms,
                    unrecoverable_losses: 0,
                });
                fec_parity_pct.store(
                    (dec.fec_parity_ratio * 100.0).round() as u32,
                    Ordering::Relaxed,
                );
                if dec.changed {
                    if let Some(ref on_br) = callbacks.on_target_bitrate {
                        on_br(dec.target_kbps, dec.target_fps);
                    }
                }
            }
            ControlMessage::Disconnect { .. } => break,
            _ => {}
        }
    }

    write_task.abort();
    video_task.abort();
    dgram_task.abort();
    file_task.abort();

    let remaining = {
        let mut list = peers_slot.write();
        list.retain(|p| p.peer_uid != peer_uid);
        let rem = list.len() as u32;
        state.telemetry.set_connected_clients(rem);
        rem
    };
    state.push_event(SessionEvent::Info {
        message: format!("Remote controller {} disconnected", client_device_id),
        timestamp_ms: unix_ms_now(),
    });

    release_peer_inputs(&callbacks, &input_state, &input_owners);

    if let Some(ref on_disc) = callbacks.on_client_disconnected {
        on_disc(remaining);
    }
    Ok(())
}

fn wake_idle_vrr(
    abr: &Arc<Mutex<AbrController>>,
    state: &Arc<EngineState>,
    callbacks: &Arc<HostCallbacks>,
) {
    if let Some(d) = abr.lock().notify_activity(true) {
        state.telemetry.set_idle_vrr_active(d.idle_vrr_active);
        if let Some(ref on_br) = callbacks.on_target_bitrate {
            on_br(d.target_kbps, d.target_fps);
        }
    }
}

/// Real `quinn` QUIC Client supporting direct P2P candidate racing, transparent QUIC-over-Relay
/// fallback (`VX_STATE_CONNECTED_RELAY`), persisted `trust_token` passwordless re-auth, RS-FEC +
/// PLI, rich clipboard, remote FS browse, async push/pull folder transfers, and auto-reconnect hook.
pub struct QuicClient {
    endpoint: quinn::Endpoint,
    mux_socket: Arc<RelayMuxSocket>,
    conn: quinn::Connection,
    ctrl_tx: mpsc::UnboundedSender<ControlMessage>,
    state: Arc<EngineState>,
    clipboard: Arc<ClipboardBridge>,
    transfers: Arc<TransferRegistry>,
    host_device_id: String,
    pointer_seq: AtomicU32,
    pointer_button_mask: AtomicU32,
    pointer_send_lock: Mutex<()>,
    audio_seq: AtomicU32,
    fs_req_seq: AtomicU64,
    user_disconnected: Arc<AtomicBool>,
    tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

impl QuicClient {
    pub async fn connect(
        target_addr: SocketAddr,
        verify_pin: &str,
        state: Arc<EngineState>,
        clipboard: Arc<ClipboardBridge>,
        callbacks: Arc<ClientCallbacks>,
    ) -> Result<Self> {
        Self::connect_plan(
            ConnectPlan::direct(target_addr),
            verify_pin,
            state,
            clipboard,
            TransferRegistry::new(),
            callbacks,
            None,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn connect_plan(
        plan: ConnectPlan,
        verify_pin: &str,
        state: Arc<EngineState>,
        clipboard: Arc<ClipboardBridge>,
        transfers: Arc<TransferRegistry>,
        callbacks: Arc<ClientCallbacks>,
        on_unexpected_drop: Option<Arc<dyn Fn() + Send + Sync>>,
    ) -> Result<Self> {
        state
            .telemetry
            .set_connection_state(ConnectionState::Connecting);

        let needs_v6 = plan.direct_candidates.iter().any(|a| a.is_ipv6())
            || plan
                .relay_hint
                .as_ref()
                .is_some_and(|r| r.relay_udp_addr.is_ipv6());
        let bind_addr = if needs_v6 {
            SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0)
        } else {
            SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)
        };
        let std_udp = bind_dual_stack_udp(bind_addr, TARGET_SOCKET_BUF_BYTES)?;
        let mux_socket = RelayMuxSocket::from_std(std_udp)?;
        let mut endpoint = quinn::Endpoint::new_with_abstract_socket(
            quinn::EndpointConfig::default(),
            None,
            Arc::clone(&mux_socket) as Arc<dyn quinn::AsyncUdpSocket>,
            Arc::new(quinn::TokioRuntime),
        )?;
        endpoint.set_default_client_config(build_client_config()?);

        // 1. Race direct LAN / IPv6 / P2P hole-punched candidates first.
        let mut connected_pair: Option<(quinn::Connection, SocketAddr)> = None;
        if !plan.direct_candidates.is_empty() {
            let race_timeout = if plan.relay_hint.is_some() {
                plan.direct_race_timeout.min(Duration::from_millis(1200))
            } else {
                plan.direct_race_timeout
            };

            // Fire simultaneous hole-punch probes if we have a relay token.
            if let Some(ref rh) = plan.relay_hint {
                for &cand in &plan.direct_candidates {
                    let m = Arc::clone(&mux_socket);
                    let tok = rh.relay_token;
                    tokio::spawn(async move {
                        m.send_hole_punch(cand, tok).await;
                    });
                }
            }

            let (win_tx, mut win_rx) = mpsc::channel::<(quinn::Connection, SocketAddr)>(4);
            let mut racer_handles = Vec::new();
            for cand in &plan.direct_candidates {
                let ep = endpoint.clone();
                let dst = *cand;
                let tx = win_tx.clone();
                racer_handles.push(tokio::spawn(async move {
                    if let Ok(connecting) = ep.connect(dst, "velox.local") {
                        if let Ok(conn) = connecting.await {
                            let _ = tx.send((conn, dst)).await;
                        }
                    }
                }));
            }
            drop(win_tx);

            if let Ok(Some(winner)) = tokio::time::timeout(race_timeout, win_rx.recv()).await {
                connected_pair = Some(winner);
            }
            for h in racer_handles {
                h.abort();
            }
        }

        // 2. Automatic QUIC-over-Relay fallback when direct NAT candidates fail/time out!
        if connected_pair.is_none() {
            if let Some(ref rh) = plan.relay_hint {
                let vaddr = mux_socket
                    .bind_relay_route(rh.relay_udp_addr, rh.relay_token)
                    .await?;
                // Brief pause for relay bind registration before QUIC Initial
                tokio::time::sleep(Duration::from_millis(30)).await;
                let connecting = endpoint
                    .connect(vaddr, "velox.local")
                    .map_err(|e| NetError::Connect(e.to_string()))?;
                let conn = tokio::time::timeout(Duration::from_secs(6), connecting)
                    .await
                    .map_err(|_| NetError::Connect("QUIC-over-Relay handshake timed out".into()))?
                    .map_err(|e| NetError::Connect(e.to_string()))?;
                connected_pair = Some((conn, vaddr));
            }
        }

        let Some((conn, connected_addr)) = connected_pair else {
            state
                .telemetry
                .set_connection_state(ConnectionState::Disconnected);
            return Err(NetError::Connect(
                "all direct P2P candidates failed and no relay fallback available".into(),
            ));
        };

        let (mut ctrl_send, mut ctrl_recv) =
            conn.open_bi().await.map_err(map_connection_err)?;
        ctrl_send
            .write_all(&[StreamKind::Control as u8])
            .await
            .map_err(map_write_err)?;

        // Look up persisted trust token strictly by 9-digit host Device ID!
        let trust_token = plan
            .expected_host_device_id
            .as_deref()
            .and_then(|id| state.identity.trust_token_for(id));
        let client_caps = state.client_capabilities();

        write_control_msg(
            &mut ctrl_send,
            &ControlMessage::Hello {
                protocol_version: PROTOCOL_VERSION,
                client_device_id: state.identity.device_id(),
                client_name: state.identity.device_name(),
                client_os: state.identity.os_kind(),
                client_os_code: state.local_os_code(),
                verify_pin: verify_pin.to_string(),
                trust_token,
                requested_codecs: VX_CODEC_HEVC
                    | if client_caps.supports_av1 {
                        VX_CODEC_AV1
                    } else {
                        0
                    }
                    | if client_caps.supports_yuv444 {
                        VX_FRAME_YUV444
                    } else {
                        0
                    }
                    | if client_caps.supports_hdr {
                        VX_FRAME_HDR10
                    } else {
                        0
                    },
                capabilities: client_caps,
            },
        )
        .await?;

        let ack = tokio::time::timeout(Duration::from_secs(5), read_control_msg(&mut ctrl_recv))
            .await
            .map_err(|_| NetError::AuthFailed("HelloAck timed out".into()))??;

        let ControlMessage::HelloAck {
            accepted,
            reason,
            host_device_id,
            host_os_code,
            issued_trust_token,
            monitor_count,
            active_monitor,
            width,
            height,
            refresh_hz,
            monitors,
            ..
        } = ack
        else {
            conn.close(1u32.into(), b"invalid ack");
            return Err(NetError::AuthFailed("unexpected handshake response".into()));
        };

        if !accepted {
            state
                .telemetry
                .set_connection_state(ConnectionState::Disconnected);
            state.push_error(-3, &reason);
            conn.close(3u32.into(), b"auth rejected");
            return Err(NetError::AuthFailed(reason));
        }

        // Persist host-issued trust token indexed by 9-digit host_device_id for passwordless reconnect!
        if let Some(ref tok) = issued_trust_token {
            state.identity.store_peer_trust_token(&host_device_id, tok);
        }
        state.set_remote_host_os_code(host_os_code);
        if !monitors.is_empty() {
            state.set_monitors_list(monitors);
        }

        let conn_state = classify_peer_addr(connected_addr);
        state.telemetry.set_reconnecting(false);
        state.telemetry.set_connection_state(conn_state);
        state.telemetry.set_display_config(
            monitor_count,
            active_monitor,
            width,
            height,
            refresh_hz,
            false,
            false,
            false,
            false,
        );
        state.push_connection_changed(conn_state as u32, &host_device_id, route_label(conn_state));

        let (ctrl_tx, mut ctrl_rx) = mpsc::unbounded_channel::<ControlMessage>();
        let user_disconnected = Arc::new(AtomicBool::new(false));
        let mut tasks = Vec::new();

        // 1. Control writer
        tasks.push(tokio::spawn(async move {
            while let Some(msg) = ctrl_rx.recv().await {
                if write_control_msg(&mut ctrl_send, &msg).await.is_err() {
                    break;
                }
            }
            let _ = ctrl_send.finish();
        }));

        // Shared FEC reassembler + PLI debouncer
        let fec_reassembler = Arc::new(Mutex::new(FecReassembler::default()));
        let last_pli_sent = Arc::new(Mutex::new(Instant::now() - Duration::from_secs(10)));
        let epoch = Instant::now();

        // 2. Datagram receiver (RS-FEC video shards, cursor, audio, RTT pong)
        let dg_conn = conn.clone();
        let dg_state = Arc::clone(&state);
        let dg_cb = Arc::clone(&callbacks);
        let dg_fec = Arc::clone(&fec_reassembler);
        let dg_pli_ts = Arc::clone(&last_pli_sent);
        let dg_ctrl_tx = ctrl_tx.clone();
        tasks.push(tokio::spawn(async move {
            while let Ok(buf) = dg_conn.read_datagram().await {
                let Ok(kind) = parse_datagram_kind(&buf) else {
                    continue;
                };
                match kind {
                    DatagramKind::VideoFecShard => {
                        let events = {
                            let mut reasm = dg_fec.lock();
                            reasm.push_shard(&buf)
                        };
                        if let Ok(outputs) = events {
                            handle_fec_outputs(
                                &outputs,
                                &dg_state,
                                &dg_cb,
                                &dg_ctrl_tx,
                                &dg_pli_ts,
                                &dg_fec,
                            );
                        }
                    }
                    DatagramKind::CursorUpdate => {
                        if let Ok((hdr, rest)) = CursorDatagramHeader::parse(&buf) {
                            let bgra = if hdr.has_lz4_shape() && !rest.is_empty() {
                                decompress_lz4(
                                    rest,
                                    hdr.uncompressed_len.get() as usize,
                                    MAX_CURSOR_BGRA_BYTES,
                                )
                                .unwrap_or_default()
                            } else {
                                Vec::new()
                            };
                            if let Some(ref on_cursor) = dg_cb.on_cursor_update {
                                on_cursor(
                                    hdr.norm_x(),
                                    hdr.norm_y(),
                                    hdr.visible(),
                                    hdr.shape_hash.get(),
                                    hdr.width.get() as u32,
                                    hdr.height.get() as u32,
                                    hdr.hot_x.get() as u32,
                                    hdr.hot_y.get() as u32,
                                    &bgra,
                                );
                            }
                        }
                    }
                    DatagramKind::AudioPacket => {
                        if let Ok((hdr, opus)) = AudioDatagramHeader::parse(&buf) {
                            if let Some(ref on_audio) = dg_cb.on_audio_packet {
                                on_audio(
                                    opus,
                                    hdr.sample_rate.get(),
                                    hdr.channels.get(),
                                    hdr.pts_us.get(),
                                    hdr.is_mic(),
                                );
                            }
                        }
                    }
                    DatagramKind::Pong => {
                        if let Ok(hdr) = PingPongHeader::parse(&buf) {
                            let now_us = epoch.elapsed().as_micros() as u64;
                            let rtt_us = now_us.saturating_sub(hdr.client_sent_us.get());
                            dg_state.telemetry.record_rtt_ms(rtt_us as f32 / 1000.0);
                        }
                    }
                    _ => {}
                }
            }
        }));

        // 3. Control reader (triggers unexpected-drop hook for automatic reconnect!)
        let cr_state = Arc::clone(&state);
        let cr_clip = Arc::clone(&clipboard);
        let cr_tx = Arc::clone(&transfers);
        let cr_cb = Arc::clone(&callbacks);
        let cr_user_disc = Arc::clone(&user_disconnected);
        let peer_id_for_disc = host_device_id.clone();
        tasks.push(tokio::spawn(async move {
            while let Ok(msg) = read_control_msg(&mut ctrl_recv).await {
                match msg {
                    ControlMessage::DisplayStateUpdate {
                        monitor_count,
                        active_monitor,
                        width,
                        height,
                        refresh_hz,
                        virtual_display,
                        privacy_blank,
                        yuv444,
                        hdr,
                    } => {
                        cr_state.telemetry.set_display_config(
                            monitor_count,
                            active_monitor,
                            width,
                            height,
                            refresh_hz,
                            virtual_display,
                            privacy_blank,
                            yuv444,
                            hdr,
                        );
                    }
                    ControlMessage::MonitorsUpdate(list) => {
                        cr_state.set_monitors_list(list);
                    }
                    ControlMessage::AudioStateUpdate {
                        host_audio_muted,
                        mic_passthrough_on,
                    } => {
                        cr_state
                            .telemetry
                            .set_audio_state(host_audio_muted, mic_passthrough_on);
                    }
                    ControlMessage::CursorCaptureChanged { captured } => {
                        cr_state.telemetry.set_host_cursor_captured(captured);
                        cr_state.push_event(SessionEvent::CursorCaptureChanged {
                            captured,
                            timestamp_ms: unix_ms_now(),
                        });
                    }
                    ControlMessage::Rumble {
                        gamepad_id,
                        low_freq,
                        high_freq,
                        duration_ms,
                    } => {
                        if let Some(ref on_rumble) = cr_cb.on_rumble {
                            on_rumble(gamepad_id, low_freq, high_freq, duration_ms);
                        }
                    }
                    ControlMessage::CursorShape {
                        norm_x,
                        norm_y,
                        visible,
                        shape_hash,
                        width,
                        height,
                        hot_x,
                        hot_y,
                        uncompressed_len,
                        lz4_bgra,
                    } => {
                        if let Ok(bgra) = decompress_lz4(
                            &lz4_bgra,
                            uncompressed_len as usize,
                            MAX_CURSOR_BGRA_BYTES,
                        ) {
                            if let Some(ref on_cursor) = cr_cb.on_cursor_update {
                                on_cursor(
                                    norm_x, norm_y, visible, shape_hash, width, height, hot_x,
                                    hot_y, &bgra,
                                );
                            }
                        }
                    }
                    ControlMessage::ClipboardText {
                        uncompressed_len,
                        lz4_utf8,
                        ..
                    } => {
                        if let Ok(Some(text)) =
                            cr_clip.apply_remote_payload(uncompressed_len, &lz4_utf8)
                        {
                            if let Some(ref on_clip) = cr_cb.on_clipboard_text {
                                on_clip(text);
                            }
                        }
                    }
                    ControlMessage::ClipboardImage {
                        width,
                        height,
                        format,
                        uncompressed_len,
                        lz4_compressed,
                        data,
                        ..
                    } => {
                        if let Ok(Some(img)) = cr_clip.apply_remote_image(
                            width,
                            height,
                            format,
                            uncompressed_len,
                            lz4_compressed,
                            &data,
                        ) {
                            if let Some(ref on_img) = cr_cb.on_clipboard_image {
                                on_img(&img.bytes, img.width, img.height, img.format);
                            }
                        }
                    }
                    ControlMessage::ClipboardFiles { paths, .. } => {
                        if cr_clip.apply_remote_files(&paths) {
                            cr_state.push_event(SessionEvent::ClipboardFiles {
                                paths: paths.clone(),
                                timestamp_ms: unix_ms_now(),
                            });
                            if let Some(ref on_files) = cr_cb.on_clipboard_files {
                                on_files(paths);
                            }
                        }
                    }
                    ControlMessage::FsListResponse(listing) => {
                        cr_state.set_fs_listing(listing);
                    }
                    ControlMessage::TransferControl {
                        transfer_id,
                        action,
                    } => {
                        cr_tx.control(transfer_id, action);
                    }
                    ControlMessage::Disconnect { reason } => {
                        if reason.starts_with("kicked") || reason.starts_with("revoked") {
                            cr_user_disc.store(true, Ordering::SeqCst);
                        }
                        break;
                    }
                    _ => {}
                }
            }

            if !cr_user_disc.load(Ordering::SeqCst) {
                if let Some(ref on_drop) = on_unexpected_drop {
                    on_drop();
                    return;
                }
            }
            cr_state
                .telemetry
                .set_connection_state(ConnectionState::Disconnected);
            cr_state.push_connection_changed(0, &peer_id_for_disc, "disconnected");
        }));

        // 4. Incoming host->client file transfer acceptor
        let file_conn = conn.clone();
        let file_state = Arc::clone(&state);
        let file_tx = Arc::clone(&transfers);
        tasks.push(tokio::spawn(async move {
            while let Ok((mut send, mut recv)) = file_conn.accept_bi().await {
                let st = Arc::clone(&file_state);
                let tr = Arc::clone(&file_tx);
                tokio::spawn(async move {
                    let mut kind_buf = [0u8; 1];
                    if recv.read_exact(&mut kind_buf).await.is_err() {
                        return;
                    }
                    if StreamKind::try_from(kind_buf[0]).ok() == Some(StreamKind::FileTransfer) {
                        handle_incoming_file_stream(st, tr, None, &mut recv, &mut send).await;
                    }
                });
            }
        }));

        // 5. Periodic FEC expiration + Ping probe + Telemetry report + OS clipboard watcher
        let hb_conn = conn.clone();
        let hb_state = Arc::clone(&state);
        let hb_cb = Arc::clone(&callbacks);
        let hb_clip = Arc::clone(&clipboard);
        let hb_fec = Arc::clone(&fec_reassembler);
        let hb_pli = Arc::clone(&last_pli_sent);
        let hb_ctrl_tx = ctrl_tx.clone();
        let watch_os_clip = state.config.enable_os_clipboard.unwrap_or(true);
        tasks.push(tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_millis(40));
            let mut ping_seq = 1u32;
            let mut tick_count = 0u64;
            let mut prev_rx = 0u64;
            let mut prev_lost = 0u64;

            loop {
                ticker.tick().await;
                tick_count += 1;

                let expired = { hb_fec.lock().flush_expired(Instant::now()) };
                if !expired.is_empty() {
                    handle_fec_outputs(&expired, &hb_state, &hb_cb, &hb_ctrl_tx, &hb_pli, &hb_fec);
                }

                // Every 240ms: RTT Ping + TelemetryReport
                if tick_count % 6 == 0 {
                    let (rx_now, lost_now) = {
                        let g = hb_fec.lock();
                        (g.rx_shards, g.est_lost_shards)
                    };
                    let rx_delta = rx_now.saturating_sub(prev_rx) as u32;
                    let lost_delta = lost_now.saturating_sub(prev_lost) as u32;
                    prev_rx = rx_now;
                    prev_lost = lost_now;

                    if rx_delta > 0 || lost_delta > 0 {
                        hb_state.telemetry.record_packet_stats(rx_delta, lost_delta);
                    }

                    let ping = PingPongHeader::encode(
                        DatagramKind::Ping,
                        ping_seq,
                        epoch.elapsed().as_micros() as u64,
                        0,
                        rx_delta,
                        lost_delta,
                    );
                    ping_seq = ping_seq.wrapping_add(1);
                    if hb_conn.send_datagram(ping).is_err() {
                        break;
                    }

                    let snap = hb_state.telemetry.snapshot();
                    let _ = hb_ctrl_tx.send(ControlMessage::TelemetryReport {
                        rtt_ms: snap.network_rtt_ms,
                        packet_loss_pct: snap.packet_loss_pct,
                        decode_latency_ms: snap.decode_latency_ms,
                        rx_fps: snap.current_fps,
                        fec_recovered_frames: snap.fec_recovered_frames,
                    });
                }

                // Every ~520ms: poll desktop OS clipboard (text + RGBA8 image)
                if watch_os_clip && tick_count % 13 == 0 {
                    if let Some(txt) = hb_clip.poll_local_os_change() {
                        if let Ok(msg) = hb_clip.encode_outgoing(&txt) {
                            let _ = hb_ctrl_tx.send(msg);
                        }
                    }
                    if let Some(img) = hb_clip.poll_local_os_image_change() {
                        if let Ok(msg) = hb_clip
                            .encode_outgoing_image(&img.bytes, img.width, img.height, img.format)
                        {
                            let _ = hb_ctrl_tx.send(msg);
                        }
                    }
                }
            }
        }));

        Ok(Self {
            endpoint,
            mux_socket,
            conn,
            ctrl_tx,
            state,
            clipboard,
            transfers,
            host_device_id,
            pointer_seq: AtomicU32::new(1),
            pointer_button_mask: AtomicU32::new(0),
            pointer_send_lock: Mutex::new(()),
            audio_seq: AtomicU32::new(1),
            fs_req_seq: AtomicU64::new(1),
            user_disconnected,
            tasks: Mutex::new(tasks),
        })
    }

    pub fn host_device_id(&self) -> &str {
        &self.host_device_id
    }

    pub fn mux_socket(&self) -> Arc<RelayMuxSocket> {
        Arc::clone(&self.mux_socket)
    }

    pub fn send_pointer(
        &self,
        x: f32,
        y: f32,
        button_mask: u32,
        wheel_x: f32,
        wheel_y: f32,
        is_relative: bool,
    ) -> Result<()> {
        let seq = self.pointer_seq.fetch_add(1, Ordering::Relaxed);
        let dgram =
            PointerDatagramHeader::encode(seq, x, y, button_mask, wheel_x, wheel_y, is_relative);
        self.conn
            .send_datagram(dgram)
            .map_err(|e| NetError::Connection(e.to_string()))?;
        Ok(())
    }

    pub fn send_pointer_action(
        &self,
        x: f32,
        y: f32,
        button_mask: u32,
        wheel_x: f32,
        wheel_y: f32,
        is_relative: bool,
        has_position: bool,
    ) -> Result<()> {
        let _guard = self.pointer_send_lock.lock();
        let seq = self.pointer_seq.fetch_add(1, Ordering::Relaxed);
        let previous = self.pointer_button_mask.load(Ordering::Relaxed);
        let changed = previous ^ button_mask;
        let has_absolute_position = has_position && !is_relative;

        if has_absolute_position {
            self.ctrl_tx
                .send(ControlMessage::ReliableInput(InputPacket {
                    kind: InputKind::PointerAbs,
                    x,
                    y,
                    modifiers: seq,
                    ..Default::default()
                }))
                .map_err(|_| NetError::NotConnected)?;
        } else if is_relative && (x.abs() > 1e-4 || y.abs() > 1e-4) {
            self.ctrl_tx
                .send(ControlMessage::ReliableInput(InputPacket {
                    kind: InputKind::PointerRel,
                    x,
                    y,
                    modifiers: seq,
                    ..Default::default()
                }))
                .map_err(|_| NetError::NotConnected)?;
        }

        for bit in 0..5 {
            let mask = 1u32 << bit;
            if changed & mask == 0 {
                continue;
            }
            self.ctrl_tx
                .send(ControlMessage::ReliableInput(InputPacket {
                    kind: InputKind::MouseButton,
                    x,
                    y,
                    code: mask,
                    modifiers: seq,
                    pressed: button_mask & mask != 0,
                    tool_flags: if has_absolute_position {
                        INPUT_FLAG_POINTER_POSITION
                    } else {
                        0
                    },
                    ..Default::default()
                }))
                .map_err(|_| NetError::NotConnected)?;
        }

        if wheel_x.abs() > 1e-4 || wheel_y.abs() > 1e-4 {
            self.ctrl_tx
                .send(ControlMessage::ReliableInput(InputPacket {
                    kind: InputKind::MouseWheel,
                    x: wheel_x,
                    y: wheel_y,
                    ..Default::default()
                }))
                .map_err(|_| NetError::NotConnected)?;
        }

        self.pointer_button_mask
            .store(button_mask, Ordering::Relaxed);
        Ok(())
    }

    pub fn send_input_reliable(&self, packet: InputPacket) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::ReliableInput(packet))
            .map_err(|_| NetError::NotConnected)
    }

    pub fn send_text(&self, utf8_text: String) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::TextInput(utf8_text))
            .map_err(|_| NetError::NotConnected)
    }

    pub fn send_combo_keys(&self, key_codes: Vec<u32>, modifiers: u32) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::ComboKeys {
                key_codes,
                modifiers,
            })
            .map_err(|_| NetError::NotConnected)
    }

    pub fn push_mic_audio(
        &self,
        opus: &[u8],
        sample_rate: u32,
        channels: u16,
        pts_us: u64,
    ) -> Result<()> {
        let seq = self.audio_seq.fetch_add(1, Ordering::Relaxed);
        let dgram = AudioDatagramHeader::encode(seq, pts_us, sample_rate, channels, true, opus)?;
        self.conn
            .send_datagram(dgram)
            .map_err(|e| NetError::Connection(e.to_string()))?;
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn configure_display(
        &self,
        monitor_idx: u32,
        width: u32,
        height: u32,
        refresh_hz: u32,
        virtual_display: bool,
        privacy_blank: bool,
        yuv444: bool,
        hdr: bool,
    ) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::ConfigureDisplay {
                monitor_idx,
                width,
                height,
                refresh_hz,
                virtual_display,
                privacy_blank,
                yuv444,
                hdr,
            })
            .map_err(|_| NetError::NotConnected)
    }

    pub fn configure_audio(
        &self,
        mute_host_speakers: bool,
        enable_mic_passthrough: bool,
    ) -> Result<()> {
        self.state
            .telemetry
            .set_audio_state(mute_host_speakers, enable_mic_passthrough);
        self.ctrl_tx
            .send(ControlMessage::ConfigureAudio {
                mute_host_speakers,
                enable_mic_passthrough,
            })
            .map_err(|_| NetError::NotConnected)
    }

    pub fn request_keyframe(&self, reason: PliReason) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::RequestKeyframe {
                reason,
                last_good_frame_id: 0,
            })
            .map_err(|_| NetError::NotConnected)
    }

    pub fn send_power_action(&self, action: u32) -> Result<()> {
        self.ctrl_tx
            .send(ControlMessage::PowerActionRequest { action })
            .map_err(|_| NetError::NotConnected)
    }

    pub fn push_clipboard_text(&self, text: &str) -> Result<()> {
        let msg = self.clipboard.encode_outgoing(text)?;
        self.ctrl_tx.send(msg).map_err(|_| NetError::NotConnected)
    }

    pub fn push_clipboard_image(
        &self,
        data: &[u8],
        width: u32,
        height: u32,
        format: u32,
    ) -> Result<()> {
        let msg = self
            .clipboard
            .encode_outgoing_image(data, width, height, format)?;
        self.ctrl_tx.send(msg).map_err(|_| NetError::NotConnected)
    }

    pub fn push_clipboard_files(&self, paths: Vec<String>) -> Result<()> {
        let msg = self.clipboard.encode_outgoing_files(paths);
        self.ctrl_tx.send(msg).map_err(|_| NetError::NotConnected)
    }

    pub fn request_list_dir(&self, remote_path: String) -> Result<u64> {
        let req_id = self.fs_req_seq.fetch_add(1, Ordering::Relaxed);
        self.ctrl_tx
            .send(ControlMessage::FsListRequest {
                req_id,
                path: remote_path,
            })
            .map_err(|_| NetError::NotConnected)?;
        Ok(req_id)
    }

    /// Non-blocking asynchronous push of a single file OR recursive directory.
    pub fn spawn_push_path(&self, local_path: PathBuf, remote_save_dir: Option<String>) -> u64 {
        spawn_async_push_path(
            self.conn.clone(),
            Arc::clone(&self.state),
            Arc::clone(&self.transfers),
            local_path,
            remote_save_dir,
        )
    }

    /// Non-blocking asynchronous pull (download) of a remote file OR recursive directory.
    pub fn spawn_pull_path(&self, remote_path: String, local_save_dir: PathBuf) -> u64 {
        let name = Path::new(&remote_path)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| remote_path.clone());
        let (transfer_id, ctrl) = self.transfers.create_transfer(
            TransferDirection::Pull,
            name,
            local_save_dir.to_string_lossy().into_owned(),
            remote_path.clone(),
            false,
        );
        let conn = self.conn.clone();
        let st = Arc::clone(&self.state);
        let tr = Arc::clone(&self.transfers);
        tokio::spawn(async move {
            let Ok((mut send, mut recv)) = conn.open_bi().await else {
                tr.mark_failed(
                    transfer_id,
                    &vx_sync::SyncError::RemoteFailed("open_bi failed".into()),
                );
                return;
            };
            if send.write_all(&[StreamKind::FilePull as u8]).await.is_err() {
                tr.mark_failed(
                    transfer_id,
                    &vx_sync::SyncError::RemoteFailed("write kind failed".into()),
                );
                return;
            }
            if let Err(e) = write_pull_request(
                &mut send,
                &FilePullRequest {
                    transfer_id,
                    remote_path,
                },
            )
            .await
            {
                tr.mark_failed(transfer_id, &e);
                return;
            }
            let st_prog = Arc::clone(&st);
            let tr_prog = Arc::clone(&tr);
            let res = receive_path_stream(&local_save_dir, ctrl, &mut recv, &mut send, |p| {
                st_prog.telemetry.set_file_transfer(p.progress, p.mbps);
                tr_prog.update_progress(
                    transfer_id,
                    p.bytes_done,
                    p.total_bytes,
                    p.files_done,
                    p.total_files,
                    p.mbps,
                );
            })
            .await;
            let _ = send.finish();
            match res {
                Ok(ok) => {
                    tr.mark_completed(transfer_id, Some(&ok.saved_path), &ok);
                    st.push_event(SessionEvent::FileReceived {
                        filename: ok.file_name,
                        path: ok.saved_path.to_string_lossy().into_owned(),
                        bytes: ok.total_bytes,
                        blake3_ok: true,
                        mbps: ok.mbps,
                        timestamp_ms: unix_ms_now(),
                    });
                }
                Err(e) => {
                    tr.mark_failed(transfer_id, &e);
                    st.push_error(-4, format!("pull transfer {transfer_id} failed: {e}"));
                }
            }
        });
        transfer_id
    }

    pub fn control_transfer(&self, transfer_id: u64, action: u32) -> bool {
        let ok = self.transfers.control(transfer_id, action);
        let _ = self.ctrl_tx.send(ControlMessage::TransferControl {
            transfer_id,
            action,
        });
        ok
    }

    pub async fn send_file(&self, file_path: &Path, save_dir_hint: Option<&str>) -> Result<()> {
        let (tid, ctrl) = self.transfers.create_transfer(
            TransferDirection::Push,
            file_path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "file".into()),
            file_path.to_string_lossy().into_owned(),
            save_dir_hint.unwrap_or("").to_string(),
            file_path.is_dir(),
        );
        send_path_on_connection(
            &self.conn,
            &self.state,
            &self.transfers,
            tid,
            ctrl,
            file_path,
            save_dir_hint,
        )
        .await
    }

    pub fn disconnect(&self) {
        self.user_disconnected.store(true, Ordering::SeqCst);
        let _ = self.ctrl_tx.send(ControlMessage::Disconnect {
            reason: "client disconnect".into(),
        });
        for t in self.tasks.lock().drain(..) {
            t.abort();
        }
        self.conn.close(0u32.into(), b"client disconnect");
        self.endpoint.close(0u32.into(), b"client disconnect");
        self.state
            .telemetry
            .set_connection_state(ConnectionState::Disconnected);
    }
}

impl Drop for QuicClient {
    fn drop(&mut self) {
        self.disconnect();
    }
}

fn handle_fec_outputs(
    outputs: &[FecOutput],
    state: &Arc<EngineState>,
    callbacks: &Arc<ClientCallbacks>,
    ctrl_tx: &mpsc::UnboundedSender<ControlMessage>,
    last_pli_sent: &Arc<Mutex<Instant>>,
    fec: &Arc<Mutex<FecReassembler>>,
) {
    for ev in outputs {
        match ev {
            FecOutput::Frame(frame) => {
                state.telemetry.record_video_frame(
                    frame.payload.len(),
                    frame.width as u32,
                    frame.height as u32,
                    frame.recovered_by_fec,
                );
                if let Some(ref on_video) = callbacks.on_video_frame {
                    on_video(
                        &frame.payload,
                        frame.width as u32,
                        frame.height as u32,
                        frame.pts_us,
                        frame.flags,
                    );
                }
            }
            FecOutput::UnrecoverableLoss { .. } => {
                let mut ts = last_pli_sent.lock();
                if ts.elapsed() >= Duration::from_millis(120) {
                    *ts = Instant::now();
                    let last_good = fec.lock().last_emitted_frame_id();
                    let _ = ctrl_tx.send(ControlMessage::RequestKeyframe {
                        reason: PliReason::FecUnrecoverableLoss,
                        last_good_frame_id: last_good,
                    });
                }
            }
        }
    }
}

fn spawn_async_push_path(
    conn: quinn::Connection,
    state: Arc<EngineState>,
    transfers: Arc<TransferRegistry>,
    local_path: PathBuf,
    save_dir_hint: Option<String>,
) -> u64 {
    let name = local_path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".into());
    let (tid, ctrl) = transfers.create_transfer(
        TransferDirection::Push,
        name,
        local_path.to_string_lossy().into_owned(),
        save_dir_hint.clone().unwrap_or_default(),
        local_path.is_dir(),
    );
    tokio::spawn(async move {
        let _ = send_path_on_connection(
            &conn,
            &state,
            &transfers,
            tid,
            ctrl,
            &local_path,
            save_dir_hint.as_deref(),
        )
        .await;
    });
    tid
}

async fn send_path_on_connection(
    conn: &quinn::Connection,
    state: &Arc<EngineState>,
    transfers: &Arc<TransferRegistry>,
    transfer_id: u64,
    ctrl: Arc<TransferControlHandle>,
    local_path: &Path,
    save_dir_hint: Option<&str>,
) -> Result<()> {
    let (mut send, mut recv) = conn.open_bi().await.map_err(map_connection_err)?;
    send.write_all(&[StreamKind::FileTransfer as u8])
        .await
        .map_err(map_write_err)?;

    let st_prog = Arc::clone(state);
    let tr_prog = Arc::clone(transfers);
    let res = send_path_stream(
        transfer_id,
        local_path,
        save_dir_hint,
        ctrl,
        &mut send,
        &mut recv,
        |p| {
            st_prog.telemetry.set_file_transfer(p.progress, p.mbps);
            tr_prog.update_progress(
                transfer_id,
                p.bytes_done,
                p.total_bytes,
                p.files_done,
                p.total_files,
                p.mbps,
            );
        },
    )
    .await;

    let _ = send.finish();
    match res {
        Ok(ok) => {
            transfers.mark_completed(transfer_id, None, &ok);
            state.push_event(SessionEvent::FileSent {
                filename: ok.file_name,
                bytes: ok.total_bytes,
                blake3_ok: true,
                mbps: ok.mbps,
                timestamp_ms: unix_ms_now(),
            });
            Ok(())
        }
        Err(e) => {
            transfers.mark_failed(transfer_id, &e);
            state.push_error(-4, format!("file send failed: {e}"));
            Err(e.into())
        }
    }
}

async fn handle_incoming_file_stream(
    state: Arc<EngineState>,
    transfers: Arc<TransferRegistry>,
    override_dir: Option<PathBuf>,
    recv: &mut quinn::RecvStream,
    send: &mut quinn::SendStream,
) {
    let receive_dir = override_dir.unwrap_or_else(|| state.receive_dir());
    let (tid, ctrl) = transfers.create_transfer(
        TransferDirection::Pull,
        "incoming".into(),
        receive_dir.to_string_lossy().into_owned(),
        String::new(),
        false,
    );
    let st_prog = Arc::clone(&state);
    let tr_prog = Arc::clone(&transfers);
    match receive_path_stream(&receive_dir, ctrl, recv, send, |p| {
        st_prog.telemetry.set_file_transfer(p.progress, p.mbps);
        tr_prog.update_progress(
            tid,
            p.bytes_done,
            p.total_bytes,
            p.files_done,
            p.total_files,
            p.mbps,
        );
    })
    .await
    {
        Ok(res) => {
            transfers.mark_completed(tid, Some(&res.saved_path), &res);
            state.push_event(SessionEvent::FileReceived {
                filename: res.file_name,
                path: res.saved_path.to_string_lossy().into_owned(),
                bytes: res.total_bytes,
                blake3_ok: true,
                mbps: res.mbps,
                timestamp_ms: unix_ms_now(),
            });
        }
        Err(e) => {
            transfers.mark_failed(tid, &e);
            state.push_error(-4, format!("file receive failed: {e}"));
        }
    }
    let _ = send.finish();
}

async fn handle_incoming_file_pull(
    state: Arc<EngineState>,
    transfers: Arc<TransferRegistry>,
    recv: &mut quinn::RecvStream,
    send: &mut quinn::SendStream,
) {
    let Ok(req) = read_pull_request(recv).await else {
        return;
    };
    let path = PathBuf::from(&req.remote_path);
    let ctrl = transfers.register_remote_transfer(
        req.transfer_id,
        TransferDirection::Push,
        path.file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| req.remote_path.clone()),
        req.remote_path.clone(),
        String::new(),
        path.is_dir(),
    );
    let st_prog = Arc::clone(&state);
    let tr_prog = Arc::clone(&transfers);
    let res = send_path_stream(req.transfer_id, &path, None, ctrl, send, recv, |p| {
        st_prog.telemetry.set_file_transfer(p.progress, p.mbps);
        tr_prog.update_progress(
            req.transfer_id,
            p.bytes_done,
            p.total_bytes,
            p.files_done,
            p.total_files,
            p.mbps,
        );
    })
    .await;
    match res {
        Ok(ok) => transfers.mark_completed(req.transfer_id, None, &ok),
        Err(e) => transfers.mark_failed(req.transfer_id, &e),
    }
    let _ = send.finish();
}
