use bytes::{BufMut, Bytes, BytesMut};
use serde::{Deserialize, Serialize};

use crate::{ProtocolError, Result, MAX_CONTROL_MESSAGE_BYTES};

/// Distinguishes dedicated bidirectional QUIC streams on a Velox session.
#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum StreamKind {
    Control = 1,
    FileTransfer = 2,
    FilePull = 3,
    RelaySignaling = 4,
}

impl TryFrom<u8> for StreamKind {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self> {
        match value {
            1 => Ok(Self::Control),
            2 => Ok(Self::FileTransfer),
            3 => Ok(Self::FilePull),
            4 => Ok(Self::RelaySignaling),
            other => Err(ProtocolError::UnknownDatagramKind(other)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PliReason {
    InitialSync,
    FecUnrecoverableLoss,
    DecoderReset,
    DisplayReconfigured,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum InputKind {
    PointerAbs = 0,
    PointerRel = 1,
    MouseButton = 2,
    MouseWheel = 3,
    Keyboard = 4,
    Gamepad = 5,
    Text = 6,
    Pen = 7,
}

impl TryFrom<u32> for InputKind {
    type Error = ProtocolError;

    fn try_from(value: u32) -> Result<Self> {
        match value {
            0 => Ok(Self::PointerAbs),
            1 => Ok(Self::PointerRel),
            2 => Ok(Self::MouseButton),
            3 => Ok(Self::MouseWheel),
            4 => Ok(Self::Keyboard),
            5 => Ok(Self::Gamepad),
            6 => Ok(Self::Text),
            7 => Ok(Self::Pen),
            _ => Err(ProtocolError::InvalidHeader("unknown input kind")),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct InputPacket {
    pub kind: InputKind,
    pub x: f32,
    pub y: f32,
    pub code: u32,
    /// Keyboard modifier mask, or sequence number for reliable pointer packets.
    pub modifiers: u32,
    pub pressed: bool,
    pub gamepad_id: u8,
    pub gamepad_buttons: u32,
    pub lx: f32,
    pub ly: f32,
    pub rx: f32,
    pub ry: f32,
    pub lt: f32,
    pub rt: f32,
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
    pub twist: f32,
    pub tool_flags: u32,
}

impl Default for InputPacket {
    fn default() -> Self {
        Self {
            kind: InputKind::PointerAbs,
            x: 0.0,
            y: 0.0,
            code: 0,
            modifiers: 0,
            pressed: false,
            gamepad_id: 0,
            gamepad_buttons: 0,
            lx: 0.0,
            ly: 0.0,
            rx: 0.0,
            ry: 0.0,
            lt: 0.0,
            rt: 0.0,
            pressure: 0.0,
            tilt_x: 0.0,
            tilt_y: 0.0,
            twist: 0.0,
            tool_flags: 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MonitorInfo {
    pub index: u32,
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub hz: u32,
    pub is_primary: bool,
    pub is_virtual: bool,
}

/// Alias kept for backwards compatibility.
pub type DisplayDescriptor = MonitorInfo;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClientCapabilities {
    pub native_width: u32,
    pub native_height: u32,
    pub native_hz: u32,
    pub supports_yuv444: bool,
    pub supports_av1: bool,
    pub supports_hdr: bool,
    pub auto_match_resolution: bool,
    pub view_only: bool,
}

impl Default for ClientCapabilities {
    fn default() -> Self {
        Self {
            native_width: 0,
            native_height: 0,
            native_hz: 60,
            supports_yuv444: true,
            supports_av1: true,
            supports_hdr: true,
            auto_match_resolution: false,
            view_only: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FsEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub size_bytes: u64,
    pub modified_unix_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FsListing {
    pub req_id: u64,
    pub path: String,
    pub parent: Option<String>,
    pub entries: Vec<FsEntry>,
    pub error: Option<String>,
}

/// Reliable control-stream messages serialized with compact `postcard`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum ControlMessage {
    Hello {
        protocol_version: u8,
        client_device_id: String,
        client_name: String,
        client_os: String,
        client_os_code: u32,
        verify_pin: String,
        trust_token: Option<String>,
        requested_codecs: u32,
        capabilities: ClientCapabilities,
    },
    HelloAck {
        accepted: bool,
        reason: String,
        session_id: u64,
        host_device_id: String,
        host_name: String,
        host_os_code: u32,
        issued_trust_token: Option<String>,
        monitor_count: u32,
        active_monitor: u32,
        width: u32,
        height: u32,
        refresh_hz: u32,
        supports_yuv444: bool,
        supports_hdr10: bool,
        supports_hdr_vivid: bool,
        supports_virtual_display: bool,
        monitors: Vec<MonitorInfo>,
    },
    RequestKeyframe {
        reason: PliReason,
        last_good_frame_id: u32,
    },
    TargetBitrate {
        target_kbps: u32,
        target_fps: u32,
        fec_parity_pct: u8,
    },
    ConfigureDisplay {
        monitor_idx: u32,
        width: u32,
        height: u32,
        refresh_hz: u32,
        virtual_display: bool,
        privacy_blank: bool,
        yuv444: bool,
        hdr: bool,
    },
    DisplayStateUpdate {
        monitor_count: u32,
        active_monitor: u32,
        width: u32,
        height: u32,
        refresh_hz: u32,
        virtual_display: bool,
        privacy_blank: bool,
        yuv444: bool,
        hdr: bool,
    },
    MonitorsUpdate(Vec<MonitorInfo>),
    ConfigureAudio {
        mute_host_speakers: bool,
        enable_mic_passthrough: bool,
    },
    AudioStateUpdate {
        host_audio_muted: bool,
        mic_passthrough_on: bool,
    },
    CursorCaptureChanged {
        captured: bool,
    },
    ReliableInput(InputPacket),
    TextInput(String),
    ComboKeys {
        key_codes: Vec<u32>,
        modifiers: u32,
    },
    Rumble {
        gamepad_id: u8,
        low_freq: f32,
        high_freq: f32,
        duration_ms: u32,
    },
    /// Large cursor shape fallback when LZ4-compressed BGRA exceeds datagram MTU.
    CursorShape {
        norm_x: f32,
        norm_y: f32,
        visible: bool,
        shape_hash: u64,
        width: u32,
        height: u32,
        hot_x: u32,
        hot_y: u32,
        uncompressed_len: u32,
        lz4_bgra: Vec<u8>,
    },
    ClipboardText {
        seq: u64,
        uncompressed_len: u32,
        lz4_utf8: Vec<u8>,
    },
    ClipboardImage {
        seq: u64,
        width: u32,
        height: u32,
        format: u32,
        uncompressed_len: u32,
        lz4_compressed: bool,
        data: Vec<u8>,
    },
    ClipboardFiles {
        seq: u64,
        paths: Vec<String>,
    },
    FsListRequest {
        req_id: u64,
        path: String,
    },
    FsListResponse(FsListing),
    TransferControl {
        transfer_id: u64,
        action: u32,
    },
    PowerActionRequest {
        action: u32,
    },
    TelemetryReport {
        rtt_ms: f32,
        packet_loss_pct: f32,
        decode_latency_ms: f32,
        rx_fps: f32,
        fec_recovered_frames: u32,
    },
    Disconnect {
        reason: String,
    },
}

/// Signaling & relay directory requests sent to `vx-relay`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum RelayRequest {
    RegisterDevice {
        device_id: String,
        name: String,
        os: String,
        os_code: u32,
        local_addrs: Vec<String>,
        reflexive_udp_addr: Option<String>,
        mac_addrs: Vec<String>,
        host_port: u16,
        capabilities: u32,
    },
    Heartbeat {
        device_id: String,
        local_addrs: Vec<String>,
        reflexive_udp_addr: Option<String>,
    },
    LookupDevice {
        target_device_id: String,
        requester_device_id: String,
        requester_addrs: Vec<String>,
        requester_reflexive_addr: Option<String>,
    },
    AllocateRelaySession {
        host_device_id: String,
        client_device_id: String,
    },
    ListOnlineDevices,
    SendWolRelay {
        via_peer_device_id: String,
        mac_address: String,
        broadcast_addr: Option<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DirectoryEntry {
    pub device_id: String,
    pub name: String,
    pub os: String,
    pub os_code: u32,
    pub local_addrs: Vec<String>,
    pub reflexive_addr: Option<String>,
    pub mac_addrs: Vec<String>,
    pub host_port: u16,
    pub capabilities: u32,
    pub last_seen_unix_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum RelayResponse {
    Registered {
        reflexive_addr: String,
        ttl_secs: u32,
        relay_udp_port: u16,
    },
    HeartbeatAck,
    LookupResult {
        found: bool,
        entry: Option<DirectoryEntry>,
        relay_token: Option<u64>,
        relay_udp_port: u16,
        punch_notified: bool,
    },
    RelaySessionAllocated {
        session_token: u64,
        relay_udp_port: u16,
    },
    OnlineDevices(Vec<DirectoryEntry>),
    WolDispatched {
        dispatched: bool,
        reason: String,
    },
    Error(String),
}

/// Push notifications sent from `vx-relay` to a host's persistent signaling stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum RelayPush {
    PunchNotify {
        requester_device_id: String,
        requester_addrs: Vec<String>,
        relay_token: u64,
        relay_udp_port: u16,
    },
    WolBroadcast {
        mac_address: String,
        broadcast_addr: Option<String>,
    },
}

/// Encode any serde message with a 4-byte big-endian length prefix using `postcard`.
pub fn encode_framed<T: Serialize>(msg: &T) -> Result<Bytes> {
    let payload = postcard::to_stdvec(msg)?;
    if payload.len() > MAX_CONTROL_MESSAGE_BYTES {
        return Err(ProtocolError::PayloadTooLarge {
            actual: payload.len(),
            limit: MAX_CONTROL_MESSAGE_BYTES,
        });
    }
    let mut buf = BytesMut::with_capacity(4 + payload.len());
    buf.put_u32(payload.len() as u32);
    buf.put_slice(&payload);
    Ok(buf.freeze())
}

/// Decode a postcard payload (without the 4-byte length prefix).
pub fn decode_framed<T: for<'de> Deserialize<'de>>(payload: &[u8]) -> Result<T> {
    if payload.len() > MAX_CONTROL_MESSAGE_BYTES {
        return Err(ProtocolError::PayloadTooLarge {
            actual: payload.len(),
            limit: MAX_CONTROL_MESSAGE_BYTES,
        });
    }
    Ok(postcard::from_bytes(payload)?)
}

pub fn encode_control(msg: &ControlMessage) -> Result<Bytes> {
    encode_framed(msg)
}

pub fn decode_control(payload: &[u8]) -> Result<ControlMessage> {
    decode_framed(payload)
}
