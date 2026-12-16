#include "media/DxgiCapture.h"

#include "media/VirtualDisplayManager.h"

#include <avrt.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <limits>
#include <unordered_map>

namespace velox::media {

namespace {

constexpr uint64_t kFnvOffsetBasis = 14695981039346656037ull;
constexpr uint64_t kFnvPrime = 1099511628211ull;

inline void FnvMixBytes(uint64_t& hash, const void* data, size_t len) noexcept {
    const auto* bytes = static_cast<const uint8_t*>(data);
    for (size_t i = 0; i < len; ++i) {
        hash ^= static_cast<uint64_t>(bytes[i]);
        hash *= kFnvPrime;
    }
}

uint32_t QueryDisplayRefreshHz(const wchar_t* device_name) noexcept {
    DEVMODEW dm{};
    dm.dmSize = sizeof(dm);
    if (EnumDisplaySettingsW(device_name, ENUM_CURRENT_SETTINGS, &dm) && dm.dmDisplayFrequency > 1) {
        return dm.dmDisplayFrequency;
    }
    return 60;
}

std::string WideToUtf8(std::wstring_view wstr) {
    if (wstr.empty()) return {};
    const int needed =
        WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

struct CcdMonitorMeta {
    std::wstring friendly_name;
    bool is_virtual = false;
};

std::unordered_map<std::wstring, CcdMonitorMeta> BuildCcdMonitorMetaMap() {
    std::unordered_map<std::wstring, CcdMonitorMeta> map;
    UINT32 path_count = 0;
    UINT32 mode_count = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count, &mode_count) != ERROR_SUCCESS ||
        path_count == 0) {
        return map;
    }

    std::vector<DISPLAYCONFIG_PATH_INFO> paths(path_count);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(mode_count);
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count, paths.data(), &mode_count, modes.data(), nullptr) !=
        ERROR_SUCCESS) {
        return map;
    }
    paths.resize(path_count);

    for (const auto& path : paths) {
        DISPLAYCONFIG_SOURCE_DEVICE_NAME src_name{};
        src_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        src_name.header.size = sizeof(src_name);
        src_name.header.adapterId = path.sourceInfo.adapterId;
        src_name.header.id = path.sourceInfo.id;
        if (DisplayConfigGetDeviceInfo(&src_name.header) != ERROR_SUCCESS) {
            continue;
        }

        DISPLAYCONFIG_TARGET_DEVICE_NAME tgt_name{};
        tgt_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
        tgt_name.header.size = sizeof(tgt_name);
        tgt_name.header.adapterId = path.targetInfo.adapterId;
        tgt_name.header.id = path.targetInfo.id;

        CcdMonitorMeta meta{};
        if (DisplayConfigGetDeviceInfo(&tgt_name.header) == ERROR_SUCCESS) {
            meta.friendly_name = tgt_name.monitorFriendlyDeviceName;
            meta.is_virtual = VirtualDisplayManager::IsVirtualDisplayDeviceName(tgt_name.monitorFriendlyDeviceName,
                                                                                tgt_name.monitorDevicePath);
        }
        map[src_name.viewGdiDeviceName] = std::move(meta);
    }
    return map;
}

HRESULT DuplicateOutputWithFormatPref(IDXGIOutput* output, ID3D11Device* device, bool prefer_hdr, bool output_is_hdr,
                                      wil::com_ptr<IDXGIOutputDuplication>& out_dupl) {
    out_dupl.reset();
    if (!output || !device) return E_INVALIDARG;

    HRESULT hr = E_NOINTERFACE;
    if (auto output5 = wil::com_ptr<IDXGIOutput>(output).try_query<IDXGIOutput5>()) {
        if (prefer_hdr || output_is_hdr) {
            constexpr DXGI_FORMAT kHdrFormats[] = {
                DXGI_FORMAT_R16G16B16A16_FLOAT,
                DXGI_FORMAT_R10G10B10A2_UNORM,
                DXGI_FORMAT_B8G8R8A8_UNORM,
            };
            hr = output5->DuplicateOutput1(device, 0, ARRAYSIZE(kHdrFormats), kHdrFormats, &out_dupl);
        } else {
            constexpr DXGI_FORMAT kSdrFormats[] = {
                DXGI_FORMAT_B8G8R8A8_UNORM,
                DXGI_FORMAT_R10G10B10A2_UNORM,
            };
            hr = output5->DuplicateOutput1(device, 0, ARRAYSIZE(kSdrFormats), kSdrFormats, &out_dupl);
        }
    }

    if (FAILED(hr)) {
        auto output1 = wil::com_ptr<IDXGIOutput>(output).try_query<IDXGIOutput1>();
        if (!output1) return E_NOINTERFACE;
        hr = output1->DuplicateOutput(device, &out_dupl);
    }
    return hr;
}

} // namespace

DxgiCapture::~DxgiCapture() {
    StopCaptureLoop();
}

uint64_t DxgiCapture::NowMicros() noexcept {
    LARGE_INTEGER freq{};
    LARGE_INTEGER counter{};
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&counter);
    if (freq.QuadPart <= 0) {
        return 0;
    }
    return static_cast<uint64_t>((counter.QuadPart * 1000000LL) / freq.QuadPart);
}

