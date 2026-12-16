use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::sync::Once;
use std::time::{Duration, Instant};

use bytes::Bytes;
use parking_lot::Mutex;
use vx_input::{
    keyboard_event, pen_event, translate_keyboard_event, GamepadMapper, GyroAimMode,
    GyroAimProcessor, KeyDomain, KeymapPolicy, OsKind, PenPhase, TouchConfig, TouchMode,
    TouchPhase, TouchPhysicsEngine, VirtualKeymapManager,
};
use vx_net::{
    enumerate_local_ips, parse_mac_address, send_local_wol, ClientCallbacks, ConnectPlan,
    HostCallbacks, MdnsDiscovery, NetError, QuicClient, QuicHost, RelayClient, RelayConnectHint,
};
use vx_protocol::{
    ClientCapabilities, InputKind, InputPacket, MonitorInfo, PliReason, RelayRequest,
    RelayResponse, VX_CODEC_AV1, VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_YUV444,
};
use vx_state::{normalize_device_id, EngineConfig, EngineState, SessionEvent};
use vx_sync::{ClipboardBridge, TransferRegistry};

pub const VX_OK: i32 = 0;
pub const VX_ERR_INVALID_ARG: i32 = -1;
pub const VX_ERR_NOT_CONNECTED: i32 = -2;
pub const VX_ERR_AUTH_FAILED: i32 = -3;
pub const VX_ERR_IO: i32 = -4;
pub const VX_ERR_INTERNAL: i32 = -5;
pub const VX_ERR_BUFFER_TOO_SMALL: i32 = -6;
pub const VX_ERR_PANIC: i32 = -99;

static TRACING_INIT: Once = Once::new();

fn init_tracing() {
    TRACING_INIT.call_once(|| {
        // Work around Apple ld-27037.1 Mach-O dylib bug where an odd `nindirectsyms` count
        // places `LC_SYMTAB.stroff` at 4 mod 8 and causes `ld: mis-aligned LINKEDIT string pool`.
        #[cfg(target_os = "macos")]
        {
            extern "C" {
                static optind: i32;
            }
            let _ = unsafe { std::ptr::read_volatile(&optind) };
        }
        let _ = tracing_subscriber::fmt()
            .with_env_filter(
                tracing_subscriber::EnvFilter::try_from_default_env()
                    .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("warn")),
            )
            .try_init();
    });
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VxInputEvent {
    pub kind: u32,
    pub x: f32,
    pub y: f32,
    pub code: u32,
    pub modifiers: u32,
    pub pressed: bool,
    pub gamepad_id: u8,
    pub gamepad_buttons: u32,
    pub lx: f32,
    pub ly: f32,
    pub rx: f32,
    pub ry: f32,
    pub lt: f32,
    pub rt: f32,
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
    pub twist: f32,
    pub tool_flags: u32,
}

