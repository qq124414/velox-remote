#ifndef VX_CORE_H
#define VX_CORE_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VxEngine VxEngine;

/* Return status codes */
#define VX_OK                     0
#define VX_ERR_INVALID_ARG       -1
#define VX_ERR_NOT_CONNECTED     -2
#define VX_ERR_AUTH_FAILED       -3
#define VX_ERR_IO                -4
#define VX_ERR_INTERNAL          -5
#define VX_ERR_BUFFER_TOO_SMALL  -6
#define VX_ERR_PANIC             -99

/* Video codec & frame capability flags */
#define VX_CODEC_HEVC       (1u << 0)
#define VX_CODEC_AV1        (1u << 1)
#define VX_FRAME_KEYFRAME   (1u << 2)
#define VX_FRAME_YUV444     (1u << 3)
#define VX_FRAME_HDR10      (1u << 4)
#define VX_FRAME_HDR_VIVID  (1u << 5)
#define VX_CODEC_H264       (1u << 6)

/* Connection state */
#define VX_STATE_DISCONNECTED     0u
#define VX_STATE_CONNECTING       1u
#define VX_STATE_CONNECTED_LAN    2u
#define VX_STATE_CONNECTED_IPV6   3u
#define VX_STATE_CONNECTED_P2P    4u
#define VX_STATE_CONNECTED_RELAY  5u

/* Mobile touch interaction modes */
#define VX_TOUCH_MODE_TRACKPAD    0u
#define VX_TOUCH_MODE_DIRECT      1u

/* Touch event phases */
#define VX_TOUCH_DOWN             0
#define VX_TOUCH_MOVE             1
#define VX_TOUCH_UP               2
#define VX_TOUCH_CANCEL           3

/* Unified input event kinds */
#define VX_INPUT_POINTER_ABS      0u
#define VX_INPUT_POINTER_REL      1u
#define VX_INPUT_MOUSE_BUTTON     2u
#define VX_INPUT_MOUSE_WHEEL      3u
#define VX_INPUT_KEYBOARD         4u
#define VX_INPUT_GAMEPAD          5u
#define VX_INPUT_TEXT             6u
#define VX_INPUT_PEN              7u
/* InputPacket.tool_flags marker for a mouse button event carrying its absolute position. */
#define VX_INPUT_FLAG_POINTER_POSITION (1u << 31)

/* Canonical keycode domains for cross-OS keyboard translation */
#define VX_KEY_DOMAIN_HID         0u
#define VX_KEY_DOMAIN_WIN_VK      1u
#define VX_KEY_DOMAIN_MACOS_CG    2u
#define VX_KEY_DOMAIN_ANDROID     3u
#define VX_KEY_DOMAIN_OHOS        4u

/* Operating system identifiers */
#define VX_OS_UNKNOWN             0u
#define VX_OS_MACOS               1u
#define VX_OS_WINDOWS             2u
#define VX_OS_ANDROID             3u
#define VX_OS_HARMONYOS           4u
#define VX_OS_LINUX               5u

/* Mouse button bitmasks */
#define VX_MOUSE_BTN_LEFT         (1u << 0)
#define VX_MOUSE_BTN_RIGHT        (1u << 1)
#define VX_MOUSE_BTN_MIDDLE       (1u << 2)
#define VX_MOUSE_BTN_X1           (1u << 3)
#define VX_MOUSE_BTN_X2           (1u << 4)

/* Keyboard modifier bitmasks */
#define VX_MOD_SHIFT              (1u << 0)
#define VX_MOD_CTRL               (1u << 1)
#define VX_MOD_ALT                (1u << 2)
#define VX_MOD_META               (1u << 3)

/* Standard virtual gamepad button bitmasks (XInput/SDL compatible) */
#define VX_GAMEPAD_DPAD_UP        (1u << 0)
#define VX_GAMEPAD_DPAD_DOWN      (1u << 1)
#define VX_GAMEPAD_DPAD_LEFT      (1u << 2)
#define VX_GAMEPAD_DPAD_RIGHT     (1u << 3)
#define VX_GAMEPAD_START          (1u << 4)
#define VX_GAMEPAD_BACK           (1u << 5)
#define VX_GAMEPAD_LEFT_THUMB     (1u << 6)
#define VX_GAMEPAD_RIGHT_THUMB    (1u << 7)
#define VX_GAMEPAD_LEFT_SHOULDER  (1u << 8)
#define VX_GAMEPAD_RIGHT_SHOULDER (1u << 9)
#define VX_GAMEPAD_GUIDE          (1u << 10)
#define VX_GAMEPAD_A              (1u << 12)
#define VX_GAMEPAD_B              (1u << 13)
#define VX_GAMEPAD_X              (1u << 14)
#define VX_GAMEPAD_Y              (1u << 15)

