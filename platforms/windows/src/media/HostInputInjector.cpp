#include "media/HostInputInjector.h"

#include <nlohmann/json.hpp>
#include <powrprof.h>
#include <shlobj.h>
#include <wincodec.h>
#include <wil/com.h>

#ifdef _MSC_VER
#pragma comment(lib, "powrprof.lib")
#pragma comment(lib, "windowscodecs.lib")
#endif

#include <algorithm>
#include <cmath>
#include <cstring>
#include <type_traits>
#include <vector>

namespace velox::media {

std::atomic<bool> HostInputInjector::g_block_local_physical_input_{false};

namespace {

constexpr uint32_t kVigemErrorNone = 0x20000000u;

struct ScopedComApt {
    bool should_uninit = false;
    explicit ScopedComApt(DWORD flags = COINIT_MULTITHREADED) noexcept {
        const HRESULT hr = CoInitializeEx(nullptr, flags);
        should_uninit = (hr == S_OK || hr == S_FALSE);
    }
    ~ScopedComApt() {
        if (should_uninit) CoUninitialize();
    }
    ScopedComApt(const ScopedComApt&) = delete;
    ScopedComApt& operator=(const ScopedComApt&) = delete;
};

// Official ViGEmClient XUSB_REPORT ABI layout (12 bytes)
#pragma pack(push, 1)
struct XusbReportAbi {
    uint16_t wButtons;
    uint8_t bLeftTrigger;
    uint8_t bRightTrigger;
    int16_t sThumbLX;
    int16_t sThumbLY;
    int16_t sThumbRX;
    int16_t sThumbRY;
};
#pragma pack(pop)
static_assert(sizeof(XusbReportAbi) == 12, "XUSB_REPORT ABI mismatch");

using PFN_vigem_alloc = void* (*)();
using PFN_vigem_free = void (*)(void*);
using PFN_vigem_connect = uint32_t (*)(void*);
using PFN_vigem_disconnect = void (*)(void*);
using PFN_vigem_target_x360_alloc = void* (*)();
using PFN_vigem_target_free = void (*)(void*);
using PFN_vigem_target_add = uint32_t (*)(void*, void*);
using PFN_vigem_target_remove = uint32_t (*)(void*, void*);
using PFN_vigem_target_x360_update = uint32_t (*)(void*, void*, XusbReportAbi);
using PFN_x360_notify = void(CALLBACK*)(void*, void*, uint8_t, uint8_t, uint8_t, void*);
using PFN_vigem_target_x360_register_notification = uint32_t (*)(void*, void*, PFN_x360_notify, void*);
using PFN_vigem_target_x360_unregister_notification = void (*)(void*);

// Windows 10 1809+ Synthetic Pointer Device ABI (`user32.dll`)
using PFN_CreateSyntheticPointerDevice = HANDLE(WINAPI*)(POINTER_INPUT_TYPE pointerType, ULONG maxCount,
                                                         POINTER_FEEDBACK_MODE mode);
using PFN_InjectSyntheticPointerInput = BOOL(WINAPI*)(HANDLE device, const POINTER_TYPE_INFO* pointerInfo,
                                                      UINT32 count);
using PFN_DestroySyntheticPointerDevice = VOID(WINAPI*)(HANDLE device);

bool IsExtendedVirtualKey(uint32_t vk, UINT scancode_ex) noexcept {
    if ((scancode_ex & 0xFF00u) == 0xE000u || (scancode_ex & 0xFF00u) == 0xE100u) {
        return true;
    }
    switch (vk) {
        case VK_RCONTROL:
        case VK_RMENU:
        case VK_INSERT:
        case VK_DELETE:
        case VK_HOME:
        case VK_END:
        case VK_PRIOR:
        case VK_NEXT:
        case VK_LEFT:
        case VK_UP:
        case VK_RIGHT:
        case VK_DOWN:
        case VK_NUMLOCK:
        case VK_DIVIDE:
        case VK_LWIN:
        case VK_RWIN:
        case VK_APPS:
            return true;
        default:
            return false;
    }
}

INPUT MakeKeyboardInput(uint32_t vk, bool pressed) noexcept {
    INPUT inp{};
    inp.type = INPUT_KEYBOARD;
    inp.ki.dwExtraInfo = HostInputInjector::kVeloxInjectedExtraInfo;
    const UINT scan_ex = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC_EX);
    if (scan_ex != 0) {
        inp.ki.wScan = static_cast<WORD>(scan_ex & 0xFFu);
        inp.ki.dwFlags = KEYEVENTF_SCANCODE;
        if (IsExtendedVirtualKey(vk, scan_ex)) {
            inp.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
        }
    } else {
        inp.ki.wVk = static_cast<WORD>(vk);
    }
    if (!pressed) {
        inp.ki.dwFlags |= KEYEVENTF_KEYUP;
    }
    return inp;
}

uint16_t MapVxGamepadButtonsToXusb(uint32_t vx_buttons) noexcept {
    uint16_t out = 0;
    if (vx_buttons & VX_GAMEPAD_DPAD_UP) out |= 0x0001u;
    if (vx_buttons & VX_GAMEPAD_DPAD_DOWN) out |= 0x0002u;
    if (vx_buttons & VX_GAMEPAD_DPAD_LEFT) out |= 0x0004u;
    if (vx_buttons & VX_GAMEPAD_DPAD_RIGHT) out |= 0x0008u;
    if (vx_buttons & VX_GAMEPAD_START) out |= 0x0010u;
    if (vx_buttons & VX_GAMEPAD_BACK) out |= 0x0020u;
    if (vx_buttons & VX_GAMEPAD_LEFT_THUMB) out |= 0x0040u;
    if (vx_buttons & VX_GAMEPAD_RIGHT_THUMB) out |= 0x0080u;
    if (vx_buttons & VX_GAMEPAD_LEFT_SHOULDER) out |= 0x0100u;
    if (vx_buttons & VX_GAMEPAD_RIGHT_SHOULDER) out |= 0x0200u;
    if (vx_buttons & VX_GAMEPAD_GUIDE) out |= 0x0400u;
    if (vx_buttons & VX_GAMEPAD_A) out |= 0x1000u;
    if (vx_buttons & VX_GAMEPAD_B) out |= 0x2000u;
    if (vx_buttons & VX_GAMEPAD_X) out |= 0x4000u;
    if (vx_buttons & VX_GAMEPAD_Y) out |= 0x8000u;
    return out;
}

int16_t FloatAxisToInt16(float v) noexcept {
    const float clamped = std::clamp(v, -1.0f, 1.0f);
    return clamped >= 0.0f ? static_cast<int16_t>(std::lround(clamped * 32767.0f))
                           : static_cast<int16_t>(std::lround(clamped * 32768.0f));
}

uint8_t FloatTriggerToByte(float v) noexcept {
    return static_cast<uint8_t>(std::lround(std::clamp(v, 0.0f, 1.0f) * 255.0f));
}

bool EnableProcessPrivilege(LPCWSTR privilege_name) noexcept {
    HANDLE raw_tok = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &raw_tok)) {
        return false;
    }
    wil::unique_handle tok(raw_tok);
    LUID luid{};
    if (!LookupPrivilegeValueW(nullptr, privilege_name, &luid)) {
        return false;
    }
    TOKEN_PRIVILEGES tp{};
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Luid = luid;
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    return AdjustTokenPrivileges(tok.get(), FALSE, &tp, sizeof(tp), nullptr, nullptr) != FALSE &&
           GetLastError() == ERROR_SUCCESS;
}

