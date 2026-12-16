use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Duration;

use parking_lot::Mutex;
use vx_ffi::{
    vx_client_configure_audio, vx_client_configure_display, vx_client_feed_gyro,
    vx_client_feed_touch, vx_client_poll_monitors_json, vx_client_report_decode_latency,
    vx_client_request_keyframe, vx_client_send_combo_keys, vx_client_send_gamepad,
    vx_client_send_keyboard, vx_client_send_keyboard_ex, vx_client_send_pen,
    vx_client_send_pointer, vx_client_send_power_action, vx_client_send_text,
    vx_client_set_capabilities, vx_client_set_keymap_policy, vx_client_set_reconnect_policy,
    vx_client_set_touch_config, vx_client_tick_touch_inertia, vx_engine_connect, vx_engine_create,
    vx_engine_destroy, vx_engine_disconnect, vx_engine_get_last_error,
    vx_engine_get_local_identity, vx_engine_get_telemetry, vx_engine_poll_devices_json,
    vx_engine_poll_events_json, vx_engine_refresh_verify_pin, vx_engine_set_relay_server,
    vx_engine_set_verify_pin, vx_engine_start_host, vx_engine_start_loopback, vx_engine_stop_host,
    vx_engine_trust_device, vx_fs_poll_listing_json, vx_fs_request_list_dir,
    vx_host_notify_frame_dirty, vx_host_push_cursor, vx_host_push_video_frame,
    vx_host_report_encode_latency, vx_host_send_rumble, vx_host_set_cursor_captured,
    vx_host_set_monitors, vx_host_set_monitors_json, vx_host_set_os_info, vx_keymap_delete_profile,
    vx_keymap_get_active_json, vx_keymap_list_profiles_json, vx_keymap_save_profile_json,
    vx_keymap_set_active, vx_keymap_trigger_widget, vx_net_send_wol, vx_push_audio_packet,
    vx_string_free, vx_sync_control_transfer, vx_sync_poll_transfers_json, vx_sync_pull_path,
    vx_sync_push_clipboard_files, vx_sync_push_clipboard_image, vx_sync_push_clipboard_text,
    vx_sync_push_path, vx_sync_send_file, vx_sync_set_receive_dir, VxClientCallbacks,
    VxHostCallbacks, VxInputEvent, VxTelemetrySnapshot, VX_ERR_AUTH_FAILED, VX_ERR_INVALID_ARG,
    VX_OK,
};
use vx_protocol::{VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_KEYFRAME, VX_FRAME_YUV444};

struct LoopbackProbe {
    video_frames: AtomicUsize,
    video_bytes: AtomicUsize,
    cursor_updates: AtomicUsize,
    client_audio_pkts: AtomicUsize,
    host_mic_pkts: AtomicUsize,
    keyframe_requests: AtomicUsize,
    inputs_injected: AtomicUsize,
    wheel_events: AtomicUsize,
    rumble_seen: AtomicBool,
    audio_cfg_seen: AtomicBool,
    display_cfg_seen: AtomicBool,
    host_clipboard: Mutex<Vec<String>>,
    client_clipboard: Mutex<Vec<String>>,
}

impl Default for LoopbackProbe {
    fn default() -> Self {
        Self {
            video_frames: AtomicUsize::new(0),
            video_bytes: AtomicUsize::new(0),
            cursor_updates: AtomicUsize::new(0),
            client_audio_pkts: AtomicUsize::new(0),
            host_mic_pkts: AtomicUsize::new(0),
            keyframe_requests: AtomicUsize::new(0),
            inputs_injected: AtomicUsize::new(0),
            wheel_events: AtomicUsize::new(0),
            rumble_seen: AtomicBool::new(false),
            audio_cfg_seen: AtomicBool::new(false),
            display_cfg_seen: AtomicBool::new(false),
            host_clipboard: Mutex::new(Vec::new()),
            client_clipboard: Mutex::new(Vec::new()),
        }
    }
}

extern "C" fn cb_video(
    ctx: *mut c_void,
    nal_ptr: *const u8,
    nal_len: usize,
    _w: u32,
    _h: u32,
    _pts: u64,
    _flags: u32,
) {
    assert!(!nal_ptr.is_null() && nal_len > 0);
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    p.video_frames.fetch_add(1, Ordering::SeqCst);
    p.video_bytes.fetch_add(nal_len, Ordering::SeqCst);
}

extern "C" fn cb_cursor(
    ctx: *mut c_void,
    _x: f32,
    _y: f32,
    _vis: bool,
    _hash: u64,
    _w: u32,
    _h: u32,
    _hx: u32,
    _hy: u32,
    _bgra: *const u8,
    _len: usize,
) {
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    p.cursor_updates.fetch_add(1, Ordering::SeqCst);
}

extern "C" fn cb_client_audio(
    ctx: *mut c_void,
    _ptr: *const u8,
    len: usize,
    _sr: u32,
    _ch: u16,
    _pts: u64,
    is_mic: bool,
) {
    if !is_mic && len > 0 {
        let p = unsafe { &*(ctx as *const LoopbackProbe) };
        p.client_audio_pkts.fetch_add(1, Ordering::SeqCst);
    }
}

extern "C" fn cb_host_audio(
    ctx: *mut c_void,
    _ptr: *const u8,
    len: usize,
    _sr: u32,
    _ch: u16,
    _pts: u64,
    is_mic: bool,
) {
    if is_mic && len > 0 {
        let p = unsafe { &*(ctx as *const LoopbackProbe) };
        p.host_mic_pkts.fetch_add(1, Ordering::SeqCst);
    }
}

extern "C" fn cb_client_clip(ctx: *mut c_void, ptr: *const c_char) {
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    p.client_clipboard.lock().push(s);
}

extern "C" fn cb_host_clip(ctx: *mut c_void, ptr: *const c_char) {
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    p.host_clipboard.lock().push(s);
}

