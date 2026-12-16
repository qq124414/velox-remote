use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::{BufMut, Bytes, BytesMut};
use reed_solomon_erasure::galois_8::ReedSolomon;
use zerocopy::IntoBytes;

use crate::wire::VideoShardHeader;
use crate::{ProtocolError, Result, DEFAULT_MAX_SHARD_PAYLOAD, MAX_DATAGRAM_MTU};

/// Configuration for MTU-bounded Reed-Solomon FEC video framing.
#[derive(Debug, Clone, Copy)]
pub struct FecConfig {
    /// Maximum payload bytes per shard (excluding 40-byte `VideoShardHeader`).
    pub max_shard_payload: usize,
    /// Parity shard ratio relative to data shards (e.g., 0.25 = 25% parity).
    pub parity_ratio: f32,
    /// Minimum parity shards per FEC block to guarantee recovery on small frames.
    pub min_parity_shards: usize,
    /// Maximum data shards per single GF(2^8) block (must leave room for parity <= 255).
    pub max_block_data_shards: usize,
}

impl Default for FecConfig {
    fn default() -> Self {
        Self {
            max_shard_payload: DEFAULT_MAX_SHARD_PAYLOAD,
            parity_ratio: 0.25,
            min_parity_shards: 2,
            max_block_data_shards: 64,
        }
    }
}

impl FecConfig {
    pub fn validated(self) -> Result<Self> {
        let max_payload = MAX_DATAGRAM_MTU.saturating_sub(VideoShardHeader::SIZE);
        if self.max_shard_payload == 0 || self.max_shard_payload > max_payload {
            return Err(ProtocolError::InvalidHeader(
                "max_shard_payload must fit within MAX_DATAGRAM_MTU",
            ));
        }
        if self.max_block_data_shards == 0 || self.max_block_data_shards > 200 {
            return Err(ProtocolError::InvalidHeader(
                "max_block_data_shards must be within 1..=200",
            ));
        }
        if !(0.0..=1.0).contains(&self.parity_ratio) {
            return Err(ProtocolError::InvalidHeader(
                "parity_ratio must be in 0.0..=1.0",
            ));
        }
        Ok(self)
    }

    pub fn parity_for(&self, data_shards: usize) -> usize {
        let computed = (data_shards as f32 * self.parity_ratio).ceil() as usize;
        let parity = computed.max(self.min_parity_shards);
        let max_parity = 255usize.saturating_sub(data_shards);
        parity.min(max_parity).max(1)
    }
}

#[derive(Default)]
struct RsCodecCache {
    codecs: HashMap<(usize, usize), Arc<ReedSolomon>>,
}

impl RsCodecCache {
    fn get_or_create(
        &mut self,
        data_shards: usize,
        parity_shards: usize,
    ) -> Result<Arc<ReedSolomon>> {
        if let Some(codec) = self.codecs.get(&(data_shards, parity_shards)) {
            return Ok(Arc::clone(codec));
        }
        let codec = ReedSolomon::new(data_shards, parity_shards)
            .map_err(|e| ProtocolError::Fec(e.to_string()))?;
        let arc = Arc::new(codec);
        self.codecs
            .insert((data_shards, parity_shards), Arc::clone(&arc));
        Ok(arc)
    }
}

/// Encodes encoded video frames (HEVC/AV1/H264 NAL units) into MTU-safe RS-FEC datagrams.
pub struct FecEncoder {
    config: FecConfig,
    cache: RsCodecCache,
    next_frame_id: u32,
}

impl FecEncoder {
    pub fn new(config: FecConfig) -> Result<Self> {
        Ok(Self {
            config: config.validated()?,
            cache: RsCodecCache::default(),
            next_frame_id: 1,
        })
    }

    pub fn config(&self) -> FecConfig {
        self.config
    }

    pub fn set_parity_ratio(&mut self, ratio: f32) {
        self.config.parity_ratio = ratio.clamp(0.05, 0.80);
    }

    pub fn set_max_shard_payload(&mut self, max_payload: usize) {
        let ceiling = MAX_DATAGRAM_MTU.saturating_sub(VideoShardHeader::SIZE);
        self.config.max_shard_payload = max_payload.clamp(256, ceiling);
    }

    pub fn encode_frame(
        &mut self,
        nal: &[u8],
        width: u16,
        height: u16,
        pts_us: u64,
        flags: u32,
    ) -> Result<(u32, Vec<Bytes>)> {
        let frame_id = self.next_frame_id;
        self.next_frame_id = self.next_frame_id.wrapping_add(1).max(1);
        let shards = self.encode_frame_with_id(frame_id, nal, width, height, pts_us, flags)?;
        Ok((frame_id, shards))
    }

