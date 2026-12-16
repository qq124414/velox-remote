#include <ace/xcomponent/native_interface_xcomponent.h>
#include <hilog/log.h>
#include <napi/native_api.h>

#include <atomic>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "vx_avcodec_decoder.h"
#include "vx_core.h"
#include "vx_ohaudio_engine.h"
#include "vx_xcomponent_surface.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD002B03
#define LOG_TAG "VeloxNapi"

namespace {

using velox::ohos::AudioDiagnostics;
using velox::ohos::DecoderDiagnostics;
using velox::ohos::SurfaceSnapshot;
using velox::ohos::VxAvCodecDecoder;
using velox::ohos::VxOhAudioEngine;
using velox::ohos::VxXComponentSurface;

struct ClipboardPayload {
    std::string text;
};

struct ClipboardImagePayload {
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t format = VX_IMAGE_FORMAT_PNG;
    std::vector<uint8_t> bytes;
};

struct ClipboardFilesPayload {
    std::string pathsJson;
};

struct RumblePayload {
    uint8_t gamepadId = 0;
    float lowFreq = 0.0f;
    float highFreq = 0.0f;
    uint32_t durationMs = 0;
};

struct CursorPayload {
    float normX = 0.0f;
    float normY = 0.0f;
    bool visible = false;
    uint64_t shapeHash = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t hotX = 0;
    uint32_t hotY = 0;
    std::vector<uint8_t> bgra;
};

struct BridgeState {
    std::mutex engineMutex;
    VxEngine* engine = nullptr;
    bool capabilitiesConfigured = false;

    VxAvCodecDecoder videoDecoder;
    VxOhAudioEngine audioEngine;

    std::mutex tsfnMutex;
    napi_threadsafe_function clipboardTsfn = nullptr;
    napi_threadsafe_function clipboardImageTsfn = nullptr;
    napi_threadsafe_function clipboardFilesTsfn = nullptr;
    napi_threadsafe_function rumbleTsfn = nullptr;
    napi_threadsafe_function cursorTsfn = nullptr;
};

BridgeState& State() {
    static BridgeState state;
    return state;
}

/* ==================== N-API Value Extraction Helpers ==================== */

bool GetArgString(napi_env env, napi_value val, std::string& out) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    out.assign(len, '\0');
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, val, out.data(), len + 1, &copied) != napi_ok) {
        return false;
    }
    out.resize(copied);
    return true;
}

bool GetArgInt32(napi_env env, napi_value val, int32_t& out) {
    return napi_get_value_int32(env, val, &out) == napi_ok;
}

bool GetArgUint32(napi_env env, napi_value val, uint32_t& out) {
    return napi_get_value_uint32(env, val, &out) == napi_ok;
}

bool GetArgDouble(napi_env env, napi_value val, double& out) {
    return napi_get_value_double(env, val, &out) == napi_ok;
}

bool GetArgBool(napi_env env, napi_value val, bool& out) {
    return napi_get_value_bool(env, val, &out) == napi_ok;
}

bool GetArgBufferBytes(napi_env env, napi_value val, const uint8_t*& outPtr, size_t& outLen) {
    bool isArrayBuffer = false;
    if (napi_is_arraybuffer(env, val, &isArrayBuffer) == napi_ok && isArrayBuffer) {
        void* data = nullptr;
        size_t len = 0;
        if (napi_get_arraybuffer_info(env, val, &data, &len) == napi_ok && data != nullptr) {
            outPtr = static_cast<const uint8_t*>(data);
            outLen = len;
            return true;
        }
        return false;
    }

    bool isTypedArray = false;
    if (napi_is_typedarray(env, val, &isTypedArray) == napi_ok && isTypedArray) {
        napi_typedarray_type type = napi_uint8_array;
        size_t length = 0;
        void* data = nullptr;
        napi_value arrayBuffer = nullptr;
        size_t byteOffset = 0;
        if (napi_get_typedarray_info(env, val, &type, &length, &data, &arrayBuffer, &byteOffset) ==
                napi_ok &&
            data != nullptr) {
            size_t elemSize = 1;
            switch (type) {
                case napi_int16_array:
                case napi_uint16_array:
                    elemSize = 2;
                    break;
                case napi_int32_array:
                case napi_uint32_array:
                case napi_float32_array:
                    elemSize = 4;
                    break;
                case napi_float64_array:
                case napi_bigint64_array:
                case napi_biguint64_array:
                    elemSize = 8;
                    break;
                default:
                    elemSize = 1;
                    break;
            }
            outPtr = static_cast<const uint8_t*>(data);
            outLen = length * elemSize;
            return true;
        }
    }
    return false;
}

napi_value MakeInt32(napi_env env, int32_t v) {
    napi_value out = nullptr;
    napi_create_int32(env, v, &out);
    return out;
}

napi_value MakeUint32(napi_env env, uint32_t v) {
    napi_value out = nullptr;
    napi_create_uint32(env, v, &out);
    return out;
}

napi_value MakeDouble(napi_env env, double v) {
    napi_value out = nullptr;
    napi_create_double(env, v, &out);
    return out;
}

napi_value MakeBool(napi_env env, bool v) {
    napi_value out = nullptr;
    napi_get_boolean(env, v, &out);
    return out;
}

napi_value MakeString(napi_env env, const std::string& s) {
    napi_value out = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &out);
    return out;
}

void SetProp(napi_env env, napi_value obj, const char* key, napi_value val) {
    napi_set_named_property(env, obj, key, val);
}

/* ==================== Threadsafe JS-Thread Dispatchers ==================== */
/* Strictly executed on the ArkTS JS main thread by N-API's threadsafe queue. */

void CallClipboardJs(napi_env env, napi_value jsCb, void* context, void* data) {
    (void)context;
    auto* payload = static_cast<ClipboardPayload*>(data);
    if (payload == nullptr) {
        return;
    }
    if (env != nullptr && jsCb != nullptr) {
        napi_value undefinedVal = nullptr;
        napi_get_undefined(env, &undefinedVal);
        napi_value argv[1] = {MakeString(env, payload->text)};
        napi_call_function(env, undefinedVal, jsCb, 1, argv, nullptr);
    }
    delete payload;
}

void CallClipboardImageJs(napi_env env, napi_value jsCb, void* context, void* data) {
    (void)context;
    auto* payload = static_cast<ClipboardImagePayload*>(data);
    if (payload == nullptr) {
        return;
    }
    if (env != nullptr && jsCb != nullptr) {
        napi_value obj = nullptr;
        napi_create_object(env, &obj);
        SetProp(env, obj, "width", MakeUint32(env, payload->width));
        SetProp(env, obj, "height", MakeUint32(env, payload->height));
        SetProp(env, obj, "format", MakeUint32(env, payload->format));

        void* rawBuf = nullptr;
        napi_value arrayBuf = nullptr;
        if (napi_create_arraybuffer(env, payload->bytes.size(), &rawBuf, &arrayBuf) == napi_ok &&
            arrayBuf != nullptr) {
            if (rawBuf != nullptr && !payload->bytes.empty()) {
                std::memcpy(rawBuf, payload->bytes.data(), payload->bytes.size());
            }
            SetProp(env, obj, "data", arrayBuf);
        }

        napi_value undefinedVal = nullptr;
        napi_get_undefined(env, &undefinedVal);
        napi_value argv[1] = {obj};
        napi_call_function(env, undefinedVal, jsCb, 1, argv, nullptr);
    }
    delete payload;
}

