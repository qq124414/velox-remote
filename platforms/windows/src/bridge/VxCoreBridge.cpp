#include "bridge/VxCoreBridge.h"

#include <nlohmann/json.hpp>

#include <array>
#include <cctype>
#include <cstring>
#include <utility>

namespace velox::bridge {

namespace {

struct ScopedVxString {
    char* ptr = nullptr;
    explicit ScopedVxString(char* p) noexcept : ptr(p) {}
    ~ScopedVxString() {
        if (ptr) {
            vx_string_free(ptr);
        }
    }
    ScopedVxString(const ScopedVxString&) = delete;
    ScopedVxString& operator=(const ScopedVxString&) = delete;
};

SessionEventType ParseEventType(std::string_view type_str) noexcept {
    if (type_str == "connection_changed") return SessionEventType::ConnectionChanged;
    if (type_str == "file_received") return SessionEventType::FileReceived;
    if (type_str == "file_sent") return SessionEventType::FileSent;
    if (type_str == "error") return SessionEventType::Error;
    if (type_str == "info") return SessionEventType::Info;
    return SessionEventType::Unknown;
}

} // namespace

std::string EngineConfig::to_json() const {
    nlohmann::json j = nlohmann::json::object();
    if (!data_dir.empty()) j["data_dir"] = data_dir;
    if (!device_name.empty()) j["device_name"] = device_name;
    if (!os_type.empty()) j["os_type"] = os_type;
    if (!relay_addr.empty()) j["relay_addr"] = relay_addr;
    if (!stun_server.empty()) j["stun_server"] = stun_server;
    if (!receive_dir.empty()) j["receive_dir"] = receive_dir;
    if (!preferred_codec.empty()) j["preferred_codec"] = preferred_codec;
    j["enable_mdns"] = enable_mdns;
    j["enable_ipv6"] = enable_ipv6;
    j["enable_os_clipboard"] = enable_os_clipboard;
    j["max_bitrate_kbps"] = max_bitrate_kbps;
    return j.dump();
}

std::string LocalIdentity::formatted_device_id() const {
    return VxCoreBridge::format_grouped_digits(device_id, 3);
}

std::string LocalIdentity::formatted_pin() const {
    return VxCoreBridge::format_grouped_digits(verify_pin, 3);
}

std::string VxCoreBridge::format_grouped_digits(std::string_view digits, size_t group_size) {
    std::string clean;
    clean.reserve(digits.size());
    for (char ch : digits) {
        if (std::isalnum(static_cast<unsigned char>(ch))) {
            clean.push_back(ch);
        }
    }
    if (group_size == 0 || clean.size() <= group_size) {
        return clean;
    }
    std::string out;
    out.reserve(clean.size() + clean.size() / group_size);
    for (size_t i = 0; i < clean.size(); ++i) {
        if (i > 0 && (i % group_size) == 0) {
            out.push_back(' ');
        }
        out.push_back(clean[i]);
    }
    return out;
}

std::string_view VxCoreBridge::connection_state_label(uint32_t state) noexcept {
    switch (state) {
        case VX_STATE_DISCONNECTED:
            return "Disconnected";
        case VX_STATE_CONNECTING:
            return "Connecting";
        case VX_STATE_CONNECTED_LAN:
            return "LAN";
        case VX_STATE_CONNECTED_IPV6:
            return "IPv6";
        case VX_STATE_CONNECTED_P2P:
            return "P2P";
        case VX_STATE_CONNECTED_RELAY:
            return "Relay";
        default:
            return "Unknown";
    }
}

VxCoreBridge::VxCoreBridge(std::string_view config_json)
    : relay_(std::make_unique<CallbackRelay>()) {
    const std::string owned(config_json.empty() ? "{}" : config_json);
    engine_ = vx_engine_create(owned.c_str());
    if (engine_) {
        vx_host_set_os_info(engine_, VX_OS_WINDOWS);
    }
}

VxCoreBridge::VxCoreBridge(const EngineConfig& config)
    : VxCoreBridge(config.to_json()) {}

VxCoreBridge::~VxCoreBridge() {
    destroy_engine();
}

VxCoreBridge::VxCoreBridge(VxCoreBridge&& other) noexcept
    : engine_(std::exchange(other.engine_, nullptr)),
      relay_(std::move(other.relay_)) {}

VxCoreBridge& VxCoreBridge::operator=(VxCoreBridge&& other) noexcept {
    if (this != &other) {
        destroy_engine();
        engine_ = std::exchange(other.engine_, nullptr);
        relay_ = std::move(other.relay_);
    }
    return *this;
}

void VxCoreBridge::destroy_engine() noexcept {
    if (relay_) {
        relay_->alive.store(false, std::memory_order_release);
        std::scoped_lock lock(relay_->mutex);
        relay_->client_cb.reset();
        relay_->host_cb.reset();
    }
    if (engine_) {
        vx_engine_disconnect(engine_);
        vx_engine_stop_host(engine_);
        vx_engine_destroy(engine_);
        engine_ = nullptr;
    }
}

LocalIdentity VxCoreBridge::get_local_identity() const {
    LocalIdentity identity{};
    if (!engine_) {
        return identity;
    }
    std::array<char, 64> id_buf{};
    std::array<char, 32> pin_buf{};
    if (vx_engine_get_local_identity(engine_, id_buf.data(), id_buf.size(), pin_buf.data(), pin_buf.size()) == VX_OK) {
        identity.device_id = id_buf.data();
        identity.verify_pin = pin_buf.data();
    }
    return identity;
}

std::string VxCoreBridge::refresh_verify_pin() {
    if (!engine_) {
        return {};
    }
    std::array<char, 32> pin_buf{};
    if (vx_engine_refresh_verify_pin(engine_, pin_buf.data(), pin_buf.size()) == VX_OK) {
        return std::string(pin_buf.data());
    }
    return {};
}

int32_t VxCoreBridge::set_verify_pin(std::string_view custom_pin) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(custom_pin);
    return vx_engine_set_verify_pin(engine_, owned.c_str());
}