    pub fn encode_frame_with_id(
        &mut self,
        frame_id: u32,
        nal: &[u8],
        width: u16,
        height: u16,
        pts_us: u64,
        flags: u32,
    ) -> Result<Vec<Bytes>> {
        if nal.is_empty() {
            return Err(ProtocolError::InvalidHeader("empty video frame"));
        }
        if nal.len() > u32::MAX as usize {
            return Err(ProtocolError::PayloadTooLarge {
                actual: nal.len(),
                limit: u32::MAX as usize,
            });
        }

        let max_block_bytes = self.config.max_shard_payload * self.config.max_block_data_shards;
        let block_count = nal.len().div_ceil(max_block_bytes);
        if block_count > u8::MAX as usize {
            return Err(ProtocolError::PayloadTooLarge {
                actual: nal.len(),
                limit: max_block_bytes * (u8::MAX as usize),
            });
        }

        let mut packets = Vec::new();
        for (block_idx, block_slice) in nal.chunks(max_block_bytes).enumerate() {
            let data_shards = block_slice
                .len()
                .div_ceil(self.config.max_shard_payload)
                .max(1);
            let parity_shards = self.config.parity_for(data_shards);
            let shard_len = block_slice.len().div_ceil(data_shards).max(1);

            let mut shards: Vec<Vec<u8>> = Vec::with_capacity(data_shards + parity_shards);
            for i in 0..data_shards {
                let start = i * shard_len;
                let mut buf = vec![0u8; shard_len];
                if start < block_slice.len() {
                    let end = (start + shard_len).min(block_slice.len());
                    let copy_len = end - start;
                    buf[..copy_len].copy_from_slice(&block_slice[start..end]);
                }
                shards.push(buf);
            }
            for _ in 0..parity_shards {
                shards.push(vec![0u8; shard_len]);
            }

            let codec = self.cache.get_or_create(data_shards, parity_shards)?;
            codec
                .encode(&mut shards)
                .map_err(|e| ProtocolError::Fec(e.to_string()))?;

            for (shard_idx, shard) in shards.into_iter().enumerate() {
                let hdr = VideoShardHeader::new(
                    frame_id,
                    pts_us,
                    width,
                    height,
                    flags,
                    nal.len() as u32,
                    block_slice.len() as u32,
                    block_idx as u8,
                    block_count as u8,
                    data_shards as u8,
                    parity_shards as u8,
                    shard_idx as u8,
                );
                let mut pkt = BytesMut::with_capacity(VideoShardHeader::SIZE + shard.len());
                pkt.put_slice(hdr.as_bytes());
                pkt.put_slice(&shard);
                debug_assert!(pkt.len() <= MAX_DATAGRAM_MTU);
                packets.push(pkt.freeze());
            }
        }

        Ok(packets)
    }
}

/// Completed video frame reassembled from RS-FEC datagrams.
#[derive(Debug, Clone)]
pub struct ReassembledFrame {
    pub frame_id: u32,
    pub pts_us: u64,
    pub width: u16,
    pub height: u16,
    pub flags: u32,
    pub payload: Bytes,
    pub recovered_by_fec: bool,
}

#[derive(Debug, Clone)]
pub enum FecOutput {
    Frame(ReassembledFrame),
    UnrecoverableLoss {
        frame_id: u32,
        missing_shards: usize,
    },
}

struct BlockAssembly {
    data_shards: usize,
    parity_shards: usize,
    block_payload_len: usize,
    shard_len: usize,
    shards: Vec<Option<Vec<u8>>>,
    received_total: usize,
    received_data: usize,
    completed: Option<(Vec<u8>, bool)>,
}

impl BlockAssembly {
    fn new(
        data_shards: usize,
        parity_shards: usize,
        block_payload_len: usize,
        shard_len: usize,
    ) -> Self {
        Self {
            data_shards,
            parity_shards,
            block_payload_len,
            shard_len,
            shards: vec![None; data_shards + parity_shards],
            received_total: 0,
            received_data: 0,
            completed: None,
        }
    }

