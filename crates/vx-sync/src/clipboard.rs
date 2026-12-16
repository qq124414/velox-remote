use std::borrow::Cow;
use std::sync::atomic::{AtomicU64, Ordering};

use parking_lot::Mutex;
use vx_protocol::{
    blake3_hash, compress_lz4, decompress_lz4, ControlMessage, ProtocolError, MAX_CLIPBOARD_BYTES,
};

use crate::Result;

pub const IMAGE_FORMAT_RGBA8: u32 = 0;
pub const IMAGE_FORMAT_PNG: u32 = 1;
pub const MAX_CLIPBOARD_IMAGE_BYTES: usize = 32 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClipboardImageData {
    pub width: u32,
    pub height: u32,
    pub format: u32,
    pub bytes: Vec<u8>,
}

struct ClipboardState {
    last_text_hash: Option<[u8; 32]>,
    last_text: String,
    last_image_hash: Option<[u8; 32]>,
    last_files_hash: Option<[u8; 32]>,
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    os_clipboard: Option<arboard::Clipboard>,
}

/// Echo-safe rich clipboard synchronizer (UTF-8 text + RGBA8/PNG images + copied file paths)
/// with native `arboard` OS text & image integration on macOS/Windows and LZ4 wire compression.
pub struct ClipboardBridge {
    inner: Mutex<ClipboardState>,
    seq: AtomicU64,
}

impl ClipboardBridge {
    pub fn new(enable_os_clipboard: bool) -> Self {
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        let os_clipboard = if enable_os_clipboard {
            match arboard::Clipboard::new() {
                Ok(cb) => Some(cb),
                Err(e) => {
                    tracing::debug!("arboard OS clipboard unavailable (headless/sandbox): {e}");
                    None
                }
            }
        } else {
            None
        };
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        let _ = enable_os_clipboard;

        Self {
            inner: Mutex::new(ClipboardState {
                last_text_hash: None,
                last_text: String::new(),
                last_image_hash: None,
                last_files_hash: None,
                #[cfg(any(target_os = "macos", target_os = "windows"))]
                os_clipboard,
            }),
            seq: AtomicU64::new(1),
        }
    }

    /// Encode local text into an LZ4 `ControlMessage::ClipboardText` and suppress echo loops.
    pub fn encode_outgoing(&self, text: &str) -> Result<ControlMessage> {
        let bytes = text.as_bytes();
        if bytes.len() > MAX_CLIPBOARD_BYTES {
            return Err(ProtocolError::PayloadTooLarge {
                actual: bytes.len(),
                limit: MAX_CLIPBOARD_BYTES,
            }
            .into());
        }
        let hash = blake3_hash(bytes);
        {
            let mut state = self.inner.lock();
            state.last_text_hash = Some(hash);
            state.last_text.clear();
            state.last_text.push_str(text);
        }
        let lz4_utf8 = compress_lz4(bytes);
        let seq = self.seq.fetch_add(1, Ordering::Relaxed);
        Ok(ControlMessage::ClipboardText {
            seq,
            uncompressed_len: bytes.len() as u32,
            lz4_utf8,
        })
    }

    /// Encode a local clipboard image (RGBA8 or PNG) with adaptive LZ4 compression & hash dedup.
    pub fn encode_outgoing_image(
        &self,
        data: &[u8],
        width: u32,
        height: u32,
        format: u32,
    ) -> Result<ControlMessage> {
        if data.is_empty() || data.len() > MAX_CLIPBOARD_IMAGE_BYTES {
            return Err(ProtocolError::PayloadTooLarge {
                actual: data.len(),
                limit: MAX_CLIPBOARD_IMAGE_BYTES,
            }
            .into());
        }
        let hash = blake3_hash(data);
        self.inner.lock().last_image_hash = Some(hash);

        let (lz4_compressed, wire_data) = if format == IMAGE_FORMAT_RGBA8 {
            let c = compress_lz4(data);
            if c.len() < data.len() {
                (true, c)
            } else {
                (false, data.to_vec())
            }
        } else {
            // PNG is already compressed.
            (false, data.to_vec())
        };

        let seq = self.seq.fetch_add(1, Ordering::Relaxed);
        Ok(ControlMessage::ClipboardImage {
            seq,
            width,
            height,
            format,
            uncompressed_len: data.len() as u32,
            lz4_compressed,
            data: wire_data,
        })
    }

    /// Encode copied file paths for cross-host Ctrl+C / Ctrl+V file-pull workflows.
    pub fn encode_outgoing_files(&self, paths: Vec<String>) -> ControlMessage {
        let joined = paths.join("\n");
        self.inner.lock().last_files_hash = Some(blake3_hash(joined.as_bytes()));
        let seq = self.seq.fetch_add(1, Ordering::Relaxed);
        ControlMessage::ClipboardFiles { seq, paths }
    }