int32_t VxCoreBridge::trust_device(std::string_view device_id, bool trusted) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(device_id);
    return vx_engine_trust_device(engine_, owned.c_str(), trusted);
}

int32_t VxCoreBridge::set_relay_server(std::string_view relay_addr) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(relay_addr);
    return vx_engine_set_relay_server(engine_, owned.c_str());
}

std::string VxCoreBridge::poll_devices_json() const {
    if (!engine_) {
        return "[]";
    }
    ScopedVxString raw_json(vx_engine_poll_devices_json(engine_));
    if (!raw_json.ptr) {
        return "[]";
    }
    return std::string(raw_json.ptr);
}

std::vector<DiscoveredDevice> VxCoreBridge::poll_devices() const {
    std::vector<DiscoveredDevice> out;
    const std::string raw = poll_devices_json();
    try {
        const auto parsed = nlohmann::json::parse(raw);
        if (!parsed.is_array()) {
            return out;
        }
        out.reserve(parsed.size());
        for (const auto& item : parsed) {
            if (!item.is_object()) continue;
            DiscoveredDevice dev{};
            dev.device_id = item.value("device_id", "");
            dev.display_id = item.value("display_id", format_grouped_digits(dev.device_id, 3));
            dev.name = item.value("name", "");
            dev.os = item.value("os", "unknown");
            dev.os_code = item.value("os_code", static_cast<uint32_t>(VX_OS_UNKNOWN));
            dev.port = item.value("port", static_cast<uint16_t>(47989));
            dev.route_hint = item.value("route_hint", "lan");
            dev.online = item.value("online", false);
            dev.trusted = item.value("trusted", false);
            dev.last_seen_unix_ms = item.value("last_seen_unix_ms", static_cast<uint64_t>(0));
            if (item.contains("rtt_ms") && item["rtt_ms"].is_number()) {
                dev.rtt_ms = item["rtt_ms"].get<float>();
            }
            if (item.contains("addresses") && item["addresses"].is_array()) {
                for (const auto& addr : item["addresses"]) {
                    if (addr.is_string()) {
                        dev.addresses.push_back(addr.get<std::string>());
                    }
                }
            }
            if (item.contains("mac_addrs") && item["mac_addrs"].is_array()) {
                for (const auto& mac : item["mac_addrs"]) {
                    if (mac.is_string()) {
                        dev.mac_addrs.push_back(mac.get<std::string>());
                    }
                }
            }
            if (item.contains("capabilities") && item["capabilities"].is_object()) {
                const auto& caps = item["capabilities"];
                dev.capabilities.max_width = caps.value("max_width", 3840u);
                dev.capabilities.max_height = caps.value("max_height", 2160u);
                dev.capabilities.max_hz = caps.value("max_hz", 120u);
                dev.capabilities.hevc = caps.value("hevc", true);
                dev.capabilities.av1 = caps.value("av1", false);
                dev.capabilities.yuv444 = caps.value("yuv444", false);
                dev.capabilities.hdr = caps.value("hdr", false);
            }
            out.push_back(std::move(dev));
        }
    } catch (...) {
    }
    return out;
}

std::string VxCoreBridge::poll_events_json() const {
    if (!engine_) {
        return "[]";
    }
    ScopedVxString raw_json(vx_engine_poll_events_json(engine_));
    if (!raw_json.ptr) {
        return "[]";
    }
    return std::string(raw_json.ptr);
}