bool DecodePngToBgra(std::span<const uint8_t> png_data, std::vector<uint8_t>& out_bgra, uint32_t& out_w,
                     uint32_t& out_h) {
    out_bgra.clear();
    out_w = 0;
    out_h = 0;
    if (png_data.empty()) return false;
    ScopedComApt com_apt(COINIT_MULTITHREADED);

    wil::com_ptr<IWICImagingFactory> wic;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic)))) {
        return false;
    }
    wil::com_ptr<IWICStream> stream;
    if (FAILED(wic->CreateStream(&stream))) return false;
    if (FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(png_data.data()), static_cast<DWORD>(png_data.size())))) {
        return false;
    }
    wil::com_ptr<IWICBitmapDecoder> decoder;
    if (FAILED(wic->CreateDecoderFromStream(stream.get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder))) {
        return false;
    }
    wil::com_ptr<IWICBitmapFrameDecode> frame;
    if (FAILED(decoder->GetFrame(0, &frame))) return false;
    UINT w = 0, h = 0;
    if (FAILED(frame->GetSize(&w, &h)) || w == 0 || h == 0) return false;

    wil::com_ptr<IWICFormatConverter> conv;
    if (FAILED(wic->CreateFormatConverter(&conv))) return false;
    if (FAILED(conv->Initialize(frame.get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0.0,
                                WICBitmapPaletteTypeCustom))) {
        return false;
    }
    const UINT stride = w * 4;
    out_bgra.resize(static_cast<size_t>(stride) * h);
    if (FAILED(conv->CopyPixels(nullptr, stride, static_cast<UINT>(out_bgra.size()), out_bgra.data()))) {
        out_bgra.clear();
        return false;
    }
    out_w = w;
    out_h = h;
    return true;
}

bool EncodeBgraToPng(std::span<const uint8_t> bgra, uint32_t w, uint32_t h, std::vector<uint8_t>& out_png) {
    out_png.clear();
    if (bgra.size() < static_cast<size_t>(w) * h * 4 || w == 0 || h == 0) return false;
    ScopedComApt com_apt(COINIT_MULTITHREADED);

    wil::com_ptr<IWICImagingFactory> wic;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic)))) {
        return false;
    }
    wil::com_ptr<IStream> mem_stream;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &mem_stream))) return false;

    wil::com_ptr<IWICBitmapEncoder> enc;
    if (FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &enc))) return false;
    if (FAILED(enc->Initialize(mem_stream.get(), WICBitmapEncoderNoCache))) return false;

    wil::com_ptr<IWICBitmapFrameEncode> frame;
    if (FAILED(enc->CreateNewFrame(&frame, nullptr))) return false;
    if (FAILED(frame->Initialize(nullptr))) return false;
    if (FAILED(frame->SetSize(w, h))) return false;
    WICPixelFormatGUID pf = GUID_WICPixelFormat32bppBGRA;
    if (FAILED(frame->SetPixelFormat(&pf))) return false;
    if (FAILED(frame->WritePixels(h, w * 4, w * h * 4, const_cast<BYTE*>(bgra.data())))) return false;
    if (FAILED(frame->Commit()) || FAILED(enc->Commit())) return false;

    HGLOBAL hg = nullptr;
    if (FAILED(GetHGlobalFromStream(mem_stream.get(), &hg)) || !hg) return false;
    STATSTG st{};
    mem_stream->Stat(&st, STATFLAG_NONAME);
    const size_t sz = static_cast<size_t>(st.cbSize.QuadPart);
    void* ptr = GlobalLock(hg);
    if (!ptr || sz == 0) return false;
    auto unlock = wil::scope_exit([&] { GlobalUnlock(hg); });
    out_png.assign(static_cast<const uint8_t*>(ptr), static_cast<const uint8_t*>(ptr) + sz);
    return true;
}

} // namespace

struct HostInputInjector::ViGEmApi {
    wil::unique_hmodule dll;
    PFN_vigem_alloc alloc = nullptr;
    PFN_vigem_free free = nullptr;
    PFN_vigem_connect connect = nullptr;
    PFN_vigem_disconnect disconnect = nullptr;
    PFN_vigem_target_x360_alloc x360_alloc = nullptr;
    PFN_vigem_target_free target_free = nullptr;
    PFN_vigem_target_add target_add = nullptr;
    PFN_vigem_target_remove target_remove = nullptr;
    PFN_vigem_target_x360_update x360_update = nullptr;
    PFN_vigem_target_x360_register_notification x360_reg_notify = nullptr;
    PFN_vigem_target_x360_unregister_notification x360_unreg_notify = nullptr;
};