impl From<InputPacket> for VxInputEvent {
    fn from(p: InputPacket) -> Self {
        Self {
            kind: p.kind as u32,
            x: p.x,
            y: p.y,
            code: p.code,
            modifiers: p.modifiers,
            pressed: p.pressed,
            gamepad_id: p.gamepad_id,
            gamepad_buttons: p.gamepad_buttons,
            lx: p.lx,
            ly: p.ly,
            rx: p.rx,
            ry: p.ry,
            lt: p.lt,
            rt: p.rt,
            pressure: p.pressure,
            tilt_x: p.tilt_x,
            tilt_y: p.tilt_y,
            twist: p.twist,
            tool_flags: p.tool_flags,
        }
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VxTelemetrySnapshot {
    pub connection_state: u32,
    pub current_fps: f32,
    pub encode_latency_ms: f32,
    pub decode_latency_ms: f32,
    pub network_rtt_ms: f32,
    pub bitrate_mbps: f32,
    pub packet_loss_pct: f32,
    pub fec_recovered_frames: u32,
    pub remote_width: u32,
    pub remote_height: u32,
    pub remote_hz: u32,
    pub active_monitor: u32,
    pub monitor_count: u32,
    pub virtual_display_on: bool,
    pub privacy_blank_on: bool,
    pub yuv444_on: bool,
    pub hdr_on: bool,
    pub file_transfer_progress: f32,
    pub file_transfer_mbps: f32,
    pub host_audio_muted: bool,
    pub mic_passthrough_on: bool,
    pub host_cursor_captured: bool,
    pub connected_clients: u32,
    pub reconnecting: bool,
    pub idle_vrr_active: bool,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VxClientCallbacks {
    pub user_ctx: *mut c_void,
    pub on_video_frame: Option<
        extern "C" fn(
            ctx: *mut c_void,
            nal_ptr: *const u8,
            nal_len: usize,
            width: u32,
            height: u32,
            pts_us: u64,
            flags: u32,
        ),
    >,
    pub on_cursor_update: Option<
        extern "C" fn(
            ctx: *mut c_void,
            norm_x: f32,
            norm_y: f32,
            visible: bool,
            shape_hash: u64,
            width: u32,
            height: u32,
            hot_x: u32,
            hot_y: u32,
            bgra_ptr: *const u8,
            bgra_len: usize,
        ),
    >,
    pub on_audio_packet: Option<
        extern "C" fn(
            ctx: *mut c_void,
            opus_ptr: *const u8,
            opus_len: usize,
            sample_rate: u32,
            channels: u16,
            pts_us: u64,
            is_mic: bool,
        ),
    >,
    pub on_clipboard_text: Option<extern "C" fn(ctx: *mut c_void, utf8_ptr: *const c_char)>,
    pub on_rumble: Option<
        extern "C" fn(
            ctx: *mut c_void,
            gamepad_id: u8,
            low_freq: f32,
            high_freq: f32,
            duration_ms: u32,
        ),
    >,
    pub on_clipboard_image: Option<
        extern "C" fn(
            ctx: *mut c_void,
            data_ptr: *const u8,
            data_len: usize,
            width: u32,
            height: u32,
            format: u32,
        ),
    >,
    pub on_clipboard_files: Option<extern "C" fn(ctx: *mut c_void, paths_json: *const c_char)>,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VxHostCallbacks {
    pub user_ctx: *mut c_void,
    pub on_request_keyframe: Option<extern "C" fn(ctx: *mut c_void)>,
    pub on_target_bitrate:
        Option<extern "C" fn(ctx: *mut c_void, target_kbps: u32, target_fps: u32)>,
    pub on_configure_display: Option<
        extern "C" fn(
            ctx: *mut c_void,
            monitor_idx: u32,
            width: u32,
            height: u32,
            refresh_hz: u32,
            virtual_display: bool,
            privacy_blank: bool,
            yuv444: bool,
            hdr: bool,
        ),
    >,
    pub on_inject_input: Option<extern "C" fn(ctx: *mut c_void, event: *const VxInputEvent)>,
    pub on_clipboard_text: Option<extern "C" fn(ctx: *mut c_void, utf8_ptr: *const c_char)>,
    pub on_audio_packet: Option<
        extern "C" fn(
            ctx: *mut c_void,
            opus_ptr: *const u8,
            opus_len: usize,
            sample_rate: u32,
            channels: u16,
            pts_us: u64,
            is_mic: bool,
        ),
    >,
    pub on_configure_audio: Option<
        extern "C" fn(ctx: *mut c_void, mute_host_speakers: bool, enable_mic_passthrough: bool),
    >,
    pub on_inject_text: Option<extern "C" fn(ctx: *mut c_void, utf8_ptr: *const c_char)>,
    pub on_clipboard_image: Option<
        extern "C" fn(
            ctx: *mut c_void,
            data_ptr: *const u8,
            data_len: usize,
            width: u32,
            height: u32,
            format: u32,
        ),
    >,
    pub on_clipboard_files: Option<extern "C" fn(ctx: *mut c_void, paths_json: *const c_char)>,
    pub on_client_disconnected: Option<extern "C" fn(ctx: *mut c_void, remaining_clients: u32)>,
    pub on_power_action: Option<extern "C" fn(ctx: *mut c_void, power_action: u32)>,
}

#[derive(Clone, Copy)]
struct SendCtx(*mut c_void);
impl SendCtx {
    #[inline]
    fn ptr(self) -> *mut c_void {
        self.0
    }
}
unsafe impl Send for SendCtx {}
unsafe impl Sync for SendCtx {}

pub struct VxEngine {
    runtime: Option<tokio::runtime::Runtime>,
    state: Arc<EngineState>,
    host_clipboard: Arc<ClipboardBridge>,
    client_clipboard: Arc<ClipboardBridge>,
    transfers: Arc<TransferRegistry>,
    mdns: Mutex<Option<MdnsDiscovery>>,
    host: Mutex<Option<Arc<QuicHost>>>,
    client: Arc<Mutex<Option<Arc<QuicClient>>>>,
    reconnect_cancel: Arc<AtomicBool>,
    reconnect_task: Mutex<Option<tokio::task::JoinHandle<()>>>,
    last_relay_presence_poll: Mutex<Instant>,
    touch_engine: Mutex<TouchPhysicsEngine>,
    gamepad_mapper: Mutex<GamepadMapper>,
    gyro_processor: Mutex<GyroAimProcessor>,
    keymap_policy: Mutex<KeymapPolicy>,
    virtual_keymaps: Mutex<VirtualKeymapManager>,
    last_pointer_buttons: Mutex<u32>,
    last_pointer_position: Mutex<(f32, f32)>,
    has_absolute_pointer: AtomicBool,
    held_keys: Mutex<HashMap<u32, (u32, u32)>>,
    held_gamepads: Mutex<HashMap<u8, InputPacket>>,
    held_pen: Mutex<Option<InputPacket>>,
}

impl VxEngine {
    fn rt(&self) -> &tokio::runtime::Runtime {
        self.runtime
            .as_ref()
            .expect("runtime active while engine alive")
    }

    fn cancel_reconnect(&self) {
        self.reconnect_cancel.store(true, Ordering::SeqCst);
        if let Some(h) = self.reconnect_task.lock().take() {
            h.abort();
        }
        self.state.telemetry.set_reconnecting(false);
    }

    fn dispatch_input_packets(&self, packets: Vec<InputPacket>) -> i32 {
        let client_opt = self.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let mut pending_abs: Option<(f32, f32)> = None;
        let send_pending_abs = |position: &mut Option<(f32, f32)>| -> Result<(), NetError> {
            if let Some((x, y)) = position.take() {
                client.send_pointer(x, y, 0, 0.0, 0.0, false)?;
            }
            Ok(())
        };
        for pkt in packets {
            let res = match pkt.kind {
                InputKind::PointerAbs => {
                    pending_abs = Some((pkt.x, pkt.y));
                    *self.last_pointer_position.lock() = (pkt.x, pkt.y);
                    self.has_absolute_pointer.store(true, Ordering::Relaxed);
                    continue;
                }
                InputKind::PointerRel => {
                    self.has_absolute_pointer.store(false, Ordering::Relaxed);
                    send_pending_abs(&mut pending_abs)
                        .and_then(|()| client.send_pointer(pkt.x, pkt.y, 0, 0.0, 0.0, true))
                }
                InputKind::MouseWheel => send_pending_abs(&mut pending_abs)
                    .and_then(|()| client.send_pointer(0.0, 0.0, 0, pkt.x, pkt.y, true)),
                InputKind::MouseButton => {
                    let mut buttons = self.last_pointer_buttons.lock();
                    let previous = *buttons;
                    let next = if pkt.pressed {
                        previous | pkt.code
                    } else {
                        previous & !pkt.code
                    };
                    if next == previous {
                        continue;
                    }
                    *buttons = next;
                    let position = pending_abs.map(|(x, y)| (x, y)).or_else(|| {
                        self.has_absolute_pointer
                            .load(Ordering::Relaxed)
                            .then(|| *self.last_pointer_position.lock())
                    });
                    let (x, y, has_position) =
                        position.map_or((0.0, 0.0, false), |(x, y)| (x, y, true));
                    let result =
                        client.send_pointer_action(x, y, next, 0.0, 0.0, false, has_position);
                    if result.is_err() {
                        *buttons = previous;
                    }
                    drop(buttons);
                    pending_abs = None;
                    result
                }
                InputKind::Keyboard => {
                    let result = send_pending_abs(&mut pending_abs)
                        .and_then(|()| client.send_input_reliable(pkt));
                    if result.is_ok() {
                        let mut keys = self.held_keys.lock();
                        if pkt.pressed {
                            keys.insert(pkt.code, (1, pkt.modifiers));
                        } else {
                            keys.remove(&pkt.code);
                        }
                    }
                    result
                }
                InputKind::Text => send_pending_abs(&mut pending_abs)
                    .and_then(|()| client.send_input_reliable(pkt)),
                InputKind::Gamepad => {
                    let result = client.send_input_reliable(pkt);
                    if result.is_ok() {
                        let mut pads = self.held_gamepads.lock();
                        if pkt.gamepad_buttons == 0
                            && pkt.lx.abs() < 0.001
                            && pkt.ly.abs() < 0.001
                            && pkt.rx.abs() < 0.001
                            && pkt.ry.abs() < 0.001
                            && pkt.lt < 0.001
                            && pkt.rt < 0.001
                        {
                            pads.remove(&pkt.gamepad_id);
                        } else {
                            pads.insert(pkt.gamepad_id, pkt);
                        }
                    }
                    result
                }
                InputKind::Pen => {
                    let result = client.send_input_reliable(pkt);
                    if result.is_ok() {
                        *self.held_pen.lock() = if pkt.pressed { Some(pkt) } else { None };
                    }
                    result
                }
            };
            if let Err(e) = res {
                self.state.set_last_error(e.to_string());
                return map_net_err(&e);
            }
            if pkt.kind == InputKind::PointerAbs {
                *self.last_pointer_position.lock() = (pkt.x, pkt.y);
            }
        }
        if let Err(e) = send_pending_abs(&mut pending_abs) {
            self.state.set_last_error(e.to_string());
            return map_net_err(&e);
        }
        VX_OK
    }

    fn release_client_inputs(&self, client: &QuicClient) {
        let keys = std::mem::take(&mut *self.held_keys.lock());
        for (code, (count, modifiers)) in keys {
            for _ in 0..count {
                let _ = client.send_input_reliable(keyboard_event(code, modifiers, false));
            }
        }

        let buttons = std::mem::take(&mut *self.last_pointer_buttons.lock());
        if buttons != 0 {
            let (x, y) = *self.last_pointer_position.lock();
            let _ = client.send_pointer_action(x, y, 0, 0.0, 0.0, false, true);
        }
        self.has_absolute_pointer.store(false, Ordering::Relaxed);

        let pads = std::mem::take(&mut *self.held_gamepads.lock());
        for (_, previous) in pads {
            let _ = client.send_input_reliable(InputPacket {
                kind: InputKind::Gamepad,
                gamepad_id: previous.gamepad_id,
                ..Default::default()
            });
        }

        if self.held_pen.lock().take().is_some() {
            let _ = client.send_input_reliable(InputPacket {
                kind: InputKind::Pen,
                pressed: false,
                ..Default::default()
            });
        }
    }
}

impl Drop for VxEngine {
    fn drop(&mut self) {
        self.cancel_reconnect();
        if let Some(client) = self.client.lock().take() {
            self.release_client_inputs(&client);
            client.disconnect();
        }
        if let Some(host) = self.host.lock().take() {
            host.shutdown();
        }
        if let Some(mut mdns) = self.mdns.lock().take() {
            mdns.shutdown();
        }
        if let Some(rt) = self.runtime.take() {
            rt.shutdown_timeout(Duration::from_secs(2));
        }
    }
}

fn ffi_guard(f: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(VX_ERR_PANIC)
}

fn map_net_err(err: &NetError) -> i32 {
    match err {
        NetError::AuthFailed(_) => VX_ERR_AUTH_FAILED,
        NetError::NotConnected => VX_ERR_NOT_CONNECTED,
        NetError::Io(_) => VX_ERR_IO,
        _ => VX_ERR_INTERNAL,
    }
}

unsafe fn cstr_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok().map(str::to_string)
}

unsafe fn write_c_string_buf(src: &str, dst: *mut c_char, cap: usize) -> i32 {
    if dst.is_null() || cap == 0 {
        return VX_ERR_INVALID_ARG;
    }
    let bytes = src.as_bytes();
    if bytes.len() + 1 > cap {
        return VX_ERR_BUFFER_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst as *mut u8, bytes.len());
    *dst.add(bytes.len()) = 0;
    VX_OK
}

fn alloc_c_string(s: &str) -> *mut c_char {
    match CString::new(s) {
        Ok(cs) => cs.into_raw(),
        Err(_) => {
            let sanitized = s.replace('\0', "");
            CString::new(sanitized)
                .map(CString::into_raw)
                .unwrap_or(std::ptr::null_mut())
        }
    }
}

fn bridge_host_callbacks(cb: VxHostCallbacks) -> Arc<HostCallbacks> {
    let ctx = SendCtx(cb.user_ctx);
    Arc::new(HostCallbacks {
        on_request_keyframe: cb
            .on_request_keyframe
            .map(|f| -> Arc<dyn Fn() + Send + Sync> {
                Arc::new(move || {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr())));
                })
            }),
        on_target_bitrate: cb
            .on_target_bitrate
            .map(|f| -> Arc<dyn Fn(u32, u32) + Send + Sync> {
                Arc::new(move |kbps, fps| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), kbps, fps)));
                })
            }),
        on_configure_display: cb.on_configure_display.map(
            |f| -> Arc<dyn Fn(u32, u32, u32, u32, bool, bool, bool, bool) + Send + Sync> {
                Arc::new(move |idx, w, h, hz, vd, pb, y444, hdr| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), idx, w, h, hz, vd, pb, y444, hdr)
                    }));
                })
            },
        ),
        on_inject_input: cb
            .on_inject_input
            .map(|f| -> Arc<dyn Fn(InputPacket) + Send + Sync> {
                Arc::new(move |pkt| {
                    let c = ctx;
                    let c_ev = VxInputEvent::from(pkt);
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), &c_ev as *const VxInputEvent)
                    }));
                })
            }),
        on_clipboard_text: cb
            .on_clipboard_text
            .map(|f| -> Arc<dyn Fn(String) + Send + Sync> {
                Arc::new(move |text| {
                    let c = ctx;
                    if let Ok(cs) = CString::new(text.replace('\0', "")) {
                        let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), cs.as_ptr())));
                    }
                })
            }),
        on_audio_packet: cb.on_audio_packet.map(
            |f| -> Arc<dyn Fn(&[u8], u32, u16, u64, bool) + Send + Sync> {
                Arc::new(move |opus, sr, ch, pts, is_mic| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), opus.as_ptr(), opus.len(), sr, ch, pts, is_mic)
                    }));
                })
            },
        ),
        on_configure_audio: cb.on_configure_audio.map(
            |f| -> Arc<dyn Fn(bool, bool) + Send + Sync> {
                Arc::new(move |mute, mic| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), mute, mic)));
                })
            },
        ),
        on_inject_text: cb
            .on_inject_text
            .map(|f| -> Arc<dyn Fn(String) + Send + Sync> {
                Arc::new(move |text| {
                    let c = ctx;
                    if let Ok(cs) = CString::new(text.replace('\0', "")) {
                        let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), cs.as_ptr())));
                    }
                })
            }),
        on_clipboard_image: cb.on_clipboard_image.map(
            |f| -> Arc<dyn Fn(&[u8], u32, u32, u32) + Send + Sync> {
                Arc::new(move |data, w, h, fmt| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), data.as_ptr(), data.len(), w, h, fmt)
                    }));
                })
            },
        ),
        on_clipboard_files: cb.on_clipboard_files.map(
            |f| -> Arc<dyn Fn(Vec<String>) + Send + Sync> {
                Arc::new(move |paths| {
                    let c = ctx;
                    let json = serde_json::to_string(&paths).unwrap_or_else(|_| "[]".into());
                    if let Ok(cs) = CString::new(json) {
                        let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), cs.as_ptr())));
                    }
                })
            },
        ),
        on_client_disconnected: cb.on_client_disconnected.map(
            |f| -> Arc<dyn Fn(u32) + Send + Sync> {
                Arc::new(move |remaining| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), remaining)));
                })
            },
        ),
        on_power_action: cb
            .on_power_action
            .map(|f| -> Arc<dyn Fn(u32) + Send + Sync> {
                Arc::new(move |action| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), action)));
                })
            }),
    })
}