std::vector<SessionEvent> VxCoreBridge::poll_events() const {
    std::vector<SessionEvent> out;
    const std::string raw = poll_events_json();
    try {
        const auto parsed = nlohmann::json::parse(raw);
        if (!parsed.is_array()) {
            return out;
        }
        out.reserve(parsed.size());
        for (const auto& item : parsed) {
            if (!item.is_object()) continue;
            SessionEvent ev{};
            ev.type = ParseEventType(item.value("type", ""));
            ev.timestamp_ms = item.value("timestamp_ms", static_cast<uint64_t>(0));
            switch (ev.type) {
                case SessionEventType::ConnectionChanged:
                    ev.state = item.value("state", static_cast<uint32_t>(VX_STATE_DISCONNECTED));
                    ev.peer_id = item.value("peer_id", "");
                    ev.route = item.value("route", "");
                    break;
                case SessionEventType::FileReceived:
                    ev.filename = item.value("filename", "");
                    ev.path = item.value("path", "");
                    ev.bytes = item.value("bytes", static_cast<uint64_t>(0));
                    ev.blake3_ok = item.value("blake3_ok", false);
                    ev.mbps = item.value("mbps", 0.0f);
                    break;
                case SessionEventType::FileSent:
                    ev.filename = item.value("filename", "");
                    ev.bytes = item.value("bytes", static_cast<uint64_t>(0));
                    ev.blake3_ok = item.value("blake3_ok", false);
                    ev.mbps = item.value("mbps", 0.0f);
                    break;
                case SessionEventType::Error:
                    ev.error_code = item.value("code", static_cast<int32_t>(VX_ERR_INTERNAL));
                    ev.message = item.value("message", "");
                    break;
                case SessionEventType::Info:
                    ev.message = item.value("message", "");
                    break;
                default:
                    break;
            }
            out.push_back(std::move(ev));
        }
    } catch (...) {
    }
    return out;
}

std::string VxCoreBridge::get_last_error() const {
    if (!engine_) {
        return "Engine not initialized";
    }
    std::array<char, 512> buf{};
    if (vx_engine_get_last_error(engine_, buf.data(), buf.size()) == VX_OK) {
        return std::string(buf.data());
    }
    return {};
}

int32_t VxCoreBridge::start_host(uint16_t port, HostCallbacks callbacks) {
    if (!engine_ || !relay_) {
        return VX_ERR_INVALID_ARG;
    }
    {
        std::scoped_lock lock(relay_->mutex);
        relay_->host_cb = std::make_shared<HostCallbacks>(std::move(callbacks));
    }
    return vx_engine_start_host(engine_, port, make_c_host_callbacks());
}

int32_t VxCoreBridge::stop_host() {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const int32_t rc = vx_engine_stop_host(engine_);
    if (relay_) {
        std::scoped_lock lock(relay_->mutex);
        relay_->host_cb.reset();
    }
    return rc;
}

int32_t VxCoreBridge::connect(std::string_view peer_target, std::string_view verify_pin, ClientCallbacks callbacks) {
    if (!engine_ || !relay_) {
        return VX_ERR_INVALID_ARG;
    }
    {
        std::scoped_lock lock(relay_->mutex);
        relay_->client_cb = std::make_shared<ClientCallbacks>(std::move(callbacks));
    }
    const std::string target_owned(peer_target);
    const std::string pin_owned(verify_pin);
    return vx_engine_connect(engine_, target_owned.c_str(), pin_owned.c_str(), make_c_client_callbacks());
}

int32_t VxCoreBridge::start_loopback(uint32_t width, uint32_t height, uint32_t hz, HostCallbacks host_cb,
                                     ClientCallbacks client_cb) {
    if (!engine_ || !relay_) {
        return VX_ERR_INVALID_ARG;
    }
    {
        std::scoped_lock lock(relay_->mutex);
        relay_->host_cb = std::make_shared<HostCallbacks>(std::move(host_cb));
        relay_->client_cb = std::make_shared<ClientCallbacks>(std::move(client_cb));
    }
    return vx_engine_start_loopback(engine_, width, height, hz, make_c_host_callbacks(), make_c_client_callbacks());
}

int32_t VxCoreBridge::disconnect() {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const int32_t rc = vx_engine_disconnect(engine_);
    if (relay_) {
        std::scoped_lock lock(relay_->mutex);
        relay_->client_cb.reset();
    }
    return rc;
}

int32_t VxCoreBridge::push_video_frame(std::span<const uint8_t> nal, uint32_t width, uint32_t height, uint64_t pts_us,
                                       uint32_t flags) {
    if (!engine_ || nal.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_push_video_frame(engine_, nal.data(), nal.size(), width, height, pts_us, flags);
}

int32_t VxCoreBridge::push_cursor(float norm_x, float norm_y, bool visible, uint64_t shape_hash, uint32_t width,
                                  uint32_t height, uint32_t hot_x, uint32_t hot_y, std::span<const uint8_t> bgra) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_push_cursor(engine_, norm_x, norm_y, visible, shape_hash, width, height, hot_x, hot_y,
                               bgra.empty() ? nullptr : bgra.data(), bgra.size());
}

