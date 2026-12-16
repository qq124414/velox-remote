use std::sync::{Arc, Mutex};

use vx_protocol::ControlMessage;
use vx_sync::{receive_file_stream, send_file_stream, ClipboardBridge};

#[tokio::test]
async fn multi_megabyte_file_transfer_blake3_and_progress() {
    let base = std::env::temp_dir().join(format!("vx_sync_test_{}", std::process::id()));
    let src_dir = base.join("src");
    let dst_dir = base.join("dst");
    let _ = std::fs::remove_dir_all(&base);
    std::fs::create_dir_all(&src_dir).unwrap();
    std::fs::create_dir_all(&dst_dir).unwrap();

    // 3.5 MiB mix of compressible and pseudo-random segments
    let src_path = src_dir.join("velox_4k_recording.bin");
    let mut payload = vec![0u8; 3_500_000];
    for (i, b) in payload.iter_mut().enumerate() {
        if (i / 100_000) % 2 == 0 {
            *b = (i % 17) as u8; // highly compressible (LZ4 triggers)
        } else {
            *b = ((i.wrapping_mul(2654435761)) >> 16) as u8; // high entropy (raw fallback)
        }
    }
    std::fs::write(&src_path, &payload).unwrap();

    let (mut client_stream, mut server_stream) = tokio::io::duplex(512 * 1024);
    let send_progress = Arc::new(Mutex::new(Vec::<f32>::new()));
    let sp = Arc::clone(&send_progress);

    let dst_dir_clone = dst_dir.clone();
    let recv_task = tokio::spawn(async move {
        let (mut r, mut w) = tokio::io::split(&mut server_stream);
        receive_file_stream(&dst_dir_clone, &mut r, &mut w, |_| {}).await
    });

    let (mut cr, mut cw) = tokio::io::split(&mut client_stream);
    let send_res = send_file_stream(&src_path, None, &mut cw, &mut cr, move |p| {
        sp.lock().unwrap().push(p.progress);
    })
    .await
    .unwrap();
    let recv_res = recv_task.await.unwrap().unwrap();

    assert_eq!(send_res.total_bytes, payload.len() as u64);
    assert_eq!(recv_res.total_bytes, payload.len() as u64);
    assert_eq!(send_res.blake3_hex, recv_res.blake3_hex);
    assert_eq!(recv_res.saved_path, dst_dir.join("velox_4k_recording.bin"));

    let received_bytes = std::fs::read(&recv_res.saved_path).unwrap();
    assert_eq!(received_bytes, payload);

    let milestones = send_progress.lock().unwrap();
    assert!(milestones.len() >= 10);
    assert!((*milestones.last().unwrap() - 1.0).abs() < 1e-4);

    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn clipboard_lz4_roundtrip_and_echo_suppression() {
    let host_cb = ClipboardBridge::new(false);
    let client_cb = ClipboardBridge::new(false);

    let sample = "Velox Remote 4K@120Hz clipboard sync: 你好世界 🚀".repeat(20);
    let msg = host_cb.encode_outgoing(&sample).unwrap();
    let ControlMessage::ClipboardText {
        uncompressed_len,
        lz4_utf8,
        ..
    } = msg
    else {
        panic!("expected ClipboardText");
    };
    assert!(
        lz4_utf8.len() < sample.len(),
        "expected LZ4 compression ratio"
    );

    // First delivery applies and reports changed = Some(text).
    let applied = client_cb
        .apply_remote_payload(uncompressed_len, &lz4_utf8)
        .unwrap();
    assert_eq!(applied.as_deref(), Some(sample.as_str()));

    // Duplicate delivery is deduplicated to None (no echo loop!).
    let dup = client_cb
        .apply_remote_payload(uncompressed_len, &lz4_utf8)
        .unwrap();
    assert!(dup.is_none());
}

#[tokio::test]
async fn corrupted_file_chunk_fails_blake3_and_cleans_up_temp_file() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let base = std::env::temp_dir().join(format!("vx_sync_corrupt_{}", std::process::id()));
    let src_dir = base.join("src");
    let dst_dir = base.join("dst");
    let _ = std::fs::remove_dir_all(&base);
    std::fs::create_dir_all(&src_dir).unwrap();
    std::fs::create_dir_all(&dst_dir).unwrap();

    let src_path = src_dir.join("sensitive.bin");
    // High-entropy incompressible payload (600 KiB -> 3 raw chunks on the wire).
    let mut state: u64 = 0x9E37_79B9_7F4A_7C15;
    let mut payload = vec![0u8; 600_000];
    for b in &mut payload {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        *b = state as u8;
    }
    std::fs::write(&src_path, &payload).unwrap();

    // Insert a MITM tamper proxy between sender and receiver that flips 1 byte mid-stream.
    let (mut s_tx, m_rx) = tokio::io::duplex(256 * 1024);
    let (m_tx, mut r_rx) = tokio::io::duplex(256 * 1024);

    let proxy = tokio::spawn(async move {
        let (mut m_from_s, mut m_to_s) = tokio::io::split(m_rx);
        let (mut m_from_r, mut m_to_r) = tokio::io::split(m_tx);

        let fwd_sr = tokio::spawn(async move {
            let mut buf = vec![0u8; 64 * 1024];
            let mut total = 0usize;
            let mut flipped = false;
            loop {
                let Ok(n) = m_from_s.read(&mut buf).await else {
                    break;
                };
                if n == 0 {
                    break;
                }
                if !flipped && total > 4096 {
                    buf[n / 2] ^= 0xFF; // corrupt 1 byte inside chunk 0 payload!
                    flipped = true;
                }
                total += n;
                if m_to_r.write_all(&buf[..n]).await.is_err() {
                    break;
                }
            }
        });

        let fwd_rs = tokio::spawn(async move {
            let _ = tokio::io::copy(&mut m_from_r, &mut m_to_s).await;
        });

        let _ = tokio::join!(fwd_sr, fwd_rs);
    });

    let dst_clone = dst_dir.clone();
    let recv_task = tokio::spawn(async move {
        let (mut r, mut w) = tokio::io::split(&mut r_rx);
        receive_file_stream(&dst_clone, &mut r, &mut w, |_| {}).await
    });

    let (mut cr, mut cw) = tokio::io::split(&mut s_tx);
    let send_res = send_file_stream(&src_path, None, &mut cw, &mut cr, |_| {}).await;
    let recv_res = recv_task.await.unwrap();
    proxy.abort();

    assert!(
        recv_res.is_err(),
        "corrupted chunk must fail BLAKE3 verification"
    );
    assert!(send_res.is_err(), "sender must receive failure Ack");
    // Final destination file must NOT exist and no temp .vxpart file left behind!
    assert!(!dst_dir.join("sensitive.bin").exists());
    let leftovers: Vec<_> = std::fs::read_dir(&dst_dir).unwrap().collect();
    assert!(
        leftovers.is_empty(),
        "temp .vxpart file must be cleaned up on failure"
    );

    let _ = std::fs::remove_dir_all(&base);
}