uint64_t DxgiCapture::ComputeCursorShapeHash(uint32_t width, uint32_t height, uint32_t hot_x, uint32_t hot_y,
                                             std::span<const uint8_t> bgra) noexcept {
    uint64_t h = kFnvOffsetBasis;
    FnvMixBytes(h, &width, sizeof(width));
    FnvMixBytes(h, &height, sizeof(height));
    FnvMixBytes(h, &hot_x, sizeof(hot_x));
    FnvMixBytes(h, &hot_y, sizeof(hot_y));
    if (!bgra.empty()) {
        FnvMixBytes(h, bgra.data(), bgra.size());
    }
    return h == 0 ? 1 : h;
}

std::vector<MonitorInfo> DxgiCapture::EnumerateMonitors() {
    std::vector<MonitorInfo> monitors;
    wil::com_ptr<IDXGIFactory6> factory;
    if (FAILED(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)))) {
        return monitors;
    }

    const auto ccd_meta = BuildCcdMonitorMetaMap();

    uint32_t global_index = 0;
    for (UINT adapter_idx = 0;; ++adapter_idx) {
        wil::com_ptr<IDXGIAdapter1> adapter;
        if (factory->EnumAdapters1(adapter_idx, &adapter) == DXGI_ERROR_NOT_FOUND) {
            break;
        }
        DXGI_ADAPTER_DESC1 adapter_desc{};
        if (FAILED(adapter->GetDesc1(&adapter_desc))) {
            continue;
        }
        if ((adapter_desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0) {
            continue;
        }

        for (UINT out_idx = 0;; ++out_idx) {
            wil::com_ptr<IDXGIOutput> output;
            if (adapter->EnumOutputs(out_idx, &output) == DXGI_ERROR_NOT_FOUND) {
                break;
            }
            DXGI_OUTPUT_DESC out_desc{};
            if (FAILED(output->GetDesc(&out_desc)) || !out_desc.AttachedToDesktop) {
                continue;
            }

            MonitorInfo info{};
            info.index = global_index++;
            info.adapter_index = adapter_idx;
            info.output_index = out_idx;
            info.device_name = out_desc.DeviceName;
            info.adapter_name = adapter_desc.Description;
            info.desktop_rect = out_desc.DesktopCoordinates;
            info.width = static_cast<uint32_t>(
                std::max<LONG>(1, out_desc.DesktopCoordinates.right - out_desc.DesktopCoordinates.left));
            info.height = static_cast<uint32_t>(
                std::max<LONG>(1, out_desc.DesktopCoordinates.bottom - out_desc.DesktopCoordinates.top));
            info.refresh_hz = QueryDisplayRefreshHz(out_desc.DeviceName);
            info.rotation = out_desc.Rotation;
            info.is_primary = (out_desc.DesktopCoordinates.left == 0 && out_desc.DesktopCoordinates.top == 0);

            auto meta_it = ccd_meta.find(info.device_name);
            if (meta_it != ccd_meta.end()) {
                info.friendly_name = meta_it->second.friendly_name;
                info.is_virtual = meta_it->second.is_virtual;
            }
            if (!info.is_virtual) {
                info.is_virtual = VirtualDisplayManager::IsVirtualDisplayDeviceName(info.friendly_name, info.adapter_name);
            }
            if (info.friendly_name.empty()) {
                info.friendly_name = L"Display " + std::to_wstring(info.index + 1);
            }

            if (auto out6 = output.try_query<IDXGIOutput6>()) {
                DXGI_OUTPUT_DESC1 desc1{};
                if (SUCCEEDED(out6->GetDesc1(&desc1))) {
                    info.is_hdr = (desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020);
                }
            }
            monitors.push_back(std::move(info));
        }
    }
    return monitors;
}

std::string DxgiCapture::SerializeMonitorsJson(std::span<const MonitorInfo> monitors) {
    nlohmann::json arr = nlohmann::json::array();
    for (const auto& m : monitors) {
        nlohmann::json obj = nlohmann::json::object();
        obj["index"] = m.index;
        obj["id"] = WideToUtf8(m.device_name);
        obj["name"] = WideToUtf8(m.friendly_name.empty() ? m.device_name : m.friendly_name);
        obj["width"] = m.width;
        obj["height"] = m.height;
        obj["hz"] = m.refresh_hz;
        obj["is_primary"] = m.is_primary;
        obj["is_virtual"] = m.is_virtual;
        arr.push_back(std::move(obj));
    }
    return arr.dump();
}

void DxgiCapture::SetDirtyNotifyCallback(DirtyNotifyCallback cb) {
    std::scoped_lock lock(cb_mutex_);
    dirty_cb_ = std::move(cb);
}

void DxgiCapture::SetCursorCaptureCallback(CursorCaptureCallback cb) {
    std::scoped_lock lock(cb_mutex_);
    cursor_capture_cb_ = std::move(cb);
}

HRESULT DxgiCapture::Initialize(uint32_t monitor_index, bool prefer_hdr) {
    std::scoped_lock lock(state_mutex_);
    target_monitor_index_ = monitor_index;
    prefer_hdr_ = prefer_hdr;
    last_cursor_hash_ = 0;
    return CreateDeviceAndDuplication(monitor_index, prefer_hdr);
}