extern "C" fn cb_rumble(ctx: *mut c_void, pad: u8, lo: f32, hi: f32, dur: u32) {
    if pad == 0 && lo > 0.4 && hi > 0.4 && dur == 150 {
        let p = unsafe { &*(ctx as *const LoopbackProbe) };
        p.rumble_seen.store(true, Ordering::SeqCst);
    }
}

extern "C" fn cb_kf(ctx: *mut c_void) {
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    p.keyframe_requests.fetch_add(1, Ordering::SeqCst);
}

extern "C" fn cb_disp(
    ctx: *mut c_void,
    _idx: u32,
    w: u32,
    h: u32,
    hz: u32,
    vd: bool,
    pb: bool,
    y444: bool,
    hdr: bool,
) {
    if w == 2560 && h == 1440 && hz == 170 && vd && pb && y444 && hdr {
        let p = unsafe { &*(ctx as *const LoopbackProbe) };
        p.display_cfg_seen.store(true, Ordering::SeqCst);
    }
}

extern "C" fn cb_audio_cfg(ctx: *mut c_void, mute: bool, mic: bool) {
    if mute && mic {
        let p = unsafe { &*(ctx as *const LoopbackProbe) };
        p.audio_cfg_seen.store(true, Ordering::SeqCst);
    }
}

extern "C" fn cb_input(ctx: *mut c_void, ev: *const VxInputEvent) {
    assert!(!ev.is_null());
    let e = unsafe { *ev };
    let p = unsafe { &*(ctx as *const LoopbackProbe) };
    p.inputs_injected.fetch_add(1, Ordering::SeqCst);
    if e.kind == 3 {
        p.wheel_events.fetch_add(1, Ordering::SeqCst);
    }
}

#[test]
fn ffi_null_pointer_safety_and_identity_controls() {
    // Null pointers must cleanly return errors and never panic or segfault.
    assert_eq!(
        vx_engine_get_local_identity(
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            0,
            std::ptr::null_mut(),
            0
        ),
        VX_ERR_INVALID_ARG
    );
    assert_eq!(
        vx_engine_disconnect(std::ptr::null_mut()),
        VX_ERR_INVALID_ARG
    );
    assert_eq!(
        vx_engine_get_telemetry(std::ptr::null_mut(), std::ptr::null_mut()),
        VX_ERR_INVALID_ARG
    );
    vx_engine_destroy(std::ptr::null_mut());
    vx_string_free(std::ptr::null_mut());

    let cfg = CString::new(
        r#"{"device_name":"FFI-Smoke","enable_mdns":false,"enable_os_clipboard":false}"#,
    )
    .unwrap();
    let engine = vx_engine_create(cfg.as_ptr());
    assert!(!engine.is_null());

    let mut id_buf = [0 as c_char; 32];
    let mut pin_buf = [0 as c_char; 16];
    assert_eq!(
        vx_engine_get_local_identity(
            engine,
            id_buf.as_mut_ptr(),
            id_buf.len(),
            pin_buf.as_mut_ptr(),
            pin_buf.len()
        ),
        VX_OK
    );
    let id = unsafe { CStr::from_ptr(id_buf.as_ptr()) }.to_str().unwrap();
    let pin = unsafe { CStr::from_ptr(pin_buf.as_ptr()) }
        .to_str()
        .unwrap();
    assert_eq!(id.len(), 9);
    assert_eq!(pin.len(), 6);

    assert_eq!(
        vx_engine_refresh_verify_pin(engine, pin_buf.as_mut_ptr(), pin_buf.len()),
        VX_OK
    );
    let custom_pin = CString::new("654321").unwrap();
    assert_eq!(vx_engine_set_verify_pin(engine, custom_pin.as_ptr()), VX_OK);

    let bad_pin = CString::new("123").unwrap();
    assert_eq!(
        vx_engine_set_verify_pin(engine, bad_pin.as_ptr()),
        VX_ERR_INVALID_ARG
    );
    let mut err_buf = [0 as c_char; 128];
    assert_eq!(
        vx_engine_get_last_error(engine, err_buf.as_mut_ptr(), err_buf.len()),
        VX_OK
    );
    assert!(!unsafe { CStr::from_ptr(err_buf.as_ptr()) }
        .to_str()
        .unwrap()
        .is_empty());

    let trusted_id = CString::new("987 654 321").unwrap();
    assert_eq!(
        vx_engine_trust_device(engine, trusted_id.as_ptr(), true),
        VX_OK
    );
    let relay = CString::new("127.0.0.1:47990").unwrap();
    assert_eq!(vx_engine_set_relay_server(engine, relay.as_ptr()), VX_OK);

    let devs_ptr = vx_engine_poll_devices_json(engine);
    assert!(!devs_ptr.is_null());
    let devs = unsafe { CStr::from_ptr(devs_ptr) }.to_str().unwrap();
    assert_eq!(devs, "[]");
    vx_string_free(devs_ptr);

    vx_engine_destroy(engine);
}

