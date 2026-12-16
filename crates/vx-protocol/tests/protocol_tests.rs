use std::time::{Duration, Instant};

use rand::seq::SliceRandom;
use rand::{Rng, SeedableRng};
use vx_protocol::{
    blake3_hash, blake3_verify, compress_lz4, decode_control, decompress_lz4, encode_control,
    parse_datagram_kind, AudioDatagramHeader, ControlMessage, CursorDatagramHeader, DatagramKind,
    FecConfig, FecEncoder, FecOutput, FecReassembler, InputKind, InputPacket, PingPongHeader,
    PliReason, PointerDatagramHeader, RelayDatagramHeader, VideoShardHeader, MAX_DATAGRAM_MTU,
    VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_KEYFRAME, VX_FRAME_YUV444,
};

#[test]
fn wire_headers_zero_copy_roundtrip_and_sizes() {
    assert_eq!(VideoShardHeader::SIZE, 40);
    assert_eq!(AudioDatagramHeader::SIZE, 28);
    assert_eq!(CursorDatagramHeader::SIZE, 40);
    assert_eq!(PointerDatagramHeader::SIZE, 32);
    assert_eq!(PingPongHeader::SIZE, 32);
    assert_eq!(RelayDatagramHeader::SIZE, 16);

    let opus = [0xAAu8, 0xBB, 0xCC, 0xDD, 0xEE];
    let audio_pkt = AudioDatagramHeader::encode(42, 123_456, 48_000, 2, true, &opus).unwrap();
    assert_eq!(
        parse_datagram_kind(&audio_pkt).unwrap(),
        DatagramKind::AudioPacket
    );
    let (ah, ap) = AudioDatagramHeader::parse(&audio_pkt).unwrap();
    assert_eq!(ah.seq.get(), 42);
    assert_eq!(ah.pts_us.get(), 123_456);
    assert_eq!(ah.sample_rate.get(), 48_000);
    assert_eq!(ah.channels.get(), 2);
    assert!(ah.is_mic());
    assert_eq!(ap, &opus);

    let bgra = vec![0x7Fu8; 32 * 32 * 4];
    let lz4_bgra = compress_lz4(&bgra);
    let cursor_pkt = CursorDatagramHeader::encode(
        7,
        0.5,
        0.25,
        true,
        0x1122_3344_5566_7788,
        32,
        32,
        4,
        6,
        bgra.len() as u32,
        Some(&lz4_bgra),
    );
    let (ch, cp) = CursorDatagramHeader::parse(&cursor_pkt).unwrap();
    assert_eq!(ch.seq.get(), 7);
    assert_eq!(ch.shape_hash.get(), 0x1122_3344_5566_7788);
    assert!((ch.norm_x() - 0.5).abs() < 1e-6);
    assert!((ch.norm_y() - 0.25).abs() < 1e-6);
    assert!(ch.visible());
    assert!(ch.has_lz4_shape());
    let decoded_bgra = decompress_lz4(cp, ch.uncompressed_len.get() as usize, 1024 * 1024).unwrap();
    assert_eq!(decoded_bgra, bgra);

    let ptr_pkt = PointerDatagramHeader::encode(99, -12.5, 4.25, 0b101, 0.0, -3.5, true);
    let ph = PointerDatagramHeader::parse(&ptr_pkt).unwrap();
    assert_eq!(ph.seq.get(), 99);
    assert!((ph.x() + 12.5).abs() < 1e-6);
    assert!((ph.y() - 4.25).abs() < 1e-6);
    assert!((ph.wheel_y() + 3.5).abs() < 1e-6);
    assert_eq!(ph.button_mask.get(), 0b101);
    assert!(ph.is_relative());

    let ping = PingPongHeader::encode(DatagramKind::Ping, 11, 5000, 0, 100, 2);
    let pgh = PingPongHeader::parse(&ping).unwrap();
    assert_eq!(pgh.seq.get(), 11);
    assert_eq!(pgh.client_sent_us.get(), 5000);
    assert_eq!(pgh.rx_packets.get(), 100);
    assert_eq!(pgh.lost_packets.get(), 2);

    let relay = RelayDatagramHeader::encode(0xCAFE_BABE, RelayDatagramHeader::FLAG_DATA, b"hello");
    let (rh, rp) = RelayDatagramHeader::parse(&relay).unwrap();
    assert_eq!(rh.session_token.get(), 0xCAFE_BABE);
    assert_eq!(rp, b"hello");
}

#[test]
fn control_message_postcard_and_blake3_roundtrip() {
    let msg = ControlMessage::ConfigureDisplay {
        monitor_idx: 1,
        width: 3840,
        height: 2160,
        refresh_hz: 120,
        virtual_display: true,
        privacy_blank: true,
        yuv444: true,
        hdr: true,
    };
    let framed = encode_control(&msg).unwrap();
    let len = u32::from_be_bytes([framed[0], framed[1], framed[2], framed[3]]) as usize;
    assert_eq!(len + 4, framed.len());
    let decoded = decode_control(&framed[4..]).unwrap();
    assert_eq!(decoded, msg);

    let data = b"velox remote 4k120 zero-loss integrity payload";
    let digest = blake3_hash(data);
    assert!(blake3_verify(data, &digest));
    assert!(!blake3_verify(b"tampered", &digest));
}