struct HostInputInjector::PenApi {
    PFN_CreateSyntheticPointerDevice create_dev = nullptr;
    PFN_InjectSyntheticPointerInput inject_input = nullptr;
    PFN_DestroySyntheticPointerDevice destroy_dev = nullptr;
};

HostInputInjector::HostInputInjector() = default;

HostInputInjector::~HostInputInjector() {
    Shutdown();
}

bool HostInputInjector::LoadViGEmApi() {
    auto api = std::make_unique<ViGEmApi>();
    api->dll.reset(LoadLibraryW(L"ViGEmClient.dll"));
    if (!api->dll) {
        vigem_dll_loaded_ = false;
        vigem_status_ = "ViGEmClient.dll not found (install ViGEmBus driver for virtual Xbox 360 gamepad)";
        return false;
    }

    auto resolve = [&](auto& fn, const char* name) -> bool {
        fn = reinterpret_cast<std::remove_reference_t<decltype(fn)>>(GetProcAddress(api->dll.get(), name));
        return fn != nullptr;
    };

    const bool ok = resolve(api->alloc, "vigem_alloc") && resolve(api->free, "vigem_free") &&
                    resolve(api->connect, "vigem_connect") && resolve(api->disconnect, "vigem_disconnect") &&
                    resolve(api->x360_alloc, "vigem_target_x360_alloc") &&
                    resolve(api->target_free, "vigem_target_free") && resolve(api->target_add, "vigem_target_add") &&
                    resolve(api->target_remove, "vigem_target_remove") &&
                    resolve(api->x360_update, "vigem_target_x360_update") &&
                    resolve(api->x360_reg_notify, "vigem_target_x360_register_notification") &&
                    resolve(api->x360_unreg_notify, "vigem_target_x360_unregister_notification");
    if (!ok) {
        vigem_dll_loaded_ = false;
        vigem_status_ = "ViGEmClient.dll missing required exports";
        return false;
    }

    vigem_ = std::move(api);
    vigem_dll_loaded_ = true;
    return true;
}

bool HostInputInjector::EnsureSyntheticPen() {
    if (synthetic_pen_device_) {
        return true;
    }
    if (!pen_api_) {
        HMODULE user32 = GetModuleHandleW(L"user32.dll");
        if (!user32) return false;
        auto api = std::make_unique<PenApi>();
        api->create_dev = reinterpret_cast<PFN_CreateSyntheticPointerDevice>(
            GetProcAddress(user32, "CreateSyntheticPointerDevice"));
        api->inject_input = reinterpret_cast<PFN_InjectSyntheticPointerInput>(
            GetProcAddress(user32, "InjectSyntheticPointerInput"));
        api->destroy_dev = reinterpret_cast<PFN_DestroySyntheticPointerDevice>(
            GetProcAddress(user32, "DestroySyntheticPointerDevice"));
        if (!api->create_dev || !api->inject_input || !api->destroy_dev) {
            return false;
        }
        pen_api_ = std::move(api);
    }
    synthetic_pen_device_ = pen_api_->create_dev(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
    return synthetic_pen_device_ != nullptr;
}

void HostInputInjector::ReleaseSyntheticPen() noexcept {
    if (synthetic_pen_device_ && pen_api_ && pen_api_->destroy_dev) {
        pen_api_->destroy_dev(synthetic_pen_device_);
    }
    synthetic_pen_device_ = nullptr;
    pen_in_contact_ = false;
}

HRESULT HostInputInjector::Initialize(RumbleCallback on_rumble) {
    Shutdown();
    std::scoped_lock lock(mutex_);
    rumble_cb_ = std::move(on_rumble);
    for (size_t i = 0; i < kMaxGamepads; ++i) {
        gamepads_[i].pad_id = static_cast<uint8_t>(i);
        gamepads_[i].owner = this;
    }

    if (LoadViGEmApi()) {
        vigem_client_ = vigem_->alloc();
        if (vigem_client_) {
            const uint32_t err = vigem_->connect(vigem_client_);
            if (err == kVigemErrorNone) {
                vigem_connected_ = true;
                vigem_status_ = "ViGEmBus connected (Xbox 360 virtual controller ready)";
            } else {
                vigem_->free(vigem_client_);
                vigem_client_ = nullptr;
                vigem_connected_ = false;
                vigem_status_ = "ViGEmBus kernel driver not installed or disabled (keyboard/mouse still active)";
            }
        }
    }
    return S_OK;
}

void HostInputInjector::SetTargetMonitorRect(RECT monitor_rect) noexcept {
    std::scoped_lock lock(mutex_);
    target_monitor_rect_ = monitor_rect;
    has_custom_monitor_rect_ = true;
}

bool HostInputInjector::EnsureGamepadSlot(uint8_t pad_id) {
    if (!vigem_ || !vigem_connected_ || !vigem_client_ || pad_id >= kMaxGamepads) {
        return false;
    }
    auto& slot = gamepads_[pad_id];
    if (slot.connected && slot.target) {
        return true;
    }

    slot.target = vigem_->x360_alloc();
    if (!slot.target) return false;

    if (vigem_->target_add(vigem_client_, slot.target) != kVigemErrorNone) {
        vigem_->target_free(slot.target);
        slot.target = nullptr;
        return false;
    }

    slot.pad_id = pad_id;
    slot.owner = this;
    slot.connected = true;
    vigem_->x360_reg_notify(vigem_client_, slot.target, &HostInputInjector::OnX360Notification, &slot);
    return true;
}

void CALLBACK HostInputInjector::OnX360Notification(void* /*client*/, void* /*target*/, uint8_t large_motor,
                                                    uint8_t small_motor, uint8_t /*led_number*/, void* user_data) {
    auto* slot = static_cast<GamepadSlot*>(user_data);
    if (!slot || !slot->owner) return;

    RumbleCallback cb;
    {
        std::scoped_lock lock(slot->owner->mutex_);
        cb = slot->owner->rumble_cb_;
    }
    if (cb) {
        const float low_freq = static_cast<float>(large_motor) / 255.0f;
        const float high_freq = static_cast<float>(small_motor) / 255.0f;
        cb(slot->pad_id, low_freq, high_freq, (large_motor > 0 || small_motor > 0) ? 250u : 0u);
    }
}

void HostInputInjector::InjectPointerAbsolute(float norm_x, float norm_y) {
    const float nx = std::clamp(norm_x, 0.0f, 1.0f);
    const float ny = std::clamp(norm_y, 0.0f, 1.0f);

    const int v_left = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int v_top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int v_width = std::max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
    const int v_height = std::max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

    RECT target_rect{};
    {
        std::scoped_lock lock(mutex_);
        if (has_custom_monitor_rect_) {
            target_rect = target_monitor_rect_;
        } else {
            target_rect = {v_left, v_top, v_left + v_width, v_top + v_height};
        }
    }

    const double px = static_cast<double>(target_rect.left) +
                      static_cast<double>(nx) * static_cast<double>(std::max<LONG>(1, target_rect.right - target_rect.left));
    const double py = static_cast<double>(target_rect.top) +
                      static_cast<double>(ny) * static_cast<double>(std::max<LONG>(1, target_rect.bottom - target_rect.top));

    const LONG abs_x = static_cast<LONG>(std::clamp(((px - v_left) * 65535.0) / static_cast<double>(v_width), 0.0, 65535.0));
    const LONG abs_y = static_cast<LONG>(std::clamp(((py - v_top) * 65535.0) / static_cast<double>(v_height), 0.0, 65535.0));

    INPUT inp{};
    inp.type = INPUT_MOUSE;
    inp.mi.dx = abs_x;
    inp.mi.dy = abs_y;
    inp.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
    inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
    SendInput(1, &inp, sizeof(INPUT));
}

void HostInputInjector::InjectPointerRelative(float dx, float dy) {
    LONG step_x = 0;
    LONG step_y = 0;
    {
        std::scoped_lock lock(mutex_);
        rel_accum_x_ += dx;
        rel_accum_y_ += dy;
        step_x = static_cast<LONG>(std::trunc(rel_accum_x_));
        step_y = static_cast<LONG>(std::trunc(rel_accum_y_));
        rel_accum_x_ -= static_cast<float>(step_x);
        rel_accum_y_ -= static_cast<float>(step_y);
    }
    if (step_x == 0 && step_y == 0) return;

    INPUT inp{};
    inp.type = INPUT_MOUSE;
    inp.mi.dx = step_x;
    inp.mi.dy = step_y;
    inp.mi.dwFlags = MOUSEEVENTF_MOVE;
    inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
    SendInput(1, &inp, sizeof(INPUT));
}

void HostInputInjector::InjectMouseButton(uint32_t button_mask, bool pressed) {
    std::vector<INPUT> inputs;
    auto push_btn = [&](DWORD flag, DWORD mouse_data = 0) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = flag;
        inp.mi.mouseData = mouse_data;
        inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
        inputs.push_back(inp);
    };

    if (button_mask & VX_MOUSE_BTN_LEFT) push_btn(pressed ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP);
    if (button_mask & VX_MOUSE_BTN_RIGHT) push_btn(pressed ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP);
    if (button_mask & VX_MOUSE_BTN_MIDDLE) push_btn(pressed ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP);
    if (button_mask & VX_MOUSE_BTN_X1) push_btn(pressed ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP, XBUTTON1);
    if (button_mask & VX_MOUSE_BTN_X2) push_btn(pressed ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP, XBUTTON2);

    if (!inputs.empty()) {
        SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
    }
}

