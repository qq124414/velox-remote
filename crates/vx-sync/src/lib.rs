pub mod clipboard;
pub mod file_transfer;
pub mod fs_browse;

use thiserror::Error;

#[derive(Debug, Error)]
pub enum SyncError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    #[error("protocol error: {0}")]
    Protocol(#[from] vx_protocol::ProtocolError),

    #[error("serialization error: {0}")]
    Serialization(#[from] postcard::Error),

    #[error("invalid file path or name: {0}")]
    InvalidPath(String),

    #[error("BLAKE3 chunk integrity mismatch on chunk {0}")]
    ChunkIntegrityFailed(u64),

    #[error("BLAKE3 full-file integrity mismatch")]
    FileIntegrityFailed,

    #[error("transfer cancelled by user")]
    Cancelled,

    #[error("remote rejected or failed file transfer: {0}")]
    RemoteFailed(String),

    #[error("UTF-8 decode error: {0}")]
    Utf8(#[from] std::string::FromUtf8Error),
}

pub type Result<T> = std::result::Result<T, SyncError>;

pub use clipboard::{
    ClipboardBridge, ClipboardImageData, IMAGE_FORMAT_PNG, IMAGE_FORMAT_RGBA8,
    MAX_CLIPBOARD_IMAGE_BYTES,
};
pub use file_transfer::{
    read_pull_request, receive_file_stream, receive_path_stream, send_file_stream,
    send_path_stream, write_pull_request, FilePullRequest, TransferControlHandle,
    TransferDirection, TransferProgress, TransferRecord, TransferRegistry, TransferResult,
    TransferState, DEFAULT_CHUNK_SIZE, TRANSFER_ACTION_CANCEL, TRANSFER_ACTION_PAUSE,
    TRANSFER_ACTION_RESUME,
};
pub use fs_browse::list_directory;
