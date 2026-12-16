use bytes::{BufMut, Bytes, BytesMut};
use zerocopy::byteorder::network_endian::{U16, U32, U64};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

use crate::{ProtocolError, Result, PROTOCOL_VERSION, WIRE_MAGIC};

#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DatagramKind {
    VideoFecShard = 1,
    CursorUpdate = 2,
    AudioPacket = 3,
    PointerInput = 4,
    Ping = 5,
    Pong = 6,
    RelayEnvelope = 7,
}

impl TryFrom<u8> for DatagramKind {
    type Error = ProtocolError;

    fn try_from(value: u8) -> Result<Self> {
        match value {
            1 => Ok(Self::VideoFecShard),
            2 => Ok(Self::CursorUpdate),
            3 => Ok(Self::AudioPacket),
            4 => Ok(Self::PointerInput),
            5 => Ok(Self::Ping),
            6 => Ok(Self::Pong),
            7 => Ok(Self::RelayEnvelope),
            other => Err(ProtocolError::UnknownDatagramKind(other)),
        }
    }
}

/// Peek magic, version, and kind from any raw Velox datagram without copying.
pub fn parse_datagram_kind(buf: &[u8]) -> Result<DatagramKind> {
    if buf.len() < 4 {
        return Err(ProtocolError::PacketTooShort {
            expected: 4,
            actual: buf.len(),
        });
    }
    if buf[0..2] != WIRE_MAGIC {
        return Err(ProtocolError::InvalidMagic);
    }
    if buf[2] != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(buf[2]));
    }
    DatagramKind::try_from(buf[3])
}

/// 40-byte zero-copy network-endian RS-FEC video shard header.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct VideoShardHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub frame_id: U32,
    pub pts_us: U64,
    pub width: U16,
    pub height: U16,
    pub flags: U32,
    pub total_frame_len: U32,
    pub block_payload_len: U32,
    pub block_index: u8,
    pub block_count: u8,
    pub data_shards: u8,
    pub parity_shards: u8,
    pub shard_index: u8,
    pub reserved: [u8; 3],
}

impl VideoShardHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();

    #[allow(clippy::too_many_arguments)]
    pub fn new(
        frame_id: u32,
        pts_us: u64,
        width: u16,
        height: u16,
        flags: u32,
        total_frame_len: u32,
        block_payload_len: u32,
        block_index: u8,
        block_count: u8,
        data_shards: u8,
        parity_shards: u8,
        shard_index: u8,
    ) -> Self {
        Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: DatagramKind::VideoFecShard as u8,
            frame_id: U32::new(frame_id),
            pts_us: U64::new(pts_us),
            width: U16::new(width),
            height: U16::new(height),
            flags: U32::new(flags),
            total_frame_len: U32::new(total_frame_len),
            block_payload_len: U32::new(block_payload_len),
            block_index,
            block_count,
            data_shards,
            parity_shards,
            shard_index,
            reserved: [0; 3],
        }
    }

    pub fn parse(buf: &[u8]) -> Result<(&Self, &[u8])> {
        if buf.len() < Self::SIZE {
            return Err(ProtocolError::PacketTooShort {
                expected: Self::SIZE,
                actual: buf.len(),
            });
        }
        let (hdr, rest) =
            Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
                expected: Self::SIZE,
                actual: buf.len(),
            })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::VideoFecShard as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        if hdr.data_shards == 0 || hdr.block_count == 0 || hdr.block_index >= hdr.block_count {
            return Err(ProtocolError::InvalidHeader("invalid shard/block geometry"));
        }
        let total_shards = hdr.data_shards as usize + hdr.parity_shards as usize;
        if (hdr.shard_index as usize) >= total_shards || total_shards > 255 {
            return Err(ProtocolError::InvalidHeader("shard index out of range"));
        }
        Ok((hdr, rest))
    }
}

/// 28-byte zero-copy Opus audio datagram header.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct AudioDatagramHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub seq: U32,
    pub pts_us: U64,
    pub sample_rate: U32,
    pub channels: U16,
    pub flags: U16,
    pub payload_len: U16,
    pub reserved: U16,
}