#[test]
fn reliable_pointer_button_preserves_legacy_input_wire_shape() {
    let msg = ControlMessage::ReliableInput(InputPacket {
        kind: InputKind::MouseButton,
        x: 0.75,
        y: 0.25,
        code: 1,
        modifiers: 42,
        pressed: true,
        tool_flags: 1 << 31,
        ..Default::default()
    });
    let framed = encode_control(&msg).unwrap();
    let decoded = decode_control(&framed[4..]).unwrap();
    assert_eq!(decoded, msg);
}

#[test]
fn fec_10pct_random_packet_loss_and_reordering_recovers_zero_ms() {
    // 35% parity cleanly absorbs 10% random loss + full shard shuffling with 0ms retransmission.
    let mut encoder = FecEncoder::new(FecConfig {
        max_shard_payload: 1240,
        parity_ratio: 0.35,
        min_parity_shards: 4,
        max_block_data_shards: 120,
    })
    .unwrap();
    let mut decoder = FecReassembler::new(8, Duration::from_millis(100));
    let mut rng = rand::rngs::StdRng::seed_from_u64(0x2026_1200_1700);

    let total_frames = 60usize;
    let mut recovered_frames = 0usize;
    let mut fec_reconstructed_count = 0usize;
    let mut total_dropped_packets = 0usize;

    for i in 0..total_frames {
        // Mix of P-frames (~24 KiB) and large 4K keyframes (~120 KiB)
        let frame_size = if i % 15 == 0 {
            120_000
        } else {
            24_000 + (i * 313) % 8000
        };
        let mut nal = vec![0u8; frame_size];
        rng.fill(nal.as_mut_slice());
        let flags = VX_CODEC_HEVC
            | VX_FRAME_YUV444
            | VX_FRAME_HDR10
            | if i % 15 == 0 { VX_FRAME_KEYFRAME } else { 0 };

        let (frame_id, mut shards) = encoder
            .encode_frame(&nal, 3840, 2160, (i as u64) * 8333, flags)
            .unwrap();

        // Enforce strict MTU <= 1320 bytes on EVERY shard!
        for shard in &shards {
            assert!(
                shard.len() <= MAX_DATAGRAM_MTU,
                "shard {} bytes exceeds MTU {}",
                shard.len(),
                MAX_DATAGRAM_MTU
            );
        }

        // Simulate realistic network reordering by shuffling shards.
        shards.shuffle(&mut rng);

        // Simulate 10% random packet loss (ensuring at least 1 shard dropped on every frame
        // so FEC reconstruction is actively exercised across the stream).
        let mut surviving = Vec::with_capacity(shards.len());
        let mut dropped_this_frame = 0usize;
        for (idx, shard) in shards.into_iter().enumerate() {
            let force_drop = idx == 0;
            let rand_drop = rng.gen_bool(0.10);
            if force_drop || rand_drop {
                dropped_this_frame += 1;
            } else {
                surviving.push(shard);
            }
        }
        total_dropped_packets += dropped_this_frame;

        let mut got_frame = None;
        for pkt in surviving {
            for ev in decoder.push_shard(&pkt).unwrap() {
                if let FecOutput::Frame(f) = ev {
                    got_frame = Some(f);
                }
            }
        }

        let frame = got_frame.expect("frame must recover in 0ms under 10% loss with RS-FEC");
        assert_eq!(frame.frame_id, frame_id);
        assert_eq!(frame.width, 3840);
        assert_eq!(frame.height, 2160);
        assert_eq!(frame.flags, flags);
        assert_eq!(&frame.payload[..], &nal[..]);
        recovered_frames += 1;
        if frame.recovered_by_fec {
            fec_reconstructed_count += 1;
        }
    }

    assert_eq!(recovered_frames, total_frames);
    assert!(total_dropped_packets > 100);
    assert!(
        fec_reconstructed_count > total_frames / 2,
        "expected RS-FEC reconstruction on majority of frames, got {}",
        fec_reconstructed_count
    );
}