void CallClipboardFilesJs(napi_env env, napi_value jsCb, void* context, void* data) {
    (void)context;
    auto* payload = static_cast<ClipboardFilesPayload*>(data);
    if (payload == nullptr) {
        return;
    }
    if (env != nullptr && jsCb != nullptr) {
        napi_value undefinedVal = nullptr;
        napi_get_undefined(env, &undefinedVal);
        napi_value argv[1] = {MakeString(env, payload->pathsJson)};
        napi_call_function(env, undefinedVal, jsCb, 1, argv, nullptr);
    }
    delete payload;
}

void CallRumbleJs(napi_env env, napi_value jsCb, void* context, void* data) {
    (void)context;
    auto* payload = static_cast<RumblePayload*>(data);
    if (payload == nullptr) {
        return;
    }
    if (env != nullptr && jsCb != nullptr) {
        napi_value obj = nullptr;
        napi_create_object(env, &obj);
        SetProp(env, obj, "gamepadId", MakeUint32(env, payload->gamepadId));
        SetProp(env, obj, "lowFreq", MakeDouble(env, payload->lowFreq));
        SetProp(env, obj, "highFreq", MakeDouble(env, payload->highFreq));
        SetProp(env, obj, "durationMs", MakeUint32(env, payload->durationMs));

        napi_value undefinedVal = nullptr;
        napi_get_undefined(env, &undefinedVal);
        napi_value argv[1] = {obj};
        napi_call_function(env, undefinedVal, jsCb, 1, argv, nullptr);
    }
    delete payload;
}

void CallCursorJs(napi_env env, napi_value jsCb, void* context, void* data) {
    (void)context;
    auto* payload = static_cast<CursorPayload*>(data);
    if (payload == nullptr) {
        return;
    }
    if (env != nullptr && jsCb != nullptr) {
        napi_value obj = nullptr;
        napi_create_object(env, &obj);
        SetProp(env, obj, "normX", MakeDouble(env, payload->normX));
        SetProp(env, obj, "normY", MakeDouble(env, payload->normY));
        SetProp(env, obj, "visible", MakeBool(env, payload->visible));
        SetProp(env, obj, "shapeHash", MakeString(env, std::to_string(payload->shapeHash)));
        SetProp(env, obj, "width", MakeUint32(env, payload->width));
        SetProp(env, obj, "height", MakeUint32(env, payload->height));
        SetProp(env, obj, "hotX", MakeUint32(env, payload->hotX));
        SetProp(env, obj, "hotY", MakeUint32(env, payload->hotY));

        const bool hasBitmap = !payload->bgra.empty();
        SetProp(env, obj, "hasBitmap", MakeBool(env, hasBitmap));
        if (hasBitmap) {
            void* rawBuf = nullptr;
            napi_value arrayBuf = nullptr;
            if (napi_create_arraybuffer(env, payload->bgra.size(), &rawBuf, &arrayBuf) == napi_ok &&
                rawBuf != nullptr) {
                std::memcpy(rawBuf, payload->bgra.data(), payload->bgra.size());
                SetProp(env, obj, "bgraBuffer", arrayBuf);
            }
        }

        napi_value undefinedVal = nullptr;
        napi_get_undefined(env, &undefinedVal);
        napi_value argv[1] = {obj};
        napi_call_function(env, undefinedVal, jsCb, 1, argv, nullptr);
    }
    delete payload;
}

void ReleaseAllThreadsafeCallbacks() {
    napi_threadsafe_function clip = nullptr;
    napi_threadsafe_function clipImg = nullptr;
    napi_threadsafe_function clipFiles = nullptr;
    napi_threadsafe_function rumble = nullptr;
    napi_threadsafe_function cursor = nullptr;
    {
        std::lock_guard<std::mutex> lock(State().tsfnMutex);
        clip = State().clipboardTsfn;
        State().clipboardTsfn = nullptr;
        clipImg = State().clipboardImageTsfn;
        State().clipboardImageTsfn = nullptr;
        clipFiles = State().clipboardFilesTsfn;
        State().clipboardFilesTsfn = nullptr;
        rumble = State().rumbleTsfn;
        State().rumbleTsfn = nullptr;
        cursor = State().cursorTsfn;
        State().cursorTsfn = nullptr;
    }
    if (clip != nullptr) {
        napi_release_threadsafe_function(clip, napi_tsfn_abort);
    }
    if (clipImg != nullptr) {
        napi_release_threadsafe_function(clipImg, napi_tsfn_abort);
    }
    if (clipFiles != nullptr) {
        napi_release_threadsafe_function(clipFiles, napi_tsfn_abort);
    }
    if (rumble != nullptr) {
        napi_release_threadsafe_function(rumble, napi_tsfn_abort);
    }
    if (cursor != nullptr) {
        napi_release_threadsafe_function(cursor, napi_tsfn_abort);
    }
}

/* ==================== Rust FFI Callbacks (Tokio Worker Threads) ==================== */
/* Video & audio stay 100% in C++ NDK; ArkTS events strictly use napi_call_threadsafe_function. */

void OnRustVideoFrame(void* ctx, const uint8_t* nalPtr, size_t nalLen, uint32_t width,
                      uint32_t height, uint64_t ptsUs, uint32_t flags) {
    (void)ctx;
    State().videoDecoder.PushEncodedFrame(nalPtr, nalLen, width, height, ptsUs, flags);
}

void OnRustAudioPacket(void* ctx, const uint8_t* opusPtr, size_t opusLen, uint32_t sampleRate,
                       uint16_t channels, uint64_t ptsUs, bool isMic) {
    (void)ctx;
    if (isMic) {
        return;
    }
    State().audioEngine.PushRemoteOpusPacket(opusPtr, opusLen, sampleRate, channels, ptsUs);
}