fn bridge_client_callbacks(cb: VxClientCallbacks) -> Arc<ClientCallbacks> {
    let ctx = SendCtx(cb.user_ctx);
    Arc::new(ClientCallbacks {
        on_video_frame: cb.on_video_frame.map(
            |f| -> Arc<dyn Fn(&[u8], u32, u32, u64, u32) + Send + Sync> {
                Arc::new(move |nal, w, h, pts, flags| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), nal.as_ptr(), nal.len(), w, h, pts, flags)
                    }));
                })
            },
        ),
        on_cursor_update: cb.on_cursor_update.map(
            |f| -> Arc<dyn Fn(f32, f32, bool, u64, u32, u32, u32, u32, &[u8]) + Send + Sync> {
                Arc::new(move |x, y, vis, hash, w, h, hx, hy, bgra| {
                    let c = ctx;
                    let ptr = if bgra.is_empty() {
                        std::ptr::null()
                    } else {
                        bgra.as_ptr()
                    };
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), x, y, vis, hash, w, h, hx, hy, ptr, bgra.len())
                    }));
                })
            },
        ),
        on_audio_packet: cb.on_audio_packet.map(
            |f| -> Arc<dyn Fn(&[u8], u32, u16, u64, bool) + Send + Sync> {
                Arc::new(move |opus, sr, ch, pts, is_mic| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), opus.as_ptr(), opus.len(), sr, ch, pts, is_mic)
                    }));
                })
            },
        ),
        on_clipboard_text: cb
            .on_clipboard_text
            .map(|f| -> Arc<dyn Fn(String) + Send + Sync> {
                Arc::new(move |text| {
                    let c = ctx;
                    if let Ok(cs) = CString::new(text.replace('\0', "")) {
                        let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), cs.as_ptr())));
                    }
                })
            }),
        on_rumble: cb
            .on_rumble
            .map(|f| -> Arc<dyn Fn(u8, f32, f32, u32) + Send + Sync> {
                Arc::new(move |pad, lo, hi, dur| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), pad, lo, hi, dur)));
                })
            }),
        on_clipboard_image: cb.on_clipboard_image.map(
            |f| -> Arc<dyn Fn(&[u8], u32, u32, u32) + Send + Sync> {
                Arc::new(move |data, w, h, fmt| {
                    let c = ctx;
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        f(c.ptr(), data.as_ptr(), data.len(), w, h, fmt)
                    }));
                })
            },
        ),
        on_clipboard_files: cb.on_clipboard_files.map(
            |f| -> Arc<dyn Fn(Vec<String>) + Send + Sync> {
                Arc::new(move |paths| {
                    let c = ctx;
                    let json = serde_json::to_string(&paths).unwrap_or_else(|_| "[]".into());
                    if let Ok(cs) = CString::new(json) {
                        let _ = catch_unwind(AssertUnwindSafe(|| f(c.ptr(), cs.as_ptr())));
                    }
                })
            },
        ),
    })
}

async fn build_connect_plan(
    state: &EngineState,
    raw_target: &str,
) -> Result<ConnectPlan, NetError> {
    let trimmed = raw_target.trim();
    if trimmed.is_empty() {
        return Err(NetError::Resolution("empty peer target".into()));
    }
    if let Ok(addr) = trimmed.parse::<SocketAddr>() {
        return Ok(ConnectPlan::direct(addr));
    }

    let digits = normalize_device_id(trimmed);
    if digits.len() == 9
        && trimmed
            .chars()
            .all(|c| c.is_ascii_digit() || c.is_whitespace() || c == '-')
    {
        let mut candidates: Vec<SocketAddr> = Vec::new();
        let mut relay_hint: Option<RelayConnectHint> = None;

        // 1. Collect any local mDNS / cached LAN/IPv6 addresses first.
        if let Some(rec) = state.devices.get(&digits) {
            for ep in &rec.addresses {
                if let Ok(addr) = ep.parse::<SocketAddr>() {
                    if vx_net::is_dialable_ip(addr.ip()) && !candidates.contains(&addr) {
                        candidates.push(addr);
                    }
                }
            }
        }

        // 2. Query vx-relay directory (also triggers coordinated PunchNotify on target host!).
        if let Some(relay_str) = state.relay_server() {
            if let Ok(relay_addr) = resolve_host_port(&relay_str).await {
                let req = RelayRequest::LookupDevice {
                    target_device_id: digits.clone(),
                    requester_device_id: state.identity.device_id(),
                    requester_addrs: enumerate_local_ips()
                        .into_iter()
                        .map(|ip| ip.to_string())
                        .collect(),
                    requester_reflexive_addr: None,
                };
                if let Ok(RelayResponse::LookupResult {
                    found: true,
                    entry: Some(entry),
                    relay_token,
                    relay_udp_port,
                    ..
                }) = RelayClient::send_request(relay_addr, &req, Duration::from_secs(3)).await
                {
                    for cand in entry.local_addrs.iter().chain(entry.reflexive_addr.iter()) {
                        let parsed = cand.parse::<SocketAddr>().ok().or_else(|| {
                            cand.parse::<IpAddr>()
                                .ok()
                                .map(|ip| SocketAddr::new(ip, entry.host_port))
                        });
                        if let Some(a) = parsed {
                            if vx_net::is_dialable_ip(a.ip()) && !candidates.contains(&a) {
                                candidates.push(a);
                            }
                        }
                    }
                    if let Some(tok) = relay_token {
                        relay_hint = Some(RelayConnectHint {
                            relay_udp_addr: SocketAddr::new(relay_addr.ip(), relay_udp_port),
                            relay_token: tok,
                        });
                    }
                }
            }
        }

        candidates.sort_by(|a, b| {
            vx_net::ip_dial_priority(a.ip())
                .cmp(&vx_net::ip_dial_priority(b.ip()))
                .then_with(|| a.to_string().cmp(&b.to_string()))
        });

        if candidates.is_empty() && relay_hint.is_none() {
            return Err(NetError::Resolution(format!(
                "device ID {digits} not found on LAN or relay directory"
            )));
        }

        return Ok(ConnectPlan {
            direct_candidates: candidates,
            expected_host_device_id: Some(digits),
            relay_hint,
            direct_race_timeout: Duration::from_millis(1200),
        });
    }

    let addr = resolve_host_port(trimmed).await?;
    Ok(ConnectPlan::direct(addr))
}