void HostInputInjector::InjectPointerButtonAt(float norm_x, float norm_y, uint32_t button_mask, bool pressed) {
    const float nx = std::clamp(norm_x, 0.0f, 1.0f);
    const float ny = std::clamp(norm_y, 0.0f, 1.0f);
    const int v_left = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int v_top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int v_width = std::max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
    const int v_height = std::max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

    RECT target_rect{};
    {
        std::scoped_lock lock(mutex_);
        target_rect = has_custom_monitor_rect_
            ? target_monitor_rect_
            : RECT{v_left, v_top, v_left + v_width, v_top + v_height};
    }

    const double px = static_cast<double>(target_rect.left) +
        static_cast<double>(nx) * static_cast<double>(std::max<LONG>(1, target_rect.right - target_rect.left));
    const double py = static_cast<double>(target_rect.top) +
        static_cast<double>(ny) * static_cast<double>(std::max<LONG>(1, target_rect.bottom - target_rect.top));

    INPUT move{};
    move.type = INPUT_MOUSE;
    move.mi.dx = static_cast<LONG>(std::clamp(((px - v_left) * 65535.0) / v_width, 0.0, 65535.0));
    move.mi.dy = static_cast<LONG>(std::clamp(((py - v_top) * 65535.0) / v_height, 0.0, 65535.0));
    move.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
    move.mi.dwExtraInfo = kVeloxInjectedExtraInfo;

    std::vector<INPUT> inputs{move};
    auto push_btn = [&](DWORD flag, DWORD mouse_data = 0) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = flag;
        inp.mi.mouseData = mouse_data;
        inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
        inputs.push_back(inp);
    };
    if (button_mask & VX_MOUSE_BTN_LEFT) push_btn(pressed ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP);
    if (button_mask & VX_MOUSE_BTN_RIGHT) push_btn(pressed ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP);
    if (button_mask & VX_MOUSE_BTN_MIDDLE) push_btn(pressed ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP);
    if (button_mask & VX_MOUSE_BTN_X1) push_btn(pressed ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP, XBUTTON1);
    if (button_mask & VX_MOUSE_BTN_X2) push_btn(pressed ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP, XBUTTON2);
    SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
}