    /// Decode an incoming LZ4 clipboard text payload and apply it to local OS clipboard if changed.
    pub fn apply_remote_payload(
        &self,
        uncompressed_len: u32,
        lz4_utf8: &[u8],
    ) -> Result<Option<String>> {
        let raw = decompress_lz4(lz4_utf8, uncompressed_len as usize, MAX_CLIPBOARD_BYTES)?;
        let text = String::from_utf8(raw)?;
        let changed = self.apply_remote_text(&text);
        Ok(changed.then_some(text))
    }

    /// Decode an incoming image clipboard payload, deduplicate via BLAKE3, and apply to OS clipboard.
    pub fn apply_remote_image(
        &self,
        width: u32,
        height: u32,
        format: u32,
        uncompressed_len: u32,
        lz4_compressed: bool,
        wire_data: &[u8],
    ) -> Result<Option<ClipboardImageData>> {
        let raw = if lz4_compressed {
            decompress_lz4(
                wire_data,
                uncompressed_len as usize,
                MAX_CLIPBOARD_IMAGE_BYTES,
            )?
        } else {
            if wire_data.len() > MAX_CLIPBOARD_IMAGE_BYTES {
                return Err(ProtocolError::PayloadTooLarge {
                    actual: wire_data.len(),
                    limit: MAX_CLIPBOARD_IMAGE_BYTES,
                }
                .into());
            }
            wire_data.to_vec()
        };

        let hash = blake3_hash(&raw);
        let mut state = self.inner.lock();
        if state.last_image_hash == Some(hash) {
            return Ok(None);
        }
        state.last_image_hash = Some(hash);

        #[cfg(any(target_os = "macos", target_os = "windows"))]
        if format == IMAGE_FORMAT_RGBA8
            && width > 0
            && height > 0
            && raw.len() == (width as usize) * (height as usize) * 4
        {
            if let Some(ref mut cb) = state.os_clipboard {
                let img = arboard::ImageData {
                    width: width as usize,
                    height: height as usize,
                    bytes: Cow::Borrowed(&raw),
                };
                if let Err(e) = cb.set_image(img) {
                    tracing::debug!("failed to write OS clipboard image: {e}");
                }
            }
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        let _ = Cow::Borrowed(&raw);

        Ok(Some(ClipboardImageData {
            width,
            height,
            format,
            bytes: raw,
        }))
    }

    /// Deduplicate incoming remote copied-file paths.
    pub fn apply_remote_files(&self, paths: &[String]) -> bool {
        if paths.is_empty() {
            return false;
        }
        let joined = paths.join("\n");
        let hash = blake3_hash(joined.as_bytes());
        let mut state = self.inner.lock();
        if state.last_files_hash == Some(hash) {
            return false;
        }
        state.last_files_hash = Some(hash);
        true
    }

    /// Apply remote UTF-8 text to state and OS clipboard, returning `true` only on genuine change.
    pub fn apply_remote_text(&self, text: &str) -> bool {
        let hash = blake3_hash(text.as_bytes());
        let mut state = self.inner.lock();
        if state.last_text_hash == Some(hash) {
            return false;
        }
        state.last_text_hash = Some(hash);
        state.last_text.clear();
        state.last_text.push_str(text);

        #[cfg(any(target_os = "macos", target_os = "windows"))]
        if let Some(ref mut cb) = state.os_clipboard {
            if let Err(e) = cb.set_text(text.to_string()) {
                tracing::debug!("failed to write OS clipboard: {e}");
            }
        }
        true
    }

    /// Poll the OS clipboard for a locally copied UTF-8 string not yet sent to the remote peer.
    pub fn poll_local_os_change(&self) -> Option<String> {
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        {
            let mut state = self.inner.lock();
            let cb = state.os_clipboard.as_mut()?;
            let text = cb.get_text().ok()?;
            if text.is_empty() || text.len() > MAX_CLIPBOARD_BYTES {
                return None;
            }
            let hash = blake3_hash(text.as_bytes());
            if state.last_text_hash == Some(hash) {
                return None;
            }
            state.last_text_hash = Some(hash);
            state.last_text = text.clone();
            Some(text)
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        {
            None
        }
    }

    /// Poll the OS clipboard for a locally copied image (RGBA8) not yet sent to the remote peer.
    pub fn poll_local_os_image_change(&self) -> Option<ClipboardImageData> {
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        {
            let mut state = self.inner.lock();
            let cb = state.os_clipboard.as_mut()?;
            let img = cb.get_image().ok()?;
            if img.bytes.is_empty() || img.bytes.len() > MAX_CLIPBOARD_IMAGE_BYTES {
                return None;
            }
            let hash = blake3_hash(img.bytes.as_ref());
            if state.last_image_hash == Some(hash) {
                return None;
            }
            state.last_image_hash = Some(hash);
            Some(ClipboardImageData {
                width: img.width as u32,
                height: img.height as u32,
                format: IMAGE_FORMAT_RGBA8,
                bytes: img.bytes.into_owned(),
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        {
            None
        }
    }

    pub fn last_text(&self) -> String {
        self.inner.lock().last_text.clone()
    }
}