impl AudioDatagramHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();
    pub const FLAG_IS_MIC: u16 = 1 << 0;

    pub fn encode(
        seq: u32,
        pts_us: u64,
        sample_rate: u32,
        channels: u16,
        is_mic: bool,
        opus_payload: &[u8],
    ) -> Result<Bytes> {
        if opus_payload.len() > u16::MAX as usize {
            return Err(ProtocolError::PayloadTooLarge {
                actual: opus_payload.len(),
                limit: u16::MAX as usize,
            });
        }
        let hdr = Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: DatagramKind::AudioPacket as u8,
            seq: U32::new(seq),
            pts_us: U64::new(pts_us),
            sample_rate: U32::new(sample_rate),
            channels: U16::new(channels),
            flags: U16::new(if is_mic { Self::FLAG_IS_MIC } else { 0 }),
            payload_len: U16::new(opus_payload.len() as u16),
            reserved: U16::new(0),
        };
        let mut out = BytesMut::with_capacity(Self::SIZE + opus_payload.len());
        out.put_slice(hdr.as_bytes());
        out.put_slice(opus_payload);
        Ok(out.freeze())
    }

    pub fn parse(buf: &[u8]) -> Result<(&Self, &[u8])> {
        let (hdr, rest) =
            Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
                expected: Self::SIZE,
                actual: buf.len(),
            })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::AudioPacket as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        let len = hdr.payload_len.get() as usize;
        if rest.len() < len {
            return Err(ProtocolError::PacketTooShort {
                expected: Self::SIZE + len,
                actual: buf.len(),
            });
        }
        Ok((hdr, &rest[..len]))
    }

    pub fn is_mic(&self) -> bool {
        (self.flags.get() & Self::FLAG_IS_MIC) != 0
    }
}

/// 40-byte zero-copy hardware cursor update datagram header.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct CursorDatagramHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub seq: U32,
    pub shape_hash: U64,
    pub norm_x_bits: U32,
    pub norm_y_bits: U32,
    pub width: U16,
    pub height: U16,
    pub hot_x: U16,
    pub hot_y: U16,
    pub flags: u8,
    pub reserved: [u8; 3],
    pub uncompressed_len: U32,
}

impl CursorDatagramHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();
    pub const FLAG_VISIBLE: u8 = 1 << 0;
    pub const FLAG_HAS_LZ4_SHAPE: u8 = 1 << 1;

    #[allow(clippy::too_many_arguments)]
    pub fn encode(
        seq: u32,
        norm_x: f32,
        norm_y: f32,
        visible: bool,
        shape_hash: u64,
        width: u16,
        height: u16,
        hot_x: u16,
        hot_y: u16,
        uncompressed_len: u32,
        lz4_shape: Option<&[u8]>,
    ) -> Bytes {
        let mut flags = 0u8;
        if visible {
            flags |= Self::FLAG_VISIBLE;
        }
        if lz4_shape.is_some() {
            flags |= Self::FLAG_HAS_LZ4_SHAPE;
        }
        let hdr = Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: DatagramKind::CursorUpdate as u8,
            seq: U32::new(seq),
            shape_hash: U64::new(shape_hash),
            norm_x_bits: U32::new(norm_x.to_bits()),
            norm_y_bits: U32::new(norm_y.to_bits()),
            width: U16::new(width),
            height: U16::new(height),
            hot_x: U16::new(hot_x),
            hot_y: U16::new(hot_y),
            flags,
            reserved: [0; 3],
            uncompressed_len: U32::new(uncompressed_len),
        };
        let extra = lz4_shape.map_or(0, <[u8]>::len);
        let mut out = BytesMut::with_capacity(Self::SIZE + extra);
        out.put_slice(hdr.as_bytes());
        if let Some(shape) = lz4_shape {
            out.put_slice(shape);
        }
        out.freeze()
    }

    pub fn parse(buf: &[u8]) -> Result<(&Self, &[u8])> {
        let (hdr, rest) =
            Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
                expected: Self::SIZE,
                actual: buf.len(),
            })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::CursorUpdate as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        Ok((hdr, rest))
    }

    pub fn norm_x(&self) -> f32 {
        f32::from_bits(self.norm_x_bits.get())
    }

    pub fn norm_y(&self) -> f32 {
        f32::from_bits(self.norm_y_bits.get())
    }

    pub fn visible(&self) -> bool {
        (self.flags & Self::FLAG_VISIBLE) != 0
    }

    pub fn has_lz4_shape(&self) -> bool {
        (self.flags & Self::FLAG_HAS_LZ4_SHAPE) != 0
    }
}

/// 32-byte zero-copy high-frequency pointer/wheel datagram header.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct PointerDatagramHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub seq: U32,
    pub x_bits: U32,
    pub y_bits: U32,
    pub wheel_x_bits: U32,
    pub wheel_y_bits: U32,
    pub button_mask: U32,
    pub flags: u8,
    pub reserved: [u8; 3],
}