/* File transfer control actions */
#define VX_TRANSFER_PAUSE         1u
#define VX_TRANSFER_RESUME        2u
#define VX_TRANSFER_CANCEL        3u

/* Clipboard image pixel/container formats */
#define VX_IMAGE_FORMAT_RGBA8     0u
#define VX_IMAGE_FORMAT_PNG       1u

/* Multi-monitor combined virtual view sentinel */
#define VX_MONITOR_ALL_COMBINED   0xFFFFFFFFu

/* Remote host power control actions */
#define VX_POWER_LOCK             1u
#define VX_POWER_SLEEP            2u
#define VX_POWER_REBOOT           3u
#define VX_POWER_SHUTDOWN         4u

/* Stylus / pen phases & tool flags */
#define VX_PEN_HOVER              0u
#define VX_PEN_DOWN               1u
#define VX_PEN_MOVE               2u
#define VX_PEN_UP                 3u
#define VX_PEN_FLAG_ERASER        (1u << 0)
#define VX_PEN_FLAG_IN_CONTACT    (1u << 1)
#define VX_PEN_FLAG_BARREL        (1u << 2)

/* Mobile gyroscope aiming modes */
#define VX_GYRO_MODE_OFF          0u
#define VX_GYRO_MODE_MOUSE_REL    1u
#define VX_GYRO_MODE_RIGHT_STICK  2u

typedef struct {
    uint32_t kind;
    float x;
    float y;
    uint32_t code;
    uint32_t modifiers;
    bool pressed;
    uint8_t gamepad_id;
    uint32_t gamepad_buttons;
    float lx, ly, rx, ry, lt, rt;
    /* P2 stylus / pen extensions (appended for 100% ABI compatibility) */
    float pressure;
    float tilt_x;
    float tilt_y;
    float twist;
    uint32_t tool_flags;
} VxInputEvent;

typedef struct {
    uint32_t connection_state;
    float current_fps;
    float encode_latency_ms;
    float decode_latency_ms;
    float network_rtt_ms;
    float bitrate_mbps;
    float packet_loss_pct;
    uint32_t fec_recovered_frames;
    uint32_t remote_width;
    uint32_t remote_height;
    uint32_t remote_hz;
    uint32_t active_monitor;
    uint32_t monitor_count;
    bool virtual_display_on;
    bool privacy_blank_on;
    bool yuv444_on;
    bool hdr_on;
    float file_transfer_progress;
    float file_transfer_mbps;
    bool host_audio_muted;
    bool mic_passthrough_on;
    /* P0-P2 telemetry extensions (appended for 100% ABI compatibility) */
    bool host_cursor_captured;
    uint32_t connected_clients;
    bool reconnecting;
    bool idle_vrr_active;
} VxTelemetrySnapshot;

typedef struct {
    void* user_ctx;
    void (*on_video_frame)(void* ctx, const uint8_t* nal_ptr, size_t nal_len,
                           uint32_t width, uint32_t height, uint64_t pts_us, uint32_t flags);
    void (*on_cursor_update)(void* ctx, float norm_x, float norm_y, bool visible,
                             uint64_t shape_hash, uint32_t width, uint32_t height,
                             uint32_t hot_x, uint32_t hot_y,
                             const uint8_t* bgra_ptr, size_t bgra_len);
    void (*on_audio_packet)(void* ctx, const uint8_t* opus_ptr, size_t opus_len,
                            uint32_t sample_rate, uint16_t channels, uint64_t pts_us, bool is_mic);
    void (*on_clipboard_text)(void* ctx, const char* utf8_ptr);
    void (*on_rumble)(void* ctx, uint8_t gamepad_id, float low_freq, float high_freq, uint32_t duration_ms);
    /* P1 rich clipboard extensions (optional; may be NULL) */
    void (*on_clipboard_image)(void* ctx, const uint8_t* data_ptr, size_t data_len,
                               uint32_t width, uint32_t height, uint32_t format);
    void (*on_clipboard_files)(void* ctx, const char* paths_json);
} VxClientCallbacks;