HRESULT DxgiCapture::SwitchMonitor(uint32_t monitor_index, bool prefer_hdr) {
    std::scoped_lock lock(state_mutex_);
    target_monitor_index_ = monitor_index;
    prefer_hdr_ = prefer_hdr;
    last_cursor_hash_ = 0;
    duplication_.reset();
    combined_slots_.clear();
    combined_mode_ = false;
    gpu_copy_texture_.reset();
    return CreateDeviceAndDuplication(monitor_index, prefer_hdr);
}

MonitorInfo DxgiCapture::GetActiveMonitor() const {
    std::scoped_lock lock(state_mutex_);
    return active_monitor_;
}

bool DxgiCapture::RebindThreadToInputDesktop() noexcept {
    wil::unique_hdesk desktop(OpenInputDesktop(0, FALSE, GENERIC_ALL));
    if (!desktop) {
        desktop.reset(OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS | DESKTOP_SWITCHDESKTOP));
    }
    if (!desktop) {
        return false;
    }
    return SetThreadDesktop(desktop.get()) != FALSE;
}

HRESULT DxgiCapture::CreateCombinedDuplications(const std::vector<MonitorInfo>& monitors, bool prefer_hdr) {
    combined_slots_.clear();
    combined_mode_ = false;
    if (monitors.empty()) return DXGI_ERROR_NOT_FOUND;

    // Duplicate all outputs sharing the primary adapter (zero-copy single-GPU composition)
    const uint32_t primary_adapter = monitors[0].adapter_index;
    wil::com_ptr<IDXGIFactory6> factory;
    HRESULT hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&factory));
    if (FAILED(hr)) return hr;

    wil::com_ptr<IDXGIAdapter1> adapter;
    hr = factory->EnumAdapters1(primary_adapter, &adapter);
    if (FAILED(hr)) return hr;

    if (!device_ || !context_) {
        constexpr D3D_FEATURE_LEVEL kLevels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
        D3D_FEATURE_LEVEL achieved = D3D_FEATURE_LEVEL_11_0;
        hr = D3D11CreateDevice(adapter.get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                               D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, kLevels,
                               ARRAYSIZE(kLevels), D3D11_SDK_VERSION, &device_, &achieved, &context_);
        if (FAILED(hr)) {
            hr = D3D11CreateDevice(adapter.get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                   kLevels, ARRAYSIZE(kLevels), D3D11_SDK_VERSION, &device_, &achieved, &context_);
            if (FAILED(hr)) return hr;
        }
        if (auto mt = device_.try_query<ID3D11Multithread>()) {
            mt->SetMultithreadProtected(TRUE);
        }
    }

    factory_ = std::move(factory);
    adapter_ = std::move(adapter);

    LONG min_left = (std::numeric_limits<LONG>::max)();
    LONG min_top = (std::numeric_limits<LONG>::max)();
    LONG max_right = (std::numeric_limits<LONG>::min)();
    LONG max_bottom = (std::numeric_limits<LONG>::min)();
    uint32_t max_hz = 60;
    bool any_hdr = false;

    for (const auto& mon : monitors) {
        if (mon.adapter_index != primary_adapter) continue;
        wil::com_ptr<IDXGIOutput> output;
        if (FAILED(adapter_->EnumOutputs(mon.output_index, &output))) continue;
        wil::com_ptr<IDXGIOutputDuplication> dupl;
        if (FAILED(DuplicateOutputWithFormatPref(output.get(), device_.get(), prefer_hdr, mon.is_hdr, dupl))) {
            continue;
        }
        CombinedOutputSlot slot{};
        slot.info = mon;
        slot.duplication = std::move(dupl);
        combined_slots_.push_back(std::move(slot));

        min_left = std::min(min_left, mon.desktop_rect.left);
        min_top = std::min(min_top, mon.desktop_rect.top);
        max_right = std::max(max_right, mon.desktop_rect.right);
        max_bottom = std::max(max_bottom, mon.desktop_rect.bottom);
        max_hz = std::max(max_hz, mon.refresh_hz);
        any_hdr = any_hdr || mon.is_hdr;
    }

    if (combined_slots_.empty()) {
        return DXGI_ERROR_NOT_FOUND;
    }

    for (auto& slot : combined_slots_) {
        slot.offset_x = slot.info.desktop_rect.left - min_left;
        slot.offset_y = slot.info.desktop_rect.top - min_top;
    }

    active_monitor_ = {};
    active_monitor_.index = VX_MONITOR_ALL_COMBINED;
    active_monitor_.adapter_index = primary_adapter;
    active_monitor_.device_name = L"COMBINED_DESKTOP";
    active_monitor_.friendly_name = L"All Monitors Combined";
    active_monitor_.adapter_name = combined_slots_[0].info.adapter_name;
    active_monitor_.desktop_rect = {min_left, min_top, max_right, max_bottom};
    active_monitor_.width = static_cast<uint32_t>(std::max<LONG>(1, max_right - min_left));
    active_monitor_.height = static_cast<uint32_t>(std::max<LONG>(1, max_bottom - min_top));
    active_monitor_.refresh_hz = max_hz;
    active_monitor_.is_primary = true;
    active_monitor_.is_hdr = any_hdr && prefer_hdr;
    combined_mode_ = true;
    return S_OK;
}