void HostInputInjector::InjectMouseWheel(float wheel_x, float wheel_y) {
    std::vector<INPUT> inputs;
    if (std::fabs(wheel_y) > 0.001f) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_WHEEL;
        inp.mi.mouseData = static_cast<DWORD>(static_cast<int32_t>(std::lround(wheel_y * WHEEL_DELTA)));
        inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
        inputs.push_back(inp);
    }
    if (std::fabs(wheel_x) > 0.001f) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_HWHEEL;
        inp.mi.mouseData = static_cast<DWORD>(static_cast<int32_t>(std::lround(wheel_x * WHEEL_DELTA)));
        inp.mi.dwExtraInfo = kVeloxInjectedExtraInfo;
        inputs.push_back(inp);
    }
    if (!inputs.empty()) {
        SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
    }
}

void HostInputInjector::TrySendSecureAttentionSequence() {
    wil::unique_hmodule sas_dll(LoadLibraryW(L"sas.dll"));
    if (!sas_dll) return;
    using PFN_SendSAS = VOID(WINAPI*)(BOOL AsUser);
    auto send_sas = reinterpret_cast<PFN_SendSAS>(GetProcAddress(sas_dll.get(), "SendSAS"));
    if (send_sas) {
        send_sas(FALSE);
    }
}

void HostInputInjector::InjectKeyboard(uint32_t key_code, uint32_t modifiers, bool pressed) {
    if (pressed && key_code == VK_DELETE && (modifiers & VX_MOD_CTRL) != 0 && (modifiers & VX_MOD_ALT) != 0) {
        TrySendSecureAttentionSequence();
        return;
    }

    INPUT inp = MakeKeyboardInput(key_code, pressed);
    SendInput(1, &inp, sizeof(INPUT));
}

void HostInputInjector::InjectUnicodeText(std::string_view utf8_text) {
    if (utf8_text.empty()) return;
    const int wide_len = MultiByteToWideChar(CP_UTF8, 0, utf8_text.data(), static_cast<int>(utf8_text.size()), nullptr, 0);
    if (wide_len <= 0) return;

    std::wstring wide(static_cast<size_t>(wide_len), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8_text.data(), static_cast<int>(utf8_text.size()), wide.data(), wide_len);

    // Send every UTF-16 code unit (including high/low surrogate pairs for CJK Extension B & emoji)
    std::vector<INPUT> inputs;
    inputs.reserve(wide.size() * 2);
    for (wchar_t ch : wide) {
        if (ch == L'\r') continue;
        if (ch == L'\n') {
            inputs.push_back(MakeKeyboardInput(VK_RETURN, true));
            inputs.push_back(MakeKeyboardInput(VK_RETURN, false));
            continue;
        }
        INPUT down{};
        down.type = INPUT_KEYBOARD;
        down.ki.wVk = 0;
        down.ki.wScan = static_cast<WORD>(ch);
        down.ki.dwFlags = KEYEVENTF_UNICODE;
        down.ki.dwExtraInfo = kVeloxInjectedExtraInfo;

        INPUT up = down;
        up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;

        inputs.push_back(down);
        inputs.push_back(up);
    }
    if (!inputs.empty()) {
        SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
    }
}

void HostInputInjector::InjectComboKeys(std::span<const uint32_t> vk_codes, uint32_t vx_modifiers) {
    if (vk_codes.size() == 1 && vk_codes[0] == VK_DELETE && (vx_modifiers & VX_MOD_CTRL) != 0 &&
        (vx_modifiers & VX_MOD_ALT) != 0) {
        TrySendSecureAttentionSequence();
        return;
    }

    std::vector<uint32_t> mods;
    if (vx_modifiers & VX_MOD_CTRL) mods.push_back(VK_LCONTROL);
    if (vx_modifiers & VX_MOD_ALT) mods.push_back(VK_LMENU);
    if (vx_modifiers & VX_MOD_SHIFT) mods.push_back(VK_LSHIFT);
    if (vx_modifiers & VX_MOD_META) mods.push_back(VK_LWIN);

    std::vector<INPUT> seq;
    seq.reserve((mods.size() + vk_codes.size()) * 2);
    for (uint32_t m : mods) seq.push_back(MakeKeyboardInput(m, true));
    for (uint32_t k : vk_codes) seq.push_back(MakeKeyboardInput(k, true));
    for (auto it = vk_codes.rbegin(); it != vk_codes.rend(); ++it) seq.push_back(MakeKeyboardInput(*it, false));
    for (auto it = mods.rbegin(); it != mods.rend(); ++it) seq.push_back(MakeKeyboardInput(*it, false));

    if (!seq.empty()) {
        SendInput(static_cast<UINT>(seq.size()), seq.data(), sizeof(INPUT));
    }
}

void HostInputInjector::InjectGamepad(const VxInputEvent& event) {
    std::scoped_lock lock(mutex_);
    if (!EnsureGamepadSlot(event.gamepad_id)) {
        return;
    }
    XusbReportAbi report{};
    report.wButtons = MapVxGamepadButtonsToXusb(event.gamepad_buttons);
    report.bLeftTrigger = FloatTriggerToByte(event.lt);
    report.bRightTrigger = FloatTriggerToByte(event.rt);
    report.sThumbLX = FloatAxisToInt16(event.lx);
    report.sThumbLY = FloatAxisToInt16(event.ly);
    report.sThumbRX = FloatAxisToInt16(event.rx);
    report.sThumbRY = FloatAxisToInt16(event.ry);
    vigem_->x360_update(vigem_client_, gamepads_[event.gamepad_id].target, report);
}