typedef struct {
    void* user_ctx;
    void (*on_request_keyframe)(void* ctx);
    void (*on_target_bitrate)(void* ctx, uint32_t target_kbps, uint32_t target_fps);
    void (*on_configure_display)(void* ctx, uint32_t monitor_idx, uint32_t width, uint32_t height,
                                 uint32_t refresh_hz, bool virtual_display, bool privacy_blank,
                                 bool yuv444, bool hdr);
    void (*on_inject_input)(void* ctx, const VxInputEvent* event);
    void (*on_clipboard_text)(void* ctx, const char* utf8_ptr);
    void (*on_audio_packet)(void* ctx, const uint8_t* opus_ptr, size_t opus_len,
                            uint32_t sample_rate, uint16_t channels, uint64_t pts_us, bool is_mic);
    void (*on_configure_audio)(void* ctx, bool mute_host_speakers, bool enable_mic_passthrough);
    /* P0-P1 host extensions (optional; may be NULL) */
    void (*on_inject_text)(void* ctx, const char* utf8_ptr);
    void (*on_clipboard_image)(void* ctx, const uint8_t* data_ptr, size_t data_len,
                               uint32_t width, uint32_t height, uint32_t format);
    void (*on_clipboard_files)(void* ctx, const char* paths_json);
    void (*on_client_disconnected)(void* ctx, uint32_t remaining_clients);
    void (*on_power_action)(void* ctx, uint32_t power_action);
} VxHostCallbacks;

/* Engine lifecycle & identity */
VxEngine* vx_engine_create(const char* config_json);
void vx_engine_destroy(VxEngine* engine);
int32_t vx_engine_get_local_identity(VxEngine* engine, char* out_device_id, size_t id_cap,
                                     char* out_verify_pin, size_t pin_cap);
int32_t vx_engine_refresh_verify_pin(VxEngine* engine, char* out_verify_pin, size_t pin_cap);
int32_t vx_engine_set_verify_pin(VxEngine* engine, const char* custom_pin);
int32_t vx_engine_trust_device(VxEngine* engine, const char* device_id, bool trusted);
int32_t vx_engine_set_relay_server(VxEngine* engine, const char* relay_addr);
char* vx_engine_poll_devices_json(VxEngine* engine);
char* vx_engine_poll_events_json(VxEngine* engine);
int32_t vx_engine_get_last_error(VxEngine* engine, char* out_buf, size_t cap);
void vx_string_free(char* str);

/* Session control */
int32_t vx_engine_start_host(VxEngine* engine, uint16_t port, VxHostCallbacks callbacks);
int32_t vx_engine_stop_host(VxEngine* engine);
int32_t vx_engine_connect(VxEngine* engine, const char* peer_target, const char* verify_pin,
                          VxClientCallbacks callbacks);
int32_t vx_engine_start_loopback(VxEngine* engine, uint32_t width, uint32_t height, uint32_t hz,
                                 VxHostCallbacks host_cb, VxClientCallbacks client_cb);
int32_t vx_engine_disconnect(VxEngine* engine);

/* Media ingestion & host feedback */
int32_t vx_host_push_video_frame(VxEngine* engine, const uint8_t* nal_ptr, size_t nal_len,
                                 uint32_t width, uint32_t height, uint64_t pts_us, uint32_t flags);
int32_t vx_host_push_cursor(VxEngine* engine, float norm_x, float norm_y, bool visible,
                            uint64_t shape_hash, uint32_t width, uint32_t height,
                            uint32_t hot_x, uint32_t hot_y,
                            const uint8_t* bgra_ptr, size_t bgra_len);
int32_t vx_push_audio_packet(VxEngine* engine, const uint8_t* opus_ptr, size_t opus_len,
                             uint32_t sample_rate, uint16_t channels, uint64_t pts_us, bool is_mic);
int32_t vx_host_set_monitors(VxEngine* engine, uint32_t monitor_count, uint32_t active_monitor);
int32_t vx_host_set_monitors_json(VxEngine* engine, const char* monitors_json);
int32_t vx_host_set_os_info(VxEngine* engine, uint32_t host_os);
int32_t vx_host_set_cursor_captured(VxEngine* engine, bool captured);
int32_t vx_host_notify_frame_dirty(VxEngine* engine, bool has_visual_change);
int32_t vx_host_send_rumble(VxEngine* engine, uint8_t gamepad_id, float low_freq, float high_freq,
                            uint32_t duration_ms);
void vx_host_report_encode_latency(VxEngine* engine, float encode_ms);

/* Client input, cross-OS keymap, touch/pen/gyro physics & display control */
int32_t vx_client_send_pointer(VxEngine* engine, float x, float y, uint32_t button_mask,
                               float wheel_x, float wheel_y, bool is_relative);
int32_t vx_client_send_keyboard(VxEngine* engine, uint32_t key_code, uint32_t modifiers, bool pressed);
int32_t vx_client_send_keyboard_ex(VxEngine* engine, uint32_t key_domain, uint32_t key_code,
                                   uint32_t modifiers, bool pressed);