void OnRustClipboardText(void* ctx, const char* utf8Ptr) {
    (void)ctx;
    if (utf8Ptr == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(State().tsfnMutex);
    if (State().clipboardTsfn == nullptr) {
        return;
    }
    auto* payload = new ClipboardPayload{std::string(utf8Ptr)};
    if (napi_call_threadsafe_function(State().clipboardTsfn, payload, napi_tsfn_nonblocking) !=
        napi_ok) {
        delete payload;
    }
}

void OnRustClipboardImage(void* ctx, const uint8_t* dataPtr, size_t dataLen, uint32_t width,
                          uint32_t height, uint32_t format) {
    (void)ctx;
    if (dataPtr == nullptr || dataLen == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(State().tsfnMutex);
    if (State().clipboardImageTsfn == nullptr) {
        return;
    }
    auto* payload = new ClipboardImagePayload();
    payload->width = width;
    payload->height = height;
    payload->format = format;
    payload->bytes.assign(dataPtr, dataPtr + dataLen);
    if (napi_call_threadsafe_function(State().clipboardImageTsfn, payload,
                                      napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

void OnRustClipboardFiles(void* ctx, const char* pathsJson) {
    (void)ctx;
    if (pathsJson == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(State().tsfnMutex);
    if (State().clipboardFilesTsfn == nullptr) {
        return;
    }
    auto* payload = new ClipboardFilesPayload{std::string(pathsJson)};
    if (napi_call_threadsafe_function(State().clipboardFilesTsfn, payload,
                                      napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

void OnRustRumble(void* ctx, uint8_t gamepadId, float lowFreq, float highFreq,
                  uint32_t durationMs) {
    (void)ctx;
    std::lock_guard<std::mutex> lock(State().tsfnMutex);
    if (State().rumbleTsfn == nullptr) {
        return;
    }
    auto* payload = new RumblePayload{gamepadId, lowFreq, highFreq, durationMs};
    if (napi_call_threadsafe_function(State().rumbleTsfn, payload, napi_tsfn_nonblocking) !=
        napi_ok) {
        delete payload;
    }
}

void OnRustCursorUpdate(void* ctx, float normX, float normY, bool visible, uint64_t shapeHash,
                        uint32_t width, uint32_t height, uint32_t hotX, uint32_t hotY,
                        const uint8_t* bgraPtr, size_t bgraLen) {
    (void)ctx;
    std::lock_guard<std::mutex> lock(State().tsfnMutex);
    if (State().cursorTsfn == nullptr) {
        return;
    }
    auto* payload = new CursorPayload();
    payload->normX = normX;
    payload->normY = normY;
    payload->visible = visible;
    payload->shapeHash = shapeHash;
    payload->width = width;
    payload->height = height;
    payload->hotX = hotX;
    payload->hotY = hotY;
    if (bgraPtr != nullptr && bgraLen > 0) {
        payload->bgra.assign(bgraPtr, bgraPtr + bgraLen);
    }
    if (napi_call_threadsafe_function(State().cursorTsfn, payload, napi_tsfn_nonblocking) !=
        napi_ok) {
        delete payload;
    }
}

VxClientCallbacks MakeClientCallbacks() {
    VxClientCallbacks cb{};
    cb.user_ctx = nullptr;
    cb.on_video_frame = &OnRustVideoFrame;
    cb.on_cursor_update = &OnRustCursorUpdate;
    cb.on_audio_packet = &OnRustAudioPacket;
    cb.on_clipboard_text = &OnRustClipboardText;
    cb.on_rumble = &OnRustRumble;
    cb.on_clipboard_image = &OnRustClipboardImage;
    cb.on_clipboard_files = &OnRustClipboardFiles;
    return cb;
}

VxHostCallbacks MakeHostCallbacks() {
    VxHostCallbacks cb{};
    cb.user_ctx = nullptr;
    cb.on_request_keyframe = nullptr;
    cb.on_target_bitrate = nullptr;
    cb.on_configure_display = nullptr;
    cb.on_inject_input = nullptr;
    cb.on_clipboard_text = &OnRustClipboardText;
    cb.on_audio_packet = nullptr;
    cb.on_configure_audio = nullptr;
    cb.on_inject_text = nullptr;
    cb.on_clipboard_image = &OnRustClipboardImage;
    cb.on_clipboard_files = &OnRustClipboardFiles;
    cb.on_client_disconnected = nullptr;
    cb.on_power_action = nullptr;
    return cb;
}

/* ==================== N-API Exported Methods ==================== */

napi_value NapiCreateEngine(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string configJson = "{}";
    if (argc >= 1) {
        GetArgString(env, args[0], configJson);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine != nullptr) {
        return MakeInt32(env, VX_OK);
    }

    VxEngine* created = vx_engine_create(configJson.c_str());
    if (created == nullptr) {
        OH_LOG_ERROR(LOG_APP, "vx_engine_create returned null");
        return MakeInt32(env, VX_ERR_INTERNAL);
    }

    State().engine = created;
    State().capabilitiesConfigured = false;
    vx_host_set_os_info(created, VX_OS_HARMONYOS);
    // Ensure HarmonyOS hardware decoder never advertises unsupported YUV 4:4:4 by default.
    const SurfaceSnapshot surf = VxXComponentSurface::Instance().GetSnapshot();
    vx_client_set_capabilities(created, surf.width, surf.height, 120, /*supports_yuv444=*/false,
                               /*supports_av1=*/true, /*supports_hdr=*/true,
                               /*auto_match_resolution=*/false, /*view_only=*/false);

    State().videoDecoder.SetEngine(created);
    State().audioEngine.SetEngine(created);
    VxXComponentSurface::Instance().SetEngine(created);
    VxXComponentSurface::Instance().SetLifecycleListener(&State().videoDecoder);

    State().videoDecoder.Start();
    State().audioEngine.Start();

    OH_LOG_INFO(LOG_APP, "Velox Rust VxEngine created and bound to HarmonyOS NDK media stack");
    return MakeInt32(env, VX_OK);
}

napi_value NapiDestroyEngine(napi_env env, napi_callback_info info) {
    (void)info;
    VxEngine* toDestroy = nullptr;
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        toDestroy = State().engine;
        State().engine = nullptr;
        State().capabilitiesConfigured = false;
    }

    VxXComponentSurface::Instance().SetEngine(nullptr);
    VxXComponentSurface::Instance().SetLifecycleListener(nullptr);
    State().videoDecoder.SetEngine(nullptr);
    State().audioEngine.SetEngine(nullptr);
    State().videoDecoder.Stop();
    State().audioEngine.Stop();

    if (toDestroy != nullptr) {
        vx_engine_disconnect(toDestroy);
        vx_engine_stop_host(toDestroy);
        vx_engine_destroy(toDestroy);
    }
    ReleaseAllThreadsafeCallbacks();

    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiIsEngineInitialized(napi_env env, napi_callback_info info) {
    (void)info;
    std::lock_guard<std::mutex> lock(State().engineMutex);
    return MakeBool(env, State().engine != nullptr);
}

napi_value NapiGetLocalIdentity(napi_env env, napi_callback_info info) {
    (void)info;
    char idBuf[64] = {0};
    char pinBuf[32] = {0};
    int32_t status = VX_ERR_NOT_CONNECTED;

    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            status = vx_engine_get_local_identity(State().engine, idBuf, sizeof(idBuf), pinBuf,
                                                  sizeof(pinBuf));
        }
    }

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "status", MakeInt32(env, status));
    SetProp(env, obj, "deviceId", MakeString(env, idBuf));
    SetProp(env, obj, "verifyPin", MakeString(env, pinBuf));
    return obj;
}

napi_value NapiRefreshVerifyPin(napi_env env, napi_callback_info info) {
    (void)info;
    char pinBuf[32] = {0};
    int32_t status = VX_ERR_NOT_CONNECTED;

    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            status = vx_engine_refresh_verify_pin(State().engine, pinBuf, sizeof(pinBuf));
        }
    }

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "status", MakeInt32(env, status));
    SetProp(env, obj, "verifyPin", MakeString(env, pinBuf));
    return obj;
}

napi_value NapiSetVerifyPin(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string pin;
    if (argc < 1 || !GetArgString(env, args[0], pin)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_engine_set_verify_pin(State().engine, pin.c_str()));
}

napi_value NapiTrustDevice(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string deviceId;
    bool trusted = false;
    if (argc < 2 || !GetArgString(env, args[0], deviceId) || !GetArgBool(env, args[1], trusted)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_engine_trust_device(State().engine, deviceId.c_str(), trusted));
}

napi_value NapiSetRelayServer(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string relayAddr;
    if (argc < 1 || !GetArgString(env, args[0], relayAddr)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    const char* addrPtr = relayAddr.empty() ? nullptr : relayAddr.c_str();
    return MakeInt32(env, vx_engine_set_relay_server(State().engine, addrPtr));
}

napi_value NapiPollDevicesJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "[]";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_engine_poll_devices_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiPollEventsJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "[]";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_engine_poll_events_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiGetLastError(napi_env env, napi_callback_info info) {
    (void)info;
    char buf[512] = {0};
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            vx_engine_get_last_error(State().engine, buf, sizeof(buf));
        }
    }
    return MakeString(env, buf);
}

napi_value NapiStartHost(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t port = 47989;
    if (argc >= 1) {
        GetArgUint32(env, args[0], port);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_engine_start_host(State().engine, static_cast<uint16_t>(port), MakeHostCallbacks()));
}

napi_value NapiStopHost(napi_env env, napi_callback_info info) {
    (void)info;
    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_engine_stop_host(State().engine));
}

napi_value NapiConnect(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string peerTarget;
    std::string verifyPin;
    if (argc < 2 || !GetArgString(env, args[0], peerTarget) ||
        !GetArgString(env, args[1], verifyPin)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    VxEngine* eng = nullptr;
    bool needDefaultCaps = false;
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        eng = State().engine;
        needDefaultCaps = !State().capabilitiesConfigured;
    }
    if (eng == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }

    if (needDefaultCaps) {
        const SurfaceSnapshot surf = VxXComponentSurface::Instance().GetSnapshot();
        vx_client_set_capabilities(eng, surf.width, surf.height, 120, /*supports_yuv444=*/false,
                                   /*supports_av1=*/true, /*supports_hdr=*/true,
                                   /*auto_match_resolution=*/false, /*view_only=*/false);
    }

    State().videoDecoder.ResetSession();
    State().audioEngine.ResetSession();

    const int32_t ret =
        vx_engine_connect(eng, peerTarget.c_str(), verifyPin.c_str(), MakeClientCallbacks());
    return MakeInt32(env, ret);
}

napi_value NapiStartLoopback(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t width = 1920;
    uint32_t height = 1080;
    uint32_t hz = 120;
    if (argc < 3 || !GetArgUint32(env, args[0], width) || !GetArgUint32(env, args[1], height) ||
        !GetArgUint32(env, args[2], hz)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    VxEngine* eng = nullptr;
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        eng = State().engine;
    }
    if (eng == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }

    State().videoDecoder.ResetSession();
    State().audioEngine.ResetSession();

    const int32_t ret = vx_engine_start_loopback(eng, width, height, hz, MakeHostCallbacks(),
                                                 MakeClientCallbacks());
    return MakeInt32(env, ret);
}

napi_value NapiDisconnect(napi_env env, napi_callback_info info) {
    (void)info;
    VxEngine* eng = nullptr;
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        eng = State().engine;
    }
    State().videoDecoder.ResetSession();
    State().audioEngine.ResetSession();

    if (eng == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_engine_disconnect(eng));
}