HRESULT DxgiCapture::CreateDeviceAndDuplication(uint32_t monitor_index, bool prefer_hdr) {
    duplication_.reset();
    combined_slots_.clear();
    combined_mode_ = false;
    gpu_copy_texture_.reset();

    const auto monitors = EnumerateMonitors();
    if (monitors.empty()) {
        return DXGI_ERROR_NOT_FOUND;
    }

    if (monitor_index == VX_MONITOR_ALL_COMBINED && monitors.size() > 1) {
        return CreateCombinedDuplications(monitors, prefer_hdr);
    }

    const MonitorInfo& chosen =
        (monitor_index < monitors.size()) ? monitors[monitor_index] : monitors[0];

    wil::com_ptr<IDXGIFactory6> factory;
    HRESULT hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&factory));
    if (FAILED(hr)) {
        return hr;
    }

    wil::com_ptr<IDXGIAdapter1> adapter;
    hr = factory->EnumAdapters1(chosen.adapter_index, &adapter);
    if (FAILED(hr)) {
        return hr;
    }

    wil::com_ptr<IDXGIOutput> output;
    hr = adapter->EnumOutputs(chosen.output_index, &output);
    if (FAILED(hr)) {
        return hr;
    }

    bool need_new_device = !device_ || !context_ || !adapter_;
    if (!need_new_device) {
        DXGI_ADAPTER_DESC1 cur_desc{};
        DXGI_ADAPTER_DESC1 new_desc{};
        if (FAILED(adapter_->GetDesc1(&cur_desc)) || FAILED(adapter->GetDesc1(&new_desc)) ||
            std::memcmp(&cur_desc.AdapterLuid, &new_desc.AdapterLuid, sizeof(LUID)) != 0) {
            need_new_device = true;
        }
    }

    if (need_new_device) {
        device_.reset();
        context_.reset();

        constexpr D3D_FEATURE_LEVEL kLevels[] = {
            D3D_FEATURE_LEVEL_11_1,
            D3D_FEATURE_LEVEL_11_0,
        };
        const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
        D3D_FEATURE_LEVEL achieved = D3D_FEATURE_LEVEL_11_0;
        hr = D3D11CreateDevice(adapter.get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, flags, kLevels, ARRAYSIZE(kLevels),
                               D3D11_SDK_VERSION, &device_, &achieved, &context_);
        if (FAILED(hr)) {
            hr = D3D11CreateDevice(adapter.get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                   kLevels, ARRAYSIZE(kLevels), D3D11_SDK_VERSION, &device_, &achieved, &context_);
            if (FAILED(hr)) {
                return hr;
            }
        }

        if (auto mt = device_.try_query<ID3D11Multithread>()) {
            mt->SetMultithreadProtected(TRUE);
        }
    }

    factory_ = std::move(factory);
    adapter_ = std::move(adapter);

    hr = DuplicateOutputWithFormatPref(output.get(), device_.get(), prefer_hdr, chosen.is_hdr, duplication_);
    if (FAILED(hr)) {
        return hr;
    }

    active_monitor_ = chosen;
    return S_OK;
}

HRESULT DxgiCapture::RecoverAccessLost() {
    duplication_.reset();
    combined_slots_.clear();
    combined_mode_ = false;
    gpu_copy_texture_.reset();
    last_cursor_hash_ = 0;

    constexpr DWORD kBackoffMs[] = {0, 10, 20, 35};
    HRESULT last_hr = DXGI_ERROR_ACCESS_LOST;
    for (DWORD delay_ms : kBackoffMs) {
        if (delay_ms > 0) {
            Sleep(delay_ms);
        }
        RebindThreadToInputDesktop();
        last_hr = CreateDeviceAndDuplication(target_monitor_index_, prefer_hdr_);
        if (SUCCEEDED(last_hr)) {
            recovery_count_.fetch_add(1, std::memory_order_relaxed);
            return S_OK;
        }
    }
    return last_hr;
}

bool DxgiCapture::DetectFrameVisualChange(IDXGIOutputDuplication* dupl, const DXGI_OUTDUPL_FRAME_INFO& frame_info) {
    if (!dupl) return false;
    if (frame_info.TotalMetadataBufferSize == 0) {
        return frame_info.AccumulatedFrames > 0 || frame_info.LastPresentTime.QuadPart != 0;
    }

    if (dirty_rect_scratch_.size() < frame_info.TotalMetadataBufferSize) {
        dirty_rect_scratch_.resize(frame_info.TotalMetadataBufferSize);
    }

    UINT move_bytes = 0;
    const HRESULT move_hr = dupl->GetFrameMoveRects(
        static_cast<UINT>(dirty_rect_scratch_.size()),
        reinterpret_cast<DXGI_OUTDUPL_MOVE_RECT*>(dirty_rect_scratch_.data()), &move_bytes);
    if (SUCCEEDED(move_hr) && move_bytes > 0) {
        return true;
    }

    UINT dirty_bytes = 0;
    const HRESULT dirty_hr = dupl->GetFrameDirtyRects(
        static_cast<UINT>(dirty_rect_scratch_.size()),
        reinterpret_cast<RECT*>(dirty_rect_scratch_.data()), &dirty_bytes);
    if (SUCCEEDED(dirty_hr) && dirty_bytes > 0) {
        return true;
    }

    return frame_info.AccumulatedFrames > 0;
}