    fn insert(
        &mut self,
        shard_index: usize,
        payload: &[u8],
        cache: &mut RsCodecCache,
    ) -> Result<bool> {
        if self.completed.is_some() {
            return Ok(true);
        }
        if shard_index >= self.shards.len() || payload.len() != self.shard_len {
            return Err(ProtocolError::InvalidHeader(
                "shard length or index mismatch",
            ));
        }
        if self.shards[shard_index].is_some() {
            return Ok(false);
        }
        self.shards[shard_index] = Some(payload.to_vec());
        self.received_total += 1;
        if shard_index < self.data_shards {
            self.received_data += 1;
        }

        if self.received_data == self.data_shards {
            let mut assembled = Vec::with_capacity(self.block_payload_len);
            for slot in self.shards.iter().take(self.data_shards) {
                if let Some(s) = slot {
                    assembled.extend_from_slice(s);
                }
            }
            assembled.truncate(self.block_payload_len);
            self.completed = Some((assembled, false));
            return Ok(true);
        }

        if self.received_total >= self.data_shards {
            let codec = cache.get_or_create(self.data_shards, self.parity_shards)?;
            codec
                .reconstruct_data(&mut self.shards)
                .map_err(|e| ProtocolError::Fec(e.to_string()))?;
            let mut assembled = Vec::with_capacity(self.block_payload_len);
            for slot in self.shards.iter().take(self.data_shards) {
                if let Some(s) = slot {
                    assembled.extend_from_slice(s);
                }
            }
            assembled.truncate(self.block_payload_len);
            self.completed = Some((assembled, true));
            return Ok(true);
        }

        Ok(false)
    }

    fn missing_for_decode(&self) -> usize {
        if self.completed.is_some() {
            0
        } else {
            self.data_shards.saturating_sub(self.received_total)
        }
    }

    fn expected_total_shards(&self) -> usize {
        self.data_shards + self.parity_shards
    }
}

struct FrameAssembly {
    pts_us: u64,
    width: u16,
    height: u16,
    flags: u32,
    total_frame_len: usize,
    block_count: usize,
    blocks: Vec<Option<BlockAssembly>>,
    first_seen: Instant,
}

impl FrameAssembly {
    fn is_complete(&self) -> bool {
        self.blocks.len() == self.block_count
            && self
                .blocks
                .iter()
                .all(|b| b.as_ref().is_some_and(|blk| blk.completed.is_some()))
    }

    fn take_reassembled(self, frame_id: u32) -> ReassembledFrame {
        let mut out = BytesMut::with_capacity(self.total_frame_len);
        let mut recovered_by_fec = false;
        for blk_opt in self.blocks {
            if let Some(blk) = blk_opt {
                if let Some((data, fec_used)) = blk.completed {
                    recovered_by_fec |= fec_used;
                    out.put_slice(&data);
                }
            }
        }
        out.truncate(self.total_frame_len);
        ReassembledFrame {
            frame_id,
            pts_us: self.pts_us,
            width: self.width,
            height: self.height,
            flags: self.flags,
            payload: out.freeze(),
            recovered_by_fec,
        }
    }

    fn missing_shards(&self) -> usize {
        self.blocks
            .iter()
            .map(|b| match b {
                Some(blk) => blk.missing_for_decode(),
                None => 1,
            })
            .sum::<usize>()
            .max(1)
    }

    fn lost_shards_vs_expected(&self) -> usize {
        self.blocks
            .iter()
            .map(|b| match b {
                Some(blk) => blk
                    .expected_total_shards()
                    .saturating_sub(blk.received_total),
                None => 1,
            })
            .sum()
    }
}

/// Out-of-order resilient RS-FEC video frame reassembler with PLI loss detection.
pub struct FecReassembler {
    cache: RsCodecCache,
    in_flight: BTreeMap<u32, FrameAssembly>,
    max_in_flight: usize,
    max_frame_age: Duration,
    last_emitted_frame_id: Option<u32>,
    pub rx_shards: u64,
    pub est_lost_shards: u64,
    pub fec_recovered_frames: u32,
}

impl Default for FecReassembler {
    fn default() -> Self {
        Self::new(8, Duration::from_millis(120))
    }
}

impl FecReassembler {
    pub fn new(max_in_flight: usize, max_frame_age: Duration) -> Self {
        Self {
            cache: RsCodecCache::default(),
            in_flight: BTreeMap::new(),
            max_in_flight: max_in_flight.max(2),
            max_frame_age,
            last_emitted_frame_id: None,
            rx_shards: 0,
            est_lost_shards: 0,
            fec_recovered_frames: 0,
        }
    }

    /// Push a raw `VideoShardHeader` datagram and collect any completed frames or unrecoverable losses.
    pub fn push_shard(&mut self, datagram: &[u8]) -> Result<Vec<FecOutput>> {
        self.push_shard_at(datagram, Instant::now())
    }