/* ==================== Input, Cross-OS Keymap, IME Text, Pen & Gyro ==================== */

napi_value NapiSendPointer(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    double x = 0.0, y = 0.0, wheelX = 0.0, wheelY = 0.0;
    uint32_t buttonMask = 0;
    bool isRelative = false;
    if (argc < 6 || !GetArgDouble(env, args[0], x) || !GetArgDouble(env, args[1], y) ||
        !GetArgUint32(env, args[2], buttonMask) || !GetArgDouble(env, args[3], wheelX) ||
        !GetArgDouble(env, args[4], wheelY) || !GetArgBool(env, args[5], isRelative)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_send_pointer(State().engine, static_cast<float>(x),
                                                 static_cast<float>(y), buttonMask,
                                                 static_cast<float>(wheelX),
                                                 static_cast<float>(wheelY), isRelative));
}

napi_value NapiSendKeyboard(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t keyCode = 0, modifiers = 0;
    bool pressed = false;
    if (argc < 3 || !GetArgUint32(env, args[0], keyCode) ||
        !GetArgUint32(env, args[1], modifiers) || !GetArgBool(env, args[2], pressed)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_send_keyboard(State().engine, keyCode, modifiers, pressed));
}

napi_value NapiSendKeyboardEx(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    if (argc < 4) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    uint32_t keyDomain = VX_KEY_DOMAIN_OHOS;
    napi_valuetype domainType = napi_undefined;
    if (napi_typeof(env, args[0], &domainType) == napi_ok &&
        domainType != napi_undefined && domainType != napi_null) {
        if (!GetArgUint32(env, args[0], keyDomain)) {
            return MakeInt32(env, VX_ERR_INVALID_ARG);
        }
    }

    uint32_t keyCode = 0, modifiers = 0;
    bool pressed = false;
    if (!GetArgUint32(env, args[1], keyCode) || !GetArgUint32(env, args[2], modifiers) ||
        !GetArgBool(env, args[3], pressed)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_send_keyboard_ex(State().engine, keyDomain, keyCode, modifiers, pressed));
}

napi_value NapiSetKeymapPolicy(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    bool autoSwapCmdCtrl = true;
    if (argc < 1 || !GetArgBool(env, args[0], autoSwapCmdCtrl)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_set_keymap_policy(State().engine, autoSwapCmdCtrl));
}

napi_value NapiSendText(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string utf8Text;
    if (argc < 1 || !GetArgString(env, args[0], utf8Text)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }
    if (utf8Text.empty()) {
        return MakeInt32(env, VX_OK);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_send_text(State().engine, utf8Text.c_str()));
}

