use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Instant;

use parking_lot::RwLock;
use serde::{Deserialize, Serialize};
use tokio::fs::{self, File};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::Notify;
use vx_protocol::{blake3_verify, compress_lz4, decompress_lz4};

use crate::{Result, SyncError};

/// 256 KiB chunks provide optimal QUIC throughput + low memory footprint + fine-grained pause/cancel.
pub const DEFAULT_CHUNK_SIZE: usize = 256 * 1024;
const MAX_FRAME_META_BYTES: usize = 64 * 1024;
const MAX_CHUNK_BYTES: usize = 4 * 1024 * 1024;
const BATCH_MAGIC: u32 = 0x5658_4232; // "VXB2"

pub const TRANSFER_ACTION_PAUSE: u32 = 1;
pub const TRANSFER_ACTION_RESUME: u32 = 2;
pub const TRANSFER_ACTION_CANCEL: u32 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferDirection {
    Push,
    Pull,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferState {
    Queued,
    Running,
    Paused,
    Completed,
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferRecord {
    pub transfer_id: u64,
    pub direction: TransferDirection,
    pub name: String,
    pub local_path: String,
    pub remote_path: String,
    pub is_dir: bool,
    pub bytes_done: u64,
    pub total_bytes: u64,
    pub files_done: u64,
    pub total_files: u64,
    pub progress: f32,
    pub mbps: f32,
    pub state: TransferState,
    pub blake3_hex: Option<String>,
    pub error: Option<String>,
}

/// Pause / resume / cancel controller checked between every 256 KiB chunk.
#[derive(Default)]
pub struct TransferControlHandle {
    paused: AtomicBool,
    cancelled: AtomicBool,
    notify: Notify,
}

impl TransferControlHandle {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    pub fn pause(&self) {
        self.paused.store(true, Ordering::SeqCst);
    }

    pub fn resume(&self) {
        self.paused.store(false, Ordering::SeqCst);
        self.notify.notify_waiters();
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        self.paused.store(false, Ordering::SeqCst);
        self.notify.notify_waiters();
    }

    pub fn is_paused(&self) -> bool {
        self.paused.load(Ordering::SeqCst)
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    pub async fn wait_if_paused(&self) -> Result<()> {
        loop {
            if self.is_cancelled() {
                return Err(SyncError::Cancelled);
            }
            if !self.is_paused() {
                return Ok(());
            }
            self.notify.notified().await;
        }
    }
}

/// Thread-safe registry tracking active & recent async file/folder transfers with pause/resume/cancel.
pub struct TransferRegistry {
    next_id: AtomicU64,
    entries: RwLock<BTreeMap<u64, (TransferRecord, Arc<TransferControlHandle>)>>,
}

impl Default for TransferRegistry {
    fn default() -> Self {
        Self {
            next_id: AtomicU64::new(1),
            entries: RwLock::new(BTreeMap::new()),
        }
    }
}

impl TransferRegistry {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    pub fn create_transfer(
        &self,
        direction: TransferDirection,
        name: String,
        local_path: String,
        remote_path: String,
        is_dir: bool,
    ) -> (u64, Arc<TransferControlHandle>) {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let ctrl = TransferControlHandle::new();
        let rec = TransferRecord {
            transfer_id: id,
            direction,
            name,
            local_path,
            remote_path,
            is_dir,
            bytes_done: 0,
            total_bytes: 0,
            files_done: 0,
            total_files: 0,
            progress: 0.0,
            mbps: 0.0,
            state: TransferState::Queued,
            blake3_hex: None,
            error: None,
        };
        let mut map = self.entries.write();
        if map.len() >= 128 {
            // Prune oldest completed entry if registry grows large.
            if let Some(old_id) = map
                .iter()
                .find(|(_, (r, _))| {
                    matches!(
                        r.state,
                        TransferState::Completed | TransferState::Cancelled | TransferState::Failed
                    )
                })
                .map(|(&k, _)| k)
            {
                map.remove(&old_id);
            }
        }
        map.insert(id, (rec, Arc::clone(&ctrl)));
        (id, ctrl)
    }

    pub fn register_remote_transfer(
        &self,
        transfer_id: u64,
        direction: TransferDirection,
        name: String,
        local_path: String,
        remote_path: String,
        is_dir: bool,
    ) -> Arc<TransferControlHandle> {
        let ctrl = TransferControlHandle::new();
        let rec = TransferRecord {
            transfer_id,
            direction,
            name,
            local_path,
            remote_path,
            is_dir,
            bytes_done: 0,
            total_bytes: 0,
            files_done: 0,
            total_files: 0,
            progress: 0.0,
            mbps: 0.0,
            state: TransferState::Running,
            blake3_hex: None,
            error: None,
        };
        self.entries
            .write()
            .insert(transfer_id, (rec, Arc::clone(&ctrl)));
        ctrl
    }

    pub fn update_progress(
        &self,
        transfer_id: u64,
        bytes_done: u64,
        total_bytes: u64,
        files_done: u64,
        total_files: u64,
        mbps: f32,
    ) {
        if let Some((rec, ctrl)) = self.entries.write().get_mut(&transfer_id) {
            rec.bytes_done = bytes_done;
            rec.total_bytes = total_bytes;
            rec.files_done = files_done;
            rec.total_files = total_files;
            rec.progress = if total_bytes == 0 {
                if total_files == 0 || files_done >= total_files {
                    1.0
                } else {
                    (files_done as f32 / total_files as f32).clamp(0.0, 1.0)
                }
            } else {
                (bytes_done as f32 / total_bytes as f32).clamp(0.0, 1.0)
            };
            rec.mbps = if mbps.is_finite() && mbps >= 0.0 {
                mbps
            } else {
                0.0
            };
            if !ctrl.is_paused() && !ctrl.is_cancelled() {
                rec.state = TransferState::Running;
            }
        }
    }

    pub fn mark_completed(
        &self,
        transfer_id: u64,
        saved_path: Option<&Path>,
        res: &TransferResult,
    ) {
        if let Some((rec, _)) = self.entries.write().get_mut(&transfer_id) {
            rec.bytes_done = res.total_bytes;
            rec.total_bytes = res.total_bytes;
            rec.files_done = rec.total_files.max(1);
            rec.progress = 1.0;
            rec.mbps = res.mbps;
            rec.state = TransferState::Completed;
            rec.blake3_hex = Some(res.blake3_hex.clone());
            if let Some(p) = saved_path {
                rec.local_path = p.to_string_lossy().into_owned();
            }
        }
    }

    pub fn mark_failed(&self, transfer_id: u64, err: &SyncError) {
        if let Some((rec, _)) = self.entries.write().get_mut(&transfer_id) {
            rec.state = if matches!(err, SyncError::Cancelled) {
                TransferState::Cancelled
            } else {
                TransferState::Failed
            };
            rec.error = Some(err.to_string());
        }
    }

    pub fn control(&self, transfer_id: u64, action: u32) -> bool {
        let mut map = self.entries.write();
        let Some((rec, ctrl)) = map.get_mut(&transfer_id) else {
            return false;
        };
        match action {
            TRANSFER_ACTION_PAUSE => {
                ctrl.pause();
                if matches!(rec.state, TransferState::Running | TransferState::Queued) {
                    rec.state = TransferState::Paused;
                }
                true
            }
            TRANSFER_ACTION_RESUME => {
                ctrl.resume();
                if rec.state == TransferState::Paused {
                    rec.state = TransferState::Running;
                }
                true
            }
            TRANSFER_ACTION_CANCEL => {
                ctrl.cancel();
                rec.state = TransferState::Cancelled;
                true
            }
            _ => false,
        }
    }

    pub fn snapshot(&self) -> Vec<TransferRecord> {
        self.entries
            .read()
            .values()
            .map(|(r, _)| r.clone())
            .collect()
    }

    pub fn to_json_string(&self) -> String {
        serde_json::to_string(&self.snapshot()).unwrap_or_else(|_| "[]".to_string())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilePullRequest {
    pub transfer_id: u64,
    pub remote_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BatchTransferOffer {
    magic: u32,
    transfer_id: u64,
    root_name: String,
    is_dir: bool,
    save_dir_hint: Option<String>,
    total_files: u64,
    total_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileTransferOffer {
    file_name: String,
    save_dir_hint: Option<String>,
    total_bytes: u64,
    chunk_size: u32,
    total_chunks: u64,
    full_file_blake3: [u8; 32],
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileChunkMeta {
    chunk_index: u64,
    raw_len: u32,
    compressed: bool,
    chunk_blake3: [u8; 32],
    wire_len: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileTransferAck {
    ok: bool,
    error: Option<String>,
    bytes_received: u64,
    verified_blake3: [u8; 32],
}

#[derive(Debug, Clone)]
pub struct TransferProgress {
    pub file_name: String,
    pub bytes_done: u64,
    pub total_bytes: u64,
    pub files_done: u64,
    pub total_files: u64,
    pub progress: f32,
    pub mbps: f32,
}

#[derive(Debug, Clone)]
pub struct TransferResult {
    pub file_name: String,
    pub saved_path: PathBuf,
    pub total_bytes: u64,
    pub total_files: u64,
    pub blake3_hex: String,
    pub mbps: f32,
}

async fn write_meta<W: AsyncWrite + Unpin, T: Serialize>(w: &mut W, msg: &T) -> Result<()> {
    let bytes = postcard::to_stdvec(msg)?;
    w.write_u32(bytes.len() as u32).await?;
    w.write_all(&bytes).await?;
    Ok(())
}

async fn read_meta<R: AsyncRead + Unpin, T: for<'de> Deserialize<'de>>(r: &mut R) -> Result<T> {
    let len = r.read_u32().await? as usize;
    if len > MAX_FRAME_META_BYTES {
        return Err(SyncError::InvalidPath(format!(
            "metadata frame too large ({len} bytes)"
        )));
    }
    let mut buf = vec![0u8; len];
    r.read_exact(&mut buf).await?;
    Ok(postcard::from_bytes(&buf)?)
}

pub async fn write_pull_request<W: AsyncWrite + Unpin>(
    w: &mut W,
    req: &FilePullRequest,
) -> Result<()> {
    write_meta(w, req).await?;
    w.flush().await?;
    Ok(())
}

pub async fn read_pull_request<R: AsyncRead + Unpin>(r: &mut R) -> Result<FilePullRequest> {
    read_meta(r).await
}

fn sanitize_file_name(path: &Path) -> Result<String> {
    let raw = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| SyncError::InvalidPath(path.display().to_string()))?;
    let clean: String = raw
        .chars()
        .filter(|&c| c != '/' && c != '\\' && c != '\0')
        .collect();
    if clean.is_empty() || clean == "." || clean == ".." {
        return Err(SyncError::InvalidPath(raw.to_string()));
    }
    Ok(clean)
}

fn sanitize_relative_path(raw: &str) -> Result<PathBuf> {
    let mut out = PathBuf::new();
    for comp in Path::new(raw).components() {
        match comp {
            Component::Normal(seg) => {
                let s = seg.to_string_lossy();
                if s.contains('\0') || s.is_empty() || s == "." || s == ".." {
                    return Err(SyncError::InvalidPath(raw.to_string()));
                }
                out.push(seg);
            }
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(SyncError::InvalidPath(raw.to_string()));
            }
        }
    }
    if out.as_os_str().is_empty() {
        return Err(SyncError::InvalidPath(raw.to_string()));
    }
    Ok(out)
}

async fn compute_file_blake3(path: &Path) -> Result<(u64, [u8; 32])> {
    let mut file = File::open(path).await?;
    let mut hasher = blake3::Hasher::new();
    let mut buf = vec![0u8; DEFAULT_CHUNK_SIZE];
    let mut total = 0u64;
    loop {
        let n = file.read(&mut buf).await?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok((total, *hasher.finalize().as_bytes()))
}

fn collect_files_recursive(root: &Path) -> Result<(String, bool, Vec<(PathBuf, String)>)> {
    let root_name = sanitize_file_name(root)?;
    if root.is_file() {
        return Ok((
            root_name.clone(),
            false,
            vec![(root.to_path_buf(), root_name)],
        ));
    }
    if !root.is_dir() {
        return Err(SyncError::InvalidPath(root.display().to_string()));
    }

    let mut files = Vec::new();
    let mut stack = vec![(root.to_path_buf(), PathBuf::from(&root_name))];
    while let Some((dir, rel_prefix)) = stack.pop() {
        let mut entries: Vec<_> = std::fs::read_dir(&dir)?.filter_map(|e| e.ok()).collect();
        entries.sort_by_key(|e| e.file_name());
        for entry in entries {
            let p = entry.path();
            let fname = entry.file_name();
            let rel = rel_prefix.join(&fname);
            if p.is_dir() {
                stack.push((p, rel));
            } else if p.is_file() {
                let rel_str = rel
                    .components()
                    .filter_map(|c| match c {
                        Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
                        _ => None,
                    })
                    .collect::<Vec<_>>()
                    .join("/");
                files.push((p, rel_str));
            }
        }
    }
    Ok((root_name, true, files))
}

/// Stream a single file OR recursive directory over any bidirectional async stream with
/// per-chunk + full-file BLAKE3 verification, adaptive LZ4, and pause/resume/cancel support.
#[allow(clippy::too_many_arguments)]
pub async fn send_path_stream<W, R, F>(
    transfer_id: u64,
    local_path: &Path,
    save_dir_hint: Option<&str>,
    ctrl: Arc<TransferControlHandle>,
    send: &mut W,
    recv: &mut R,
    mut on_progress: F,
) -> Result<TransferResult>
where
    W: AsyncWrite + Unpin,
    R: AsyncRead + Unpin,
    F: FnMut(TransferProgress),
{
    let (root_name, is_dir, items) = collect_files_recursive(local_path)?;
    let mut file_plans = Vec::with_capacity(items.len());
    let mut total_bytes = 0u64;
    let mut batch_hasher = blake3::Hasher::new();

    for (abs_path, rel_str) in items {
        ctrl.wait_if_paused().await?;
        let (size, digest) = compute_file_blake3(&abs_path).await?;
        total_bytes += size;
        batch_hasher.update(rel_str.as_bytes());
        batch_hasher.update(&digest);
        file_plans.push((abs_path, rel_str, size, digest));
    }

    let total_files = file_plans.len() as u64;
    let batch_offer = BatchTransferOffer {
        magic: BATCH_MAGIC,
        transfer_id,
        root_name: root_name.clone(),
        is_dir,
        save_dir_hint: save_dir_hint
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string),
        total_files,
        total_bytes,
    };
    write_meta(send, &batch_offer).await?;

    let started = Instant::now();
    let mut total_sent = 0u64;
    let mut files_done = 0u64;
    let mut buf = vec![0u8; DEFAULT_CHUNK_SIZE];

    for (abs_path, rel_str, file_bytes, file_blake3) in file_plans {
        ctrl.wait_if_paused().await?;
        let total_chunks = if file_bytes == 0 {
            0
        } else {
            file_bytes.div_ceil(DEFAULT_CHUNK_SIZE as u64)
        };
        let offer = FileTransferOffer {
            file_name: rel_str.clone(),
            save_dir_hint: None,
            total_bytes: file_bytes,
            chunk_size: DEFAULT_CHUNK_SIZE as u32,
            total_chunks,
            full_file_blake3: file_blake3,
        };
        write_meta(send, &offer).await?;

        let mut file = File::open(&abs_path).await?;
        let mut sent_in_file = 0u64;

        for chunk_index in 0..total_chunks {
            ctrl.wait_if_paused().await?;
            let target = ((file_bytes - sent_in_file) as usize).min(DEFAULT_CHUNK_SIZE);
            file.read_exact(&mut buf[..target]).await?;
            let raw = &buf[..target];
            let chunk_blake3 = *blake3::hash(raw).as_bytes();

            let lz4 = compress_lz4(raw);
            let (compressed, wire_slice): (bool, &[u8]) = if lz4.len() * 10 < raw.len() * 9 {
                (true, &lz4)
            } else {
                (false, raw)
            };

            let meta = FileChunkMeta {
                chunk_index,
                raw_len: raw.len() as u32,
                compressed,
                chunk_blake3,
                wire_len: wire_slice.len() as u32,
            };
            write_meta(send, &meta).await?;
            send.write_all(wire_slice).await?;

            sent_in_file += raw.len() as u64;
            total_sent += raw.len() as u64;

            let elapsed = started.elapsed().as_secs_f32().max(0.0001);
            let mbps = (total_sent as f32 * 8.0) / (elapsed * 1_000_000.0);
            let progress = if total_bytes == 0 {
                1.0
            } else {
                (total_sent as f32 / total_bytes as f32).clamp(0.0, 1.0)
            };
            on_progress(TransferProgress {
                file_name: root_name.clone(),
                bytes_done: total_sent,
                total_bytes,
                files_done,
                total_files,
                progress,
                mbps,
            });
        }
        files_done += 1;
    }

    send.flush().await?;
    let ack: FileTransferAck = read_meta(recv).await?;
    if !ack.ok {
        return Err(SyncError::RemoteFailed(
            ack.error.unwrap_or_else(|| "unknown error".into()),
        ));
    }
    let expected_batch_digest = *batch_hasher.finalize().as_bytes();
    if ack.verified_blake3 != expected_batch_digest || ack.bytes_received != total_bytes {
        return Err(SyncError::FileIntegrityFailed);
    }

    let elapsed = started.elapsed().as_secs_f32().max(0.0001);
    let mbps = (total_bytes as f32 * 8.0) / (elapsed * 1_000_000.0);
    on_progress(TransferProgress {
        file_name: root_name.clone(),
        bytes_done: total_bytes,
        total_bytes,
        files_done: total_files,
        total_files,
        progress: 1.0,
        mbps,
    });

    Ok(TransferResult {
        file_name: root_name,
        saved_path: local_path.to_path_buf(),
        total_bytes,
        total_files,
        blake3_hex: blake3::Hash::from(expected_batch_digest)
            .to_hex()
            .to_string(),
        mbps,
    })
}

/// Receive a single file OR recursive directory batch stream with per-chunk and full-batch BLAKE3
/// verification, atomic `.vxpart` rename, and pause/resume/cancel support.
pub async fn receive_path_stream<R, W, F>(
    default_save_dir: &Path,
    ctrl: Arc<TransferControlHandle>,
    recv: &mut R,
    send: &mut W,
    mut on_progress: F,
) -> Result<TransferResult>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
    F: FnMut(TransferProgress),
{
    let batch: BatchTransferOffer = read_meta(recv).await?;
    if batch.magic != BATCH_MAGIC {
        return Err(SyncError::InvalidPath(
            "invalid batch transfer magic".into(),
        ));
    }
    let root_name = sanitize_file_name(Path::new(&batch.root_name))?;
    let target_dir = batch
        .save_dir_hint
        .as_deref()
        .map(PathBuf::from)
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| default_save_dir.to_path_buf());
    fs::create_dir_all(&target_dir).await?;

    let started = Instant::now();
    let mut batch_hasher = blake3::Hasher::new();
    let mut total_received = 0u64;
    let mut files_done = 0u64;

    let res: Result<TransferResult> = async {
        for _ in 0..batch.total_files {
            ctrl.wait_if_paused().await?;
            let offer: FileTransferOffer = read_meta(recv).await?;
            let rel_path = sanitize_relative_path(&offer.file_name)?;
            let final_path = target_dir.join(&rel_path);
            if let Some(parent) = final_path.parent() {
                fs::create_dir_all(parent).await?;
            }
            let nonce = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos());
            let file_base = final_path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "file".into());
            let temp_path = final_path
                .parent()
                .unwrap_or(&target_dir)
                .join(format!(".{file_base}.vxpart.{nonce}"));

            let file_res: Result<()> = async {
                let mut out_file = File::create(&temp_path).await?;
                let mut file_hasher = blake3::Hasher::new();
                let mut file_received = 0u64;

                for expected_idx in 0..offer.total_chunks {
                    ctrl.wait_if_paused().await?;
                    let meta: FileChunkMeta = read_meta(recv).await?;
                    if meta.chunk_index != expected_idx {
                        return Err(SyncError::ChunkIntegrityFailed(expected_idx));
                    }
                    let wire_len = meta.wire_len as usize;
                    let raw_len = meta.raw_len as usize;
                    if wire_len > MAX_CHUNK_BYTES || raw_len > MAX_CHUNK_BYTES {
                        return Err(SyncError::InvalidPath("chunk exceeds maximum size".into()));
                    }
                    let mut wire_buf = vec![0u8; wire_len];
                    recv.read_exact(&mut wire_buf).await?;

                    let raw_buf = if meta.compressed {
                        decompress_lz4(&wire_buf, raw_len, MAX_CHUNK_BYTES)?
                    } else {
                        if wire_buf.len() != raw_len {
                            return Err(SyncError::ChunkIntegrityFailed(expected_idx));
                        }
                        wire_buf
                    };

                    if !blake3_verify(&raw_buf, &meta.chunk_blake3) {
                        return Err(SyncError::ChunkIntegrityFailed(expected_idx));
                    }

                    out_file.write_all(&raw_buf).await?;
                    file_hasher.update(&raw_buf);
                    file_received += raw_buf.len() as u64;
                    total_received += raw_buf.len() as u64;

                    let elapsed = started.elapsed().as_secs_f32().max(0.0001);
                    let mbps = (total_received as f32 * 8.0) / (elapsed * 1_000_000.0);
                    let progress = if batch.total_bytes == 0 {
                        1.0
                    } else {
                        (total_received as f32 / batch.total_bytes as f32).clamp(0.0, 1.0)
                    };
                    on_progress(TransferProgress {
                        file_name: root_name.clone(),
                        bytes_done: total_received,
                        total_bytes: batch.total_bytes,
                        files_done,
                        total_files: batch.total_files,
                        progress,
                        mbps,
                    });
                }

                out_file.flush().await?;
                out_file.sync_all().await?;
                drop(out_file);

                let computed = *file_hasher.finalize().as_bytes();
                if file_received != offer.total_bytes || computed != offer.full_file_blake3 {
                    return Err(SyncError::FileIntegrityFailed);
                }
                fs::rename(&temp_path, &final_path).await?;
                batch_hasher.update(offer.file_name.as_bytes());
                batch_hasher.update(&computed);
                Ok(())
            }
            .await;

            if let Err(e) = file_res {
                let _ = fs::remove_file(&temp_path).await;
                return Err(e);
            }
            files_done += 1;
        }

        let batch_digest = *batch_hasher.finalize().as_bytes();
        let elapsed = started.elapsed().as_secs_f32().max(0.0001);
        let mbps = (total_received as f32 * 8.0) / (elapsed * 1_000_000.0);
        let saved_root = target_dir.join(&root_name);
        on_progress(TransferProgress {
            file_name: root_name.clone(),
            bytes_done: total_received,
            total_bytes: batch.total_bytes,
            files_done: batch.total_files,
            total_files: batch.total_files,
            progress: 1.0,
            mbps,
        });

        Ok(TransferResult {
            file_name: root_name.clone(),
            saved_path: saved_root,
            total_bytes: total_received,
            total_files: batch.total_files,
            blake3_hex: blake3::Hash::from(batch_digest).to_hex().to_string(),
            mbps,
        })
    }
    .await;

    match res {
        Ok(ok) => {
            let mut digest = [0u8; 32];
            if let Ok(h) = blake3::Hash::from_hex(&ok.blake3_hex) {
                digest = *h.as_bytes();
            }
            let ack = FileTransferAck {
                ok: true,
                error: None,
                bytes_received: ok.total_bytes,
                verified_blake3: digest,
            };
            let _ = write_meta(send, &ack).await;
            let _ = send.flush().await;
            Ok(ok)
        }
        Err(err) => {
            let ack = FileTransferAck {
                ok: false,
                error: Some(err.to_string()),
                bytes_received: 0,
                verified_blake3: [0u8; 32],
            };
            let _ = write_meta(send, &ack).await;
            let _ = send.flush().await;
            Err(err)
        }
    }
}

/// Backwards-compatible single-file stream sender.
pub async fn send_file_stream<W, R, F>(
    file_path: &Path,
    save_dir_hint: Option<&str>,
    send: &mut W,
    recv: &mut R,
    on_progress: F,
) -> Result<TransferResult>
where
    W: AsyncWrite + Unpin,
    R: AsyncRead + Unpin,
    F: FnMut(TransferProgress),
{
    send_path_stream(
        0,
        file_path,
        save_dir_hint,
        TransferControlHandle::new(),
        send,
        recv,
        on_progress,
    )
    .await
}

/// Backwards-compatible single-file stream receiver.
pub async fn receive_file_stream<R, W, F>(
    default_save_dir: &Path,
    recv: &mut R,
    send: &mut W,
    on_progress: F,
) -> Result<TransferResult>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
    F: FnMut(TransferProgress),
{
    receive_path_stream(
        default_save_dir,
        TransferControlHandle::new(),
        recv,
        send,
        on_progress,
    )
    .await
}
