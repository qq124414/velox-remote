#pragma once

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace velox::bridge {

/// Engine initialization parameters serialized into `config_json` for `vx_engine_create`.
struct EngineConfig {
    std::string data_dir;
    std::string device_name;
    std::string os_type = "windows";
    std::string relay_addr;
    std::string stun_server;
    std::string receive_dir;
    std::string preferred_codec = "hevc";
    bool enable_mdns = true;
    bool enable_ipv6 = true;
    bool enable_os_clipboard = true;
    uint32_t max_bitrate_kbps = 120000;

    [[nodiscard]] std::string to_json() const;
};

/// Local host 9-digit device identity and rotatable 6-digit verification PIN.
struct LocalIdentity {
    std::string device_id;
    std::string verify_pin;

    /// Returns device_id formatted as "XXX XXX XXX" for tabular UI rendering.
    [[nodiscard]] std::string formatted_device_id() const;

    /// Returns verify_pin formatted as "XXX XXX" for tabular UI rendering.
    [[nodiscard]] std::string formatted_pin() const;
};

/// Media capabilities advertised by a discovered Velox peer.
struct DeviceCapabilities {
    uint32_t max_width = 3840;
    uint32_t max_height = 2160;
    uint32_t max_hz = 120;
    bool hevc = true;
    bool av1 = false;
    bool yuv444 = false;
    bool hdr = false;
};

/// Discovered LAN/IPv6/P2P/Relay peer entry returned by `vx_engine_poll_devices_json`.
struct DiscoveredDevice {
    std::string device_id;
    std::string display_id;
    std::string name;
    std::string os;
    uint32_t os_code = VX_OS_UNKNOWN;
    std::vector<std::string> addresses;
    uint16_t port = 47989;
    std::string route_hint = "lan"; // "lan" | "ipv6" | "p2p" | "relay"
    bool online = false;
    bool trusted = false;
    DeviceCapabilities capabilities{};
    std::vector<std::string> mac_addrs;
    std::optional<float> rtt_ms;
    uint64_t last_seen_unix_ms = 0;
};

/// Rich display descriptor serialized by `vx_host_set_monitors_json` / `vx_client_poll_monitors_json`.
struct RemoteMonitorInfo {
    uint32_t index = 0;
    std::string id;
    std::string name;
    uint32_t width = 1920;
    uint32_t height = 1080;
    uint32_t hz = 60;
    bool is_primary = false;
    bool is_virtual = false;
};

/// Single entry inside a remote directory listing (`vx_fs_poll_listing_json`).
struct RemoteFsEntry {
    std::string name;
    std::string path;
    bool is_dir = false;
    uint64_t size_bytes = 0;
    uint64_t modified_unix_ms = 0;
};

/// Directory listing payload returned by `vx_fs_poll_listing_json`.
struct RemoteFsListing {
    uint64_t req_id = 0;
    std::string path;
    std::optional<std::string> parent;
    std::vector<RemoteFsEntry> entries;
    std::optional<std::string> error;
};

/// Async bidirectional file/folder transfer record returned by `vx_sync_poll_transfers_json`.
struct AsyncTransferRecord {
    uint64_t transfer_id = 0;
    std::string direction; // "push" | "pull"
    std::string name;
    std::string local_path;
    std::string remote_path;
    bool is_dir = false;
    uint64_t bytes_done = 0;
    uint64_t total_bytes = 0;
    uint64_t files_done = 0;
    uint64_t total_files = 0;
    float progress = 0.0f;
    float mbps = 0.0f;
    std::string state; // "queued" | "running" | "paused" | "completed" | "cancelled" | "failed"
    std::optional<std::string> blake3_hex;
    std::optional<std::string> error;
};

enum class SessionEventType : uint8_t {
    ConnectionChanged,
    FileReceived,
    FileSent,
    Error,
    Info,
    Unknown,
};

/// Asynchronous event drained from `vx_engine_poll_events_json`.
struct SessionEvent {
    SessionEventType type = SessionEventType::Unknown;
    uint32_t state = VX_STATE_DISCONNECTED;
    std::string peer_id;
    std::string route;
    std::string filename;
    std::string path;
    uint64_t bytes = 0;
    bool blake3_ok = false;
    float mbps = 0.0f;
    int32_t error_code = VX_OK;
    std::string message;
    uint64_t timestamp_ms = 0;
};

/// Non-blocking callbacks invoked from Rust worker threads during client sessions.
/// Implementations MUST NOT block, acquire UI main-thread locks synchronously, or
/// call mutating lifecycle APIs (`disconnect`, destructor) synchronously.
struct ClientCallbacks {
    std::function<void(std::span<const uint8_t> nal, uint32_t width, uint32_t height, uint64_t pts_us, uint32_t flags)>
        on_video_frame;
    std::function<void(float norm_x, float norm_y, bool visible, uint64_t shape_hash, uint32_t width, uint32_t height,
                       uint32_t hot_x, uint32_t hot_y, std::span<const uint8_t> bgra)>
        on_cursor_update;
    std::function<void(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels, uint64_t pts_us,
                       bool is_mic)>
        on_audio_packet;
    std::function<void(std::string_view utf8_text)> on_clipboard_text;
    std::function<void(uint8_t gamepad_id, float low_freq, float high_freq, uint32_t duration_ms)> on_rumble;
    // P1 rich clipboard extensions
    std::function<void(std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format)>
        on_clipboard_image;
    std::function<void(std::string_view paths_json)> on_clipboard_files;
};

/// Non-blocking callbacks invoked from Rust worker threads during host sessions.
struct HostCallbacks {
    std::function<void()> on_request_keyframe;
    std::function<void(uint32_t target_kbps, uint32_t target_fps)> on_target_bitrate;
    std::function<void(uint32_t monitor_idx, uint32_t width, uint32_t height, uint32_t refresh_hz,
                       bool virtual_display, bool privacy_blank, bool yuv444, bool hdr)>
        on_configure_display;
    std::function<void(const VxInputEvent& event)> on_inject_input;
    std::function<void(std::string_view utf8_text)> on_clipboard_text;
    std::function<void(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels, uint64_t pts_us,
                       bool is_mic)>
        on_audio_packet;
    std::function<void(bool mute_host_speakers, bool enable_mic_passthrough)> on_configure_audio;
    // P0-P1 host extensions
    std::function<void(std::string_view utf8_text)> on_inject_text;
    std::function<void(std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format)>
        on_clipboard_image;
    std::function<void(std::string_view paths_json)> on_clipboard_files;
    std::function<void(uint32_t remaining_clients)> on_client_disconnected;
    std::function<void(uint32_t power_action)> on_power_action;
};

/// C++20 RAII bridge wrapping all 65 frozen C-ABI symbols in `include/vx_core.h`.
class VxCoreBridge final {
public:
    explicit VxCoreBridge(std::string_view config_json = "{}");
    explicit VxCoreBridge(const EngineConfig& config);
    ~VxCoreBridge();

    VxCoreBridge(const VxCoreBridge&) = delete;
    VxCoreBridge& operator=(const VxCoreBridge&) = delete;
    VxCoreBridge(VxCoreBridge&& other) noexcept;
    VxCoreBridge& operator=(VxCoreBridge&& other) noexcept;

    [[nodiscard]] bool is_valid() const noexcept { return engine_ != nullptr; }
    [[nodiscard]] VxEngine* raw() const noexcept { return engine_; }

    // --- Identity, trust & discovery ---
    [[nodiscard]] LocalIdentity get_local_identity() const;
    [[nodiscard]] std::string refresh_verify_pin();
    int32_t set_verify_pin(std::string_view custom_pin);
    int32_t trust_device(std::string_view device_id, bool trusted);
    int32_t set_relay_server(std::string_view relay_addr);
    [[nodiscard]] std::string poll_devices_json() const;
    [[nodiscard]] std::vector<DiscoveredDevice> poll_devices() const;
    [[nodiscard]] std::string poll_events_json() const;
    [[nodiscard]] std::vector<SessionEvent> poll_events() const;
    [[nodiscard]] std::string get_last_error() const;

    // --- Session lifecycle ---
    int32_t start_host(uint16_t port, HostCallbacks callbacks);
    int32_t stop_host();
    int32_t connect(std::string_view peer_target, std::string_view verify_pin, ClientCallbacks callbacks);
    int32_t start_loopback(uint32_t width, uint32_t height, uint32_t hz, HostCallbacks host_cb,
                           ClientCallbacks client_cb);
    int32_t disconnect();

    // --- Host media ingestion, monitors & feedback ---
    int32_t push_video_frame(std::span<const uint8_t> nal, uint32_t width, uint32_t height, uint64_t pts_us,
                             uint32_t flags);
    int32_t push_cursor(float norm_x, float norm_y, bool visible, uint64_t shape_hash, uint32_t width, uint32_t height,
                        uint32_t hot_x, uint32_t hot_y, std::span<const uint8_t> bgra);
    int32_t push_audio_packet(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels, uint64_t pts_us,
                              bool is_mic);
    int32_t set_monitors(uint32_t monitor_count, uint32_t active_monitor);
    int32_t set_monitors_json(std::string_view monitors_json);
    int32_t set_monitors_info(std::span<const RemoteMonitorInfo> monitors);
    int32_t set_os_info(uint32_t host_os);
    int32_t set_cursor_captured(bool captured);
    int32_t notify_frame_dirty(bool has_visual_change);
    int32_t send_rumble(uint8_t gamepad_id, float low_freq, float high_freq, uint32_t duration_ms);
    void report_encode_latency(float encode_ms);

    // --- Client input, cross-OS keymap, touch/pen/gyro & display/audio control ---
    int32_t send_pointer(float x, float y, uint32_t button_mask, float wheel_x, float wheel_y, bool is_relative);
    int32_t send_keyboard(uint32_t key_code, uint32_t modifiers, bool pressed);
    int32_t send_keyboard_ex(uint32_t key_domain, uint32_t key_code, uint32_t modifiers, bool pressed);
    int32_t set_keymap_policy(bool auto_swap_cmd_ctrl);
    int32_t send_text(std::string_view utf8_text);
    int32_t send_combo_keys(std::span<const uint32_t> key_codes, uint32_t modifiers);
    int32_t send_gamepad(uint8_t pad_id, uint32_t buttons, float lx, float ly, float rx, float ry, float lt, float rt);
    int32_t send_pen(float norm_x, float norm_y, float pressure, float tilt_x, float tilt_y, float twist,
                     uint32_t buttons, uint32_t phase, bool is_eraser);
    int32_t feed_gyro(float pitch_rate, float yaw_rate, float roll_rate, float dt_sec, uint32_t mode);
    int32_t feed_touch(uint32_t touch_mode, int32_t pointer_id, int32_t phase, float x, float y, float view_w,
                       float view_h, uint64_t timestamp_ms);
    int32_t tick_touch_inertia(uint64_t timestamp_ms);
    int32_t set_touch_config(float sensitivity, float scroll_speed, float inertia_decay, bool natural_scroll,
                             bool tap_to_click);
    int32_t configure_display(uint32_t monitor_idx, uint32_t width, uint32_t height, uint32_t refresh_hz,
                              bool virtual_display, bool privacy_blank, bool yuv444, bool hdr);
    int32_t configure_audio(bool mute_host_speakers, bool enable_mic_passthrough);
    int32_t request_keyframe();
    int32_t set_capabilities(uint32_t native_width, uint32_t native_height, uint32_t native_hz, bool supports_yuv444,
                             bool supports_av1, bool supports_hdr, bool auto_match_resolution, bool view_only = false);
    int32_t set_reconnect_policy(bool enabled, uint32_t max_duration_ms = 30000);
    [[nodiscard]] std::string poll_monitors_json() const;
    [[nodiscard]] std::vector<RemoteMonitorInfo> poll_monitors() const;

    // --- WOL & Remote Power Control ---
    int32_t send_wol(std::string_view mac_address, std::string_view broadcast_addr = {},
                     std::string_view via_relay_peer_id = {});
    int32_t send_power_action(uint32_t power_action);

    // --- Custom Virtual Keymap Editor & Game Cloud Preset Engine ---
    [[nodiscard]] std::string keymap_list_profiles_json() const;
    [[nodiscard]] std::string keymap_get_active_json() const;
    int32_t keymap_set_active(std::string_view profile_id);
    int32_t keymap_save_profile_json(std::string_view profile_json);
    int32_t keymap_delete_profile(std::string_view profile_id);
    int32_t keymap_trigger_widget(std::string_view widget_id, bool pressed, float axis_x = 0.0f, float axis_y = 0.0f);

    // --- Rich Clipboard, Remote File Explorer, Async File/Folder Transfer & Telemetry ---
    int32_t push_clipboard_text(std::string_view utf8_text);
    int32_t push_clipboard_image(std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format);
    int32_t push_clipboard_files(std::string_view remote_paths_json);
    int32_t fs_request_list_dir(std::string_view remote_path = {});
    [[nodiscard]] std::string fs_poll_listing_json() const;
    [[nodiscard]] std::optional<RemoteFsListing> fs_poll_listing() const;
    int32_t send_file(std::string_view file_path, std::string_view save_dir = {});
    int32_t sync_push_path(std::string_view local_path, std::string_view remote_save_dir = {},
                           uint64_t* out_transfer_id = nullptr);
    int32_t sync_pull_path(std::string_view remote_path, std::string_view local_save_dir = {},
                           uint64_t* out_transfer_id = nullptr);
    int32_t sync_control_transfer(uint64_t transfer_id, uint32_t action);
    [[nodiscard]] std::string sync_poll_transfers_json() const;
    [[nodiscard]] std::vector<AsyncTransferRecord> sync_poll_transfers() const;
    int32_t set_receive_dir(std::string_view save_dir);
    void report_decode_latency(float decode_ms);
    [[nodiscard]] bool get_telemetry(VxTelemetrySnapshot& out_snapshot) const;
    [[nodiscard]] VxTelemetrySnapshot get_telemetry() const;

    // --- Static formatting & route utilities ---
    [[nodiscard]] static std::string format_grouped_digits(std::string_view digits, size_t group_size = 3);
    [[nodiscard]] static std::string_view connection_state_label(uint32_t state) noexcept;

private:
    struct CallbackRelay {
        std::atomic<bool> alive{true};
        mutable std::mutex mutex;
        std::shared_ptr<const ClientCallbacks> client_cb;
        std::shared_ptr<const HostCallbacks> host_cb;
    };

    void destroy_engine() noexcept;
    VxClientCallbacks make_c_client_callbacks() const noexcept;
    VxHostCallbacks make_c_host_callbacks() const noexcept;

    static void on_video_frame_trampoline(void* ctx, const uint8_t* nal_ptr, size_t nal_len, uint32_t width,
                                          uint32_t height, uint64_t pts_us, uint32_t flags);
    static void on_cursor_update_trampoline(void* ctx, float norm_x, float norm_y, bool visible, uint64_t shape_hash,
                                            uint32_t width, uint32_t height, uint32_t hot_x, uint32_t hot_y,
                                            const uint8_t* bgra_ptr, size_t bgra_len);
    static void on_client_audio_trampoline(void* ctx, const uint8_t* opus_ptr, size_t opus_len, uint32_t sample_rate,
                                           uint16_t channels, uint64_t pts_us, bool is_mic);
    static void on_client_clipboard_trampoline(void* ctx, const char* utf8_ptr);
    static void on_rumble_trampoline(void* ctx, uint8_t gamepad_id, float low_freq, float high_freq,
                                     uint32_t duration_ms);
    static void on_client_clipboard_image_trampoline(void* ctx, const uint8_t* data_ptr, size_t data_len,
                                                     uint32_t width, uint32_t height, uint32_t format);
    static void on_client_clipboard_files_trampoline(void* ctx, const char* paths_json);

    static void on_request_keyframe_trampoline(void* ctx);
    static void on_target_bitrate_trampoline(void* ctx, uint32_t target_kbps, uint32_t target_fps);
    static void on_configure_display_trampoline(void* ctx, uint32_t monitor_idx, uint32_t width, uint32_t height,
                                                uint32_t refresh_hz, bool virtual_display, bool privacy_blank,
                                                bool yuv444, bool hdr);
    static void on_inject_input_trampoline(void* ctx, const VxInputEvent* event);
    static void on_host_clipboard_trampoline(void* ctx, const char* utf8_ptr);
    static void on_host_audio_trampoline(void* ctx, const uint8_t* opus_ptr, size_t opus_len, uint32_t sample_rate,
                                         uint16_t channels, uint64_t pts_us, bool is_mic);
    static void on_configure_audio_trampoline(void* ctx, bool mute_host_speakers, bool enable_mic_passthrough);
    static void on_inject_text_trampoline(void* ctx, const char* utf8_ptr);
    static void on_host_clipboard_image_trampoline(void* ctx, const uint8_t* data_ptr, size_t data_len,
                                                   uint32_t width, uint32_t height, uint32_t format);
    static void on_host_clipboard_files_trampoline(void* ctx, const char* paths_json);
    static void on_client_disconnected_trampoline(void* ctx, uint32_t remaining_clients);
    static void on_power_action_trampoline(void* ctx, uint32_t power_action);

    VxEngine* engine_ = nullptr;
    std::unique_ptr<CallbackRelay> relay_;
};

} // namespace velox::bridge