napi_value NapiSendComboKeys(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    bool isArray = false;
    uint32_t modifiers = 0;
    if (argc < 2 || napi_is_array(env, args[0], &isArray) != napi_ok || !isArray ||
        !GetArgUint32(env, args[1], modifiers)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    uint32_t length = 0;
    napi_get_array_length(env, args[0], &length);
    std::vector<uint32_t> codes;
    codes.reserve(length);
    for (uint32_t i = 0; i < length; ++i) {
        napi_value elem = nullptr;
        uint32_t code = 0;
        if (napi_get_element(env, args[0], i, &elem) == napi_ok && GetArgUint32(env, elem, code)) {
            codes.push_back(code);
        }
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_send_combo_keys(State().engine, codes.data(), codes.size(), modifiers));
}

napi_value NapiSendGamepad(napi_env env, napi_callback_info info) {
    size_t argc = 8;
    napi_value args[8] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t padId = 0, buttons = 0;
    double lx = 0, ly = 0, rx = 0, ry = 0, lt = 0, rt = 0;
    if (argc < 8 || !GetArgUint32(env, args[0], padId) || !GetArgUint32(env, args[1], buttons) ||
        !GetArgDouble(env, args[2], lx) || !GetArgDouble(env, args[3], ly) ||
        !GetArgDouble(env, args[4], rx) || !GetArgDouble(env, args[5], ry) ||
        !GetArgDouble(env, args[6], lt) || !GetArgDouble(env, args[7], rt)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_send_gamepad(State().engine, static_cast<uint8_t>(padId),
                                                 buttons, static_cast<float>(lx),
                                                 static_cast<float>(ly), static_cast<float>(rx),
                                                 static_cast<float>(ry), static_cast<float>(lt),
                                                 static_cast<float>(rt)));
}

napi_value NapiSendPen(napi_env env, napi_callback_info info) {
    size_t argc = 9;
    napi_value args[9] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    double normX = 0.0, normY = 0.0, pressure = 0.0, tiltX = 0.0, tiltY = 0.0, twist = 0.0;
    uint32_t buttons = 0, phase = VX_PEN_HOVER;
    bool isEraser = false;
    if (argc < 9 || !GetArgDouble(env, args[0], normX) || !GetArgDouble(env, args[1], normY) ||
        !GetArgDouble(env, args[2], pressure) || !GetArgDouble(env, args[3], tiltX) ||
        !GetArgDouble(env, args[4], tiltY) || !GetArgDouble(env, args[5], twist) ||
        !GetArgUint32(env, args[6], buttons) || !GetArgUint32(env, args[7], phase) ||
        !GetArgBool(env, args[8], isEraser)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_send_pen(State().engine, static_cast<float>(normX),
                                static_cast<float>(normY), static_cast<float>(pressure),
                                static_cast<float>(tiltX), static_cast<float>(tiltY),
                                static_cast<float>(twist), buttons, phase, isEraser));
}

napi_value NapiFeedGyro(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    double pitchRate = 0.0, yawRate = 0.0, rollRate = 0.0, dtSec = 0.0;
    uint32_t mode = VX_GYRO_MODE_OFF;
    if (argc < 5 || !GetArgDouble(env, args[0], pitchRate) ||
        !GetArgDouble(env, args[1], yawRate) || !GetArgDouble(env, args[2], rollRate) ||
        !GetArgDouble(env, args[3], dtSec) || !GetArgUint32(env, args[4], mode)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_feed_gyro(State().engine, static_cast<float>(pitchRate),
                                 static_cast<float>(yawRate), static_cast<float>(rollRate),
                                 static_cast<float>(dtSec), mode));
}

napi_value NapiFeedTouch(napi_env env, napi_callback_info info) {
    size_t argc = 8;
    napi_value args[8] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t touchMode = 0;
    int32_t pointerId = 0, phase = 0;
    double x = 0, y = 0, viewW = 1, viewH = 1, tsMs = 0;
    if (argc < 8 || !GetArgUint32(env, args[0], touchMode) ||
        !GetArgInt32(env, args[1], pointerId) || !GetArgInt32(env, args[2], phase) ||
        !GetArgDouble(env, args[3], x) || !GetArgDouble(env, args[4], y) ||
        !GetArgDouble(env, args[5], viewW) || !GetArgDouble(env, args[6], viewH) ||
        !GetArgDouble(env, args[7], tsMs)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_feed_touch(State().engine, touchMode, pointerId, phase,
                                  static_cast<float>(x), static_cast<float>(y),
                                  static_cast<float>(viewW), static_cast<float>(viewH),
                                  static_cast<uint64_t>(tsMs)));
}

napi_value NapiTickTouchInertia(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double tsMs = 0;
    if (argc < 1 || !GetArgDouble(env, args[0], tsMs)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env,
                     vx_client_tick_touch_inertia(State().engine, static_cast<uint64_t>(tsMs)));
}

napi_value NapiSetTouchConfig(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    double sensitivity = 1.0, scrollSpeed = 1.0, inertiaDecay = 0.92;
    bool naturalScroll = true, tapToClick = true;
    if (argc < 5 || !GetArgDouble(env, args[0], sensitivity) ||
        !GetArgDouble(env, args[1], scrollSpeed) || !GetArgDouble(env, args[2], inertiaDecay) ||
        !GetArgBool(env, args[3], naturalScroll) || !GetArgBool(env, args[4], tapToClick)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_set_touch_config(
                              State().engine, static_cast<float>(sensitivity),
                              static_cast<float>(scrollSpeed), static_cast<float>(inertiaDecay),
                              naturalScroll, tapToClick));
}

/* ==================== Display, Capabilities, Reconnect, Monitors, WOL & Power ==================== */

napi_value NapiConfigureDisplay(napi_env env, napi_callback_info info) {
    size_t argc = 8;
    napi_value args[8] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t monitorIdx = 0, width = 0, height = 0, refreshHz = 0;
    bool virtualDisplay = false, privacyBlank = false, yuv444 = false, hdr = false;
    if (argc < 8 || !GetArgUint32(env, args[0], monitorIdx) || !GetArgUint32(env, args[1], width) ||
        !GetArgUint32(env, args[2], height) || !GetArgUint32(env, args[3], refreshHz) ||
        !GetArgBool(env, args[4], virtualDisplay) || !GetArgBool(env, args[5], privacyBlank) ||
        !GetArgBool(env, args[6], yuv444) || !GetArgBool(env, args[7], hdr)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    // Clamp yuv444 = false for HarmonyOS NEXT hardware OH_VideoDecoder 4:2:0 surface safety.
    const bool safeYuv444 = false;
    (void)yuv444;

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_configure_display(State().engine, monitorIdx, width, height,
                                                      refreshHz, virtualDisplay, privacyBlank,
                                                      safeYuv444, hdr));
}

napi_value NapiConfigureAudio(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    bool muteHostSpeakers = false, enableMicPassthrough = false;
    if (argc < 2 || !GetArgBool(env, args[0], muteHostSpeakers) ||
        !GetArgBool(env, args[1], enableMicPassthrough)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    // Start/stop local OHAudio FAST mic capturer + Opus encoder in lockstep with host audio negotiation.
    State().audioEngine.SetMicPassthroughEnabled(enableMicPassthrough);

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_client_configure_audio(State().engine, muteHostSpeakers, enableMicPassthrough));
}

napi_value NapiRequestKeyframe(napi_env env, napi_callback_info info) {
    (void)info;
    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_request_keyframe(State().engine));
}