void HostInputInjector::InjectPen(const VxInputEvent& event) {
    RECT rect{};
    bool use_synthetic = false;
    {
        std::scoped_lock lock(mutex_);
        if (has_custom_monitor_rect_) {
            rect = target_monitor_rect_;
        } else {
            const int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            const int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
            rect = {vx, vy, vx + std::max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN)),
                    vy + std::max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN))};
        }
        use_synthetic = EnsureSyntheticPen();
    }

    const uint32_t phase = event.code;
    const bool in_contact = (phase == VX_PEN_DOWN) ||
                            (phase == VX_PEN_MOVE && ((event.tool_flags & VX_PEN_FLAG_IN_CONTACT) != 0 || event.pressed));

    if (!use_synthetic) {
        // Fallback when synthetic pen injection is blocked by OS policy
        InjectPointerAbsolute(event.x, event.y);
        if (phase == VX_PEN_DOWN) {
            InjectMouseButton(VX_MOUSE_BTN_LEFT, true);
        } else if (phase == VX_PEN_UP) {
            InjectMouseButton(VX_MOUSE_BTN_LEFT, false);
        }
        return;
    }

    const LONG px = rect.left + static_cast<LONG>(std::lround(
                                    std::clamp(event.x, 0.0f, 1.0f) *
                                    static_cast<float>(std::max<LONG>(1, rect.right - rect.left))));
    const LONG py = rect.top + static_cast<LONG>(std::lround(
                                   std::clamp(event.y, 0.0f, 1.0f) *
                                   static_cast<float>(std::max<LONG>(1, rect.bottom - rect.top))));

    POINTER_TYPE_INFO pti{};
    pti.type = PT_PEN;
    pti.penInfo.pointerInfo.pointerType = PT_PEN;
    pti.penInfo.pointerInfo.pointerId = 1;
    pti.penInfo.pointerInfo.ptPixelLocation = {px, py};

    POINTER_FLAGS pflags = POINTER_FLAG_INRANGE;
    switch (phase) {
        case VX_PEN_DOWN:
            pflags |= POINTER_FLAG_INCONTACT | POINTER_FLAG_DOWN;
            pen_in_contact_ = true;
            break;
        case VX_PEN_UP:
            pflags |= POINTER_FLAG_UP;
            pen_in_contact_ = false;
            break;
        case VX_PEN_MOVE:
            pflags |= POINTER_FLAG_UPDATE;
            if (in_contact) {
                pflags |= POINTER_FLAG_INCONTACT;
            }
            pen_in_contact_ = in_contact;
            break;
        case VX_PEN_HOVER:
        default:
            pflags |= POINTER_FLAG_UPDATE;
            pen_in_contact_ = false;
            break;
    }
    pti.penInfo.pointerInfo.pointerFlags = pflags;

    PEN_FLAGS pen_flags = PEN_FLAG_NONE;
    if ((event.tool_flags & VX_PEN_FLAG_ERASER) != 0) {
        pen_flags |= PEN_FLAG_ERASER | PEN_FLAG_INVERTED;
    }
    if ((event.tool_flags & VX_PEN_FLAG_BARREL) != 0) {
        pen_flags |= PEN_FLAG_BARREL;
    }
    pti.penInfo.penFlags = pen_flags;
    pti.penInfo.penMask = PEN_MASK_PRESSURE | PEN_MASK_ROTATION | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
    pti.penInfo.pressure = static_cast<UINT32>(std::lround(std::clamp(event.pressure, 0.0f, 1.0f) * 1024.0f));
    const float wrapped_twist = std::fmod(std::fmod(event.twist, 360.0f) + 360.0f, 360.0f);
    pti.penInfo.rotation = static_cast<UINT32>(std::lround(wrapped_twist)) % 360u;
    pti.penInfo.tiltX = std::clamp(static_cast<INT32>(std::lround(event.tilt_x)), -90, 90);
    pti.penInfo.tiltY = std::clamp(static_cast<INT32>(std::lround(event.tilt_y)), -90, 90);

    std::scoped_lock lock(mutex_);
    if (synthetic_pen_device_ && pen_api_ && pen_api_->inject_input) {
        pen_api_->inject_input(synthetic_pen_device_, &pti, 1);
    }
}

void HostInputInjector::InjectEvent(const VxInputEvent& event) {
    switch (event.kind) {
        case VX_INPUT_POINTER_ABS:
            InjectPointerAbsolute(event.x, event.y);
            break;
        case VX_INPUT_POINTER_REL:
            InjectPointerRelative(event.x, event.y);
            break;
        case VX_INPUT_MOUSE_BUTTON:
            if ((event.tool_flags & VX_INPUT_FLAG_POINTER_POSITION) != 0) {
                InjectPointerButtonAt(event.x, event.y, event.code, event.pressed);
            } else {
                InjectMouseButton(event.code, event.pressed);
            }
            break;
        case VX_INPUT_MOUSE_WHEEL:
            InjectMouseWheel(event.x, event.y);
            break;
        case VX_INPUT_KEYBOARD:
            InjectKeyboard(event.code, event.modifiers, event.pressed);
            break;
        case VX_INPUT_GAMEPAD:
            InjectGamepad(event);
            break;
        case VX_INPUT_PEN:
            InjectPen(event);
            break;
        default:
            break;
    }
}

// ---------------------------------------------------------------------------
// Privacy Local Physical Input Lock (`BlockInput` + WH_KEYBOARD_LL/WH_MOUSE_LL)
// ---------------------------------------------------------------------------

LRESULT CALLBACK HostInputInjector::LowLevelKeyboardProc(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION && g_block_local_physical_input_.load(std::memory_order_acquire) && lp != 0) {
        const auto* kb = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lp);
        // Pass through Velox-injected events (`0x56454C58`); block physical host keyboard.
        // Note: OS kernel Ctrl+Alt+Del Secure Attention Sequence always bypasses WH_KEYBOARD_LL as failsafe.
        if (kb->dwExtraInfo != kVeloxInjectedExtraInfo) {
            return 1;
        }
    }
    return CallNextHookEx(nullptr, code, wp, lp);
}

LRESULT CALLBACK HostInputInjector::LowLevelMouseProc(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION && g_block_local_physical_input_.load(std::memory_order_acquire) && lp != 0) {
        const auto* ms = reinterpret_cast<const MSLLHOOKSTRUCT*>(lp);
        if (ms->dwExtraInfo != kVeloxInjectedExtraInfo) {
            return 1;
        }
    }
    return CallNextHookEx(nullptr, code, wp, lp);
}