impl PointerDatagramHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();
    pub const FLAG_RELATIVE: u8 = 1 << 0;

    pub fn encode(
        seq: u32,
        x: f32,
        y: f32,
        button_mask: u32,
        wheel_x: f32,
        wheel_y: f32,
        is_relative: bool,
    ) -> Bytes {
        let hdr = Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: DatagramKind::PointerInput as u8,
            seq: U32::new(seq),
            x_bits: U32::new(x.to_bits()),
            y_bits: U32::new(y.to_bits()),
            wheel_x_bits: U32::new(wheel_x.to_bits()),
            wheel_y_bits: U32::new(wheel_y.to_bits()),
            button_mask: U32::new(button_mask),
            flags: if is_relative { Self::FLAG_RELATIVE } else { 0 },
            reserved: [0; 3],
        };
        Bytes::copy_from_slice(hdr.as_bytes())
    }

    pub fn parse(buf: &[u8]) -> Result<&Self> {
        let (hdr, _) = Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
            expected: Self::SIZE,
            actual: buf.len(),
        })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::PointerInput as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        Ok(hdr)
    }

    pub fn x(&self) -> f32 {
        f32::from_bits(self.x_bits.get())
    }

    pub fn y(&self) -> f32 {
        f32::from_bits(self.y_bits.get())
    }

    pub fn wheel_x(&self) -> f32 {
        f32::from_bits(self.wheel_x_bits.get())
    }

    pub fn wheel_y(&self) -> f32 {
        f32::from_bits(self.wheel_y_bits.get())
    }

    pub fn is_relative(&self) -> bool {
        (self.flags & Self::FLAG_RELATIVE) != 0
    }
}

/// 32-byte zero-copy Ping/Pong probe for sub-millisecond RTT and loss reporting.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct PingPongHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub seq: U32,
    pub client_sent_us: U64,
    pub server_recv_us: U64,
    pub rx_packets: U32,
    pub lost_packets: U32,
}

impl PingPongHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();

    pub fn encode(
        kind: DatagramKind,
        seq: u32,
        client_sent_us: u64,
        server_recv_us: u64,
        rx_packets: u32,
        lost_packets: u32,
    ) -> Bytes {
        let hdr = Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: kind as u8,
            seq: U32::new(seq),
            client_sent_us: U64::new(client_sent_us),
            server_recv_us: U64::new(server_recv_us),
            rx_packets: U32::new(rx_packets),
            lost_packets: U32::new(lost_packets),
        };
        Bytes::copy_from_slice(hdr.as_bytes())
    }

    pub fn parse(buf: &[u8]) -> Result<&Self> {
        let (hdr, _) = Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
            expected: Self::SIZE,
            actual: buf.len(),
        })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::Ping as u8 && hdr.kind != DatagramKind::Pong as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        Ok(hdr)
    }
}

/// 16-byte zero-copy relay forwarding envelope for symmetric-NAT fallback.
#[repr(C)]
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned,
)]
pub struct RelayDatagramHeader {
    pub magic: [u8; 2],
    pub version: u8,
    pub kind: u8,
    pub session_token: U64,
    pub flags: U32,
}

impl RelayDatagramHeader {
    pub const SIZE: usize = core::mem::size_of::<Self>();
    pub const FLAG_BIND: u32 = 1 << 0;
    pub const FLAG_DATA: u32 = 1 << 1;
    pub const FLAG_PUNCH: u32 = 1 << 2;

    pub fn encode(session_token: u64, flags: u32, payload: &[u8]) -> Bytes {
        let hdr = Self {
            magic: WIRE_MAGIC,
            version: PROTOCOL_VERSION,
            kind: DatagramKind::RelayEnvelope as u8,
            session_token: U64::new(session_token),
            flags: U32::new(flags),
        };
        let mut out = BytesMut::with_capacity(Self::SIZE + payload.len());
        out.put_slice(hdr.as_bytes());
        out.put_slice(payload);
        out.freeze()
    }

    pub fn parse(buf: &[u8]) -> Result<(&Self, &[u8])> {
        let (hdr, rest) =
            Self::ref_from_prefix(buf).map_err(|_| ProtocolError::PacketTooShort {
                expected: Self::SIZE,
                actual: buf.len(),
            })?;
        if hdr.magic != WIRE_MAGIC {
            return Err(ProtocolError::InvalidMagic);
        }
        if hdr.version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(hdr.version));
        }
        if hdr.kind != DatagramKind::RelayEnvelope as u8 {
            return Err(ProtocolError::UnknownDatagramKind(hdr.kind));
        }
        Ok((hdr, rest))
    }
}