async fn resolve_host_port(host_port: &str) -> Result<SocketAddr, NetError> {
    if let Ok(addr) = host_port.parse::<SocketAddr>() {
        return Ok(addr);
    }
    let mut addrs = tokio::net::lookup_host(host_port)
        .await
        .map_err(|e| NetError::Resolution(format!("DNS lookup failed for {host_port}: {e}")))?;
    addrs
        .next()
        .ok_or_else(|| NetError::Resolution(format!("no addresses resolved for {host_port}")))
}

#[allow(clippy::too_many_arguments)]
fn make_reconnect_hook(
    rt_handle: tokio::runtime::Handle,
    target: String,
    pin: String,
    host_device_id_hint: Option<String>,
    state: Arc<EngineState>,
    clipboard: Arc<ClipboardBridge>,
    transfers: Arc<TransferRegistry>,
    callbacks: Arc<ClientCallbacks>,
    client_slot: Arc<Mutex<Option<Arc<QuicClient>>>>,
    cancel_flag: Arc<AtomicBool>,
) -> Arc<dyn Fn() + Send + Sync> {
    Arc::new(move || {
        let (enabled, max_ms) = state.reconnect_policy();
        if !enabled || cancel_flag.load(Ordering::SeqCst) {
            state
                .telemetry
                .set_connection_state(vx_state::ConnectionState::Disconnected);
            return;
        }
        let target_c = target.clone();
        let pin_c = pin.clone();
        let hint_c = host_device_id_hint.clone();
        let st = Arc::clone(&state);
        let clip = Arc::clone(&clipboard);
        let tr = Arc::clone(&transfers);
        let cb = Arc::clone(&callbacks);
        let slot = Arc::clone(&client_slot);
        let cancel = Arc::clone(&cancel_flag);
        let rt_inner = rt_handle.clone();

        rt_handle.spawn(async move {
            st.telemetry.set_reconnecting(true);
            let started = Instant::now();
            let max_dur = Duration::from_millis(max_ms as u64);
            let backoffs_ms: [u32; 4] = [300, 800, 1500, 3000];
            let mut attempt = 0u32;

            while !cancel.load(Ordering::SeqCst) && started.elapsed() < max_dur {
                let delay_ms = backoffs_ms[(attempt as usize).min(backoffs_ms.len() - 1)];
                attempt += 1;
                st.push_event(SessionEvent::Reconnecting {
                    attempt,
                    delay_ms,
                    peer_target: target_c.clone(),
                    timestamp_ms: std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)
                        .map_or(0, |d| d.as_millis() as u64),
                });

                tokio::time::sleep(Duration::from_millis(delay_ms as u64)).await;
                if cancel.load(Ordering::SeqCst) {
                    break;
                }

                let Ok(mut plan) = build_connect_plan(&st, &target_c).await else {
                    continue;
                };
                if plan.expected_host_device_id.is_none() {
                    plan.expected_host_device_id = hint_c.clone();
                }

                let next_hook = make_reconnect_hook(
                    rt_inner.clone(),
                    target_c.clone(),
                    pin_c.clone(),
                    plan.expected_host_device_id.clone(),
                    Arc::clone(&st),
                    Arc::clone(&clip),
                    Arc::clone(&tr),
                    Arc::clone(&cb),
                    Arc::clone(&slot),
                    Arc::clone(&cancel),
                );

                match QuicClient::connect_plan(
                    plan,
                    &pin_c,
                    Arc::clone(&st),
                    Arc::clone(&clip),
                    Arc::clone(&tr),
                    Arc::clone(&cb),
                    Some(next_hook),
                )
                .await
                {
                    Ok(new_client) => {
                        let _ = new_client.request_keyframe(PliReason::InitialSync);
                        st.telemetry.set_reconnecting(false);
                        *slot.lock() = Some(Arc::new(new_client));
                        return;
                    }
                    Err(NetError::AuthFailed(_)) => break,
                    Err(_) => continue,
                }
            }

            st.telemetry.set_reconnecting(false);
            st.telemetry
                .set_connection_state(vx_state::ConnectionState::Disconnected);
        });
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_create(config_json: *const c_char) -> *mut VxEngine {
    catch_unwind(AssertUnwindSafe(|| {
        init_tracing();
        let cfg = unsafe { cstr_to_string(config_json) }
            .and_then(|s| serde_json::from_str::<EngineConfig>(&s).ok())
            .unwrap_or_default();

        let runtime = match tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .thread_name("vx-core")
            .enable_all()
            .build()
        {
            Ok(rt) => rt,
            Err(_) => return std::ptr::null_mut(),
        };

        let enable_mdns = cfg.enable_mdns.unwrap_or(true);
        let enable_os_clip = cfg.enable_os_clipboard.unwrap_or(true);
        let keymap_path = cfg
            .data_dir
            .as_ref()
            .filter(|s| !s.trim().is_empty())
            .map(|d| PathBuf::from(d).join("keymaps.json"));
        let state = EngineState::new(cfg);

        let mdns = if enable_mdns {
            Some(MdnsDiscovery::start(
                Arc::clone(&state.devices),
                state.identity.device_id(),
            ))
        } else {
            None
        };

        let engine = Box::new(VxEngine {
            runtime: Some(runtime),
            state,
            host_clipboard: Arc::new(ClipboardBridge::new(enable_os_clip)),
            client_clipboard: Arc::new(ClipboardBridge::new(enable_os_clip)),
            transfers: TransferRegistry::new(),
            mdns: Mutex::new(mdns),
            host: Mutex::new(None),
            client: Arc::new(Mutex::new(None)),
            reconnect_cancel: Arc::new(AtomicBool::new(false)),
            reconnect_task: Mutex::new(None),
            last_relay_presence_poll: Mutex::new(Instant::now() - Duration::from_secs(30)),
            touch_engine: Mutex::new(TouchPhysicsEngine::default()),
            gamepad_mapper: Mutex::new(GamepadMapper::default()),
            gyro_processor: Mutex::new(GyroAimProcessor::default()),
            keymap_policy: Mutex::new(KeymapPolicy::default()),
            virtual_keymaps: Mutex::new(VirtualKeymapManager::load_or_default(keymap_path)),
            last_pointer_buttons: Mutex::new(0),
            last_pointer_position: Mutex::new((0.5, 0.5)),
            has_absolute_pointer: AtomicBool::new(false),
            held_keys: Mutex::new(HashMap::new()),
            held_gamepads: Mutex::new(HashMap::new()),
            held_pen: Mutex::new(None),
        });
        Box::into_raw(engine)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_engine_destroy(engine: *mut VxEngine) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !engine.is_null() {
            unsafe {
                let boxed = Box::from_raw(engine);
                if let Some(client) = boxed.client.lock().take() {
                    boxed.release_client_inputs(&client);
                    client.disconnect();
                }
                drop(boxed);
            }
        }
    }));
}

#[no_mangle]
pub extern "C" fn vx_engine_get_local_identity(
    engine: *mut VxEngine,
    out_device_id: *mut c_char,
    id_cap: usize,
    out_verify_pin: *mut c_char,
    pin_cap: usize,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let id = eng.state.identity.device_id();
        let pin = eng.state.identity.verify_pin();
        let r1 = unsafe { write_c_string_buf(&id, out_device_id, id_cap) };
        if r1 != VX_OK {
            return r1;
        }
        unsafe { write_c_string_buf(&pin, out_verify_pin, pin_cap) }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_refresh_verify_pin(
    engine: *mut VxEngine,
    out_verify_pin: *mut c_char,
    pin_cap: usize,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let pin = eng.state.identity.refresh_verify_pin();
        unsafe { write_c_string_buf(&pin, out_verify_pin, pin_cap) }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_set_verify_pin(
    engine: *mut VxEngine,
    custom_pin: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let pin_opt = unsafe { cstr_to_string(custom_pin) };
        let arg = pin_opt.as_deref().filter(|s| !s.trim().is_empty());
        match eng.state.identity.set_verify_pin(arg) {
            Ok(_) => VX_OK,
            Err(e) => {
                eng.state.set_last_error(e);
                VX_ERR_INVALID_ARG
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_trust_device(
    engine: *mut VxEngine,
    device_id: *const c_char,
    trusted: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(id) = (unsafe { cstr_to_string(device_id) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let norm = normalize_device_id(&id);
        if norm.len() != 9 {
            eng.state.set_last_error("device_id must contain 9 digits");
            return VX_ERR_INVALID_ARG;
        }
        eng.state.identity.set_trusted(&norm, trusted);
        eng.state.devices.set_trusted(&norm, trusted);
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_set_relay_server(
    engine: *mut VxEngine,
    relay_addr: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let addr = unsafe { cstr_to_string(relay_addr) };
        eng.state.set_relay_server(addr);
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_poll_devices_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("[]");
        };

        // Trigger non-blocking background WAN presence refresh from vx-relay at most every 5s.
        if let Some(relay_str) = eng.state.relay_server() {
            let should_refresh = {
                let mut last = eng.last_relay_presence_poll.lock();
                if last.elapsed() >= Duration::from_secs(5) {
                    *last = Instant::now();
                    true
                } else {
                    false
                }
            };
            if should_refresh {
                let st = Arc::clone(&eng.state);
                eng.rt().spawn(async move {
                    if let Ok(addr) = resolve_host_port(&relay_str).await {
                        if let Ok(RelayResponse::OnlineDevices(entries)) =
                            RelayClient::send_request(
                                addr,
                                &RelayRequest::ListOnlineDevices,
                                Duration::from_secs(2),
                            )
                            .await
                        {
                            st.devices
                                .merge_relay_presence(&st.identity.device_id(), &entries);
                        }
                    }
                });
            }
        }

        let json = eng.state.devices.to_json_string();
        alloc_c_string(&json)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_engine_poll_events_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("[]");
        };
        let json = eng.state.drain_events_json();
        alloc_c_string(&json)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_engine_get_last_error(
    engine: *mut VxEngine,
    out_buf: *mut c_char,
    cap: usize,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let msg = eng.state.last_error();
        unsafe { write_c_string_buf(&msg, out_buf, cap) }
    })
}

#[no_mangle]
pub extern "C" fn vx_string_free(str_ptr: *mut c_char) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !str_ptr.is_null() {
            unsafe {
                drop(CString::from_raw(str_ptr));
            }
        }
    }));
}

#[no_mangle]
pub extern "C" fn vx_engine_start_host(
    engine: *mut VxEngine,
    port: u16,
    callbacks: VxHostCallbacks,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if let Some(prev) = eng.host.lock().take() {
            eng.rt().block_on(prev.shutdown_and_release());
        }

        let use_v6 = eng.state.config.enable_ipv6.unwrap_or(true);
        let bind_addr = if use_v6 {
            SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), port)
        } else {
            SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), port)
        };
        let host_cb = bridge_host_callbacks(callbacks);

        let started = eng.rt().block_on(async {
            QuicHost::start_with_transfers(
                bind_addr,
                Arc::clone(&eng.state),
                Arc::clone(&eng.host_clipboard),
                Arc::clone(&eng.transfers),
                host_cb,
            )
        });

        match started {
            Ok(host) => {
                let bound_port = host.local_addr().port();
                let caps = VX_CODEC_HEVC | VX_CODEC_AV1 | VX_FRAME_YUV444 | VX_FRAME_HDR10;
                if let Some(ref mut mdns) = *eng.mdns.lock() {
                    mdns.advertise_host(
                        &eng.state.identity.device_id(),
                        &eng.state.identity.device_name(),
                        &eng.state.identity.os_kind(),
                        bound_port,
                        caps,
                    );
                }

                let host_arc = Arc::new(host);

                // Attach persistent vx-relay signaling + 25s heartbeat + STUN + PunchNotify + WOL!
                if let Some(relay_str) = eng.state.relay_server() {
                    let host_c = Arc::clone(&host_arc);
                    eng.rt().spawn(async move {
                        if let Ok(relay_addr) = resolve_host_port(&relay_str).await {
                            host_c.attach_relay_signaling(relay_addr, Vec::new());
                        }
                    });
                }

                *eng.host.lock() = Some(host_arc);
                VX_OK
            }
            Err(e) => {
                eng.state.push_error(map_net_err(&e), e.to_string());
                map_net_err(&e)
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_stop_host(engine: *mut VxEngine) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if let Some(ref mut mdns) = *eng.mdns.lock() {
            mdns.unadvertise_host();
        }
        if let Some(host) = eng.host.lock().take() {
            eng.rt().block_on(host.shutdown_and_release());
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_connect(
    engine: *mut VxEngine,
    peer_target: *const c_char,
    verify_pin: *const c_char,
    callbacks: VxClientCallbacks,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(target) = (unsafe { cstr_to_string(peer_target) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let pin = unsafe { cstr_to_string(verify_pin) }.unwrap_or_default();

        eng.cancel_reconnect();
        if let Some(prev) = eng.client.lock().take() {
            eng.release_client_inputs(&prev);
            prev.disconnect();
        }
        *eng.last_pointer_buttons.lock() = 0;
        eng.has_absolute_pointer.store(false, Ordering::Relaxed);

        eng.reconnect_cancel.store(false, Ordering::SeqCst);
        let client_cb = bridge_client_callbacks(callbacks);
        let rt_handle = eng.rt().handle().clone();

        let res = eng.rt().block_on(async {
            let plan = build_connect_plan(&eng.state, &target).await?;
            let drop_hook = make_reconnect_hook(
                rt_handle,
                target.clone(),
                pin.clone(),
                plan.expected_host_device_id.clone(),
                Arc::clone(&eng.state),
                Arc::clone(&eng.client_clipboard),
                Arc::clone(&eng.transfers),
                Arc::clone(&client_cb),
                Arc::clone(&eng.client),
                Arc::clone(&eng.reconnect_cancel),
            );
            QuicClient::connect_plan(
                plan,
                &pin,
                Arc::clone(&eng.state),
                Arc::clone(&eng.client_clipboard),
                Arc::clone(&eng.transfers),
                client_cb,
                Some(drop_hook),
            )
            .await
        });

        match res {
            Ok(client) => {
                let snap = eng.state.telemetry.snapshot();
                eng.touch_engine
                    .lock()
                    .set_remote_dimensions(snap.remote_width, snap.remote_height);
                *eng.client.lock() = Some(Arc::new(client));
                VX_OK
            }
            Err(e) => {
                let code = map_net_err(&e);
                eng.state.push_error(code, e.to_string());
                code
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_start_loopback(
    engine: *mut VxEngine,
    width: u32,
    height: u32,
    hz: u32,
    host_cb: VxHostCallbacks,
    client_cb: VxClientCallbacks,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.cancel_reconnect();
        if let Some(prev) = eng.client.lock().take() {
            eng.release_client_inputs(&prev);
            prev.disconnect();
        }
        *eng.last_pointer_buttons.lock() = 0;
        eng.has_absolute_pointer.store(false, Ordering::Relaxed);
        if let Some(prev) = eng.host.lock().take() {
            eng.rt().block_on(prev.shutdown_and_release());
        }

        eng.state.telemetry.set_display_config(
            1,
            0,
            width.max(320),
            height.max(240),
            hz.clamp(30, 240),
            false,
            false,
            false,
            false,
        );
        eng.touch_engine
            .lock()
            .set_remote_dimensions(width.max(320), height.max(240));

        let hcb = bridge_host_callbacks(host_cb);
        let ccb = bridge_client_callbacks(client_cb);
        let pin = eng.state.identity.verify_pin();

        let res = eng.rt().block_on(async {
            let host = QuicHost::start_with_transfers(
                SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
                Arc::clone(&eng.state),
                Arc::clone(&eng.host_clipboard),
                Arc::clone(&eng.transfers),
                hcb,
            )?;
            let addr = host.local_addr();
            let client = QuicClient::connect_plan(
                ConnectPlan::direct(addr),
                &pin,
                Arc::clone(&eng.state),
                Arc::clone(&eng.client_clipboard),
                Arc::clone(&eng.transfers),
                ccb,
                None,
            )
            .await?;
            for _ in 0..40 {
                if host.is_peer_connected() {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            Ok::<(QuicHost, QuicClient), NetError>((host, client))
        });

        match res {
            Ok((host, client)) => {
                *eng.host.lock() = Some(Arc::new(host));
                *eng.client.lock() = Some(Arc::new(client));
                VX_OK
            }
            Err(e) => {
                let code = map_net_err(&e);
                eng.state.push_error(code, e.to_string());
                code
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_engine_disconnect(engine: *mut VxEngine) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.cancel_reconnect();
        if let Some(client) = eng.client.lock().take() {
            eng.release_client_inputs(&client);
            client.disconnect();
        }
        if let Some(host) = eng.host.lock().take() {
            eng.rt().block_on(host.shutdown_and_release());
        }
        eng.touch_engine.lock().reset();
        eng.gyro_processor.lock().reset();
        *eng.last_pointer_buttons.lock() = 0;
        *eng.last_pointer_position.lock() = (0.5, 0.5);
        eng.has_absolute_pointer.store(false, Ordering::Relaxed);
        eng.state.telemetry.reset_session();
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_push_video_frame(
    engine: *mut VxEngine,
    nal_ptr: *const u8,
    nal_len: usize,
    width: u32,
    height: u32,
    pts_us: u64,
    flags: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if nal_ptr.is_null() || nal_len == 0 {
            return VX_ERR_INVALID_ARG;
        }
        let host_opt = eng.host.lock().clone();
        let Some(host) = host_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let slice = unsafe { std::slice::from_raw_parts(nal_ptr, nal_len) };
        match host.push_video_frame(Bytes::copy_from_slice(slice), width, height, pts_us, flags) {
            Ok(()) => VX_OK,
            Err(e) => map_net_err(&e),
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_host_push_cursor(
    engine: *mut VxEngine,
    norm_x: f32,
    norm_y: f32,
    visible: bool,
    shape_hash: u64,
    width: u32,
    height: u32,
    hot_x: u32,
    hot_y: u32,
    bgra_ptr: *const u8,
    bgra_len: usize,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let host_opt = eng.host.lock().clone();
        let Some(host) = host_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let bgra = if bgra_ptr.is_null() || bgra_len == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(bgra_ptr, bgra_len) }
        };
        match host.push_cursor(
            norm_x, norm_y, visible, shape_hash, width, height, hot_x, hot_y, bgra,
        ) {
            Ok(()) => VX_OK,
            Err(e) => map_net_err(&e),
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_push_audio_packet(
    engine: *mut VxEngine,
    opus_ptr: *const u8,
    opus_len: usize,
    sample_rate: u32,
    channels: u16,
    pts_us: u64,
    is_mic: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if opus_ptr.is_null() || opus_len == 0 {
            return VX_ERR_INVALID_ARG;
        }
        let opus = unsafe { std::slice::from_raw_parts(opus_ptr, opus_len) };
        if is_mic {
            let client_opt = eng.client.lock().clone();
            let Some(client) = client_opt else {
                return VX_ERR_NOT_CONNECTED;
            };
            client
                .push_mic_audio(opus, sample_rate, channels, pts_us)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK)
        } else {
            let host_opt = eng.host.lock().clone();
            let Some(host) = host_opt else {
                return VX_ERR_NOT_CONNECTED;
            };
            host.push_audio_packet(opus, sample_rate, channels, pts_us, false)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK)
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_host_set_monitors(
    engine: *mut VxEngine,
    monitor_count: u32,
    active_monitor: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.state
            .telemetry
            .set_monitors(monitor_count, active_monitor);
        if let Some(host) = eng.host.lock().clone() {
            let _ = host.notify_display_state();
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_set_monitors_json(
    engine: *mut VxEngine,
    monitors_json: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(json) = (unsafe { cstr_to_string(monitors_json) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let monitors: Vec<MonitorInfo> = match serde_json::from_str(&json) {
            Ok(m) => m,
            Err(e) => {
                eng.state
                    .set_last_error(format!("invalid monitors_json: {e}"));
                return VX_ERR_INVALID_ARG;
            }
        };
        if let Some(host) = eng.host.lock().clone() {
            let _ = host.notify_monitors(monitors);
        } else {
            eng.state.set_monitors_list(monitors);
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_set_os_info(engine: *mut VxEngine, host_os: u32) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.state.set_local_os_code(host_os);
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_set_cursor_captured(engine: *mut VxEngine, captured: bool) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if let Some(host) = eng.host.lock().clone() {
            let _ = host.set_cursor_captured(captured);
        } else {
            eng.state.telemetry.set_host_cursor_captured(captured);
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_notify_frame_dirty(
    engine: *mut VxEngine,
    has_visual_change: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if let Some(host) = eng.host.lock().clone() {
            host.notify_frame_dirty(has_visual_change);
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_host_send_rumble(
    engine: *mut VxEngine,
    gamepad_id: u8,
    low_freq: f32,
    high_freq: f32,
    duration_ms: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let host_opt = eng.host.lock().clone();
        let Some(host) = host_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        host.send_rumble(gamepad_id, low_freq, high_freq, duration_ms)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_host_report_encode_latency(engine: *mut VxEngine, encode_ms: f32) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(eng) = unsafe { engine.as_ref() } {
            eng.state.telemetry.record_encode_latency_ms(encode_ms);
        }
    }));
}

#[no_mangle]
pub extern "C" fn vx_client_send_pointer(
    engine: *mut VxEngine,
    x: f32,
    y: f32,
    button_mask: u32,
    wheel_x: f32,
    wheel_y: f32,
    is_relative: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };

        let mut buttons = eng.last_pointer_buttons.lock();
        let prev = *buttons;
        let button_transition = prev != button_mask;
        let reliable_relative_position =
            button_transition && is_relative && (x.abs() > 1e-4 || y.abs() > 1e-4);
        if !is_relative {
            *eng.last_pointer_position.lock() = (x, y);
        }
        eng.has_absolute_pointer
            .store(!is_relative, Ordering::Relaxed);
        if button_transition {
            if let Err(e) =
                client.send_pointer_action(x, y, button_mask, 0.0, 0.0, is_relative, !is_relative)
            {
                return map_net_err(&e);
            }
            *buttons = button_mask;
        }
        drop(buttons);

        client
            .send_pointer(
                if reliable_relative_position { 0.0 } else { x },
                if reliable_relative_position { 0.0 } else { y },
                button_mask,
                wheel_x,
                wheel_y,
                is_relative,
            )
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_keyboard(
    engine: *mut VxEngine,
    key_code: u32,
    modifiers: u32,
    pressed: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_os = OsKind::from(eng.state.local_os_code());
        let domain = if key_code >= 2000 {
            KeyDomain::Ohos
        } else {
            client_os.native_key_domain()
        };
        vx_client_send_keyboard_ex(engine, domain as u32, key_code, modifiers, pressed)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_keyboard_ex(
    engine: *mut VxEngine,
    key_domain: u32,
    key_code: u32,
    modifiers: u32,
    pressed: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let client_os = OsKind::from(eng.state.local_os_code());
        let host_os = OsKind::from(eng.state.remote_host_os_code());
        let policy = *eng.keymap_policy.lock();
        let translated = translate_keyboard_event(
            KeyDomain::from(key_domain),
            key_code,
            modifiers,
            client_os,
            host_os,
            policy,
        );
        let result = client.send_input_reliable(keyboard_event(
            translated.target_code,
            translated.target_modifiers,
            pressed,
        ));
        if result.is_ok() {
            let mut keys = eng.held_keys.lock();
            if pressed {
                keys.insert(translated.target_code, (1, translated.target_modifiers));
            } else {
                keys.remove(&translated.target_code);
            }
        }
        result.map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_set_keymap_policy(
    engine: *mut VxEngine,
    auto_swap_cmd_ctrl: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.keymap_policy.lock().auto_swap_cmd_ctrl = auto_swap_cmd_ctrl;
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_text(engine: *mut VxEngine, utf8_text: *const c_char) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(text) = (unsafe { cstr_to_string(utf8_text) }) else {
            return VX_ERR_INVALID_ARG;
        };
        if text.is_empty() {
            return VX_OK;
        }
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        client
            .send_text(text)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_combo_keys(
    engine: *mut VxEngine,
    key_codes: *const u32,
    count: usize,
    modifiers: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if key_codes.is_null() || count == 0 || count > 16 {
            return VX_ERR_INVALID_ARG;
        }
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let slice = unsafe { std::slice::from_raw_parts(key_codes, count) };
        let client_os = OsKind::from(eng.state.local_os_code());
        let host_os = OsKind::from(eng.state.remote_host_os_code());
        let policy = *eng.keymap_policy.lock();
        let translated = slice
            .iter()
            .map(|&code| {
                translate_keyboard_event(
                    KeyDomain::WinVk,
                    code,
                    modifiers,
                    client_os,
                    host_os,
                    policy,
                )
            })
            .collect::<Vec<_>>();
        let target_codes = translated.iter().map(|key| key.target_code).collect();
        let target_modifiers = translated
            .first()
            .map_or(modifiers, |key| key.target_modifiers);
        client
            .send_combo_keys(target_codes, target_modifiers)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_gamepad(
    engine: *mut VxEngine,
    pad_id: u8,
    buttons: u32,
    lx: f32,
    ly: f32,
    rx: f32,
    ry: f32,
    lt: f32,
    rt: f32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let pkt = eng
            .gamepad_mapper
            .lock()
            .update(pad_id, buttons, lx, ly, rx, ry, lt, rt);
        let result = client.send_input_reliable(pkt);
        if result.is_ok() {
            let mut pads = eng.held_gamepads.lock();
            if buttons == 0
                && lx.abs() < 0.001
                && ly.abs() < 0.001
                && rx.abs() < 0.001
                && ry.abs() < 0.001
                && lt < 0.001
                && rt < 0.001
            {
                pads.remove(&pad_id);
            } else {
                pads.insert(pad_id, pkt);
            }
        }
        result.map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_pen(
    engine: *mut VxEngine,
    norm_x: f32,
    norm_y: f32,
    pressure: f32,
    tilt_x: f32,
    tilt_y: f32,
    twist: f32,
    buttons: u32,
    phase: u32,
    is_eraser: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let pkt = pen_event(
            norm_x,
            norm_y,
            pressure,
            tilt_x,
            tilt_y,
            twist,
            buttons,
            PenPhase::from(phase),
            is_eraser,
        );
        eng.dispatch_input_packets(vec![pkt])
    })
}

#[no_mangle]
pub extern "C" fn vx_client_feed_gyro(
    engine: *mut VxEngine,
    pitch_rate: f32,
    yaw_rate: f32,
    roll_rate: f32,
    dt_sec: f32,
    mode: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let maybe_pkt = eng.gyro_processor.lock().feed(
            pitch_rate,
            yaw_rate,
            roll_rate,
            dt_sec,
            GyroAimMode::from(mode),
        );
        match maybe_pkt {
            Some(pkt) => eng.dispatch_input_packets(vec![pkt]),
            None => VX_OK,
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_client_feed_touch(
    engine: *mut VxEngine,
    touch_mode: u32,
    pointer_id: i32,
    phase: i32,
    x: f32,
    y: f32,
    view_w: f32,
    view_h: f32,
    timestamp_ms: u64,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let snap = eng.state.telemetry.snapshot();
        let packets = {
            let mut touch = eng.touch_engine.lock();
            if snap.remote_width > 0 && snap.remote_height > 0 {
                touch.set_remote_dimensions(snap.remote_width, snap.remote_height);
            }
            touch.feed_touch(
                TouchMode::from(touch_mode),
                pointer_id,
                TouchPhase::from(phase),
                x,
                y,
                view_w,
                view_h,
                timestamp_ms,
            )
        };
        if packets.is_empty() {
            return VX_OK;
        }
        eng.dispatch_input_packets(packets)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_tick_touch_inertia(engine: *mut VxEngine, timestamp_ms: u64) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let packets = eng.touch_engine.lock().tick_inertia(timestamp_ms);
        if packets.is_empty() {
            return VX_OK;
        }
        eng.dispatch_input_packets(packets)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_set_touch_config(
    engine: *mut VxEngine,
    sensitivity: f32,
    scroll_speed: f32,
    inertia_decay: f32,
    natural_scroll: bool,
    tap_to_click: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let mut touch = eng.touch_engine.lock();
        let mut cfg: TouchConfig = touch.config();
        cfg.sensitivity = sensitivity;
        cfg.scroll_speed = scroll_speed;
        cfg.inertia_decay_rate = inertia_decay;
        cfg.natural_scroll = natural_scroll;
        cfg.tap_to_click = tap_to_click;
        touch.set_config(cfg);
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_configure_display(
    engine: *mut VxEngine,
    monitor_idx: u32,
    width: u32,
    height: u32,
    refresh_hz: u32,
    virtual_display: bool,
    privacy_blank: bool,
    yuv444: bool,
    hdr: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let caps = eng.state.client_capabilities();
        let eff_y444 = yuv444 && caps.supports_yuv444;
        let eff_hdr = hdr && caps.supports_hdr;
        eng.touch_engine.lock().set_remote_dimensions(width, height);
        client
            .configure_display(
                monitor_idx,
                width,
                height,
                refresh_hz,
                virtual_display,
                privacy_blank,
                eff_y444,
                eff_hdr,
            )
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_configure_audio(
    engine: *mut VxEngine,
    mute_host_speakers: bool,
    enable_mic_passthrough: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        client
            .configure_audio(mute_host_speakers, enable_mic_passthrough)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_request_keyframe(engine: *mut VxEngine) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        client
            .request_keyframe(PliReason::DecoderReset)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_client_set_capabilities(
    engine: *mut VxEngine,
    native_width: u32,
    native_height: u32,
    native_hz: u32,
    supports_yuv444: bool,
    supports_av1: bool,
    supports_hdr: bool,
    auto_match_resolution: bool,
    view_only: bool,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.state.set_client_capabilities(ClientCapabilities {
            native_width,
            native_height,
            native_hz,
            supports_yuv444,
            supports_av1,
            supports_hdr,
            auto_match_resolution,
            view_only,
        });
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_set_reconnect_policy(
    engine: *mut VxEngine,
    enabled: bool,
    max_duration_ms: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        eng.state.set_reconnect_policy(enabled, max_duration_ms);
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_poll_monitors_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("[]");
        };
        alloc_c_string(&eng.state.monitors_json())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_net_send_wol(
    engine: *mut VxEngine,
    mac_address: *const c_char,
    broadcast_addr: *const c_char,
    via_relay_peer_id: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(mac) = (unsafe { cstr_to_string(mac_address) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let bcast = unsafe { cstr_to_string(broadcast_addr) }.filter(|s| !s.trim().is_empty());
        let via_peer =
            unsafe { cstr_to_string(via_relay_peer_id) }.filter(|s| !s.trim().is_empty());

        // Validate MAC upfront so malformed addresses cleanly return VX_ERR_INVALID_ARG.
        if let Err(e) = parse_mac_address(&mac) {
            eng.state.set_last_error(e.to_string());
            return VX_ERR_INVALID_ARG;
        }
        // Broadcast locally immediately
        if let Err(e) = send_local_wol(&mac, bcast.as_deref()) {
            eng.state.set_last_error(e.to_string());
            return map_net_err(&e);
        }

        // Optionally dispatch via vx-relay to an online peer on the remote LAN!
        if let (Some(peer_id), Some(relay_str)) = (via_peer, eng.state.relay_server()) {
            let _ = eng.rt().block_on(async {
                if let Ok(relay_addr) = resolve_host_port(&relay_str).await {
                    let _ = RelayClient::send_request(
                        relay_addr,
                        &RelayRequest::SendWolRelay {
                            via_peer_device_id: peer_id,
                            mac_address: mac,
                            broadcast_addr: bcast,
                        },
                        Duration::from_secs(3),
                    )
                    .await;
                }
            });
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_send_power_action(engine: *mut VxEngine, power_action: u32) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if !(1..=4).contains(&power_action) {
            return VX_ERR_INVALID_ARG;
        }
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        client
            .send_power_action(power_action)
            .map_or_else(|e| map_net_err(&e), |()| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_keymap_list_profiles_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("[]");
        };
        alloc_c_string(&eng.virtual_keymaps.lock().list_profiles_json())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_keymap_get_active_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("{}");
        };
        alloc_c_string(&eng.virtual_keymaps.lock().active_profile_json())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_keymap_set_active(engine: *mut VxEngine, profile_id: *const c_char) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(id) = (unsafe { cstr_to_string(profile_id) }) else {
            return VX_ERR_INVALID_ARG;
        };
        match eng.virtual_keymaps.lock().set_active(&id) {
            Ok(()) => VX_OK,
            Err(e) => {
                eng.state.set_last_error(e);
                VX_ERR_INVALID_ARG
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_keymap_save_profile_json(
    engine: *mut VxEngine,
    profile_json: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(json) = (unsafe { cstr_to_string(profile_json) }) else {
            return VX_ERR_INVALID_ARG;
        };
        match eng.virtual_keymaps.lock().save_profile_json(&json) {
            Ok(_) => VX_OK,
            Err(e) => {
                eng.state.set_last_error(e);
                VX_ERR_INVALID_ARG
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_keymap_delete_profile(
    engine: *mut VxEngine,
    profile_id: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(id) = (unsafe { cstr_to_string(profile_id) }) else {
            return VX_ERR_INVALID_ARG;
        };
        match eng.virtual_keymaps.lock().delete_profile(&id) {
            Ok(()) => VX_OK,
            Err(e) => {
                eng.state.set_last_error(e);
                VX_ERR_INVALID_ARG
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_keymap_trigger_widget(
    engine: *mut VxEngine,
    widget_id: *const c_char,
    pressed: bool,
    axis_x: f32,
    axis_y: f32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(wid) = (unsafe { cstr_to_string(widget_id) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let host_os = OsKind::from(eng.state.remote_host_os_code());
        let policy = *eng.keymap_policy.lock();
        let packets = match eng
            .virtual_keymaps
            .lock()
            .trigger_widget(&wid, pressed, axis_x, axis_y, host_os, policy)
        {
            Ok(pkts) => pkts,
            Err(e) => {
                eng.state.set_last_error(e);
                return VX_ERR_INVALID_ARG;
            }
        };
        if packets.is_empty() {
            return VX_OK;
        }
        eng.dispatch_input_packets(packets)
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_push_clipboard_text(
    engine: *mut VxEngine,
    utf8_text: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(text) = (unsafe { cstr_to_string(utf8_text) }) else {
            return VX_ERR_INVALID_ARG;
        };

        if let Some(client) = eng.client.lock().clone() {
            return client
                .push_clipboard_text(&text)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        if let Some(host) = eng.host.lock().clone() {
            return host
                .push_clipboard_text(&text)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        VX_ERR_NOT_CONNECTED
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_push_clipboard_image(
    engine: *mut VxEngine,
    data_ptr: *const u8,
    data_len: usize,
    width: u32,
    height: u32,
    format: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if data_ptr.is_null() || data_len == 0 {
            return VX_ERR_INVALID_ARG;
        }
        let slice = unsafe { std::slice::from_raw_parts(data_ptr, data_len) };
        if let Some(client) = eng.client.lock().clone() {
            return client
                .push_clipboard_image(slice, width, height, format)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        if let Some(host) = eng.host.lock().clone() {
            return host
                .push_clipboard_image(slice, width, height, format)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        VX_ERR_NOT_CONNECTED
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_push_clipboard_files(
    engine: *mut VxEngine,
    remote_paths_json: *const c_char,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(json) = (unsafe { cstr_to_string(remote_paths_json) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let paths: Vec<String> = match serde_json::from_str(&json) {
            Ok(p) => p,
            Err(e) => {
                eng.state.set_last_error(format!("invalid paths json: {e}"));
                return VX_ERR_INVALID_ARG;
            }
        };
        if let Some(client) = eng.client.lock().clone() {
            return client
                .push_clipboard_files(paths)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        if let Some(host) = eng.host.lock().clone() {
            return host
                .push_clipboard_files(paths)
                .map_or_else(|e| map_net_err(&e), |()| VX_OK);
        }
        VX_ERR_NOT_CONNECTED
    })
}

#[no_mangle]
pub extern "C" fn vx_fs_request_list_dir(engine: *mut VxEngine, remote_path: *const c_char) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let path = unsafe { cstr_to_string(remote_path) }.unwrap_or_default();
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        client
            .request_list_dir(path)
            .map_or_else(|e| map_net_err(&e), |_| VX_OK)
    })
}

#[no_mangle]
pub extern "C" fn vx_fs_poll_listing_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("{}");
        };
        alloc_c_string(&eng.state.latest_fs_listing_json())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_sync_send_file(
    engine: *mut VxEngine,
    file_path: *const c_char,
    save_dir: *const c_char,
) -> i32 {
    vx_sync_push_path(engine, file_path, save_dir, std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_sync_push_path(
    engine: *mut VxEngine,
    local_path: *const c_char,
    remote_save_dir: *const c_char,
    out_transfer_id: *mut u64,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(path_str) = (unsafe { cstr_to_string(local_path) }) else {
            return VX_ERR_INVALID_ARG;
        };
        let save_hint = unsafe { cstr_to_string(remote_save_dir) };
        let path = PathBuf::from(&path_str);
        if !path.exists() {
            eng.state
                .push_error(VX_ERR_INVALID_ARG, format!("path not found: {path_str}"));
            return VX_ERR_INVALID_ARG;
        }

        let _enter = eng.rt().enter();
        if let Some(client) = eng.client.lock().clone() {
            let tid = client.spawn_push_path(path, save_hint);
            if !out_transfer_id.is_null() {
                unsafe { *out_transfer_id = tid };
            }
            return VX_OK;
        }
        if let Some(host) = eng.host.lock().clone() {
            return match host.spawn_push_path(path, save_hint) {
                Ok(tid) => {
                    if !out_transfer_id.is_null() {
                        unsafe { *out_transfer_id = tid };
                    }
                    VX_OK
                }
                Err(e) => map_net_err(&e),
            };
        }
        VX_ERR_NOT_CONNECTED
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_pull_path(
    engine: *mut VxEngine,
    remote_path: *const c_char,
    local_save_dir: *const c_char,
    out_transfer_id: *mut u64,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(rpath) = (unsafe { cstr_to_string(remote_path) }) else {
            return VX_ERR_INVALID_ARG;
        };
        if rpath.trim().is_empty() {
            return VX_ERR_INVALID_ARG;
        }
        let save_dir = unsafe { cstr_to_string(local_save_dir) }
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| eng.state.receive_dir());

        let _enter = eng.rt().enter();
        let client_opt = eng.client.lock().clone();
        let Some(client) = client_opt else {
            return VX_ERR_NOT_CONNECTED;
        };
        let tid = client.spawn_pull_path(rpath, save_dir);
        if !out_transfer_id.is_null() {
            unsafe { *out_transfer_id = tid };
        }
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_control_transfer(
    engine: *mut VxEngine,
    transfer_id: u64,
    action: u32,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if let Some(client) = eng.client.lock().clone() {
            return if client.control_transfer(transfer_id, action) {
                VX_OK
            } else {
                VX_ERR_INVALID_ARG
            };
        }
        if let Some(host) = eng.host.lock().clone() {
            return if host.control_transfer(transfer_id, action) {
                VX_OK
            } else {
                VX_ERR_INVALID_ARG
            };
        }
        if eng.transfers.control(transfer_id, action) {
            VX_OK
        } else {
            VX_ERR_INVALID_ARG
        }
    })
}

#[no_mangle]
pub extern "C" fn vx_sync_poll_transfers_json(engine: *mut VxEngine) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return alloc_c_string("[]");
        };
        alloc_c_string(&eng.transfers.to_json_string())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn vx_sync_set_receive_dir(engine: *mut VxEngine, save_dir: *const c_char) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        let Some(dir) = (unsafe { cstr_to_string(save_dir) }) else {
            return VX_ERR_INVALID_ARG;
        };
        if dir.trim().is_empty() {
            return VX_ERR_INVALID_ARG;
        }
        eng.state.set_receive_dir(PathBuf::from(dir));
        VX_OK
    })
}

#[no_mangle]
pub extern "C" fn vx_client_report_decode_latency(engine: *mut VxEngine, decode_ms: f32) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(eng) = unsafe { engine.as_ref() } {
            eng.state.telemetry.record_decode_latency_ms(decode_ms);
        }
    }));
}

#[no_mangle]
pub extern "C" fn vx_engine_get_telemetry(
    engine: *mut VxEngine,
    out_snapshot: *mut VxTelemetrySnapshot,
) -> i32 {
    ffi_guard(|| {
        let Some(eng) = (unsafe { engine.as_ref() }) else {
            return VX_ERR_INVALID_ARG;
        };
        if out_snapshot.is_null() {
            return VX_ERR_INVALID_ARG;
        }
        let s = eng.state.telemetry.snapshot();
        let c_snap = VxTelemetrySnapshot {
            connection_state: s.connection_state as u32,
            current_fps: s.current_fps,
            encode_latency_ms: s.encode_latency_ms,
            decode_latency_ms: s.decode_latency_ms,
            network_rtt_ms: s.network_rtt_ms,
            bitrate_mbps: s.bitrate_mbps,
            packet_loss_pct: s.packet_loss_pct,
            fec_recovered_frames: s.fec_recovered_frames,
            remote_width: s.remote_width,
            remote_height: s.remote_height,
            remote_hz: s.remote_hz,
            active_monitor: s.active_monitor,
            monitor_count: s.monitor_count,
            virtual_display_on: s.virtual_display_on,
            privacy_blank_on: s.privacy_blank_on,
            yuv444_on: s.yuv444_on,
            hdr_on: s.hdr_on,
            file_transfer_progress: s.file_transfer_progress,
            file_transfer_mbps: s.file_transfer_mbps,
            host_audio_muted: s.host_audio_muted,
            mic_passthrough_on: s.mic_passthrough_on,
            host_cursor_captured: s.host_cursor_captured,
            connected_clients: s.connected_clients,
            reconnecting: s.reconnecting,
            idle_vrr_active: s.idle_vrr_active,
        };
        unsafe {
            *out_snapshot = c_snap;
        }
        VX_OK
    })
}