napi_value NapiSetCapabilities(napi_env env, napi_callback_info info) {
    size_t argc = 8;
    napi_value args[8] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t nativeWidth = 0, nativeHeight = 0, nativeHz = 120;
    bool supportsYuv444 = false, supportsAv1 = true, supportsHdr = true;
    bool autoMatchResolution = false, viewOnly = false;
    if (argc < 8 || !GetArgUint32(env, args[0], nativeWidth) ||
        !GetArgUint32(env, args[1], nativeHeight) || !GetArgUint32(env, args[2], nativeHz) ||
        !GetArgBool(env, args[3], supportsYuv444) || !GetArgBool(env, args[4], supportsAv1) ||
        !GetArgBool(env, args[5], supportsHdr) ||
        !GetArgBool(env, args[6], autoMatchResolution) || !GetArgBool(env, args[7], viewOnly)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    if (nativeWidth == 0 || nativeHeight == 0) {
        const SurfaceSnapshot surf = VxXComponentSurface::Instance().GetSnapshot();
        if (surf.width > 0 && surf.height > 0) {
            nativeWidth = surf.width;
            nativeHeight = surf.height;
        }
    }

    // Explicitly clamp supports_yuv444 = false for HarmonyOS OH_VideoDecoder 4:2:0 safety.
    (void)supportsYuv444;
    constexpr bool kSafeOhosYuv444 = false;

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    State().capabilitiesConfigured = true;
    return MakeInt32(
        env, vx_client_set_capabilities(State().engine, nativeWidth, nativeHeight, nativeHz,
                                        kSafeOhosYuv444, supportsAv1, supportsHdr,
                                        autoMatchResolution, viewOnly));
}

napi_value NapiSetReconnectPolicy(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    bool enabled = true;
    uint32_t maxDurationMs = 30000;
    if (argc < 2 || !GetArgBool(env, args[0], enabled) ||
        !GetArgUint32(env, args[1], maxDurationMs)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_set_reconnect_policy(State().engine, enabled, maxDurationMs));
}

napi_value NapiPollMonitorsJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "[]";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_client_poll_monitors_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiSendWol(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string macAddr, broadcastAddr, viaRelayPeerId;
    if (argc < 1 || !GetArgString(env, args[0], macAddr)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }
    if (argc >= 2) {
        GetArgString(env, args[1], broadcastAddr);
    }
    if (argc >= 3) {
        GetArgString(env, args[2], viaRelayPeerId);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    const char* bcastPtr = broadcastAddr.empty() ? nullptr : broadcastAddr.c_str();
    const char* relayPeerPtr = viaRelayPeerId.empty() ? nullptr : viaRelayPeerId.c_str();
    return MakeInt32(env, vx_net_send_wol(State().engine, macAddr.c_str(), bcastPtr, relayPeerPtr));
}

napi_value NapiSendPowerAction(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    uint32_t action = 0;
    if (argc < 1 || !GetArgUint32(env, args[0], action)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_client_send_power_action(State().engine, action));
}

/* ==================== Custom Virtual Keymap Engine ==================== */

napi_value NapiKeymapListProfilesJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "[]";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_keymap_list_profiles_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiKeymapGetActiveJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "{}";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_keymap_get_active_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiKeymapSetActive(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string profileId;
    if (argc < 1 || !GetArgString(env, args[0], profileId)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_keymap_set_active(State().engine, profileId.c_str()));
}

napi_value NapiKeymapSaveProfileJson(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string profileJson;
    if (argc < 1 || !GetArgString(env, args[0], profileJson)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_keymap_save_profile_json(State().engine, profileJson.c_str()));
}

napi_value NapiKeymapDeleteProfile(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string profileId;
    if (argc < 1 || !GetArgString(env, args[0], profileId)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_keymap_delete_profile(State().engine, profileId.c_str()));
}

napi_value NapiKeymapTriggerWidget(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string widgetId;
    bool pressed = false;
    double axisX = 0.0, axisY = 0.0;
    if (argc < 4 || !GetArgString(env, args[0], widgetId) || !GetArgBool(env, args[1], pressed) ||
        !GetArgDouble(env, args[2], axisX) || !GetArgDouble(env, args[3], axisY)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_keymap_trigger_widget(State().engine, widgetId.c_str(), pressed,
                                                   static_cast<float>(axisX),
                                                   static_cast<float>(axisY)));
}

/* ==================== Rich Clipboard, Remote File Explorer & Transfers ==================== */

napi_value NapiPushClipboardText(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string text;
    if (argc < 1 || !GetArgString(env, args[0], text)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_sync_push_clipboard_text(State().engine, text.c_str()));
}

napi_value NapiPushClipboardImage(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    const uint8_t* dataPtr = nullptr;
    size_t dataLen = 0;
    uint32_t width = 0, height = 0, format = VX_IMAGE_FORMAT_PNG;
    if (argc < 4 || !GetArgBufferBytes(env, args[0], dataPtr, dataLen) || dataLen == 0 ||
        !GetArgUint32(env, args[1], width) || !GetArgUint32(env, args[2], height) ||
        !GetArgUint32(env, args[3], format)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_sync_push_clipboard_image(State().engine, dataPtr, dataLen, width, height, format));
}

napi_value NapiPushClipboardFiles(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string pathsJson;
    if (argc < 1 || !GetArgString(env, args[0], pathsJson)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_sync_push_clipboard_files(State().engine, pathsJson.c_str()));
}

napi_value NapiFsRequestListDir(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string remotePath;
    if (argc >= 1) {
        GetArgString(env, args[0], remotePath);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_fs_request_list_dir(State().engine, remotePath.c_str()));
}

napi_value NapiFsPollListingJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "{}";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_fs_poll_listing_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiSendFile(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string filePath;
    std::string saveDir;
    if (argc < 1 || !GetArgString(env, args[0], filePath)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }
    if (argc >= 2) {
        GetArgString(env, args[1], saveDir);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    const char* savePtr = saveDir.empty() ? nullptr : saveDir.c_str();
    return MakeInt32(env, vx_sync_send_file(State().engine, filePath.c_str(), savePtr));
}

napi_value NapiSyncPushPath(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string localPath;
    std::string remoteSaveDir;
    int32_t status = VX_ERR_INVALID_ARG;
    uint64_t transferId = 0;

    if (argc >= 1 && GetArgString(env, args[0], localPath)) {
        if (argc >= 2) {
            GetArgString(env, args[1], remoteSaveDir);
        }
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine == nullptr) {
            status = VX_ERR_NOT_CONNECTED;
        } else {
            const char* dirPtr = remoteSaveDir.empty() ? nullptr : remoteSaveDir.c_str();
            status = vx_sync_push_path(State().engine, localPath.c_str(), dirPtr, &transferId);
        }
    }

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "status", MakeInt32(env, status));
    SetProp(env, obj, "transferId", MakeDouble(env, static_cast<double>(transferId)));
    return obj;
}

napi_value NapiSyncPullPath(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string remotePath;
    std::string localSaveDir;
    int32_t status = VX_ERR_INVALID_ARG;
    uint64_t transferId = 0;

    if (argc >= 1 && GetArgString(env, args[0], remotePath)) {
        if (argc >= 2) {
            GetArgString(env, args[1], localSaveDir);
        }
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine == nullptr) {
            status = VX_ERR_NOT_CONNECTED;
        } else {
            const char* dirPtr = localSaveDir.empty() ? nullptr : localSaveDir.c_str();
            status = vx_sync_pull_path(State().engine, remotePath.c_str(), dirPtr, &transferId);
        }
    }

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "status", MakeInt32(env, status));
    SetProp(env, obj, "transferId", MakeDouble(env, static_cast<double>(transferId)));
    return obj;
}

napi_value NapiSyncControlTransfer(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    double transferId = 0.0;
    uint32_t action = 0;
    if (argc < 2 || !GetArgDouble(env, args[0], transferId) || transferId < 0.0 ||
        !GetArgUint32(env, args[1], action)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(
        env, vx_sync_control_transfer(State().engine, static_cast<uint64_t>(transferId), action));
}

napi_value NapiSyncPollTransfersJson(napi_env env, napi_callback_info info) {
    (void)info;
    std::string result = "[]";
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            char* raw = vx_sync_poll_transfers_json(State().engine);
            if (raw != nullptr) {
                result.assign(raw);
                vx_string_free(raw);
            }
        }
    }
    return MakeString(env, result);
}