int32_t VxCoreBridge::push_audio_packet(std::span<const uint8_t> opus, uint32_t sample_rate, uint16_t channels,
                                        uint64_t pts_us, bool is_mic) {
    if (!engine_ || opus.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_push_audio_packet(engine_, opus.data(), opus.size(), sample_rate, channels, pts_us, is_mic);
}

int32_t VxCoreBridge::set_monitors(uint32_t monitor_count, uint32_t active_monitor) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_set_monitors(engine_, monitor_count, active_monitor);
}

int32_t VxCoreBridge::set_monitors_json(std::string_view monitors_json) {
    if (!engine_ || monitors_json.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(monitors_json);
    return vx_host_set_monitors_json(engine_, owned.c_str());
}

int32_t VxCoreBridge::set_monitors_info(std::span<const RemoteMonitorInfo> monitors) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    nlohmann::json arr = nlohmann::json::array();
    for (const auto& m : monitors) {
        nlohmann::json obj = nlohmann::json::object();
        obj["index"] = m.index;
        obj["id"] = m.id;
        obj["name"] = m.name;
        obj["width"] = m.width;
        obj["height"] = m.height;
        obj["hz"] = m.hz;
        obj["is_primary"] = m.is_primary;
        obj["is_virtual"] = m.is_virtual;
        arr.push_back(std::move(obj));
    }
    const std::string serialized = arr.dump();
    return vx_host_set_monitors_json(engine_, serialized.c_str());
}

int32_t VxCoreBridge::set_os_info(uint32_t host_os) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_set_os_info(engine_, host_os);
}

int32_t VxCoreBridge::set_cursor_captured(bool captured) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_set_cursor_captured(engine_, captured);
}

int32_t VxCoreBridge::notify_frame_dirty(bool has_visual_change) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_notify_frame_dirty(engine_, has_visual_change);
}

int32_t VxCoreBridge::send_rumble(uint8_t gamepad_id, float low_freq, float high_freq, uint32_t duration_ms) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_host_send_rumble(engine_, gamepad_id, low_freq, high_freq, duration_ms);
}

void VxCoreBridge::report_encode_latency(float encode_ms) {
    if (engine_) {
        vx_host_report_encode_latency(engine_, encode_ms);
    }
}

int32_t VxCoreBridge::send_pointer(float x, float y, uint32_t button_mask, float wheel_x, float wheel_y,
                                   bool is_relative) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_pointer(engine_, x, y, button_mask, wheel_x, wheel_y, is_relative);
}

int32_t VxCoreBridge::send_keyboard(uint32_t key_code, uint32_t modifiers, bool pressed) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_keyboard(engine_, key_code, modifiers, pressed);
}

int32_t VxCoreBridge::send_keyboard_ex(uint32_t key_domain, uint32_t key_code, uint32_t modifiers, bool pressed) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_keyboard_ex(engine_, key_domain, key_code, modifiers, pressed);
}

int32_t VxCoreBridge::set_keymap_policy(bool auto_swap_cmd_ctrl) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_keymap_policy(engine_, auto_swap_cmd_ctrl);
}

int32_t VxCoreBridge::send_text(std::string_view utf8_text) {
    if (!engine_ || utf8_text.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(utf8_text);
    return vx_client_send_text(engine_, owned.c_str());
}

int32_t VxCoreBridge::send_combo_keys(std::span<const uint32_t> key_codes, uint32_t modifiers) {
    if (!engine_ || key_codes.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_combo_keys(engine_, key_codes.data(), key_codes.size(), modifiers);
}

int32_t VxCoreBridge::send_gamepad(uint8_t pad_id, uint32_t buttons, float lx, float ly, float rx, float ry, float lt,
                                   float rt) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_gamepad(engine_, pad_id, buttons, lx, ly, rx, ry, lt, rt);
}

int32_t VxCoreBridge::send_pen(float norm_x, float norm_y, float pressure, float tilt_x, float tilt_y, float twist,
                               uint32_t buttons, uint32_t phase, bool is_eraser) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_pen(engine_, norm_x, norm_y, pressure, tilt_x, tilt_y, twist, buttons, phase, is_eraser);
}

int32_t VxCoreBridge::feed_gyro(float pitch_rate, float yaw_rate, float roll_rate, float dt_sec, uint32_t mode) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_feed_gyro(engine_, pitch_rate, yaw_rate, roll_rate, dt_sec, mode);
}

int32_t VxCoreBridge::feed_touch(uint32_t touch_mode, int32_t pointer_id, int32_t phase, float x, float y, float view_w,
                                 float view_h, uint64_t timestamp_ms) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_feed_touch(engine_, touch_mode, pointer_id, phase, x, y, view_w, view_h, timestamp_ms);
}

int32_t VxCoreBridge::tick_touch_inertia(uint64_t timestamp_ms) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_tick_touch_inertia(engine_, timestamp_ms);
}