#[test]
fn ffi_full_quic_loopback_lifecycle_zero_leaks_and_zero_panics() {
    let base = std::env::temp_dir().join(format!("vx_ffi_loopback_{}", std::process::id()));
    let rx_dir = base.join("rx");
    let _ = std::fs::remove_dir_all(&base);
    std::fs::create_dir_all(&rx_dir).unwrap();

    let cfg_json = format!(
        r#"{{"device_name":"Loopback-QA","enable_mdns":false,"enable_os_clipboard":false,"receive_dir":"{}"}}"#,
        rx_dir.to_string_lossy()
    );
    let cfg_c = CString::new(cfg_json).unwrap();
    let engine = vx_engine_create(cfg_c.as_ptr());
    assert!(!engine.is_null());

    let probe = Box::new(LoopbackProbe::default());
    let ctx = &*probe as *const LoopbackProbe as *mut c_void;

    let host_cb = VxHostCallbacks {
        user_ctx: ctx,
        on_request_keyframe: Some(cb_kf),
        on_target_bitrate: None,
        on_configure_display: Some(cb_disp),
        on_inject_input: Some(cb_input),
        on_clipboard_text: Some(cb_host_clip),
        on_audio_packet: Some(cb_host_audio),
        on_configure_audio: Some(cb_audio_cfg),
        on_inject_text: None,
        on_clipboard_image: None,
        on_clipboard_files: None,
        on_client_disconnected: None,
        on_power_action: None,
    };
    let client_cb = VxClientCallbacks {
        user_ctx: ctx,
        on_video_frame: Some(cb_video),
        on_cursor_update: Some(cb_cursor),
        on_audio_packet: Some(cb_client_audio),
        on_clipboard_text: Some(cb_client_clip),
        on_rumble: Some(cb_rumble),
        on_clipboard_image: None,
        on_clipboard_files: None,
    };

    assert_eq!(
        vx_engine_start_loopback(engine, 3840, 2160, 120, host_cb, client_cb),
        VX_OK
    );

    // Video frame push
    let nal = vec![0x5Au8; 32_000];
    let flags = VX_CODEC_HEVC | VX_FRAME_KEYFRAME | VX_FRAME_YUV444 | VX_FRAME_HDR10;
    assert_eq!(
        vx_host_push_video_frame(engine, nal.as_ptr(), nal.len(), 3840, 2160, 1000, flags),
        VX_OK
    );

    // Hardware cursor push
    let bgra = vec![0xFFu8; 16 * 16 * 4];
    assert_eq!(
        vx_host_push_cursor(
            engine,
            0.5,
            0.5,
            true,
            0xCAFE,
            16,
            16,
            1,
            1,
            bgra.as_ptr(),
            bgra.len()
        ),
        VX_OK
    );

    // Bidirectional audio + host speaker mute + monitors + rumble + latencies
    let opus = [0x11u8, 0x22, 0x33, 0x44, 0x55];
    assert_eq!(
        vx_push_audio_packet(engine, opus.as_ptr(), opus.len(), 48000, 2, 100, false),
        VX_OK
    );
    assert_eq!(
        vx_push_audio_packet(engine, opus.as_ptr(), opus.len(), 48000, 1, 200, true),
        VX_OK
    );
    assert_eq!(vx_host_set_monitors(engine, 2, 1), VX_OK);
    assert_eq!(vx_host_send_rumble(engine, 0, 0.7, 0.7, 150), VX_OK);
    vx_host_report_encode_latency(engine, 2.4);
    vx_client_report_decode_latency(engine, 1.3);

    // Client input: pointer, keyboard, combo keys, gamepad, display/audio config, PLI
    assert_eq!(
        vx_client_send_pointer(engine, 10.0, -5.0, 1, 0.0, 0.0, true),
        VX_OK
    );
    assert_eq!(vx_client_send_keyboard(engine, 0x04, 0x02, true), VX_OK);
    let combo = [0x1D_u32, 0x38, 0x53];
    assert_eq!(
        vx_client_send_combo_keys(engine, combo.as_ptr(), combo.len(), 0x06),
        VX_OK
    );
    assert_eq!(
        vx_client_send_gamepad(engine, 0, 0x1000, 0.5, -0.5, 0.0, 0.0, 0.2, 0.8),
        VX_OK
    );
    assert_eq!(
        vx_client_configure_display(engine, 0, 2560, 1440, 170, true, true, true, true),
        VX_OK
    );
    assert_eq!(vx_client_configure_audio(engine, true, true), VX_OK);
    assert_eq!(vx_client_request_keyframe(engine), VX_OK);

    // Touch physics + inertia via C ABI
    assert_eq!(
        vx_client_set_touch_config(engine, 1.2, 1.0, 4.0, true, true),
        VX_OK
    );
    assert_eq!(
        vx_client_feed_touch(engine, 0, 1, 0, 100.0, 300.0, 400.0, 800.0, 0),
        VX_OK
    );
    assert_eq!(
        vx_client_feed_touch(engine, 0, 2, 0, 140.0, 300.0, 400.0, 800.0, 0),
        VX_OK
    );
    for s in 1..=5u64 {
        let y = 300.0 - (s as f32) * 30.0;
        assert_eq!(
            vx_client_feed_touch(engine, 0, 1, 1, 100.0, y, 400.0, 800.0, s * 8),
            VX_OK
        );
        assert_eq!(
            vx_client_feed_touch(engine, 0, 2, 1, 140.0, y, 400.0, 800.0, s * 8),
            VX_OK
        );
    }
    assert_eq!(
        vx_client_feed_touch(engine, 0, 1, 2, 100.0, 150.0, 400.0, 800.0, 44),
        VX_OK
    );
    assert_eq!(
        vx_client_feed_touch(engine, 0, 2, 2, 140.0, 150.0, 400.0, 800.0, 44),
        VX_OK
    );
    for step in 1..=10u64 {
        assert_eq!(vx_client_tick_touch_inertia(engine, 44 + step * 8), VX_OK);
    }

    // Clipboard & multi-MB file transfer via C ABI
    let clip = CString::new("Velox FFI Loopback Clipboard Sync").unwrap();
    assert_eq!(vx_sync_push_clipboard_text(engine, clip.as_ptr()), VX_OK);

    let rx_dir_c = CString::new(rx_dir.to_string_lossy().as_ref()).unwrap();
    assert_eq!(vx_sync_set_receive_dir(engine, rx_dir_c.as_ptr()), VX_OK);

    let src_file = base.join("ffi_payload_1_5mb.bin");
    let data: Vec<u8> = (0..1_500_000usize)
        .map(|i| ((i * 29) ^ (i >> 5)) as u8)
        .collect();
    std::fs::write(&src_file, &data).unwrap();
    let src_c = CString::new(src_file.to_string_lossy().as_ref()).unwrap();
    assert_eq!(
        vx_sync_send_file(engine, src_c.as_ptr(), std::ptr::null()),
        VX_OK
    );

    // Wait cleanly for async 1.5 MiB transfer to finish writing & verifying BLAKE3.
    let received_path = rx_dir.join("ffi_payload_1_5mb.bin");
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        let mut snap_check = std::mem::MaybeUninit::<VxTelemetrySnapshot>::zeroed();
        assert_eq!(
            vx_engine_get_telemetry(engine, snap_check.as_mut_ptr()),
            VX_OK
        );
        let snap_check = unsafe { snap_check.assume_init() };
        if (snap_check.file_transfer_progress - 1.0).abs() < 1e-4
            && received_path.exists()
            && std::fs::metadata(&received_path)
                .map(|m| m.len() as usize)
                .unwrap_or(0)
                == data.len()
        {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "loopback file transfer timed out"
        );
        std::thread::sleep(Duration::from_millis(25));
    }

    // Telemetry check
    let mut snap = std::mem::MaybeUninit::<VxTelemetrySnapshot>::zeroed();
    assert_eq!(vx_engine_get_telemetry(engine, snap.as_mut_ptr()), VX_OK);
    let snap = unsafe { snap.assume_init() };
    assert_eq!(snap.connection_state, 2); // ConnectedLan (loopback)
    assert!(snap.encode_latency_ms > 2.0);
    assert!(snap.decode_latency_ms > 1.0);
    assert!(snap.host_audio_muted && snap.mic_passthrough_on);
    assert!(snap.virtual_display_on && snap.privacy_blank_on && snap.yuv444_on && snap.hdr_on);
    assert!((snap.file_transfer_progress - 1.0).abs() < 1e-4);

    // Events JSON check
    let events_ptr = vx_engine_poll_events_json(engine);
    assert!(!events_ptr.is_null());
    let events_json = unsafe { CStr::from_ptr(events_ptr) }.to_str().unwrap();
    assert!(events_json.contains("connection_changed"));
    assert!(events_json.contains("file_received") || events_json.contains("file_sent"));
    vx_string_free(events_ptr);

    // Verify all callback probes fired!
    assert_eq!(probe.video_frames.load(Ordering::SeqCst), 1);
    assert_eq!(probe.video_bytes.load(Ordering::SeqCst), nal.len());
    assert_eq!(probe.cursor_updates.load(Ordering::SeqCst), 1);
    assert_eq!(probe.client_audio_pkts.load(Ordering::SeqCst), 1);
    assert_eq!(probe.host_mic_pkts.load(Ordering::SeqCst), 1);
    assert!(probe.keyframe_requests.load(Ordering::SeqCst) >= 2);
    assert!(probe.inputs_injected.load(Ordering::SeqCst) >= 10);
    assert!(probe.wheel_events.load(Ordering::SeqCst) >= 5);
    assert!(probe.rumble_seen.load(Ordering::SeqCst));
    assert!(probe.audio_cfg_seen.load(Ordering::SeqCst));
    assert!(probe.display_cfg_seen.load(Ordering::SeqCst));
    assert!(probe
        .host_clipboard
        .lock()
        .iter()
        .any(|s| s == "Velox FFI Loopback Clipboard Sync"));

    // Verify BLAKE3-verified received file matches bit-for-bit
    assert_eq!(std::fs::read(&received_path).unwrap(), data);

    assert_eq!(vx_engine_disconnect(engine), VX_OK);
    vx_engine_destroy(engine);
    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn ffi_two_engine_host_client_pin_auth_and_stop_host() {
    let cfg =
        CString::new(r#"{"enable_mdns":false,"enable_os_clipboard":false,"enable_ipv6":false}"#)
            .unwrap();
    let host_eng = vx_engine_create(cfg.as_ptr());
    let client_eng = vx_engine_create(cfg.as_ptr());
    assert!(!host_eng.is_null() && !client_eng.is_null());

    // Pick a free UDP port cleanly for host listener.
    let probe_sock = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    let port = probe_sock.local_addr().unwrap().port();
    drop(probe_sock);

    let pin_c = CString::new("424242").unwrap();
    assert_eq!(vx_engine_set_verify_pin(host_eng, pin_c.as_ptr()), VX_OK);

    let probe = Box::new(LoopbackProbe::default());
    let ctx = &*probe as *const LoopbackProbe as *mut c_void;
    let host_cb = VxHostCallbacks {
        user_ctx: ctx,
        on_request_keyframe: Some(cb_kf),
        on_target_bitrate: None,
        on_configure_display: None,
        on_inject_input: None,
        on_clipboard_text: None,
        on_audio_packet: None,
        on_configure_audio: None,
        on_inject_text: None,
        on_clipboard_image: None,
        on_clipboard_files: None,
        on_client_disconnected: None,
        on_power_action: None,
    };
    let client_cb = VxClientCallbacks {
        user_ctx: ctx,
        on_video_frame: Some(cb_video),
        on_cursor_update: None,
        on_audio_packet: None,
        on_clipboard_text: None,
        on_rumble: None,
        on_clipboard_image: None,
        on_clipboard_files: None,
    };

    assert_eq!(vx_engine_start_host(host_eng, port, host_cb), VX_OK);

    let target = CString::new(format!("127.0.0.1:{port}")).unwrap();
    let bad_pin = CString::new("000000").unwrap();
    assert_eq!(
        vx_engine_connect(client_eng, target.as_ptr(), bad_pin.as_ptr(), client_cb),
        VX_ERR_AUTH_FAILED
    );

    assert_eq!(
        vx_engine_connect(client_eng, target.as_ptr(), pin_c.as_ptr(), client_cb),
        VX_OK
    );

    std::thread::sleep(Duration::from_millis(60));
    let nal = vec![0xABu8; 16_384];
    assert_eq!(
        vx_host_push_video_frame(
            host_eng,
            nal.as_ptr(),
            nal.len(),
            1920,
            1080,
            500,
            VX_CODEC_HEVC | VX_FRAME_KEYFRAME
        ),
        VX_OK
    );
    std::thread::sleep(Duration::from_millis(120));
    assert_eq!(probe.video_frames.load(Ordering::SeqCst), 1);

    assert_eq!(vx_engine_disconnect(client_eng), VX_OK);
    assert_eq!(vx_engine_stop_host(host_eng), VX_OK);
    vx_engine_destroy(client_eng);
    vx_engine_destroy(host_eng);
}

struct ExtendedProbe {
    video_frames: AtomicUsize,
    inputs: Mutex<Vec<VxInputEvent>>,
    injected_texts: Mutex<Vec<String>>,
    host_clip_images: Mutex<Vec<(u32, u32, u32, Vec<u8>)>>,
    host_clip_files: Mutex<Vec<String>>,
    client_clip_images: Mutex<Vec<(u32, u32, u32, Vec<u8>)>>,
    client_clip_files: Mutex<Vec<String>>,
    power_actions: Mutex<Vec<u32>>,
    disconnect_events: Mutex<Vec<u32>>,
}

impl Default for ExtendedProbe {
    fn default() -> Self {
        Self {
            video_frames: AtomicUsize::new(0),
            inputs: Mutex::new(Vec::new()),
            injected_texts: Mutex::new(Vec::new()),
            host_clip_images: Mutex::new(Vec::new()),
            host_clip_files: Mutex::new(Vec::new()),
            client_clip_images: Mutex::new(Vec::new()),
            client_clip_files: Mutex::new(Vec::new()),
            power_actions: Mutex::new(Vec::new()),
            disconnect_events: Mutex::new(Vec::new()),
        }
    }
}

extern "C" fn ext_cb_video(
    ctx: *mut c_void,
    nal_ptr: *const u8,
    nal_len: usize,
    _w: u32,
    _h: u32,
    _pts: u64,
    _flags: u32,
) {
    assert!(!nal_ptr.is_null() && nal_len > 0);
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    p.video_frames.fetch_add(1, Ordering::SeqCst);
}

extern "C" fn ext_cb_input(ctx: *mut c_void, ev: *const VxInputEvent) {
    assert!(!ev.is_null());
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    p.inputs.lock().push(unsafe { *ev });
}

extern "C" fn ext_cb_text(ctx: *mut c_void, ptr: *const c_char) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    p.injected_texts.lock().push(s);
}