void DxgiCapture::PollHostCursorCaptureState() {
    bool captured = false;

    CURSORINFO ci{};
    ci.cbSize = sizeof(ci);
    if (GetCursorInfo(&ci)) {
        if ((ci.flags & CURSOR_SHOWING) == 0) {
            captured = true;
        }
    }

    if (!captured) {
        RECT clip_rc{};
        if (GetClipCursor(&clip_rc)) {
            const LONG clip_w = clip_rc.right - clip_rc.left;
            const LONG clip_h = clip_rc.bottom - clip_rc.top;
            const LONG mon_w = std::max<LONG>(1, active_monitor_.desktop_rect.right - active_monitor_.desktop_rect.left);
            const LONG mon_h = std::max<LONG>(1, active_monitor_.desktop_rect.bottom - active_monitor_.desktop_rect.top);
            // Tight cursor confinement inside a game window / center crosshair box indicates FPS capture
            if (clip_w > 0 && clip_h > 0 && (clip_w < (mon_w * 90) / 100 || clip_h < (mon_h * 90) / 100)) {
                captured = true;
            }
        }
    }

    const bool prev = last_cursor_captured_.exchange(captured, std::memory_order_relaxed);
    if (!cursor_capture_initialized_ || prev != captured) {
        cursor_capture_initialized_ = true;
        CursorCaptureCallback cb;
        {
            std::scoped_lock lock(cb_mutex_);
            cb = cursor_capture_cb_;
        }
        if (cb) {
            cb(captured);
        }
    }
}

bool DxgiCapture::ConvertPointerShapeToBgra(const DXGI_OUTDUPL_POINTER_SHAPE_INFO& shape_info,
                                            std::span<const uint8_t> raw_shape, std::vector<uint8_t>& out_bgra,
                                            uint32_t& out_width, uint32_t& out_height) const {
    if (shape_info.Width == 0 || shape_info.Height == 0 || shape_info.Pitch == 0 || raw_shape.empty()) {
        return false;
    }

    out_width = shape_info.Width;
    if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME) {
        out_height = shape_info.Height / 2;
        if (out_height == 0) return false;
        const size_t plane_bytes = static_cast<size_t>(shape_info.Pitch) * out_height;
        if (raw_shape.size() < plane_bytes * 2) return false;

        out_bgra.assign(static_cast<size_t>(out_width) * out_height * 4, 0);
        const uint8_t* and_mask = raw_shape.data();
        const uint8_t* xor_mask = raw_shape.data() + plane_bytes;

        for (uint32_t y = 0; y < out_height; ++y) {
            for (uint32_t x = 0; x < out_width; ++x) {
                const uint8_t bit_mask = static_cast<uint8_t>(0x80u >> (x & 7u));
                const size_t byte_off = static_cast<size_t>(y) * shape_info.Pitch + (x >> 3u);
                const bool and_bit = (and_mask[byte_off] & bit_mask) != 0;
                const bool xor_bit = (xor_mask[byte_off] & bit_mask) != 0;
                uint8_t* dst = &out_bgra[(static_cast<size_t>(y) * out_width + x) * 4];

                if (!and_bit && !xor_bit) {
                    dst[0] = 0;
                    dst[1] = 0;
                    dst[2] = 0;
                    dst[3] = 255;
                } else if (!and_bit && xor_bit) {
                    dst[0] = 255;
                    dst[1] = 255;
                    dst[2] = 255;
                    dst[3] = 255;
                } else if (and_bit && !xor_bit) {
                    dst[0] = 0;
                    dst[1] = 0;
                    dst[2] = 0;
                    dst[3] = 0;
                } else {
                    dst[0] = 255;
                    dst[1] = 255;
                    dst[2] = 255;
                    dst[3] = 230;
                }
            }
        }
        return true;
    }

    out_height = shape_info.Height;
    const size_t required = static_cast<size_t>(shape_info.Pitch) * out_height;
    if (raw_shape.size() < required || shape_info.Pitch < out_width * 4) {
        return false;
    }

    out_bgra.resize(static_cast<size_t>(out_width) * out_height * 4);
    if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR) {
        for (uint32_t y = 0; y < out_height; ++y) {
            std::memcpy(&out_bgra[static_cast<size_t>(y) * out_width * 4],
                        raw_shape.data() + static_cast<size_t>(y) * shape_info.Pitch,
                        static_cast<size_t>(out_width) * 4);
        }
        return true;
    }

    if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR) {
        for (uint32_t y = 0; y < out_height; ++y) {
            const uint8_t* src_row = raw_shape.data() + static_cast<size_t>(y) * shape_info.Pitch;
            uint8_t* dst_row = &out_bgra[static_cast<size_t>(y) * out_width * 4];
            for (uint32_t x = 0; x < out_width; ++x) {
                const uint8_t b = src_row[x * 4 + 0];
                const uint8_t g = src_row[x * 4 + 1];
                const uint8_t r = src_row[x * 4 + 2];
                const uint8_t mask = src_row[x * 4 + 3];
                if (mask == 0) {
                    dst_row[x * 4 + 0] = b;
                    dst_row[x * 4 + 1] = g;
                    dst_row[x * 4 + 2] = r;
                    dst_row[x * 4 + 3] = 255;
                } else if (b == 0 && g == 0 && r == 0) {
                    dst_row[x * 4 + 0] = 0;
                    dst_row[x * 4 + 1] = 0;
                    dst_row[x * 4 + 2] = 0;
                    dst_row[x * 4 + 3] = 0;
                } else {
                    dst_row[x * 4 + 0] = static_cast<uint8_t>(b ^ 0xFFu);
                    dst_row[x * 4 + 1] = static_cast<uint8_t>(g ^ 0xFFu);
                    dst_row[x * 4 + 2] = static_cast<uint8_t>(r ^ 0xFFu);
                    dst_row[x * 4 + 3] = 255;
                }
            }
        }
        return true;
    }

    return false;
}