int32_t VxCoreBridge::set_touch_config(float sensitivity, float scroll_speed, float inertia_decay, bool natural_scroll,
                                       bool tap_to_click) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_touch_config(engine_, sensitivity, scroll_speed, inertia_decay, natural_scroll, tap_to_click);
}

int32_t VxCoreBridge::configure_display(uint32_t monitor_idx, uint32_t width, uint32_t height, uint32_t refresh_hz,
                                        bool virtual_display, bool privacy_blank, bool yuv444, bool hdr) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_configure_display(engine_, monitor_idx, width, height, refresh_hz, virtual_display, privacy_blank,
                                       yuv444, hdr);
}

int32_t VxCoreBridge::configure_audio(bool mute_host_speakers, bool enable_mic_passthrough) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_configure_audio(engine_, mute_host_speakers, enable_mic_passthrough);
}

int32_t VxCoreBridge::request_keyframe() {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_request_keyframe(engine_);
}

int32_t VxCoreBridge::set_capabilities(uint32_t native_width, uint32_t native_height, uint32_t native_hz,
                                       bool supports_yuv444, bool supports_av1, bool supports_hdr,
                                       bool auto_match_resolution, bool view_only) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_capabilities(engine_, native_width, native_height, native_hz, supports_yuv444, supports_av1,
                                      supports_hdr, auto_match_resolution, view_only);
}

int32_t VxCoreBridge::set_reconnect_policy(bool enabled, uint32_t max_duration_ms) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_reconnect_policy(engine_, enabled, max_duration_ms);
}

std::string VxCoreBridge::poll_monitors_json() const {
    if (!engine_) {
        return "[]";
    }
    ScopedVxString raw_json(vx_client_poll_monitors_json(engine_));
    if (!raw_json.ptr) {
        return "[]";
    }
    return std::string(raw_json.ptr);
}

std::vector<RemoteMonitorInfo> VxCoreBridge::poll_monitors() const {
    std::vector<RemoteMonitorInfo> out;
    const std::string raw = poll_monitors_json();
    try {
        const auto parsed = nlohmann::json::parse(raw);
        if (!parsed.is_array()) {
            return out;
        }
        out.reserve(parsed.size());
        for (const auto& item : parsed) {
            if (!item.is_object()) continue;
            RemoteMonitorInfo m{};
            m.index = item.value("index", 0u);
            m.id = item.value("id", "");
            m.name = item.value("name", "");
            m.width = item.value("width", 1920u);
            m.height = item.value("height", 1080u);
            m.hz = item.value("hz", 60u);
            m.is_primary = item.value("is_primary", false);
            m.is_virtual = item.value("is_virtual", false);
            out.push_back(std::move(m));
        }
    } catch (...) {
    }
    return out;
}

int32_t VxCoreBridge::send_wol(std::string_view mac_address, std::string_view broadcast_addr,
                               std::string_view via_relay_peer_id) {
    if (!engine_ || mac_address.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string mac_owned(mac_address);
    const std::string bcast_owned(broadcast_addr);
    const std::string relay_owned(via_relay_peer_id);
    return vx_net_send_wol(engine_, mac_owned.c_str(), bcast_owned.empty() ? nullptr : bcast_owned.c_str(),
                           relay_owned.empty() ? nullptr : relay_owned.c_str());
}

int32_t VxCoreBridge::send_power_action(uint32_t power_action) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_power_action(engine_, power_action);
}

std::string VxCoreBridge::keymap_list_profiles_json() const {
    if (!engine_) {
        return "[]";
    }
    ScopedVxString raw(vx_keymap_list_profiles_json(engine_));
    return raw.ptr ? std::string(raw.ptr) : "[]";
}

std::string VxCoreBridge::keymap_get_active_json() const {
    if (!engine_) {
        return "{}";
    }
    ScopedVxString raw(vx_keymap_get_active_json(engine_));
    return raw.ptr ? std::string(raw.ptr) : "{}";
}