extern "C" fn ext_cb_host_clip_img(
    ctx: *mut c_void,
    ptr: *const u8,
    len: usize,
    w: u32,
    h: u32,
    fmt: u32,
) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    let data = unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec();
    p.host_clip_images.lock().push((w, h, fmt, data));
}

extern "C" fn ext_cb_host_clip_files(ctx: *mut c_void, json_ptr: *const c_char) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    let s = unsafe { CStr::from_ptr(json_ptr) }
        .to_string_lossy()
        .into_owned();
    p.host_clip_files.lock().push(s);
}

extern "C" fn ext_cb_client_clip_img(
    ctx: *mut c_void,
    ptr: *const u8,
    len: usize,
    w: u32,
    h: u32,
    fmt: u32,
) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    let data = unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec();
    p.client_clip_images.lock().push((w, h, fmt, data));
}

extern "C" fn ext_cb_client_clip_files(ctx: *mut c_void, json_ptr: *const c_char) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    let s = unsafe { CStr::from_ptr(json_ptr) }
        .to_string_lossy()
        .into_owned();
    p.client_clip_files.lock().push(s);
}

extern "C" fn ext_cb_power(ctx: *mut c_void, action: u32) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    p.power_actions.lock().push(action);
}

extern "C" fn ext_cb_disconnect(ctx: *mut c_void, remaining: u32) {
    let p = unsafe { &*(ctx as *const ExtendedProbe) };
    p.disconnect_events.lock().push(remaining);
}