void DxgiCapture::ExtractAndEmitCursor(IDXGIOutputDuplication* dupl, const DXGI_OUTDUPL_FRAME_INFO& frame_info,
                                       LONG origin_offset_x, LONG origin_offset_y, const CursorCallback& cursor_cb) {
    if (!cursor_cb || !dupl) {
        return;
    }

    bool cursor_changed = false;
    bool shape_updated = false;
    std::vector<uint8_t> new_bgra;

    if (frame_info.LastMouseUpdateTime.QuadPart != 0) {
        const float w = static_cast<float>(std::max<uint32_t>(1, active_monitor_.width));
        const float h = static_cast<float>(std::max<uint32_t>(1, active_monitor_.height));
        const float nx = std::clamp(static_cast<float>(frame_info.PointerPosition.Position.x + origin_offset_x) / w,
                                    0.0f, 1.0f);
        const float ny = std::clamp(static_cast<float>(frame_info.PointerPosition.Position.y + origin_offset_y) / h,
                                    0.0f, 1.0f);
        const bool vis = frame_info.PointerPosition.Visible != FALSE;
        if (nx != last_cursor_x_ || ny != last_cursor_y_ || vis != last_cursor_visible_) {
            last_cursor_x_ = nx;
            last_cursor_y_ = ny;
            last_cursor_visible_ = vis;
            cursor_changed = true;
        }
    }

    if (frame_info.PointerShapeBufferSize > 0) {
        if (pointer_shape_scratch_.size() < frame_info.PointerShapeBufferSize) {
            pointer_shape_scratch_.resize(frame_info.PointerShapeBufferSize);
        }
        UINT required_size = 0;
        DXGI_OUTDUPL_POINTER_SHAPE_INFO shape_info{};
        const HRESULT hr = dupl->GetFramePointerShape(
            static_cast<UINT>(pointer_shape_scratch_.size()), pointer_shape_scratch_.data(), &required_size, &shape_info);
        if (SUCCEEDED(hr) && required_size > 0) {
            uint32_t conv_w = 0;
            uint32_t conv_h = 0;
            if (ConvertPointerShapeToBgra(
                    shape_info, std::span<const uint8_t>(pointer_shape_scratch_.data(), required_size), new_bgra,
                    conv_w, conv_h)) {
                const uint32_t hot_x = static_cast<uint32_t>(std::max<INT>(0, shape_info.HotSpot.x));
                const uint32_t hot_y = static_cast<uint32_t>(std::max<INT>(0, shape_info.HotSpot.y));
                const uint64_t hash = ComputeCursorShapeHash(conv_w, conv_h, hot_x, hot_y, new_bgra);
                if (hash != last_cursor_hash_) {
                    last_cursor_hash_ = hash;
                    last_cursor_w_ = conv_w;
                    last_cursor_h_ = conv_h;
                    last_cursor_hot_x_ = hot_x;
                    last_cursor_hot_y_ = hot_y;
                    shape_updated = true;
                    cursor_changed = true;
                }
            }
        }
    }

    if (!cursor_changed) {
        return;
    }

    HardwareCursorUpdate update{};
    update.norm_x = last_cursor_x_;
    update.norm_y = last_cursor_y_;
    update.visible = last_cursor_visible_;
    update.shape_hash = last_cursor_hash_;
    update.width = last_cursor_w_;
    update.height = last_cursor_h_;
    update.hot_x = last_cursor_hot_x_;
    update.hot_y = last_cursor_hot_y_;
    if (shape_updated) {
        update.bgra_pixels = std::move(new_bgra);
    }
    cursor_cb(update);
}

