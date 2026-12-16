pub mod compress;
pub mod fec;
pub mod messages;
pub mod wire;

use thiserror::Error;

pub const PROTOCOL_VERSION: u8 = 1;
pub const WIRE_MAGIC: [u8; 2] = *b"VX";
pub const ALPN_VELOX: &[u8] = b"velox-remote/1";
pub const MDNS_SERVICE_TYPE: &str = "_velox-remote._udp.local.";

/// Maximum UDP/QUIC datagram size to stay strictly below IPv6/PPPoE/VPN MTU limits.
pub const MAX_DATAGRAM_MTU: usize = 1320;

/// Default maximum payload per RS-FEC shard (40B header + 1120B payload = 1160B <= 1168B min QUIC datagram).
pub const DEFAULT_MAX_SHARD_PAYLOAD: usize = 1120;

/// Maximum safe single control message payload (16 MiB).
pub const MAX_CONTROL_MESSAGE_BYTES: usize = 16 * 1024 * 1024;

/// Maximum uncompressed clipboard text size (4 MiB).
pub const MAX_CLIPBOARD_BYTES: usize = 4 * 1024 * 1024;

/// Maximum uncompressed cursor BGRA size (512x512x4 = 1 MiB).
pub const MAX_CURSOR_BGRA_BYTES: usize = 512 * 512 * 4;

// Video codec & frame flags (kept 1:1 with include/vx_core.h)
pub const VX_CODEC_HEVC: u32 = 1 << 0;
pub const VX_CODEC_AV1: u32 = 1 << 1;
pub const VX_FRAME_KEYFRAME: u32 = 1 << 2;
pub const VX_FRAME_YUV444: u32 = 1 << 3;
pub const VX_FRAME_HDR10: u32 = 1 << 4;
pub const VX_FRAME_HDR_VIVID: u32 = 1 << 5;
pub const VX_CODEC_H264: u32 = 1 << 6;

#[derive(Debug, Error)]
pub enum ProtocolError {
    #[error("packet too short: expected at least {expected} bytes, got {actual}")]
    PacketTooShort { expected: usize, actual: usize },

    #[error("invalid magic bytes")]
    InvalidMagic,

    #[error("unsupported protocol version: {0}")]
    UnsupportedVersion(u8),

    #[error("unknown datagram kind: {0}")]
    UnknownDatagramKind(u8),

    #[error("invalid header field: {0}")]
    InvalidHeader(&'static str),

    #[error("payload exceeds limit ({actual} > {limit})")]
    PayloadTooLarge { actual: usize, limit: usize },

    #[error("FEC codec error: {0}")]
    Fec(String),

    #[error("LZ4 decompression error: {0}")]
    Decompress(String),

    #[error("postcard serialization error: {0}")]
    Serialization(#[from] postcard::Error),

    #[error("BLAKE3 integrity check failed")]
    IntegrityMismatch,
}

pub type Result<T> = std::result::Result<T, ProtocolError>;

pub use compress::{blake3_hash, blake3_verify, compress_lz4, decompress_lz4};
pub use fec::{FecConfig, FecEncoder, FecOutput, FecReassembler, ReassembledFrame};
pub use messages::{
    decode_control, decode_framed, encode_control, encode_framed, ClientCapabilities,
    ControlMessage, DirectoryEntry, DisplayDescriptor, FsEntry, FsListing, InputKind, InputPacket,
    MonitorInfo, PliReason, RelayPush, RelayRequest, RelayResponse, StreamKind,
};
pub use wire::{
    parse_datagram_kind, AudioDatagramHeader, CursorDatagramHeader, DatagramKind, PingPongHeader,
    PointerDatagramHeader, RelayDatagramHeader, VideoShardHeader,
};