#[tokio::test]
async fn recursive_directory_transfer_and_pause_resume_cancel() {
    use vx_sync::{
        list_directory, receive_path_stream, send_path_stream, SyncError, TransferControlHandle,
    };

    let base = std::env::temp_dir().join(format!("vx_sync_dir_{}", std::process::id()));
    let src_root = base.join("bundle_folder");
    let dst_dir = base.join("out");
    let _ = std::fs::remove_dir_all(&base);
    std::fs::create_dir_all(src_root.join("nested/sub")).unwrap();
    std::fs::create_dir_all(&dst_dir).unwrap();

    let f1 = b"root readme content".to_vec();
    let f2: Vec<u8> = (0..350_000usize).map(|i| (i * 19) as u8).collect();
    std::fs::write(src_root.join("root.txt"), &f1).unwrap();
    std::fs::write(src_root.join("nested/sub/blob.bin"), &f2).unwrap();

    // 1. Remote filesystem directory listing
    let roots = list_directory("", 1);
    assert!(!roots.entries.is_empty());
    let listing = list_directory(&src_root.to_string_lossy(), 2);
    assert!(listing.error.is_none());
    assert_eq!(listing.entries.len(), 2);
    assert!(listing.entries[0].is_dir); // directories sorted first!
    assert_eq!(listing.entries[0].name, "nested");
    assert_eq!(listing.entries[1].name, "root.txt");

    // 2. Recursive directory transfer with pause -> resume mid-flight
    let (mut s_stream, mut r_stream) = tokio::io::duplex(256 * 1024);
    let ctrl = TransferControlHandle::new();
    ctrl.pause();
    let ctrl_resume = std::sync::Arc::clone(&ctrl);
    tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
        ctrl_resume.resume();
    });

    let dst_clone = dst_dir.clone();
    let recv_task = tokio::spawn(async move {
        let (mut r, mut w) = tokio::io::split(&mut r_stream);
        receive_path_stream(
            &dst_clone,
            TransferControlHandle::new(),
            &mut r,
            &mut w,
            |_| {},
        )
        .await
    });

    let (mut cr, mut cw) = tokio::io::split(&mut s_stream);
    let send_res = send_path_stream(10, &src_root, None, ctrl, &mut cw, &mut cr, |_| {})
        .await
        .unwrap();
    let recv_res = recv_task.await.unwrap().unwrap();

    assert_eq!(send_res.total_files, 2);
    assert_eq!(recv_res.total_files, 2);
    assert_eq!(send_res.blake3_hex, recv_res.blake3_hex);
    assert_eq!(
        std::fs::read(dst_dir.join("bundle_folder/root.txt")).unwrap(),
        f1
    );
    assert_eq!(
        std::fs::read(dst_dir.join("bundle_folder/nested/sub/blob.bin")).unwrap(),
        f2
    );

    // 3. Cancellation cleanly returns SyncError::Cancelled
    let (mut cs, rs) = tokio::io::duplex(64 * 1024);
    let cancel_ctrl = TransferControlHandle::new();
    cancel_ctrl.cancel();
    let (mut cr2, mut cw2) = tokio::io::split(&mut cs);
    let err = send_path_stream(11, &src_root, None, cancel_ctrl, &mut cw2, &mut cr2, |_| {})
        .await
        .unwrap_err();
    assert!(matches!(err, SyncError::Cancelled));
    drop(rs);

    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn rich_clipboard_image_lz4_and_files_deduplication() {
    use vx_sync::{IMAGE_FORMAT_PNG, IMAGE_FORMAT_RGBA8};

    let host_cb = ClipboardBridge::new(false);
    let client_cb = ClipboardBridge::new(false);

    // RGBA8 image compresses via LZ4 and deduplicates on repeat delivery
    let rgba = vec![0x44u8; 64 * 64 * 4];
    let msg = host_cb
        .encode_outgoing_image(&rgba, 64, 64, IMAGE_FORMAT_RGBA8)
        .unwrap();
    let ControlMessage::ClipboardImage {
        width,
        height,
        format,
        uncompressed_len,
        lz4_compressed,
        data,
        ..
    } = msg
    else {
        panic!("expected ClipboardImage");
    };
    assert!(lz4_compressed && data.len() < rgba.len());

    let applied = client_cb
        .apply_remote_image(
            width,
            height,
            format,
            uncompressed_len,
            lz4_compressed,
            &data,
        )
        .unwrap()
        .unwrap();
    assert_eq!(applied.bytes, rgba);
    assert!(client_cb
        .apply_remote_image(
            width,
            height,
            format,
            uncompressed_len,
            lz4_compressed,
            &data
        )
        .unwrap()
        .is_none());

    // PNG passthrough (no double compression)
    let fake_png = vec![0x89, b'P', b'N', b'G', 1, 2, 3, 4];
    let png_msg = host_cb
        .encode_outgoing_image(&fake_png, 2, 2, IMAGE_FORMAT_PNG)
        .unwrap();
    assert!(matches!(
        png_msg,
        ControlMessage::ClipboardImage {
            lz4_compressed: false,
            ..
        }
    ));

    // Copied file paths deduplication
    let files = vec!["/tmp/a.txt".into(), "/tmp/b.png".into()];
    assert!(client_cb.apply_remote_files(&files));
    assert!(!client_cb.apply_remote_files(&files));
}