void HostInputInjector::InputLockHookThreadMain() {
    hook_thread_id_ = GetCurrentThreadId();
    HINSTANCE hinst = GetModuleHandleW(nullptr);
    HHOOK kb_hook = SetWindowsHookExW(WH_KEYBOARD_LL, &HostInputInjector::LowLevelKeyboardProc, hinst, 0);
    HHOOK ms_hook = SetWindowsHookExW(WH_MOUSE_LL, &HostInputInjector::LowLevelMouseProc, hinst, 0);
    auto unhook_guard = wil::scope_exit([&] {
        if (kb_hook) UnhookWindowsHookEx(kb_hook);
        if (ms_hook) UnhookWindowsHookEx(ms_hook);
    });

    if (hook_ready_event_) {
        hook_ready_event_.SetEvent();
    }

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

HRESULT HostInputInjector::SetLocalInputBlocked(bool blocked) {
    if (blocked) {
        if (local_input_blocked_.exchange(true, std::memory_order_acq_rel)) {
            return S_OK;
        }
        g_block_local_physical_input_.store(true, std::memory_order_release);
        // Best-effort kernel input block (works when elevated; LL hooks enforce selective pass-through for Velox)
        BlockInput(TRUE);
        hook_ready_event_.create();
        hook_thread_ = std::thread(&HostInputInjector::InputLockHookThreadMain, this);
        WaitForSingleObject(hook_ready_event_.get(), 1000);
        return S_OK;
    }

    g_block_local_physical_input_.store(false, std::memory_order_release);
    if (!local_input_blocked_.exchange(false, std::memory_order_acq_rel)) {
        BlockInput(FALSE);
        return S_OK;
    }
    if (hook_thread_id_ != 0) {
        PostThreadMessageW(hook_thread_id_, WM_QUIT, 0, 0);
    }
    if (hook_thread_.joinable()) {
        hook_thread_.join();
    }
    hook_thread_id_ = 0;
    BlockInput(FALSE);
    return S_OK;
}

// ---------------------------------------------------------------------------
// Remote Host Power Control (`VX_POWER_*`)
// ---------------------------------------------------------------------------

HRESULT HostInputInjector::ExecutePowerAction(uint32_t power_action) {
    switch (power_action) {
        case VX_POWER_LOCK:
            return LockWorkStation() ? S_OK : HRESULT_FROM_WIN32(GetLastError());

        case VX_POWER_SLEEP:
            EnableProcessPrivilege(SE_SHUTDOWN_NAME);
            return SetSuspendState(FALSE, FALSE, FALSE) ? S_OK : HRESULT_FROM_WIN32(GetLastError());

        case VX_POWER_REBOOT:
            EnableProcessPrivilege(SE_SHUTDOWN_NAME);
            return ExitWindowsEx(EWX_REBOOT | EWX_FORCEIFHUNG,
                                 SHTDN_REASON_MAJOR_APPLICATION | SHTDN_REASON_FLAG_PLANNED)
                       ? S_OK
                       : HRESULT_FROM_WIN32(GetLastError());

        case VX_POWER_SHUTDOWN:
            EnableProcessPrivilege(SE_SHUTDOWN_NAME);
            return ExitWindowsEx(EWX_SHUTDOWN | EWX_POWEROFF | EWX_FORCEIFHUNG,
                                 SHTDN_REASON_MAJOR_APPLICATION | SHTDN_REASON_FLAG_PLANNED)
                       ? S_OK
                       : HRESULT_FROM_WIN32(GetLastError());

        default:
            return E_INVALIDARG;
    }
}

// ---------------------------------------------------------------------------
// Rich Windows Clipboard Helpers (UTF-8 Text, PNG/CF_DIB Image, CF_HDROP Files)
// ---------------------------------------------------------------------------

bool HostInputInjector::SetClipboardUtf8Text(std::string_view utf8_text) {
    if (utf8_text.empty()) return false;
    const int wide_len = MultiByteToWideChar(CP_UTF8, 0, utf8_text.data(), static_cast<int>(utf8_text.size()), nullptr, 0);
    if (wide_len <= 0) return false;

    if (!OpenClipboard(nullptr)) return false;
    auto close_clip = wil::scope_exit([] { CloseClipboard(); });
    EmptyClipboard();

    HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, static_cast<size_t>(wide_len + 1) * sizeof(wchar_t));
    if (!hmem) return false;
    auto* dst = static_cast<wchar_t*>(GlobalLock(hmem));
    if (!dst) {
        GlobalFree(hmem);
        return false;
    }
    MultiByteToWideChar(CP_UTF8, 0, utf8_text.data(), static_cast<int>(utf8_text.size()), dst, wide_len);
    dst[wide_len] = L'\0';
    GlobalUnlock(hmem);
    if (!SetClipboardData(CF_UNICODETEXT, hmem)) {
        GlobalFree(hmem);
        return false;
    }
    return true;
}