int32_t vx_client_set_keymap_policy(VxEngine* engine, bool auto_swap_cmd_ctrl);
int32_t vx_client_send_text(VxEngine* engine, const char* utf8_text);
int32_t vx_client_send_combo_keys(VxEngine* engine, const uint32_t* key_codes, size_t count,
                                  uint32_t modifiers);
int32_t vx_client_send_gamepad(VxEngine* engine, uint8_t pad_id, uint32_t buttons,
                               float lx, float ly, float rx, float ry, float lt, float rt);
int32_t vx_client_send_pen(VxEngine* engine, float norm_x, float norm_y, float pressure,
                           float tilt_x, float tilt_y, float twist, uint32_t buttons,
                           uint32_t phase, bool is_eraser);
int32_t vx_client_feed_gyro(VxEngine* engine, float pitch_rate, float yaw_rate, float roll_rate,
                            float dt_sec, uint32_t mode);
int32_t vx_client_feed_touch(VxEngine* engine, uint32_t touch_mode, int32_t pointer_id,
                             int32_t phase, float x, float y, float view_w, float view_h,
                             uint64_t timestamp_ms);
int32_t vx_client_tick_touch_inertia(VxEngine* engine, uint64_t timestamp_ms);
int32_t vx_client_set_touch_config(VxEngine* engine, float sensitivity, float scroll_speed,
                                   float inertia_decay, bool natural_scroll, bool tap_to_click);
int32_t vx_client_configure_display(VxEngine* engine, uint32_t monitor_idx, uint32_t width,
                                    uint32_t height, uint32_t refresh_hz, bool virtual_display,
                                    bool privacy_blank, bool yuv444, bool hdr);
int32_t vx_client_configure_audio(VxEngine* engine, bool mute_host_speakers,
                                  bool enable_mic_passthrough);
int32_t vx_client_request_keyframe(VxEngine* engine);
int32_t vx_client_set_capabilities(VxEngine* engine, uint32_t native_width, uint32_t native_height,
                                   uint32_t native_hz, bool supports_yuv444, bool supports_av1,
                                   bool supports_hdr, bool auto_match_resolution, bool view_only);
int32_t vx_client_set_reconnect_policy(VxEngine* engine, bool enabled, uint32_t max_duration_ms);
char* vx_client_poll_monitors_json(VxEngine* engine);

/* WOL & Remote Power Control */
int32_t vx_net_send_wol(VxEngine* engine, const char* mac_address, const char* broadcast_addr,
                        const char* via_relay_peer_id);
int32_t vx_client_send_power_action(VxEngine* engine, uint32_t power_action);

/* Custom Virtual Keymap Editor & Game Cloud Preset Engine */
char* vx_keymap_list_profiles_json(VxEngine* engine);
char* vx_keymap_get_active_json(VxEngine* engine);
int32_t vx_keymap_set_active(VxEngine* engine, const char* profile_id);
int32_t vx_keymap_save_profile_json(VxEngine* engine, const char* profile_json);
int32_t vx_keymap_delete_profile(VxEngine* engine, const char* profile_id);
int32_t vx_keymap_trigger_widget(VxEngine* engine, const char* widget_id, bool pressed,
                                 float axis_x, float axis_y);

/* Clipboard, Remote File Explorer, Async File/Folder Transfer & Telemetry */
int32_t vx_sync_push_clipboard_text(VxEngine* engine, const char* utf8_text);
int32_t vx_sync_push_clipboard_image(VxEngine* engine, const uint8_t* data_ptr, size_t data_len,
                                     uint32_t width, uint32_t height, uint32_t format);
int32_t vx_sync_push_clipboard_files(VxEngine* engine, const char* remote_paths_json);
int32_t vx_fs_request_list_dir(VxEngine* engine, const char* remote_path);
char* vx_fs_poll_listing_json(VxEngine* engine);
int32_t vx_sync_send_file(VxEngine* engine, const char* file_path, const char* save_dir);
int32_t vx_sync_push_path(VxEngine* engine, const char* local_path, const char* remote_save_dir,
                          uint64_t* out_transfer_id);
int32_t vx_sync_pull_path(VxEngine* engine, const char* remote_path, const char* local_save_dir,
                          uint64_t* out_transfer_id);
int32_t vx_sync_control_transfer(VxEngine* engine, uint64_t transfer_id, uint32_t action);
char* vx_sync_poll_transfers_json(VxEngine* engine);
int32_t vx_sync_set_receive_dir(VxEngine* engine, const char* save_dir);
void vx_client_report_decode_latency(VxEngine* engine, float decode_ms);
int32_t vx_engine_get_telemetry(VxEngine* engine, VxTelemetrySnapshot* out_snapshot);

#ifdef __cplusplus
}
#endif
#endif