int32_t VxCoreBridge::keymap_set_active(std::string_view profile_id) {
    if (!engine_ || profile_id.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(profile_id);
    return vx_keymap_set_active(engine_, owned.c_str());
}

int32_t VxCoreBridge::keymap_save_profile_json(std::string_view profile_json) {
    if (!engine_ || profile_json.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(profile_json);
    return vx_keymap_save_profile_json(engine_, owned.c_str());
}

int32_t VxCoreBridge::keymap_delete_profile(std::string_view profile_id) {
    if (!engine_ || profile_id.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(profile_id);
    return vx_keymap_delete_profile(engine_, owned.c_str());
}

int32_t VxCoreBridge::keymap_trigger_widget(std::string_view widget_id, bool pressed, float axis_x, float axis_y) {
    if (!engine_ || widget_id.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(widget_id);
    return vx_keymap_trigger_widget(engine_, owned.c_str(), pressed, axis_x, axis_y);
}

int32_t VxCoreBridge::push_clipboard_text(std::string_view utf8_text) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(utf8_text);
    return vx_sync_push_clipboard_text(engine_, owned.c_str());
}

int32_t VxCoreBridge::push_clipboard_image(std::span<const uint8_t> data, uint32_t width, uint32_t height,
                                           uint32_t format) {
    if (!engine_ || data.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_sync_push_clipboard_image(engine_, data.data(), data.size(), width, height, format);
}

int32_t VxCoreBridge::push_clipboard_files(std::string_view remote_paths_json) {
    if (!engine_ || remote_paths_json.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(remote_paths_json);
    return vx_sync_push_clipboard_files(engine_, owned.c_str());
}

int32_t VxCoreBridge::fs_request_list_dir(std::string_view remote_path) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string owned(remote_path);
    return vx_fs_request_list_dir(engine_, owned.c_str());
}

std::string VxCoreBridge::fs_poll_listing_json() const {
    if (!engine_) {
        return {};
    }
    ScopedVxString raw(vx_fs_poll_listing_json(engine_));
    return raw.ptr ? std::string(raw.ptr) : std::string{};
}

std::optional<RemoteFsListing> VxCoreBridge::fs_poll_listing() const {
    const std::string raw = fs_poll_listing_json();
    if (raw.empty() || raw == "null") {
        return std::nullopt;
    }
    try {
        const auto parsed = nlohmann::json::parse(raw);
        if (!parsed.is_object()) {
            return std::nullopt;
        }
        RemoteFsListing listing{};
        listing.req_id = parsed.value("req_id", static_cast<uint64_t>(0));
        listing.path = parsed.value("path", "");
        if (parsed.contains("parent") && parsed["parent"].is_string()) {
            listing.parent = parsed["parent"].get<std::string>();
        }
        if (parsed.contains("error") && parsed["error"].is_string()) {
            listing.error = parsed["error"].get<std::string>();
        }
        if (parsed.contains("entries") && parsed["entries"].is_array()) {
            listing.entries.reserve(parsed["entries"].size());
            for (const auto& e : parsed["entries"]) {
                if (!e.is_object()) continue;
                RemoteFsEntry entry{};
                entry.name = e.value("name", "");
                entry.path = e.value("path", "");
                entry.is_dir = e.value("is_dir", false);
                entry.size_bytes = e.value("size_bytes", static_cast<uint64_t>(0));
                entry.modified_unix_ms = e.value("modified_unix_ms", static_cast<uint64_t>(0));
                listing.entries.push_back(std::move(entry));
            }
        }
        return listing;
    } catch (...) {
        return std::nullopt;
    }
}

int32_t VxCoreBridge::send_file(std::string_view file_path, std::string_view save_dir) {
    if (!engine_ || file_path.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string path_owned(file_path);
    const std::string dir_owned(save_dir);
    return vx_sync_send_file(engine_, path_owned.c_str(), dir_owned.empty() ? nullptr : dir_owned.c_str());
}

int32_t VxCoreBridge::sync_push_path(std::string_view local_path, std::string_view remote_save_dir,
                                     uint64_t* out_transfer_id) {
    if (!engine_ || local_path.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string local_owned(local_path);
    const std::string remote_owned(remote_save_dir);
    return vx_sync_push_path(engine_, local_owned.c_str(), remote_owned.empty() ? nullptr : remote_owned.c_str(),
                             out_transfer_id);
}

int32_t VxCoreBridge::sync_pull_path(std::string_view remote_path, std::string_view local_save_dir,
                                     uint64_t* out_transfer_id) {
    if (!engine_ || remote_path.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string remote_owned(remote_path);
    const std::string local_owned(local_save_dir);
    return vx_sync_pull_path(engine_, remote_owned.c_str(), local_owned.empty() ? nullptr : local_owned.c_str(),
                             out_transfer_id);
}

int32_t VxCoreBridge::sync_control_transfer(uint64_t transfer_id, uint32_t action) {
    if (!engine_) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_sync_control_transfer(engine_, transfer_id, action);
}

std::string VxCoreBridge::sync_poll_transfers_json() const {
    if (!engine_) {
        return "[]";
    }
    ScopedVxString raw(vx_sync_poll_transfers_json(engine_));
    return raw.ptr ? std::string(raw.ptr) : "[]";
}

std::vector<AsyncTransferRecord> VxCoreBridge::sync_poll_transfers() const {
    std::vector<AsyncTransferRecord> out;
    const std::string raw = sync_poll_transfers_json();
    try {
        const auto parsed = nlohmann::json::parse(raw);
        if (!parsed.is_array()) {
            return out;
        }
        out.reserve(parsed.size());
        for (const auto& item : parsed) {
            if (!item.is_object()) continue;
            AsyncTransferRecord rec{};
            rec.transfer_id = item.value("transfer_id", static_cast<uint64_t>(0));
            rec.direction = item.value("direction", "push");
            rec.name = item.value("name", "");
            rec.local_path = item.value("local_path", "");
            rec.remote_path = item.value("remote_path", "");
            rec.is_dir = item.value("is_dir", false);
            rec.bytes_done = item.value("bytes_done", static_cast<uint64_t>(0));
            rec.total_bytes = item.value("total_bytes", static_cast<uint64_t>(0));
            rec.files_done = item.value("files_done", static_cast<uint64_t>(0));
            rec.total_files = item.value("total_files", static_cast<uint64_t>(0));
            rec.progress = item.value("progress", 0.0f);
            rec.mbps = item.value("mbps", 0.0f);
            rec.state = item.value("state", "queued");
            if (item.contains("blake3_hex") && item["blake3_hex"].is_string()) {
                rec.blake3_hex = item["blake3_hex"].get<std::string>();
            }
            if (item.contains("error") && item["error"].is_string()) {
                rec.error = item["error"].get<std::string>();
            }
            out.push_back(std::move(rec));
        }
    } catch (...) {
    }
    return out;
}

int32_t VxCoreBridge::set_receive_dir(std::string_view save_dir) {
    if (!engine_ || save_dir.empty()) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string dir_owned(save_dir);
    return vx_sync_set_receive_dir(engine_, dir_owned.c_str());
}

void VxCoreBridge::report_decode_latency(float decode_ms) {
    if (engine_) {
        vx_client_report_decode_latency(engine_, decode_ms);
    }
}

bool VxCoreBridge::get_telemetry(VxTelemetrySnapshot& out_snapshot) const {
    if (!engine_) {
        out_snapshot = {};
        return false;
    }
    return vx_engine_get_telemetry(engine_, &out_snapshot) == VX_OK;
}

VxTelemetrySnapshot VxCoreBridge::get_telemetry() const {
    VxTelemetrySnapshot snap{};
    (void)get_telemetry(snap);
    return snap;
}

VxClientCallbacks VxCoreBridge::make_c_client_callbacks() const noexcept {
    VxClientCallbacks cb{};
    cb.user_ctx = relay_.get();
    cb.on_video_frame = &VxCoreBridge::on_video_frame_trampoline;
    cb.on_cursor_update = &VxCoreBridge::on_cursor_update_trampoline;
    cb.on_audio_packet = &VxCoreBridge::on_client_audio_trampoline;
    cb.on_clipboard_text = &VxCoreBridge::on_client_clipboard_trampoline;
    cb.on_rumble = &VxCoreBridge::on_rumble_trampoline;
    cb.on_clipboard_image = &VxCoreBridge::on_client_clipboard_image_trampoline;
    cb.on_clipboard_files = &VxCoreBridge::on_client_clipboard_files_trampoline;
    return cb;
}

VxHostCallbacks VxCoreBridge::make_c_host_callbacks() const noexcept {
    VxHostCallbacks cb{};
    cb.user_ctx = relay_.get();
    cb.on_request_keyframe = &VxCoreBridge::on_request_keyframe_trampoline;
    cb.on_target_bitrate = &VxCoreBridge::on_target_bitrate_trampoline;
    cb.on_configure_display = &VxCoreBridge::on_configure_display_trampoline;
    cb.on_inject_input = &VxCoreBridge::on_inject_input_trampoline;
    cb.on_clipboard_text = &VxCoreBridge::on_host_clipboard_trampoline;
    cb.on_audio_packet = &VxCoreBridge::on_host_audio_trampoline;
    cb.on_configure_audio = &VxCoreBridge::on_configure_audio_trampoline;
    cb.on_inject_text = &VxCoreBridge::on_inject_text_trampoline;
    cb.on_clipboard_image = &VxCoreBridge::on_host_clipboard_image_trampoline;
    cb.on_clipboard_files = &VxCoreBridge::on_host_clipboard_files_trampoline;
    cb.on_client_disconnected = &VxCoreBridge::on_client_disconnected_trampoline;
    cb.on_power_action = &VxCoreBridge::on_power_action_trampoline;
    return cb;
}

// --- Non-blocking, exception-shielded C-ABI callback trampolines ---

void VxCoreBridge::on_video_frame_trampoline(void* ctx, const uint8_t* nal_ptr, size_t nal_len, uint32_t width,
                                             uint32_t height, uint64_t pts_us, uint32_t flags) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !nal_ptr || nal_len == 0) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_video_frame) {
        try {
            cb->on_video_frame(std::span<const uint8_t>(nal_ptr, nal_len), width, height, pts_us, flags);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_cursor_update_trampoline(void* ctx, float norm_x, float norm_y, bool visible, uint64_t shape_hash,
                                               uint32_t width, uint32_t height, uint32_t hot_x, uint32_t hot_y,
                                               const uint8_t* bgra_ptr, size_t bgra_len) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_cursor_update) {
        try {
            std::span<const uint8_t> pixels;
            if (bgra_ptr && bgra_len > 0) {
                pixels = std::span<const uint8_t>(bgra_ptr, bgra_len);
            }
            cb->on_cursor_update(norm_x, norm_y, visible, shape_hash, width, height, hot_x, hot_y, pixels);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_client_audio_trampoline(void* ctx, const uint8_t* opus_ptr, size_t opus_len, uint32_t sample_rate,
                                              uint16_t channels, uint64_t pts_us, bool is_mic) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !opus_ptr || opus_len == 0) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_audio_packet) {
        try {
            cb->on_audio_packet(std::span<const uint8_t>(opus_ptr, opus_len), sample_rate, channels, pts_us, is_mic);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_client_clipboard_trampoline(void* ctx, const char* utf8_ptr) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !utf8_ptr) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_clipboard_text) {
        try {
            cb->on_clipboard_text(std::string_view(utf8_ptr));
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_rumble_trampoline(void* ctx, uint8_t gamepad_id, float low_freq, float high_freq,
                                        uint32_t duration_ms) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_rumble) {
        try {
            cb->on_rumble(gamepad_id, low_freq, high_freq, duration_ms);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_client_clipboard_image_trampoline(void* ctx, const uint8_t* data_ptr, size_t data_len,
                                                        uint32_t width, uint32_t height, uint32_t format) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !data_ptr || data_len == 0) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_clipboard_image) {
        try {
            cb->on_clipboard_image(std::span<const uint8_t>(data_ptr, data_len), width, height, format);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_client_clipboard_files_trampoline(void* ctx, const char* paths_json) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !paths_json) return;
    std::shared_ptr<const ClientCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->client_cb;
    }
    if (cb && cb->on_clipboard_files) {
        try {
            cb->on_clipboard_files(std::string_view(paths_json));
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_request_keyframe_trampoline(void* ctx) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_request_keyframe) {
        try {
            cb->on_request_keyframe();
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_target_bitrate_trampoline(void* ctx, uint32_t target_kbps, uint32_t target_fps) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_target_bitrate) {
        try {
            cb->on_target_bitrate(target_kbps, target_fps);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_configure_display_trampoline(void* ctx, uint32_t monitor_idx, uint32_t width, uint32_t height,
                                                   uint32_t refresh_hz, bool virtual_display, bool privacy_blank,
                                                   bool yuv444, bool hdr) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_configure_display) {
        try {
            cb->on_configure_display(monitor_idx, width, height, refresh_hz, virtual_display, privacy_blank, yuv444,
                                     hdr);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_inject_input_trampoline(void* ctx, const VxInputEvent* event) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !event) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_inject_input) {
        try {
            cb->on_inject_input(*event);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_host_clipboard_trampoline(void* ctx, const char* utf8_ptr) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !utf8_ptr) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_clipboard_text) {
        try {
            cb->on_clipboard_text(std::string_view(utf8_ptr));
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_host_audio_trampoline(void* ctx, const uint8_t* opus_ptr, size_t opus_len, uint32_t sample_rate,
                                            uint16_t channels, uint64_t pts_us, bool is_mic) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !opus_ptr || opus_len == 0) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_audio_packet) {
        try {
            cb->on_audio_packet(std::span<const uint8_t>(opus_ptr, opus_len), sample_rate, channels, pts_us, is_mic);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_configure_audio_trampoline(void* ctx, bool mute_host_speakers, bool enable_mic_passthrough) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_configure_audio) {
        try {
            cb->on_configure_audio(mute_host_speakers, enable_mic_passthrough);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_inject_text_trampoline(void* ctx, const char* utf8_ptr) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !utf8_ptr) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_inject_text) {
        try {
            cb->on_inject_text(std::string_view(utf8_ptr));
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_host_clipboard_image_trampoline(void* ctx, const uint8_t* data_ptr, size_t data_len,
                                                      uint32_t width, uint32_t height, uint32_t format) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !data_ptr || data_len == 0) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_clipboard_image) {
        try {
            cb->on_clipboard_image(std::span<const uint8_t>(data_ptr, data_len), width, height, format);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_host_clipboard_files_trampoline(void* ctx, const char* paths_json) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire) || !paths_json) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_clipboard_files) {
        try {
            cb->on_clipboard_files(std::string_view(paths_json));
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_client_disconnected_trampoline(void* ctx, uint32_t remaining_clients) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_client_disconnected) {
        try {
            cb->on_client_disconnected(remaining_clients);
        } catch (...) {
        }
    }
}

void VxCoreBridge::on_power_action_trampoline(void* ctx, uint32_t power_action) {
    auto* relay = static_cast<CallbackRelay*>(ctx);
    if (!relay || !relay->alive.load(std::memory_order_acquire)) return;
    std::shared_ptr<const HostCallbacks> cb;
    {
        std::scoped_lock lock(relay->mutex);
        cb = relay->host_cb;
    }
    if (cb && cb->on_power_action) {
        try {
            cb->on_power_action(power_action);
        } catch (...) {
        }
    }
}

} // namespace velox::bridge