napi_value NapiSetReceiveDir(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string saveDir;
    if (argc < 1 || !GetArgString(env, args[0], saveDir)) {
        return MakeInt32(env, VX_ERR_INVALID_ARG);
    }

    std::lock_guard<std::mutex> lock(State().engineMutex);
    if (State().engine == nullptr) {
        return MakeInt32(env, VX_ERR_NOT_CONNECTED);
    }
    return MakeInt32(env, vx_sync_set_receive_dir(State().engine, saveDir.c_str()));
}

napi_value NapiReportDecodeLatency(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double decodeMs = 0.0;
    if (argc >= 1 && GetArgDouble(env, args[0], decodeMs)) {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            vx_client_report_decode_latency(State().engine, static_cast<float>(decodeMs));
        }
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiGetTelemetry(napi_env env, napi_callback_info info) {
    (void)info;
    VxTelemetrySnapshot snap{};
    int32_t status = VX_ERR_NOT_CONNECTED;

    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        if (State().engine != nullptr) {
            status = vx_engine_get_telemetry(State().engine, &snap);
        }
    }

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "status", MakeInt32(env, status));
    SetProp(env, obj, "connectionState", MakeUint32(env, snap.connection_state));
    SetProp(env, obj, "currentFps", MakeDouble(env, snap.current_fps));
    SetProp(env, obj, "encodeLatencyMs", MakeDouble(env, snap.encode_latency_ms));
    SetProp(env, obj, "decodeLatencyMs", MakeDouble(env, snap.decode_latency_ms));
    SetProp(env, obj, "networkRttMs", MakeDouble(env, snap.network_rtt_ms));
    SetProp(env, obj, "bitrateMbps", MakeDouble(env, snap.bitrate_mbps));
    SetProp(env, obj, "packetLossPct", MakeDouble(env, snap.packet_loss_pct));
    SetProp(env, obj, "fecRecoveredFrames", MakeUint32(env, snap.fec_recovered_frames));
    SetProp(env, obj, "remoteWidth", MakeUint32(env, snap.remote_width));
    SetProp(env, obj, "remoteHeight", MakeUint32(env, snap.remote_height));
    SetProp(env, obj, "remoteHz", MakeUint32(env, snap.remote_hz));
    SetProp(env, obj, "activeMonitor", MakeUint32(env, snap.active_monitor));
    SetProp(env, obj, "monitorCount", MakeUint32(env, snap.monitor_count));
    SetProp(env, obj, "virtualDisplayOn", MakeBool(env, snap.virtual_display_on));
    SetProp(env, obj, "privacyBlankOn", MakeBool(env, snap.privacy_blank_on));
    SetProp(env, obj, "yuv444On", MakeBool(env, snap.yuv444_on));
    SetProp(env, obj, "hdrOn", MakeBool(env, snap.hdr_on));
    SetProp(env, obj, "fileTransferProgress", MakeDouble(env, snap.file_transfer_progress));
    SetProp(env, obj, "fileTransferMbps", MakeDouble(env, snap.file_transfer_mbps));
    SetProp(env, obj, "hostAudioMuted", MakeBool(env, snap.host_audio_muted));
    SetProp(env, obj, "micPassthroughOn", MakeBool(env, snap.mic_passthrough_on));
    SetProp(env, obj, "hostCursorCaptured", MakeBool(env, snap.host_cursor_captured));
    SetProp(env, obj, "connectedClients", MakeUint32(env, snap.connected_clients));
    SetProp(env, obj, "reconnecting", MakeBool(env, snap.reconnecting));
    SetProp(env, obj, "idleVrrActive", MakeBool(env, snap.idle_vrr_active));
    return obj;
}

/* ==================== HarmonyOS NDK Controls & Threadsafe Callbacks ==================== */