HRESULT DxgiCapture::AcquireCombinedFrame(uint32_t timeout_ms, CapturedDesktopFrame& out_frame,
                                          const CursorCallback& cursor_cb) {
    if (combined_slots_.empty()) {
        return RecoverAccessLost();
    }

    const UINT per_slot_timeout = std::max<UINT>(1u, timeout_ms / static_cast<UINT>(combined_slots_.size()));
    bool any_visual_change = false;
    bool need_recover = false;
    DXGI_FORMAT canvas_format = prefer_hdr_ ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_B8G8R8A8_UNORM;

    for (auto& slot : combined_slots_) {
        if (!slot.duplication) continue;
        DXGI_OUTDUPL_FRAME_INFO info{};
        wil::com_ptr<IDXGIResource> res;
        const HRESULT hr = slot.duplication->AcquireNextFrame(per_slot_timeout, &info, &res);
        if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_INVALID_CALL) {
            need_recover = true;
            break;
        }
        if (FAILED(hr)) {
            continue;
        }

        auto rel = wil::scope_exit([&] { slot.duplication->ReleaseFrame(); });
        ExtractAndEmitCursor(slot.duplication.get(), info, slot.offset_x, slot.offset_y, cursor_cb);

        if (info.LastPresentTime.QuadPart != 0 && res) {
            auto src_tex = res.try_query<ID3D11Texture2D>();
            if (!src_tex) continue;
            D3D11_TEXTURE2D_DESC src_desc{};
            src_tex->GetDesc(&src_desc);
            canvas_format = src_desc.Format;

            if (!gpu_copy_texture_ || gpu_copy_desc_.Width != active_monitor_.width ||
                gpu_copy_desc_.Height != active_monitor_.height || gpu_copy_desc_.Format != canvas_format) {
                gpu_copy_texture_.reset();
                D3D11_TEXTURE2D_DESC cd{};
                cd.Width = active_monitor_.width;
                cd.Height = active_monitor_.height;
                cd.MipLevels = 1;
                cd.ArraySize = 1;
                cd.Format = canvas_format;
                cd.SampleDesc.Count = 1;
                cd.Usage = D3D11_USAGE_DEFAULT;
                cd.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
                if (FAILED(device_->CreateTexture2D(&cd, nullptr, &gpu_copy_texture_))) {
                    return E_FAIL;
                }
                gpu_copy_desc_ = cd;
            }

            if (src_desc.Format == gpu_copy_desc_.Format) {
                context_->CopySubresourceRegion(gpu_copy_texture_.get(), 0, static_cast<UINT>(slot.offset_x),
                                                static_cast<UINT>(slot.offset_y), 0, src_tex.get(), 0, nullptr);
            }
            if (DetectFrameVisualChange(slot.duplication.get(), info)) {
                any_visual_change = true;
            }
        }
    }

    if (need_recover) {
        return RecoverAccessLost();
    }

    DirtyNotifyCallback dirty_cb;
    {
        std::scoped_lock lock(cb_mutex_);
        dirty_cb = dirty_cb_;
    }
    if (dirty_cb) {
        dirty_cb(any_visual_change);
    }

    if (!gpu_copy_texture_) {
        return DXGI_ERROR_WAIT_TIMEOUT;
    }
    if (!any_visual_change && !force_emit_frame_.exchange(false, std::memory_order_acq_rel)) {
        return DXGI_ERROR_WAIT_TIMEOUT;
    }
    if (any_visual_change) {
        force_emit_frame_.store(false, std::memory_order_release);
    }

    out_frame.texture = gpu_copy_texture_;
    out_frame.width = gpu_copy_desc_.Width;
    out_frame.height = gpu_copy_desc_.Height;
    out_frame.format = gpu_copy_desc_.Format;
    out_frame.pts_us = NowMicros();
    out_frame.is_hdr =
        (gpu_copy_desc_.Format == DXGI_FORMAT_R16G16B16A16_FLOAT || gpu_copy_desc_.Format == DXGI_FORMAT_R10G10B10A2_UNORM);
    out_frame.has_visual_change = any_visual_change;
    return S_OK;
}

