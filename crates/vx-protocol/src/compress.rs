use crate::{ProtocolError, Result};

/// Compress a slice using raw LZ4 block compression.
pub fn compress_lz4(input: &[u8]) -> Vec<u8> {
    lz4_flex::block::compress(input)
}

/// Decompress a raw LZ4 block with an explicit upper bound to prevent zip-bomb DoS.
pub fn decompress_lz4(
    compressed: &[u8],
    uncompressed_len: usize,
    max_allowed: usize,
) -> Result<Vec<u8>> {
    if uncompressed_len > max_allowed {
        return Err(ProtocolError::PayloadTooLarge {
            actual: uncompressed_len,
            limit: max_allowed,
        });
    }
    if uncompressed_len == 0 {
        return Ok(Vec::new());
    }
    lz4_flex::block::decompress(compressed, uncompressed_len)
        .map_err(|e| ProtocolError::Decompress(e.to_string()))
}

/// Compute a 32-byte BLAKE3 digest of `data`.
pub fn blake3_hash(data: &[u8]) -> [u8; 32] {
    *blake3::hash(data).as_bytes()
}

/// Verify that `data` matches an expected 32-byte BLAKE3 digest (constant-time via blake3::Hash Eq).
pub fn blake3_verify(data: &[u8], expected: &[u8; 32]) -> bool {
    blake3::hash(data) == blake3::Hash::from(*expected)
}