napi_value NapiSetSurfaceTouchMode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t mode = VX_TOUCH_MODE_TRACKPAD;
    if (argc >= 1 && GetArgUint32(env, args[0], mode)) {
        VxXComponentSurface::Instance().SetTouchMode(mode);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiSetNativeTouchForwarding(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool enabled = true;
    if (argc >= 1 && GetArgBool(env, args[0], enabled)) {
        VxXComponentSurface::Instance().SetNativeTouchForwarding(enabled);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiSetLocalAudioMuted(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool muted = false;
    if (argc >= 1 && GetArgBool(env, args[0], muted)) {
        State().audioEngine.SetLocalMuted(muted);
    }
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiGetNativeDiagnostics(napi_env env, napi_callback_info info) {
    (void)info;
    bool initialized = false;
    {
        std::lock_guard<std::mutex> lock(State().engineMutex);
        initialized = (State().engine != nullptr);
    }

    const SurfaceSnapshot surf = VxXComponentSurface::Instance().GetSnapshot();
    const DecoderDiagnostics dec = State().videoDecoder.GetDiagnostics();
    const AudioDiagnostics aud = State().audioEngine.GetDiagnostics();

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    SetProp(env, obj, "engineInitialized", MakeBool(env, initialized));
    SetProp(env, obj, "surfaceReady", MakeBool(env, surf.ready));
    SetProp(env, obj, "surfaceId", MakeString(env, surf.surfaceId));
    SetProp(env, obj, "surfaceWidth", MakeUint32(env, surf.width));
    SetProp(env, obj, "surfaceHeight", MakeUint32(env, surf.height));
    SetProp(env, obj, "decoderActive", MakeBool(env, dec.active));
    SetProp(env, obj, "decoderCodec", MakeString(env, dec.codec));
    SetProp(env, obj, "decoderLowLatency", MakeBool(env, dec.lowLatency));
    SetProp(env, obj, "decoderHdrMode", MakeString(env, dec.hdrMode));
    SetProp(env, obj, "decoderColorSpace", MakeString(env, dec.colorSpace));
    SetProp(env, obj, "decodedFrames", MakeDouble(env, static_cast<double>(dec.decodedFrames)));
    SetProp(env, obj, "lastDecodeLatencyMs", MakeDouble(env, dec.lastDecodeLatencyMs));
    SetProp(env, obj, "yuv444ClampedCount",
            MakeDouble(env, static_cast<double>(dec.yuv444ClampedCount)));
    SetProp(env, obj, "audioRendererActive", MakeBool(env, aud.rendererActive));
    SetProp(env, obj, "audioFastMode", MakeBool(env, aud.fastMode));
    SetProp(env, obj, "audioCapturerActive", MakeBool(env, aud.capturerActive));
    SetProp(env, obj, "audioSampleRate", MakeUint32(env, aud.sampleRate));
    SetProp(env, obj, "audioChannels", MakeUint32(env, aud.channels));
    SetProp(env, obj, "audioUnderruns", MakeDouble(env, static_cast<double>(aud.underruns)));
    return obj;
}

napi_value RegisterTsfnCallback(napi_env env, napi_callback_info info,
                                napi_threadsafe_function& targetSlot, const char* resourceName,
                                size_t maxQueueSize, napi_threadsafe_function_call_js callJsCb) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    napi_threadsafe_function newTsfn = nullptr;
    if (argc >= 1) {
        napi_valuetype type = napi_undefined;
        napi_typeof(env, args[0], &type);
        if (type == napi_function) {
            napi_value nameVal = MakeString(env, resourceName);
            const napi_status st = napi_create_threadsafe_function(
                env, args[0], nullptr, nameVal, maxQueueSize, 1, nullptr, nullptr, nullptr,
                callJsCb, &newTsfn);
            if (st != napi_ok) {
                OH_LOG_ERROR(LOG_APP, "napi_create_threadsafe_function(%{public}s) failed: %{public}d",
                             resourceName, static_cast<int32_t>(st));
                newTsfn = nullptr;
            }
        }
    }

    napi_threadsafe_function oldTsfn = nullptr;
    {
        std::lock_guard<std::mutex> lock(State().tsfnMutex);
        oldTsfn = targetSlot;
        targetSlot = newTsfn;
    }
    if (oldTsfn != nullptr) {
        napi_release_threadsafe_function(oldTsfn, napi_tsfn_abort);
    }

    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value NapiSetClipboardCallback(napi_env env, napi_callback_info info) {
    return RegisterTsfnCallback(env, info, State().clipboardTsfn, "VeloxClipboardTSFN", 16,
                                &CallClipboardJs);
}

napi_value NapiSetClipboardImageCallback(napi_env env, napi_callback_info info) {
    return RegisterTsfnCallback(env, info, State().clipboardImageTsfn, "VeloxClipboardImageTSFN", 8,
                                &CallClipboardImageJs);
}

napi_value NapiSetClipboardFilesCallback(napi_env env, napi_callback_info info) {
    return RegisterTsfnCallback(env, info, State().clipboardFilesTsfn, "VeloxClipboardFilesTSFN", 16,
                                &CallClipboardFilesJs);
}

napi_value NapiSetRumbleCallback(napi_env env, napi_callback_info info) {
    return RegisterTsfnCallback(env, info, State().rumbleTsfn, "VeloxRumbleTSFN", 32,
                                &CallRumbleJs);
}

napi_value NapiSetCursorCallback(napi_env env, napi_callback_info info) {
    return RegisterTsfnCallback(env, info, State().cursorTsfn, "VeloxCursorTSFN", 16,
                                &CallCursorJs);
}

/* ==================== N-API Module Init & XComponent Bind ==================== */

static napi_value Init(napi_env env, napi_value exports) {
    const napi_property_descriptor desc[] = {
        {"createEngine", nullptr, NapiCreateEngine, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"destroyEngine", nullptr, NapiDestroyEngine, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isEngineInitialized", nullptr, NapiIsEngineInitialized, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getLocalIdentity", nullptr, NapiGetLocalIdentity, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"refreshVerifyPin", nullptr, NapiRefreshVerifyPin, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVerifyPin", nullptr, NapiSetVerifyPin, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"trustDevice", nullptr, NapiTrustDevice, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setRelayServer", nullptr, NapiSetRelayServer, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pollDevicesJson", nullptr, NapiPollDevicesJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pollEventsJson", nullptr, NapiPollEventsJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getLastError", nullptr, NapiGetLastError, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"startHost", nullptr, NapiStartHost, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopHost", nullptr, NapiStopHost, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"connect", nullptr, NapiConnect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"startLoopback", nullptr, NapiStartLoopback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"disconnect", nullptr, NapiDisconnect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendPointer", nullptr, NapiSendPointer, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendKeyboard", nullptr, NapiSendKeyboard, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendKeyboardEx", nullptr, NapiSendKeyboardEx, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setKeymapPolicy", nullptr, NapiSetKeymapPolicy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendText", nullptr, NapiSendText, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendComboKeys", nullptr, NapiSendComboKeys, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendGamepad", nullptr, NapiSendGamepad, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendPen", nullptr, NapiSendPen, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"feedGyro", nullptr, NapiFeedGyro, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"feedTouch", nullptr, NapiFeedTouch, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tickTouchInertia", nullptr, NapiTickTouchInertia, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setTouchConfig", nullptr, NapiSetTouchConfig, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"configureDisplay", nullptr, NapiConfigureDisplay, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"configureAudio", nullptr, NapiConfigureAudio, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"requestKeyframe", nullptr, NapiRequestKeyframe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCapabilities", nullptr, NapiSetCapabilities, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setReconnectPolicy", nullptr, NapiSetReconnectPolicy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pollMonitorsJson", nullptr, NapiPollMonitorsJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendWol", nullptr, NapiSendWol, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendPowerAction", nullptr, NapiSendPowerAction, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapListProfilesJson", nullptr, NapiKeymapListProfilesJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapGetActiveJson", nullptr, NapiKeymapGetActiveJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapSetActive", nullptr, NapiKeymapSetActive, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapSaveProfileJson", nullptr, NapiKeymapSaveProfileJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapDeleteProfile", nullptr, NapiKeymapDeleteProfile, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"keymapTriggerWidget", nullptr, NapiKeymapTriggerWidget, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pushClipboardText", nullptr, NapiPushClipboardText, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pushClipboardImage", nullptr, NapiPushClipboardImage, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pushClipboardFiles", nullptr, NapiPushClipboardFiles, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"fsRequestListDir", nullptr, NapiFsRequestListDir, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"fsPollListingJson", nullptr, NapiFsPollListingJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendFile", nullptr, NapiSendFile, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncPushPath", nullptr, NapiSyncPushPath, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncPullPath", nullptr, NapiSyncPullPath, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncControlTransfer", nullptr, NapiSyncControlTransfer, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"syncPollTransfersJson", nullptr, NapiSyncPollTransfersJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setReceiveDir", nullptr, NapiSetReceiveDir, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"reportDecodeLatency", nullptr, NapiReportDecodeLatency, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTelemetry", nullptr, NapiGetTelemetry, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSurfaceTouchMode", nullptr, NapiSetSurfaceTouchMode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setNativeTouchForwarding", nullptr, NapiSetNativeTouchForwarding, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setLocalAudioMuted", nullptr, NapiSetLocalAudioMuted, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getNativeDiagnostics", nullptr, NapiGetNativeDiagnostics, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setClipboardCallback", nullptr, NapiSetClipboardCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setClipboardImageCallback", nullptr, NapiSetClipboardImageCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setClipboardFilesCallback", nullptr, NapiSetClipboardFilesCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setRumbleCallback", nullptr, NapiSetRumbleCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCursorCallback", nullptr, NapiSetCursorCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    // Attach OH_NativeXComponent callback automatically when loaded by ArkUI XComponent.
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) ==
        napi_ok) {
        OH_NativeXComponent* nativeXComponent = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&nativeXComponent)) ==
                napi_ok &&
            nativeXComponent != nullptr) {
            VxXComponentSurface::Instance().SetLifecycleListener(&State().videoDecoder);
            VxXComponentSurface::Instance().RegisterXComponent(nativeXComponent);
        }
    }

    return exports;
}

static napi_module gVeloxModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "vx_ohos_bridge",
    .nm_priv = nullptr,
    .reserved = {0},
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterVeloxOhosBridgeModule(void) {
    napi_module_register(&gVeloxModule);
}