#[test]
fn fec_unrecoverable_loss_triggers_pli_event() {
    let mut encoder = FecEncoder::new(FecConfig::default()).unwrap();
    let mut decoder = FecReassembler::new(4, Duration::from_millis(40));
    let t0 = Instant::now();

    // Frame 1: drop >50% of shards so RS-FEC cannot reconstruct it.
    let nal1 = vec![0x11u8; 30_000];
    let (id1, shards1) = encoder
        .encode_frame(&nal1, 2560, 1440, 1000, VX_CODEC_HEVC | VX_FRAME_KEYFRAME)
        .unwrap();
    let keep = shards1.len() / 3;
    for pkt in shards1.iter().take(keep) {
        let out = decoder.push_shard_at(pkt, t0).unwrap();
        assert!(out.is_empty());
    }

    // Frame 2 arrives completely: evicts incomplete Frame 1 -> emits UnrecoverableLoss (PLI trigger!)
    let nal2 = vec![0x22u8; 18_000];
    let (id2, shards2) = encoder
        .encode_frame(&nal2, 2560, 1440, 7000, VX_CODEC_HEVC)
        .unwrap();

    let mut saw_loss_for_id1 = false;
    let mut saw_frame2 = false;
    for pkt in &shards2 {
        for ev in decoder
            .push_shard_at(pkt, t0 + Duration::from_millis(6))
            .unwrap()
        {
            match ev {
                FecOutput::UnrecoverableLoss {
                    frame_id,
                    missing_shards,
                } => {
                    if frame_id == id1 && missing_shards > 0 {
                        saw_loss_for_id1 = true;
                    }
                }
                FecOutput::Frame(f) => {
                    assert_eq!(f.frame_id, id2);
                    assert_eq!(&f.payload[..], &nal2[..]);
                    saw_frame2 = true;
                }
            }
        }
    }

    assert!(
        saw_loss_for_id1,
        "expected UnrecoverableLoss PLI trigger for dropped frame"
    );
    assert!(saw_frame2, "expected subsequent frame 2 to decode cleanly");

    // Also verify timeout-based PLI eviction when no subsequent frame arrives.
    let nal3 = vec![0x33u8; 25_000];
    let (id3, shards3) = encoder
        .encode_frame(&nal3, 2560, 1440, 14000, VX_CODEC_HEVC)
        .unwrap();
    decoder
        .push_shard_at(&shards3[0], t0 + Duration::from_millis(20))
        .unwrap();
    let expired = decoder.flush_expired(t0 + Duration::from_millis(70));
    assert!(expired.iter().any(|e| matches!(
        e,
        FecOutput::UnrecoverableLoss { frame_id, .. } if *frame_id == id3
    )));

    // Verify PliReason serializes cleanly.
    let pli = ControlMessage::RequestKeyframe {
        reason: PliReason::FecUnrecoverableLoss,
        last_good_frame_id: id2,
    };
    let bytes = encode_control(&pli).unwrap();
    assert_eq!(decode_control(&bytes[4..]).unwrap(), pli);
}

#[test]
fn fec_handles_multi_block_4k_444_idr_frame() {
    let mut encoder = FecEncoder::new(FecConfig::default()).unwrap();
    let mut decoder = FecReassembler::default();
    // 450 KiB frame spans 3 independent RS-FEC blocks.
    let nal: Vec<u8> = (0..450_000usize)
        .map(|i| ((i * 31) ^ (i >> 7)) as u8)
        .collect();
    let (frame_id, shards) = encoder
        .encode_frame(
            &nal,
            3840,
            2160,
            999_000,
            VX_CODEC_HEVC | VX_FRAME_KEYFRAME | VX_FRAME_YUV444,
        )
        .unwrap();
    assert!(shards.len() > 360);
    for pkt in &shards {
        assert!(pkt.len() <= MAX_DATAGRAM_MTU);
    }

    // Drop every 10th shard across all 3 blocks.
    let mut completed = None;
    for (idx, pkt) in shards.iter().enumerate() {
        if idx % 10 == 0 {
            continue;
        }
        for ev in decoder.push_shard(pkt).unwrap() {
            if let FecOutput::Frame(f) = ev {
                completed = Some(f);
            }
        }
    }
    let frame = completed.expect("multi-block 4K IDR must recover cleanly");
    assert_eq!(frame.frame_id, frame_id);
    assert!(frame.recovered_by_fec);
    assert_eq!(&frame.payload[..], &nal[..]);
}

#[test]
fn protocol_rejects_malformed_headers_and_lz4_dos_limits() {
    use vx_protocol::ProtocolError;

    assert!(matches!(
        parse_datagram_kind(&[0, 1]),
        Err(ProtocolError::PacketTooShort { .. })
    ));
    assert!(matches!(
        parse_datagram_kind(b"XX\x01\x01"),
        Err(ProtocolError::InvalidMagic)
    ));
    assert!(matches!(
        parse_datagram_kind(b"VX\x09\x01"),
        Err(ProtocolError::UnsupportedVersion(9))
    ));
    assert!(matches!(
        parse_datagram_kind(b"VX\x01\x7f"),
        Err(ProtocolError::UnknownDatagramKind(0x7f))
    ));

    let small = compress_lz4(b"hello");
    assert!(matches!(
        decompress_lz4(&small, 10_000_000, 1024),
        Err(ProtocolError::PayloadTooLarge { .. })
    ));
}