HRESULT DxgiCapture::AcquireFrame(uint32_t timeout_ms, CapturedDesktopFrame& out_frame,
                                  CursorCallback const& cursor_cb) {
    std::scoped_lock lock(state_mutex_);
    PollHostCursorCaptureState();

    if (combined_mode_) {
        return AcquireCombinedFrame(timeout_ms, out_frame, cursor_cb);
    }

    if (!duplication_) {
        HRESULT hr = RecoverAccessLost();
        if (FAILED(hr)) {
            return hr;
        }
        if (combined_mode_) {
            return AcquireCombinedFrame(timeout_ms, out_frame, cursor_cb);
        }
    }

    DXGI_OUTDUPL_FRAME_INFO frame_info{};
    wil::com_ptr<IDXGIResource> desktop_resource;
    HRESULT hr = duplication_->AcquireNextFrame(timeout_ms, &frame_info, &desktop_resource);
    if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_INVALID_CALL) {
        hr = RecoverAccessLost();
        if (FAILED(hr)) {
            return hr;
        }
        hr = duplication_->AcquireNextFrame(timeout_ms, &frame_info, &desktop_resource);
    }
    if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
        DirtyNotifyCallback dirty_cb;
        {
            std::scoped_lock cb_lock(cb_mutex_);
            dirty_cb = dirty_cb_;
        }
        if (dirty_cb) {
            dirty_cb(false);
        }
        if (gpu_copy_texture_ && force_emit_frame_.exchange(false, std::memory_order_acq_rel)) {
            out_frame.texture = gpu_copy_texture_;
            out_frame.width = gpu_copy_desc_.Width;
            out_frame.height = gpu_copy_desc_.Height;
            out_frame.format = gpu_copy_desc_.Format;
            out_frame.pts_us = NowMicros();
            out_frame.is_hdr = (gpu_copy_desc_.Format == DXGI_FORMAT_R16G16B16A16_FLOAT ||
                                gpu_copy_desc_.Format == DXGI_FORMAT_R10G10B10A2_UNORM);
            out_frame.has_visual_change = true;
            return S_OK;
        }
        return hr;
    }
    if (FAILED(hr)) {
        return hr;
    }

    auto release_guard = wil::scope_exit([&] {
        if (duplication_) {
            duplication_->ReleaseFrame();
        }
    });

    ExtractAndEmitCursor(duplication_.get(), frame_info, 0, 0, cursor_cb);

    const bool has_visual_change =
        (frame_info.LastPresentTime.QuadPart != 0) && DetectFrameVisualChange(duplication_.get(), frame_info);

    DirtyNotifyCallback dirty_cb;
    {
        std::scoped_lock cb_lock(cb_mutex_);
        dirty_cb = dirty_cb_;
    }
    if (dirty_cb) {
        dirty_cb(has_visual_change);
    }

    if (frame_info.LastPresentTime.QuadPart == 0 || !desktop_resource) {
        if (gpu_copy_texture_ && force_emit_frame_.exchange(false, std::memory_order_acq_rel)) {
            out_frame.texture = gpu_copy_texture_;
            out_frame.width = gpu_copy_desc_.Width;
            out_frame.height = gpu_copy_desc_.Height;
            out_frame.format = gpu_copy_desc_.Format;
            out_frame.pts_us = NowMicros();
            out_frame.is_hdr = (gpu_copy_desc_.Format == DXGI_FORMAT_R16G16B16A16_FLOAT ||
                                gpu_copy_desc_.Format == DXGI_FORMAT_R10G10B10A2_UNORM);
            out_frame.has_visual_change = true;
            return S_OK;
        }
        return DXGI_ERROR_WAIT_TIMEOUT;
    }

    auto acquired_tex = desktop_resource.try_query<ID3D11Texture2D>();
    if (!acquired_tex) {
        return E_NOINTERFACE;
    }

    D3D11_TEXTURE2D_DESC src_desc{};
    acquired_tex->GetDesc(&src_desc);

    if (!gpu_copy_texture_ || gpu_copy_desc_.Width != src_desc.Width || gpu_copy_desc_.Height != src_desc.Height ||
        gpu_copy_desc_.Format != src_desc.Format) {
        gpu_copy_texture_.reset();
        D3D11_TEXTURE2D_DESC copy_desc{};
        copy_desc.Width = src_desc.Width;
        copy_desc.Height = src_desc.Height;
        copy_desc.MipLevels = 1;
        copy_desc.ArraySize = 1;
        copy_desc.Format = src_desc.Format;
        copy_desc.SampleDesc.Count = 1;
        copy_desc.SampleDesc.Quality = 0;
        copy_desc.Usage = D3D11_USAGE_DEFAULT;
        copy_desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
        copy_desc.CPUAccessFlags = 0;
        copy_desc.MiscFlags = 0;

        hr = device_->CreateTexture2D(&copy_desc, nullptr, &gpu_copy_texture_);
        if (FAILED(hr)) {
            return hr;
        }
        gpu_copy_desc_ = copy_desc;
    }

    // Zero-copy GPU-to-GPU copy stays strictly in VRAM so ReleaseFrame() runs immediately.
    context_->CopyResource(gpu_copy_texture_.get(), acquired_tex.get());
    force_emit_frame_.store(false, std::memory_order_release);

    out_frame.texture = gpu_copy_texture_;
    out_frame.width = src_desc.Width;
    out_frame.height = src_desc.Height;
    out_frame.format = src_desc.Format;
    out_frame.pts_us = NowMicros();
    out_frame.is_hdr = (src_desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT ||
                        src_desc.Format == DXGI_FORMAT_R10G10B10A2_UNORM);
    out_frame.has_visual_change = has_visual_change;
    return S_OK;
}

HRESULT DxgiCapture::StartCaptureLoop(uint32_t target_fps, FrameCallback frame_cb, CursorCallback cursor_cb) {
    if (running_.exchange(true, std::memory_order_acq_rel)) {
        return S_FALSE;
    }
    const uint32_t clamped_fps = std::clamp(target_fps, 15u, 240u);
    capture_thread_ = std::thread([this, clamped_fps, fcb = std::move(frame_cb), ccb = std::move(cursor_cb)]() {
        DWORD mmcss_task_idx = 0;
        HANDLE mmcss_handle = AvSetMmThreadCharacteristicsW(L"Games", &mmcss_task_idx);
        auto revert_mmcss = wil::scope_exit([&] {
            if (mmcss_handle) {
                AvRevertMmThreadCharacteristics(mmcss_handle);
            }
        });

        RebindThreadToInputDesktop();
        const uint64_t frame_interval_us = 1000000ull / clamped_fps;
        const uint32_t wait_ms = std::max<uint32_t>(4u, static_cast<uint32_t>(frame_interval_us / 1000ull));

        while (running_.load(std::memory_order_acquire)) {
            const uint64_t loop_start = NowMicros();
            CapturedDesktopFrame frame{};
            const HRESULT hr = AcquireFrame(wait_ms, frame, ccb);
            if (SUCCEEDED(hr) && frame.texture && fcb) {
                fcb(frame);
            } else if (hr != DXGI_ERROR_WAIT_TIMEOUT && FAILED(hr)) {
                Sleep(15);
            }

            const uint64_t elapsed = NowMicros() - loop_start;
            if (elapsed + 1500 < frame_interval_us) {
                Sleep(static_cast<DWORD>((frame_interval_us - elapsed) / 1000ull));
            }
        }
    });
    return S_OK;
}

void DxgiCapture::StopCaptureLoop() {
    running_.store(false, std::memory_order_release);
    if (capture_thread_.joinable()) {
        capture_thread_.join();
    }
    std::scoped_lock lock(state_mutex_);
    duplication_.reset();
    combined_slots_.clear();
    combined_mode_ = false;
    gpu_copy_texture_.reset();
}

} // namespace velox::media