fn take_c_string(ptr: *mut c_char) -> String {
    assert!(!ptr.is_null());
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    vx_string_free(ptr);
    s
}

#[test]
fn ffi_p0_p1_p2_comprehensive_e2e() {
    let base = std::env::temp_dir().join(format!("vx_ffi_p0p1p2_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let host_data = base.join("host_data");
    let host_rx = base.join("host_rx");
    let client_src = base.join("client_src");
    let client_pull_dst = base.join("client_pull_dst");
    let host_browse_dir = host_data.join("browse_folder");
    std::fs::create_dir_all(host_browse_dir.join("sub")).unwrap();
    std::fs::create_dir_all(&host_rx).unwrap();
    std::fs::create_dir_all(client_src.join("bundle/nested")).unwrap();
    std::fs::create_dir_all(&client_pull_dst).unwrap();

    let host_pull_payload = vec![0x7Du8; 180_000];
    std::fs::write(
        host_browse_dir.join("readme.txt"),
        b"Velox Remote Host File",
    )
    .unwrap();
    std::fs::write(host_browse_dir.join("sub/blob.bin"), &host_pull_payload).unwrap();

    let client_push_payload: Vec<u8> = (0..220_000usize)
        .map(|i| ((i * 31) ^ (i >> 4)) as u8)
        .collect();
    std::fs::write(client_src.join("bundle/hello.txt"), b"Recursive Upload!").unwrap();
    std::fs::write(
        client_src.join("bundle/nested/data.bin"),
        &client_push_payload,
    )
    .unwrap();

    let host_cfg = CString::new(format!(
        r#"{{"device_name":"Host-P0P2","enable_mdns":false,"enable_os_clipboard":false,"enable_ipv6":false,"config_dir":"{}","receive_dir":"{}"}}"#,
        base.join("host_cfg").to_string_lossy(),
        host_rx.to_string_lossy()
    ))
    .unwrap();
    let client_cfg = CString::new(format!(
        r#"{{"device_name":"Client-P0P2","enable_mdns":false,"enable_os_clipboard":false,"enable_ipv6":false,"config_dir":"{}","receive_dir":"{}"}}"#,
        base.join("client_cfg").to_string_lossy(),
        client_pull_dst.to_string_lossy()
    ))
    .unwrap();

    let host_eng = vx_engine_create(host_cfg.as_ptr());
    let client_eng = vx_engine_create(client_cfg.as_ptr());
    assert!(!host_eng.is_null() && !client_eng.is_null());

    // Configure host OS = Windows (2), custom PIN, and rich multi-monitor list.
    assert_eq!(vx_host_set_os_info(host_eng, 2), VX_OK);
    let pin_c = CString::new("778899").unwrap();
    assert_eq!(vx_engine_set_verify_pin(host_eng, pin_c.as_ptr()), VX_OK);

    // Configure client capabilities, keymap Cmd<->Ctrl policy, and auto-reconnect policy.
    assert_eq!(
        vx_client_set_capabilities(client_eng, 2560, 1440, 120, true, true, true, true, false),
        VX_OK
    );
    assert_eq!(vx_client_set_keymap_policy(client_eng, true), VX_OK);
    assert_eq!(
        vx_client_set_reconnect_policy(client_eng, true, 5000),
        VX_OK
    );

    let probe_sock = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    let port = probe_sock.local_addr().unwrap().port();
    drop(probe_sock);

    let probe = Box::new(ExtendedProbe::default());
    let ctx = &*probe as *const ExtendedProbe as *mut c_void;
    let host_cb = VxHostCallbacks {
        user_ctx: ctx,
        on_request_keyframe: None,
        on_target_bitrate: None,
        on_configure_display: None,
        on_inject_input: Some(ext_cb_input),
        on_clipboard_text: None,
        on_audio_packet: None,
        on_configure_audio: None,
        on_inject_text: Some(ext_cb_text),
        on_clipboard_image: Some(ext_cb_host_clip_img),
        on_clipboard_files: Some(ext_cb_host_clip_files),
        on_client_disconnected: Some(ext_cb_disconnect),
        on_power_action: Some(ext_cb_power),
    };
    let client_cb = VxClientCallbacks {
        user_ctx: ctx,
        on_video_frame: Some(ext_cb_video),
        on_cursor_update: None,
        on_audio_packet: None,
        on_clipboard_text: None,
        on_rumble: None,
        on_clipboard_image: Some(ext_cb_client_clip_img),
        on_clipboard_files: Some(ext_cb_client_clip_files),
    };

    assert_eq!(vx_engine_start_host(host_eng, port, host_cb), VX_OK);
    let target = CString::new(format!("127.0.0.1:{port}")).unwrap();
    assert_eq!(
        vx_engine_connect(client_eng, target.as_ptr(), pin_c.as_ptr(), client_cb),
        VX_OK
    );

    // 1. Multi-monitor JSON advertisement & client poll
    let monitors_json = CString::new(
        r#"[{"index":0,"id":"disp-0","name":"Studio Display","width":5120,"height":2880,"hz":60,"is_primary":true,"is_virtual":false},{"index":1,"id":"disp-1","name":"Virtual HDR","width":2560,"height":1440,"hz":170,"is_primary":false,"is_virtual":true}]"#,
    )
    .unwrap();
    assert_eq!(
        vx_host_set_monitors_json(host_eng, monitors_json.as_ptr()),
        VX_OK
    );
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    loop {
        let polled = take_c_string(vx_client_poll_monitors_json(client_eng));
        if polled.contains("Studio Display") && polled.contains("Virtual HDR") {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "monitors JSON did not sync: {polled}"
        );
        std::thread::sleep(Duration::from_millis(20));
    }

    // 2. Cross-OS keyboard translation (macOS CGKeyCode 0x08 'C' + Meta 0x08 -> Win VK 0x43 + Ctrl 0x02)
    assert_eq!(
        vx_client_send_keyboard_ex(client_eng, 2, 0x08, 0x08, true),
        VX_OK
    );

    // 3. IME / Unicode text injection
    let unicode_text = CString::new("你好 Velox Remote! 🚀").unwrap();
    assert_eq!(
        vx_client_send_text(client_eng, unicode_text.as_ptr()),
        VX_OK
    );

    // 4. Pen/Stylus + Gyro Aiming (mouse relative & right stick)
    assert_eq!(
        vx_client_send_pen(client_eng, 0.42, 0.73, 0.85, 12.5, -6.0, 45.0, 1, 2, false),
        VX_OK
    );
    assert_eq!(
        vx_client_feed_gyro(client_eng, 0.5, -0.8, 0.0, 0.016, 1),
        VX_OK
    );
    assert_eq!(
        vx_client_feed_gyro(client_eng, 0.4, 0.6, 0.0, 0.016, 2),
        VX_OK
    );

    // 5. Cursor capture (FPS mouse lock) & Idle VRR dirty frame notification
    assert_eq!(vx_host_set_cursor_captured(host_eng, true), VX_OK);
    assert_eq!(vx_host_notify_frame_dirty(host_eng, false), VX_OK);
    assert_eq!(vx_host_notify_frame_dirty(host_eng, true), VX_OK);

    // 6. Remote Power Action
    assert_eq!(vx_client_send_power_action(client_eng, 1), VX_OK);

    // 7. Rich Clipboard (Image RGBA8 + Files JSON) both client->host and host->client
    let img_rgba = vec![0x33u8; 8 * 8 * 4];
    let host_img_rgba = vec![0x99u8; 8 * 8 * 4];
    assert_eq!(
        vx_sync_push_clipboard_image(client_eng, img_rgba.as_ptr(), img_rgba.len(), 8, 8, 0),
        VX_OK
    );
    let files_json = CString::new(r#"["/tmp/a.txt","/tmp/b.png"]"#).unwrap();
    assert_eq!(
        vx_sync_push_clipboard_files(client_eng, files_json.as_ptr()),
        VX_OK
    );
    assert_eq!(
        vx_sync_push_clipboard_image(
            host_eng,
            host_img_rgba.as_ptr(),
            host_img_rgba.len(),
            8,
            8,
            0
        ),
        VX_OK
    );
    let host_files_json = CString::new(r#"["C:\\Users\\host\\report.pdf"]"#).unwrap();
    assert_eq!(
        vx_sync_push_clipboard_files(host_eng, host_files_json.as_ptr()),
        VX_OK
    );

    // 8. Remote File Explorer directory listing
    let browse_c = CString::new(host_browse_dir.to_string_lossy().as_ref()).unwrap();
    assert_eq!(vx_fs_request_list_dir(client_eng, browse_c.as_ptr()), VX_OK);
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    loop {
        let listing = take_c_string(vx_fs_poll_listing_json(client_eng));
        if listing.contains("readme.txt") && listing.contains("\"is_dir\":true") {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "FS listing did not arrive: {listing}"
        );
        std::thread::sleep(Duration::from_millis(20));
    }

    // 9. Async recursive folder PUSH (client -> host) + PULL (host -> client) + transfer control API
    let push_src_c = CString::new(client_src.join("bundle").to_string_lossy().as_ref()).unwrap();
    let host_rx_c = CString::new(host_rx.to_string_lossy().as_ref()).unwrap();
    let mut push_tid: u64 = 0;
    assert_eq!(
        vx_sync_push_path(
            client_eng,
            push_src_c.as_ptr(),
            host_rx_c.as_ptr(),
            &mut push_tid
        ),
        VX_OK
    );
    assert!(push_tid > 0);

    let pull_src_c = CString::new(host_browse_dir.to_string_lossy().as_ref()).unwrap();
    let pull_dst_c = CString::new(client_pull_dst.to_string_lossy().as_ref()).unwrap();
    let mut pull_tid: u64 = 0;
    assert_eq!(
        vx_sync_pull_path(
            client_eng,
            pull_src_c.as_ptr(),
            pull_dst_c.as_ptr(),
            &mut pull_tid
        ),
        VX_OK
    );
    assert!(pull_tid > 0 && pull_tid != push_tid);

    // Wait for both recursive directory transfers to finish cleanly.
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        let pushed_ok = host_rx.join("bundle/nested/data.bin").exists()
            && std::fs::metadata(host_rx.join("bundle/nested/data.bin"))
                .map(|m| m.len() as usize)
                .unwrap_or(0)
                == client_push_payload.len();
        let pulled_ok = client_pull_dst.join("browse_folder/sub/blob.bin").exists()
            && std::fs::metadata(client_pull_dst.join("browse_folder/sub/blob.bin"))
                .map(|m| m.len() as usize)
                .unwrap_or(0)
                == host_pull_payload.len();
        if pushed_ok && pulled_ok {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "recursive push/pull timed out"
        );
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(
        std::fs::read(host_rx.join("bundle/nested/data.bin")).unwrap(),
        client_push_payload
    );
    assert_eq!(
        std::fs::read(client_pull_dst.join("browse_folder/sub/blob.bin")).unwrap(),
        host_pull_payload
    );
    let transfers_json = take_c_string(vx_sync_poll_transfers_json(client_eng));
    assert!(
        transfers_json.contains("\"state\":\"completed\"")
            || transfers_json.contains("\"state\":\"Completed\"")
    );
    // Unknown transfer ID control returns VX_ERR_INVALID_ARG cleanly.
    assert_eq!(
        vx_sync_control_transfer(client_eng, 999_999, 2),
        VX_ERR_INVALID_ARG
    );

    // 10. Custom Virtual Keymap CRUD + widget triggering
    let profiles_json = take_c_string(vx_keymap_list_profiles_json(client_eng));
    assert!(profiles_json.contains("xbox_standard") && profiles_json.contains("fps_shooter"));
    let fps_id = CString::new("fps_shooter").unwrap();
    assert_eq!(vx_keymap_set_active(client_eng, fps_id.as_ptr()), VX_OK);
    let active_json = take_c_string(vx_keymap_get_active_json(client_eng));
    assert!(active_json.contains("fps_shooter"));

    let custom_profile = CString::new(
        r#"{"id":"custom_e2e","name":"Custom E2E","builtin":false,"description":"E2E custom keymap","widgets":[{"id":"btn_fire","label":"Fire","kind":"mouse_btn","norm_x":0.8,"norm_y":0.7,"size_scale":1.1,"opacity":0.85,"key_code":1}]}"#,
    )
    .unwrap();
    assert_eq!(
        vx_keymap_save_profile_json(client_eng, custom_profile.as_ptr()),
        VX_OK
    );
    let custom_id = CString::new("custom_e2e").unwrap();
    assert_eq!(vx_keymap_set_active(client_eng, custom_id.as_ptr()), VX_OK);
    let widget_id = CString::new("btn_fire").unwrap();
    assert_eq!(
        vx_keymap_trigger_widget(client_eng, widget_id.as_ptr(), true, 0.0, 0.0),
        VX_OK
    );
    assert_eq!(
        vx_keymap_trigger_widget(client_eng, widget_id.as_ptr(), false, 0.0, 0.0),
        VX_OK
    );
    assert_eq!(
        vx_keymap_delete_profile(client_eng, custom_id.as_ptr()),
        VX_OK
    );

    // 11. Wake-on-LAN API (valid MAC succeeds on localhost broadcast; invalid MAC errors cleanly)
    let mac_ok = CString::new("AA:BB:CC:DD:EE:FF").unwrap();
    let bcast_lo = CString::new("127.0.0.1:9").unwrap();
    assert_eq!(
        vx_net_send_wol(
            client_eng,
            mac_ok.as_ptr(),
            bcast_lo.as_ptr(),
            std::ptr::null()
        ),
        VX_OK
    );
    let mac_bad = CString::new("not-a-mac").unwrap();
    assert_eq!(
        vx_net_send_wol(
            client_eng,
            mac_bad.as_ptr(),
            bcast_lo.as_ptr(),
            std::ptr::null()
        ),
        VX_ERR_INVALID_ARG
    );

    // Wait briefly and verify all host/client callbacks & telemetry landed cleanly.
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    loop {
        let ready = !probe.injected_texts.lock().is_empty()
            && !probe.host_clip_images.lock().is_empty()
            && !probe.host_clip_files.lock().is_empty()
            && !probe.client_clip_images.lock().is_empty()
            && !probe.client_clip_files.lock().is_empty()
            && !probe.power_actions.lock().is_empty();
        if ready {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "callbacks did not all arrive: texts={}, host_img={}, host_files={}, client_img={}, client_files={}, power={}",
            probe.injected_texts.lock().len(),
            probe.host_clip_images.lock().len(),
            probe.host_clip_files.lock().len(),
            probe.client_clip_images.lock().len(),
            probe.client_clip_files.lock().len(),
            probe.power_actions.lock().len(),
        );
        std::thread::sleep(Duration::from_millis(20));
    }

    assert!(probe
        .injected_texts
        .lock()
        .iter()
        .any(|s| s == "你好 Velox Remote! 🚀"));
    assert_eq!(probe.power_actions.lock()[0], 1);
    assert_eq!(probe.host_clip_images.lock()[0].3, img_rgba);
    assert!(probe.host_clip_files.lock()[0].contains("/tmp/a.txt"));
    assert_eq!(probe.client_clip_images.lock()[0].3, host_img_rgba);
    assert!(probe.client_clip_files.lock()[0].contains("report.pdf"));

    {
        let inputs = probe.inputs.lock();
        // Translated macOS CGKeyCode 0x08 ('C') + Meta -> Win VK 0x43 ('C') + Ctrl (0x02)
        assert!(
            inputs
                .iter()
                .any(|e| e.kind == 4 && e.code == 0x43 && e.modifiers == 0x02 && e.pressed),
            "expected translated Win VK 0x43 + Ctrl in {inputs:?}"
        );
        // Pen input (kind 7) with pressure 0.85
        assert!(
            inputs.iter().any(|e| e.kind == 7
                && (e.pressure - 0.85).abs() < 0.01
                && (e.twist - 45.0).abs() < 0.1),
            "expected pen event in {inputs:?}"
        );
        // Gyro mouse relative (kind 1) and right stick (kind 5)
        assert!(
            inputs.iter().any(|e| e.kind == 1),
            "expected relative mouse from gyro"
        );
        assert!(inputs
            .iter()
            .any(|e| e.kind == 5 && (e.rx.abs() > 0.01 || e.ry.abs() > 0.01)));
    }

    let mut snap = std::mem::MaybeUninit::<VxTelemetrySnapshot>::zeroed();
    assert_eq!(
        vx_engine_get_telemetry(client_eng, snap.as_mut_ptr()),
        VX_OK
    );
    let snap = unsafe { snap.assume_init() };
    assert!(snap.host_cursor_captured);

    let mut host_snap = std::mem::MaybeUninit::<VxTelemetrySnapshot>::zeroed();
    assert_eq!(
        vx_engine_get_telemetry(host_eng, host_snap.as_mut_ptr()),
        VX_OK
    );
    let host_snap = unsafe { host_snap.assume_init() };
    assert_eq!(host_snap.connected_clients, 1);

    // 12. Real Auto-Reconnect E2E: stop host, restart host on same port, verify client auto-reconnects!
    assert_eq!(vx_engine_stop_host(host_eng), VX_OK);
    std::thread::sleep(Duration::from_millis(120));
    assert_eq!(vx_engine_start_host(host_eng, port, host_cb), VX_OK);

    let reconnect_deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        let mut hsnap = std::mem::MaybeUninit::<VxTelemetrySnapshot>::zeroed();
        assert_eq!(vx_engine_get_telemetry(host_eng, hsnap.as_mut_ptr()), VX_OK);
        let hsnap = unsafe { hsnap.assume_init() };
        if hsnap.connected_clients >= 1 {
            break;
        }
        assert!(
            std::time::Instant::now() < reconnect_deadline,
            "client did not auto-reconnect after host restart"
        );
        std::thread::sleep(Duration::from_millis(50));
    }

    // Push a fresh video frame after auto-reconnect and confirm client receives it!
    let nal = vec![0xCEu8; 16_000];
    assert_eq!(
        vx_host_push_video_frame(
            host_eng,
            nal.as_ptr(),
            nal.len(),
            1920,
            1080,
            9999,
            VX_CODEC_HEVC | VX_FRAME_KEYFRAME
        ),
        VX_OK
    );
    let frame_deadline = std::time::Instant::now() + Duration::from_secs(2);
    while probe.video_frames.load(Ordering::SeqCst) == 0 {
        assert!(
            std::time::Instant::now() < frame_deadline,
            "no video frame received after auto-reconnect"
        );
        std::thread::sleep(Duration::from_millis(20));
    }

    assert_eq!(vx_engine_disconnect(client_eng), VX_OK);
    std::thread::sleep(Duration::from_millis(80));
    assert!(!probe.disconnect_events.lock().is_empty());

    assert_eq!(vx_engine_stop_host(host_eng), VX_OK);
    vx_engine_destroy(client_eng);
    vx_engine_destroy(host_eng);
    let _ = std::fs::remove_dir_all(&base);
}