bool HostInputInjector::SetClipboardImage(std::span<const uint8_t> data, uint32_t width, uint32_t height,
                                          uint32_t format) {
    if (data.empty()) return false;

    std::vector<uint8_t> png_bytes;
    std::vector<uint8_t> bgra_top_down;
    uint32_t img_w = width;
    uint32_t img_h = height;

    if (format == VX_IMAGE_FORMAT_PNG) {
        png_bytes.assign(data.begin(), data.end());
        DecodePngToBgra(data, bgra_top_down, img_w, img_h);
    } else if (format == VX_IMAGE_FORMAT_RGBA8) {
        const size_t expected = static_cast<size_t>(width) * height * 4;
        if (width == 0 || height == 0 || data.size() < expected) return false;
        bgra_top_down.resize(expected);
        for (size_t i = 0; i < expected; i += 4) {
            bgra_top_down[i + 0] = data[i + 2]; // B
            bgra_top_down[i + 1] = data[i + 1]; // G
            bgra_top_down[i + 2] = data[i + 0]; // R
            bgra_top_down[i + 3] = data[i + 3]; // A
        }
        EncodeBgraToPng(bgra_top_down, img_w, img_h, png_bytes);
    } else {
        return false;
    }

    if (!OpenClipboard(nullptr)) return false;
    auto close_clip = wil::scope_exit([] { CloseClipboard(); });
    EmptyClipboard();

    bool any_set = false;

    // 1. Register and write modern PNG clipboard format
    if (!png_bytes.empty()) {
        const UINT cf_png = RegisterClipboardFormatW(L"PNG");
        if (cf_png != 0) {
            HGLOBAL hpng = GlobalAlloc(GMEM_MOVEABLE, png_bytes.size());
            if (hpng) {
                if (void* ptr = GlobalLock(hpng)) {
                    std::memcpy(ptr, png_bytes.data(), png_bytes.size());
                    GlobalUnlock(hpng);
                    if (SetClipboardData(cf_png, hpng)) {
                        any_set = true;
                    } else {
                        GlobalFree(hpng);
                    }
                } else {
                    GlobalFree(hpng);
                }
            }
        }
    }

    // 2. Write standard CF_DIB (32-bit bottom-up BGRA) for universal Win32 compatibility
    if (!bgra_top_down.empty() && img_w > 0 && img_h > 0) {
        const size_t pixel_bytes = static_cast<size_t>(img_w) * img_h * 4;
        HGLOBAL hdib = GlobalAlloc(GMEM_MOVEABLE, sizeof(BITMAPINFOHEADER) + pixel_bytes);
        if (hdib) {
            if (auto* base = static_cast<uint8_t*>(GlobalLock(hdib))) {
                BITMAPINFOHEADER bih{};
                bih.biSize = sizeof(BITMAPINFOHEADER);
                bih.biWidth = static_cast<LONG>(img_w);
                bih.biHeight = static_cast<LONG>(img_h); // positive = bottom-up DIB
                bih.biPlanes = 1;
                bih.biBitCount = 32;
                bih.biCompression = BI_RGB;
                bih.biSizeImage = static_cast<DWORD>(pixel_bytes);
                std::memcpy(base, &bih, sizeof(bih));

                uint8_t* dst_pixels = base + sizeof(bih);
                const size_t stride = static_cast<size_t>(img_w) * 4;
                for (uint32_t y = 0; y < img_h; ++y) {
                    const uint32_t src_row = (img_h - 1u) - y;
                    std::memcpy(dst_pixels + static_cast<size_t>(y) * stride,
                                bgra_top_down.data() + static_cast<size_t>(src_row) * stride, stride);
                }
                GlobalUnlock(hdib);
                if (SetClipboardData(CF_DIB, hdib)) {
                    any_set = true;
                } else {
                    GlobalFree(hdib);
                }
            } else {
                GlobalFree(hdib);
            }
        }
    }
    return any_set;
}

bool HostInputInjector::SetClipboardFilePaths(std::string_view paths_json) {
    if (paths_json.empty()) return false;
    std::vector<std::wstring> wide_paths;
    try {
        const auto parsed = nlohmann::json::parse(std::string(paths_json));
        if (!parsed.is_array()) return false;
        for (const auto& item : parsed) {
            if (!item.is_string()) continue;
            const std::string utf8 = item.get<std::string>();
            if (utf8.empty()) continue;
            const int wlen = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
            if (wlen <= 0) continue;
            std::wstring wp(static_cast<size_t>(wlen), L'\0');
            MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wp.data(), wlen);
            wide_paths.push_back(std::move(wp));
        }
    } catch (...) {
        return false;
    }

    if (wide_paths.empty()) return false;

    size_t total_chars = 1; // final double-null terminator
    for (const auto& p : wide_paths) {
        total_chars += p.size() + 1;
    }
    const size_t total_bytes = sizeof(DROPFILES) + total_chars * sizeof(wchar_t);

    if (!OpenClipboard(nullptr)) return false;
    auto close_clip = wil::scope_exit([] { CloseClipboard(); });
    EmptyClipboard();

    HGLOBAL hdrop = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, total_bytes);
    if (!hdrop) return false;
    auto* base = static_cast<uint8_t*>(GlobalLock(hdrop));
    if (!base) {
        GlobalFree(hdrop);
        return false;
    }

    auto* df = reinterpret_cast<DROPFILES*>(base);
    df->pFiles = sizeof(DROPFILES);
    df->fWide = TRUE;
    auto* cursor = reinterpret_cast<wchar_t*>(base + sizeof(DROPFILES));
    for (const auto& p : wide_paths) {
        std::memcpy(cursor, p.data(), p.size() * sizeof(wchar_t));
        cursor += p.size();
        *cursor++ = L'\0';
    }
    *cursor = L'\0';
    GlobalUnlock(hdrop);

    if (!SetClipboardData(CF_HDROP, hdrop)) {
        GlobalFree(hdrop);
        return false;
    }
    return true;
}

void HostInputInjector::Shutdown() {
    (void)SetLocalInputBlocked(false);

    std::scoped_lock lock(mutex_);
    ReleaseSyntheticPen();
    if (vigem_ && vigem_client_) {
        for (auto& slot : gamepads_) {
            if (slot.target) {
                if (slot.connected) {
                    vigem_->x360_unreg_notify(slot.target);
                    vigem_->target_remove(vigem_client_, slot.target);
                }
                vigem_->target_free(slot.target);
                slot.target = nullptr;
                slot.connected = false;
            }
        }
        if (vigem_connected_) {
            vigem_->disconnect(vigem_client_);
            vigem_connected_ = false;
        }
        vigem_->free(vigem_client_);
        vigem_client_ = nullptr;
    }
    vigem_.reset();
    vigem_dll_loaded_ = false;
}

ViGEmDiagnostics HostInputInjector::GetViGEmDiagnostics() const {
    std::scoped_lock lock(mutex_);
    ViGEmDiagnostics d{};
    d.dll_loaded = vigem_dll_loaded_;
    d.driver_connected = vigem_connected_;
    uint32_t active = 0;
    for (const auto& s : gamepads_) {
        if (s.connected) ++active;
    }
    d.active_controllers = active;
    d.status_message = vigem_status_;
    return d;
}

ViGEmDiagnostics HostInputInjector::ProbeViGEmDiagnostics() {
    HostInputInjector probe;
    probe.Initialize(nullptr);
    return probe.GetViGEmDiagnostics();
}

} // namespace velox::media