    pub fn push_shard_at(&mut self, datagram: &[u8], now: Instant) -> Result<Vec<FecOutput>> {
        let (hdr, payload) = VideoShardHeader::parse(datagram)?;
        if payload.is_empty() {
            return Err(ProtocolError::InvalidHeader("empty shard payload"));
        }
        self.rx_shards += 1;

        let frame_id = hdr.frame_id.get();
        // Ignore stale shards for frames already emitted or evicted.
        if let Some(last) = self.last_emitted_frame_id {
            if frame_id <= last {
                return Ok(Vec::new());
            }
        }

        let block_count = hdr.block_count as usize;
        let block_index = hdr.block_index as usize;
        let data_shards = hdr.data_shards as usize;
        let parity_shards = hdr.parity_shards as usize;
        let shard_index = hdr.shard_index as usize;
        let block_payload_len = hdr.block_payload_len.get() as usize;
        let total_frame_len = hdr.total_frame_len.get() as usize;

        let entry = self
            .in_flight
            .entry(frame_id)
            .or_insert_with(|| FrameAssembly {
                pts_us: hdr.pts_us.get(),
                width: hdr.width.get(),
                height: hdr.height.get(),
                flags: hdr.flags.get(),
                total_frame_len,
                block_count,
                blocks: (0..block_count).map(|_| None).collect(),
                first_seen: now,
            });

        if entry.block_count != block_count || entry.total_frame_len != total_frame_len {
            return Err(ProtocolError::InvalidHeader(
                "inconsistent frame geometry across shards",
            ));
        }

        let block_slot = &mut entry.blocks[block_index];
        let block = block_slot.get_or_insert_with(|| {
            BlockAssembly::new(data_shards, parity_shards, block_payload_len, payload.len())
        });
        block.insert(shard_index, payload, &mut self.cache)?;

        let mut outputs = Vec::new();
        if entry.is_complete() {
            let completed_assembly = self.in_flight.remove(&frame_id).unwrap();
            let frame = completed_assembly.take_reassembled(frame_id);
            if frame.recovered_by_fec {
                self.fec_recovered_frames = self.fec_recovered_frames.saturating_add(1);
            }
            // Any older incomplete frames strictly before `frame_id` are now skipped/lost.
            let stale_ids: Vec<u32> = self
                .in_flight
                .keys()
                .copied()
                .filter(|&id| id < frame_id)
                .collect();
            for stale_id in stale_ids {
                if let Some(stale) = self.in_flight.remove(&stale_id) {
                    let missing = stale.missing_shards();
                    self.est_lost_shards += stale.lost_shards_vs_expected() as u64;
                    outputs.push(FecOutput::UnrecoverableLoss {
                        frame_id: stale_id,
                        missing_shards: missing,
                    });
                }
            }
            self.last_emitted_frame_id = Some(frame_id);
            outputs.push(FecOutput::Frame(frame));
        }

        // Enforce sliding window capacity to prevent unbounded memory on heavy burst loss.
        while self.in_flight.len() > self.max_in_flight {
            if let Some((&oldest_id, _)) = self.in_flight.iter().next() {
                if let Some(evicted) = self.in_flight.remove(&oldest_id) {
                    let missing = evicted.missing_shards();
                    self.est_lost_shards += evicted.lost_shards_vs_expected() as u64;
                    self.last_emitted_frame_id = Some(
                        self.last_emitted_frame_id
                            .map_or(oldest_id, |l| l.max(oldest_id)),
                    );
                    outputs.push(FecOutput::UnrecoverableLoss {
                        frame_id: oldest_id,
                        missing_shards: missing,
                    });
                }
            }
        }

        outputs.extend(self.flush_expired(now));
        Ok(outputs)
    }

    /// Evict incomplete frames older than `max_frame_age` and emit `UnrecoverableLoss` for PLI.
    pub fn flush_expired(&mut self, now: Instant) -> Vec<FecOutput> {
        let expired_ids: Vec<u32> = self
            .in_flight
            .iter()
            .filter_map(|(&id, assembly)| {
                if now.saturating_duration_since(assembly.first_seen) >= self.max_frame_age {
                    Some(id)
                } else {
                    None
                }
            })
            .collect();

        let mut outputs = Vec::new();
        for id in expired_ids {
            if let Some(evicted) = self.in_flight.remove(&id) {
                let missing = evicted.missing_shards();
                self.est_lost_shards += evicted.lost_shards_vs_expected() as u64;
                self.last_emitted_frame_id =
                    Some(self.last_emitted_frame_id.map_or(id, |l| l.max(id)));
                outputs.push(FecOutput::UnrecoverableLoss {
                    frame_id: id,
                    missing_shards: missing,
                });
            }
        }
        outputs
    }

    pub fn last_emitted_frame_id(&self) -> u32 {
        self.last_emitted_frame_id.unwrap_or(0)
    }
}
