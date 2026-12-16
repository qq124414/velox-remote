#include <android/api-level.h>
#include <android/log.h>
#include <android/native_window_jni.h>
#include <jni.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "vx_android_audio.h"
#include "vx_android_decoder.h"
#include "vx_core.h"

#define VX_JNI_TAG "VeloxJNI"
#define VX_JLOGI(...) __android_log_print(ANDROID_LOG_INFO, VX_JNI_TAG, __VA_ARGS__)
#define VX_JLOGW(...) __android_log_print(ANDROID_LOG_WARN, VX_JNI_TAG, __VA_ARGS__)
#define VX_JLOGE(...) __android_log_print(ANDROID_LOG_ERROR, VX_JNI_TAG, __VA_ARGS__)

namespace {

JavaVM* g_vm = nullptr;

// Converts standard UTF-8 (including 4-byte supplementary code points) to JNI jstring via UTF-16.
jstring utf8ToJString(JNIEnv* env, const char* data, size_t len) {
    if (data == nullptr || len == 0) {
        return env->NewString(nullptr, 0);
    }
    std::vector<jchar> utf16;
    utf16.reserve(len);
    size_t i = 0;
    while (i < len) {
        const uint8_t c = static_cast<uint8_t>(data[i]);
        uint32_t cp = 0xFFFD;
        if (c < 0x80) {
            cp = c;
            i += 1;
        } else if ((c & 0xE0) == 0xC0 && i + 1 < len) {
            cp = ((c & 0x1Fu) << 6) | (static_cast<uint8_t>(data[i + 1]) & 0x3Fu);
            i += 2;
        } else if ((c & 0xF0) == 0xE0 && i + 2 < len) {
            cp = ((c & 0x0Fu) << 12) |
                 ((static_cast<uint8_t>(data[i + 1]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(data[i + 2]) & 0x3Fu);
            i += 3;
        } else if ((c & 0xF8) == 0xF0 && i + 3 < len) {
            cp = ((c & 0x07u) << 18) |
                 ((static_cast<uint8_t>(data[i + 1]) & 0x3Fu) << 12) |
                 ((static_cast<uint8_t>(data[i + 2]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(data[i + 3]) & 0x3Fu);
            i += 4;
        } else {
            i += 1;
        }

        if (cp <= 0xFFFF) {
            utf16.push_back(static_cast<jchar>(cp));
        } else if (cp <= 0x10FFFF) {
            cp -= 0x10000;
            utf16.push_back(static_cast<jchar>(0xD800u | (cp >> 10)));
            utf16.push_back(static_cast<jchar>(0xDC00u | (cp & 0x3FFu)));
        } else {
            utf16.push_back(0xFFFD);
        }
    }
    return env->NewString(utf16.data(), static_cast<jsize>(utf16.size()));
}

jstring utf8ToJString(JNIEnv* env, const std::string& str) {
    return utf8ToJString(env, str.data(), str.size());
}

// Converts JNI jstring (UTF-16) to standard UTF-8 (preserving emojis & CJK cleanly).
std::string jstringToUtf8(JNIEnv* env, jstring jstr) {
    if (jstr == nullptr) {
        return {};
    }
    const jsize len = env->GetStringLength(jstr);
    if (len <= 0) {
        return {};
    }
    const jchar* chars = env->GetStringChars(jstr, nullptr);
    if (chars == nullptr) {
        return {};
    }
    std::string out;
    out.reserve(static_cast<size_t>(len) * 2);
    for (jsize i = 0; i < len; ++i) {
        uint32_t cp = chars[i];
        if (cp >= 0xD800 && cp <= 0xDBFF && (i + 1) < len) {
            const uint32_t lo = chars[i + 1];
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                cp = 0x10000u + (((cp - 0xD800u) << 10) | (lo - 0xDC00u));
                ++i;
            }
        }
        if (cp < 0x80) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else if (cp < 0x10000) {
            out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else {
            out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        }
    }
    env->ReleaseStringChars(jstr, chars);
    return out;
}

const char* aaudioPerfModeName(int32_t mode) {
    switch (mode) {
        case AAUDIO_PERFORMANCE_MODE_LOW_LATENCY:
            return "LOW_LATENCY";
        case AAUDIO_PERFORMANCE_MODE_POWER_SAVING:
            return "POWER_SAVING";
        default:
            return "NONE";
    }
}

const char* aaudioSharingModeName(int32_t mode) {
    switch (mode) {
        case AAUDIO_SHARING_MODE_EXCLUSIVE:
            return "EXCLUSIVE";
        default:
            return "SHARED";
    }
}

std::string jsonEscape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default: out.push_back(c); break;
        }
    }
    return out;
}

struct JvmCallbackEvent {
    enum class Kind {
        Clipboard,
        ClipboardImage,
        ClipboardFiles,
        Rumble,
        Cursor,
    } kind = Kind::Clipboard;

    // Clipboard text / files JSON
    std::string text;

    // Clipboard image
    std::vector<uint8_t> image_data;
    uint32_t image_format = VX_IMAGE_FORMAT_PNG;

    // Rumble
    uint8_t gamepad_id = 0;
    float low_freq = 0.0f;
    float high_freq = 0.0f;
    uint32_t duration_ms = 0;

    // Cursor / Image dimensions
    float norm_x = 0.0f;
    float norm_y = 0.0f;
    bool visible = true;
    uint64_t shape_hash = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t hot_x = 0;
    uint32_t hot_y = 0;
    std::vector<uint8_t> bgra;
};

struct VxAndroidBridgeContext {
    VxEngine* engine = nullptr;
    std::unique_ptr<velox::android::VxAndroidDecoder> decoder;
    std::unique_ptr<velox::android::VxAndroidAudio> audio;

    jobject bridgeGlobalRef = nullptr;
    jmethodID midOnClipboard = nullptr;
    jmethodID midOnClipboardImage = nullptr;
    jmethodID midOnClipboardFiles = nullptr;
    jmethodID midOnRumble = nullptr;
    jmethodID midOnCursor = nullptr;

    std::atomic<bool> shuttingDown{false};
    std::atomic<int32_t> activeRustCallbacks{0};

    // Dedicated JVM-attached dispatcher thread ensures Rust worker threads NEVER
    // block on JVM attachment, GC pauses, or Kotlin listener execution.
    static constexpr size_t kMaxCallbackQueue = 32;
    std::mutex callbackMutex;
    std::condition_variable callbackCv;
    std::deque<JvmCallbackEvent> callbackQueue;
    std::atomic<bool> callbackRunning{false};
    std::thread callbackThread;

    void startCallbackDispatcher() {
        callbackRunning.store(true, std::memory_order_release);
        callbackThread = std::thread([this] { runCallbackDispatcher(); });
    }

    void stopCallbackDispatcher() {
        callbackRunning.store(false, std::memory_order_release);
        callbackCv.notify_all();
        if (callbackThread.joinable()) {
            callbackThread.join();
        }
        std::lock_guard<std::mutex> lock(callbackMutex);
        callbackQueue.clear();
    }

    void postCallback(JvmCallbackEvent&& ev) {
        if (shuttingDown.load(std::memory_order_acquire) ||
            !callbackRunning.load(std::memory_order_acquire)) {
            return;
        }
        {
            std::lock_guard<std::mutex> lock(callbackMutex);
            if (callbackQueue.size() >= kMaxCallbackQueue) {
                // Drop oldest cursor/rumble event first to keep queue bounded and non-blocking.
                auto it = std::find_if(callbackQueue.begin(), callbackQueue.end(),
                                       [](const JvmCallbackEvent& e) {
                                           return e.kind == JvmCallbackEvent::Kind::Cursor;
                                       });
                if (it != callbackQueue.end()) {
                    callbackQueue.erase(it);
                } else {
                    callbackQueue.pop_front();
                }
            }
            callbackQueue.push_back(std::move(ev));
        }
        callbackCv.notify_one();
    }

    void runCallbackDispatcher() {
        if (g_vm == nullptr) {
            return;
        }
        JNIEnv* env = nullptr;
        JavaVMAttachArgs args{JNI_VERSION_1_6, "VeloxJniCallback", nullptr};
        if (g_vm->AttachCurrentThread(&env, &args) != JNI_OK || env == nullptr) {
            VX_JLOGE("Failed to attach VeloxJniCallback thread to JavaVM");
            return;
        }

        while (callbackRunning.load(std::memory_order_acquire)) {
            JvmCallbackEvent ev;
            {
                std::unique_lock<std::mutex> lock(callbackMutex);
                callbackCv.wait(lock, [this] {
                    return !callbackRunning.load(std::memory_order_acquire) ||
                           !callbackQueue.empty();
                });
                if (!callbackRunning.load(std::memory_order_acquire)) {
                    break;
                }
                if (callbackQueue.empty()) {
                    continue;
                }
                ev = std::move(callbackQueue.front());
                callbackQueue.pop_front();
            }

            if (bridgeGlobalRef == nullptr) {
                continue;
            }

            switch (ev.kind) {
                case JvmCallbackEvent::Kind::Clipboard: {
                    if (midOnClipboard != nullptr) {
                        jstring jText = utf8ToJString(env, ev.text);
                        env->CallVoidMethod(bridgeGlobalRef, midOnClipboard, jText);
                        if (jText != nullptr) {
                            env->DeleteLocalRef(jText);
                        }
                    }
                    break;
                }
                case JvmCallbackEvent::Kind::ClipboardImage: {
                    if (midOnClipboardImage != nullptr && !ev.image_data.empty()) {
                        jbyteArray jData = env->NewByteArray(static_cast<jsize>(ev.image_data.size()));
                        if (jData != nullptr) {
                            env->SetByteArrayRegion(
                                jData,
                                0,
                                static_cast<jsize>(ev.image_data.size()),
                                reinterpret_cast<const jbyte*>(ev.image_data.data()));
                            env->CallVoidMethod(bridgeGlobalRef,
                                                midOnClipboardImage,
                                                jData,
                                                static_cast<jint>(ev.width),
                                                static_cast<jint>(ev.height),
                                                static_cast<jint>(ev.image_format));
                            env->DeleteLocalRef(jData);
                        }
                    }
                    break;
                }
                case JvmCallbackEvent::Kind::ClipboardFiles: {
                    if (midOnClipboardFiles != nullptr) {
                        jstring jPaths = utf8ToJString(env, ev.text);
                        env->CallVoidMethod(bridgeGlobalRef, midOnClipboardFiles, jPaths);
                        if (jPaths != nullptr) {
                            env->DeleteLocalRef(jPaths);
                        }
                    }
                    break;
                }
                case JvmCallbackEvent::Kind::Rumble: {
                    if (midOnRumble != nullptr) {
                        env->CallVoidMethod(bridgeGlobalRef,
                                            midOnRumble,
                                            static_cast<jint>(ev.gamepad_id),
                                            static_cast<jfloat>(ev.low_freq),
                                            static_cast<jfloat>(ev.high_freq),
                                            static_cast<jint>(ev.duration_ms));
                    }
                    break;
                }
                case JvmCallbackEvent::Kind::Cursor: {
                    if (midOnCursor != nullptr) {
                        jbyteArray jBgra = nullptr;
                        if (!ev.bgra.empty()) {
                            jBgra = env->NewByteArray(static_cast<jsize>(ev.bgra.size()));
                            if (jBgra != nullptr) {
                                env->SetByteArrayRegion(
                                    jBgra,
                                    0,
                                    static_cast<jsize>(ev.bgra.size()),
                                    reinterpret_cast<const jbyte*>(ev.bgra.data()));
                            }
                        }
                        env->CallVoidMethod(bridgeGlobalRef,
                                            midOnCursor,
                                            static_cast<jfloat>(ev.norm_x),
                                            static_cast<jfloat>(ev.norm_y),
                                            static_cast<jboolean>(ev.visible ? JNI_TRUE : JNI_FALSE),
                                            static_cast<jlong>(ev.shape_hash),
                                            static_cast<jint>(ev.width),
                                            static_cast<jint>(ev.height),
                                            static_cast<jint>(ev.hot_x),
                                            static_cast<jint>(ev.hot_y),
                                            jBgra);
                        if (jBgra != nullptr) {
                            env->DeleteLocalRef(jBgra);
                        }
                    }
                    break;
                }
            }

            if (env->ExceptionCheck()) {
                VX_JLOGE("Unhandled Java exception during native callback dispatch");
                env->ExceptionDescribe();
                env->ExceptionClear();
            }
        }

        g_vm->DetachCurrentThread();
    }
};

inline VxAndroidBridgeContext* fromHandle(jlong handle) {
    return reinterpret_cast<VxAndroidBridgeContext*>(handle);
}

// Lock-free RAII Dekker guard preventing nativeDestroy from tearing down media
// pipelines while an in-flight Rust worker callback is still accessing them.
struct CallbackScope {
    VxAndroidBridgeContext* ctx = nullptr;
    bool active = false;

    explicit CallbackScope(VxAndroidBridgeContext* c) : ctx(c) {
        if (ctx != nullptr) {
            ctx->activeRustCallbacks.fetch_add(1, std::memory_order_seq_cst);
            if (!ctx->shuttingDown.load(std::memory_order_seq_cst)) {
                active = true;
            } else {
                ctx->activeRustCallbacks.fetch_sub(1, std::memory_order_seq_cst);
                ctx = nullptr;
            }
        }
    }

    ~CallbackScope() {
        if (ctx != nullptr) {
            ctx->activeRustCallbacks.fetch_sub(1, std::memory_order_seq_cst);
        }
    }

    explicit operator bool() const { return active; }
};

// --- Rust FFI Client Callbacks (invoked on Rust worker threads; strictly non-blocking) ---

void onClientVideoFrame(void* userCtx,
                        const uint8_t* nalPtr,
                        size_t nalLen,
                        uint32_t width,
                        uint32_t height,
                        uint64_t ptsUs,
                        uint32_t flags) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || !ctx->decoder) {
        return;
    }
    ctx->decoder->submitFrame(nalPtr, nalLen, width, height, ptsUs, flags);
}

void onClientCursorUpdate(void* userCtx,
                          float normX,
                          float normY,
                          bool visible,
                          uint64_t shapeHash,
                          uint32_t width,
                          uint32_t height,
                          uint32_t hotX,
                          uint32_t hotY,
                          const uint8_t* bgraPtr,
                          size_t bgraLen) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard) {
        return;
    }
    JvmCallbackEvent ev;
    ev.kind = JvmCallbackEvent::Kind::Cursor;
    ev.norm_x = normX;
    ev.norm_y = normY;
    ev.visible = visible;
    ev.shape_hash = shapeHash;
    ev.width = width;
    ev.height = height;
    ev.hot_x = hotX;
    ev.hot_y = hotY;
    if (bgraPtr != nullptr && bgraLen > 0) {
        ev.bgra.assign(bgraPtr, bgraPtr + bgraLen);
    }
    ctx->postCallback(std::move(ev));
}

void onClientAudioPacket(void* userCtx,
                         const uint8_t* opusPtr,
                         size_t opusLen,
                         uint32_t sampleRate,
                         uint16_t channels,
                         uint64_t ptsUs,
                         bool isMic) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || !ctx->audio) {
        return;
    }
    if (!isMic) {
        ctx->audio->enqueuePlaybackOpus(opusPtr, opusLen, sampleRate, channels, ptsUs);
    }
}

void onClipboardTextCallback(void* userCtx, const char* utf8Ptr) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || utf8Ptr == nullptr) {
        return;
    }
    JvmCallbackEvent ev;
    ev.kind = JvmCallbackEvent::Kind::Clipboard;
    ev.text = utf8Ptr;
    ctx->postCallback(std::move(ev));
}

void onClientRumble(void* userCtx,
                    uint8_t gamepadId,
                    float lowFreq,
                    float highFreq,
                    uint32_t durationMs) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard) {
        return;
    }
    JvmCallbackEvent ev;
    ev.kind = JvmCallbackEvent::Kind::Rumble;
    ev.gamepad_id = gamepadId;
    ev.low_freq = lowFreq;
    ev.high_freq = highFreq;
    ev.duration_ms = durationMs;
    ctx->postCallback(std::move(ev));
}

void onClipboardImageCallback(void* userCtx,
                              const uint8_t* dataPtr,
                              size_t dataLen,
                              uint32_t width,
                              uint32_t height,
                              uint32_t format) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    constexpr size_t kMaxClipboardImageBytes = 32u * 1024u * 1024u;
    if (!guard || dataPtr == nullptr || dataLen == 0 || dataLen > kMaxClipboardImageBytes) {
        return;
    }
    JvmCallbackEvent ev;
    ev.kind = JvmCallbackEvent::Kind::ClipboardImage;
    ev.image_data.assign(dataPtr, dataPtr + dataLen);
    ev.width = width;
    ev.height = height;
    ev.image_format = format;
    ctx->postCallback(std::move(ev));
}

void onClipboardFilesCallback(void* userCtx, const char* pathsJson) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || pathsJson == nullptr) {
        return;
    }
    JvmCallbackEvent ev;
    ev.kind = JvmCallbackEvent::Kind::ClipboardFiles;
    ev.text = pathsJson;
    ctx->postCallback(std::move(ev));
}

VxClientCallbacks makeClientCallbacks(VxAndroidBridgeContext* ctx) {
    VxClientCallbacks cb{};
    cb.user_ctx = ctx;
    cb.on_video_frame = &onClientVideoFrame;
    cb.on_cursor_update = &onClientCursorUpdate;
    cb.on_audio_packet = &onClientAudioPacket;
    cb.on_clipboard_text = &onClipboardTextCallback;
    cb.on_rumble = &onClientRumble;
    cb.on_clipboard_image = &onClipboardImageCallback;
    cb.on_clipboard_files = &onClipboardFilesCallback;
    return cb;
}

// --- Rust FFI Host Callbacks (used for Host Ready mode & Loopback self-test) ---

void onHostRequestKeyframe(void* /*userCtx*/) {}

void onHostTargetBitrate(void* /*userCtx*/, uint32_t /*targetKbps*/, uint32_t /*targetFps*/) {}

void onHostConfigureDisplay(void* /*userCtx*/,
                            uint32_t /*monitorIdx*/,
                            uint32_t /*width*/,
                            uint32_t /*height*/,
                            uint32_t /*refreshHz*/,
                            bool /*virtualDisplay*/,
                            bool /*privacyBlank*/,
                            bool /*yuv444*/,
                            bool /*hdr*/) {}

void onHostInjectInput(void* /*userCtx*/, const VxInputEvent* /*event*/) {}

void onHostAudioPacket(void* userCtx,
                       const uint8_t* opusPtr,
                       size_t opusLen,
                       uint32_t sampleRate,
                       uint16_t channels,
                       uint64_t ptsUs,
                       bool isMic) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || !ctx->audio) {
        return;
    }
    if (isMic) {
        ctx->audio->enqueuePlaybackOpus(opusPtr, opusLen, sampleRate, channels, ptsUs);
    }
}

void onHostConfigureAudio(void* userCtx,
                          bool muteHostSpeakers,
                          bool /*enableMicPassthrough*/) {
    auto* ctx = static_cast<VxAndroidBridgeContext*>(userCtx);
    CallbackScope guard(ctx);
    if (!guard || !ctx->audio) {
        return;
    }
    ctx->audio->setLocalMuted(muteHostSpeakers);
}

VxHostCallbacks makeHostCallbacks(VxAndroidBridgeContext* ctx) {
    VxHostCallbacks cb{};
    cb.user_ctx = ctx;
    cb.on_request_keyframe = &onHostRequestKeyframe;
    cb.on_target_bitrate = &onHostTargetBitrate;
    cb.on_configure_display = &onHostConfigureDisplay;
    cb.on_inject_input = &onHostInjectInput;
    cb.on_clipboard_text = &onClipboardTextCallback;
    cb.on_audio_packet = &onHostAudioPacket;
    cb.on_configure_audio = &onHostConfigureAudio;
    cb.on_clipboard_image = &onClipboardImageCallback;
    cb.on_clipboard_files = &onClipboardFilesCallback;
    return cb;
}

}  // namespace

extern "C" {

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* /*reserved*/) {
    g_vm = vm;
    VX_JLOGI("JNI_OnLoad initialized (API level %d)", android_get_device_api_level());
    return JNI_VERSION_1_6;
}

JNIEXPORT jlong JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeCreate(
    JNIEnv* env, jobject thiz, jstring configJson) {
    const std::string cfg = jstringToUtf8(env, configJson);
    VxEngine* engine = vx_engine_create(cfg.empty() ? nullptr : cfg.c_str());
    if (engine == nullptr) {
        VX_JLOGE("vx_engine_create returned null");
        return 0;
    }

    // Register Android OS identity and safe baseline capabilities (4:2:0 only on Android HW AMediaCodec).
    vx_host_set_os_info(engine, VX_OS_ANDROID);
    vx_client_set_capabilities(engine, 0, 0, 60, false /*supports_yuv444*/,
                               true /*supports_av1*/, true /*supports_hdr*/,
                               false /*auto_match_resolution*/, false /*view_only*/);

    auto ctx = std::make_unique<VxAndroidBridgeContext>();
    ctx->engine = engine;
    ctx->decoder = std::make_unique<velox::android::VxAndroidDecoder>(engine);
    ctx->audio = std::make_unique<velox::android::VxAndroidAudio>(engine);
    ctx->bridgeGlobalRef = env->NewGlobalRef(thiz);

    jclass cls = env->GetObjectClass(thiz);
    if (cls != nullptr) {
        auto lookupMethod = [&](const char* primary, const char* fallback, const char* sig) -> jmethodID {
            jmethodID mid = env->GetMethodID(cls, primary, sig);
            if (!env->ExceptionCheck() && mid != nullptr) {
                return mid;
            }
            env->ExceptionClear();
            if (fallback != nullptr) {
                mid = env->GetMethodID(cls, fallback, sig);
                if (!env->ExceptionCheck() && mid != nullptr) {
                    return mid;
                }
                env->ExceptionClear();
            }
            VX_JLOGW("Callback method %s %s not found on VeloxNativeBridge", primary, sig);
            return nullptr;
        };

        ctx->midOnClipboard = lookupMethod("onNativeClipboardText", nullptr, "(Ljava/lang/String;)V");
        ctx->midOnClipboardImage = lookupMethod("onNativeClipboardImage", "onClipboardImage", "([BIII)V");
        ctx->midOnClipboardFiles = lookupMethod("onNativeClipboardFiles", "onClipboardFiles", "(Ljava/lang/String;)V");
        ctx->midOnRumble = lookupMethod("onNativeRumble", nullptr, "(IFFI)V");
        ctx->midOnCursor = lookupMethod("onNativeCursorUpdate", nullptr, "(FFZJIIII[B)V");
        env->DeleteLocalRef(cls);
    }

    ctx->startCallbackDispatcher();
    VX_JLOGI("Created VxAndroidBridgeContext handle=%p", static_cast<void*>(ctx.get()));
    return reinterpret_cast<jlong>(ctx.release());
}

JNIEXPORT void JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeDestroy(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr) {
        return;
    }

    // 1. Signal shutdown so any subsequent Rust callbacks immediately return.
    ctx->shuttingDown.store(true, std::memory_order_seq_cst);

    // 2. Disconnect active client/host sessions without freeing VxEngine* yet.
    if (ctx->engine != nullptr) {
        vx_engine_disconnect(ctx->engine);
        vx_engine_stop_host(ctx->engine);
    }

    // 3. Wait for any in-flight Rust callbacks that entered before Step 1 to finish
    //    touching decoder/audio, then stop & join all C++ media worker threads while
    //    ctx->engine is still valid (micThread_/inputThread_/outputThread_ call vx_*).
    while (ctx->activeRustCallbacks.load(std::memory_order_seq_cst) > 0) {
        std::this_thread::yield();
    }
    if (ctx->audio) {
        ctx->audio->stopAll();
        ctx->audio.reset();
    }
    if (ctx->decoder) {
        ctx->decoder->clearSurface();
        ctx->decoder.reset();
    }

    // 4. Destroy Rust engine & shut down Tokio runtime now that zero media threads exist.
    if (ctx->engine != nullptr) {
        vx_engine_destroy(ctx->engine);
        ctx->engine = nullptr;
    }

    // 5. Stop JVM callback dispatcher thread before deleting global JNI reference.
    ctx->stopCallbackDispatcher();
    if (ctx->bridgeGlobalRef != nullptr) {
        env->DeleteGlobalRef(ctx->bridgeGlobalRef);
        ctx->bridgeGlobalRef = nullptr;
    }

    delete ctx;
    VX_JLOGI("Destroyed VxAndroidBridgeContext");
}

JNIEXPORT jobjectArray JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeGetLocalIdentity(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return nullptr;
    }

    char deviceId[64] = {0};
    char verifyPin[64] = {0};
    const int32_t rc = vx_engine_get_local_identity(
        ctx->engine, deviceId, sizeof(deviceId), verifyPin, sizeof(verifyPin));
    if (rc != VX_OK) {
        return nullptr;
    }

    jclass strClass = env->FindClass("java/lang/String");
    if (strClass == nullptr) {
        return nullptr;
    }
    jobjectArray result = env->NewObjectArray(2, strClass, nullptr);
    env->DeleteLocalRef(strClass);
    if (result == nullptr) {
        return nullptr;
    }

    jstring jId = utf8ToJString(env, deviceId, std::strlen(deviceId));
    jstring jPin = utf8ToJString(env, verifyPin, std::strlen(verifyPin));
    env->SetObjectArrayElement(result, 0, jId);
    env->SetObjectArrayElement(result, 1, jPin);
    env->DeleteLocalRef(jId);
    env->DeleteLocalRef(jPin);
    return result;
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeRefreshPin(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return nullptr;
    }
    char pinBuf[64] = {0};
    const int32_t rc = vx_engine_refresh_verify_pin(ctx->engine, pinBuf, sizeof(pinBuf));
    if (rc != VX_OK) {
        return nullptr;
    }
    return utf8ToJString(env, pinBuf, std::strlen(pinBuf));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetPin(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring customPin) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    if (customPin == nullptr) {
        return vx_engine_set_verify_pin(ctx->engine, nullptr);
    }
    const std::string pin = jstringToUtf8(env, customPin);
    return vx_engine_set_verify_pin(ctx->engine, pin.empty() ? nullptr : pin.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeTrustDevice(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring deviceId, jboolean trusted) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || deviceId == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string id = jstringToUtf8(env, deviceId);
    return vx_engine_trust_device(ctx->engine, id.c_str(), trusted == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetRelayServer(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring relayAddr) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    if (relayAddr == nullptr) {
        return vx_engine_set_relay_server(ctx->engine, nullptr);
    }
    const std::string addr = jstringToUtf8(env, relayAddr);
    return vx_engine_set_relay_server(ctx->engine, addr.empty() ? nullptr : addr.c_str());
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePollDevicesJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    char* json = vx_engine_poll_devices_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePollEventsJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    char* json = vx_engine_poll_events_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeGetLastError(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "", 0);
    }
    char errBuf[512] = {0};
    const int32_t rc = vx_engine_get_last_error(ctx->engine, errBuf, sizeof(errBuf));
    if (rc != VX_OK) {
        return utf8ToJString(env, "", 0);
    }
    return utf8ToJString(env, errBuf, std::strlen(errBuf));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeConnect(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring peerTarget, jstring verifyPin) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || peerTarget == nullptr) {
        return VX_ERR_INVALID_ARG;
    }

    const std::string target = jstringToUtf8(env, peerTarget);
    const std::string pin = jstringToUtf8(env, verifyPin);
    if (ctx->decoder) {
        ctx->decoder->resetSession();
    }
    if (ctx->audio) {
        ctx->audio->startPlayback(48000, 2);
    }

    const int32_t rc = vx_engine_connect(
        ctx->engine, target.c_str(), pin.c_str(), makeClientCallbacks(ctx));
    if (rc != VX_OK && ctx->audio) {
        ctx->audio->stopAll();
    }
    return rc;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeStartLoopback(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint width, jint height, jint refreshHz) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const uint32_t w = width > 0 ? static_cast<uint32_t>(width) : 1920u;
    const uint32_t h = height > 0 ? static_cast<uint32_t>(height) : 1080u;
    const uint32_t hz = refreshHz > 0 ? static_cast<uint32_t>(refreshHz) : 60u;

    if (ctx->decoder) {
        ctx->decoder->resetSession();
        ctx->decoder->setDisplayHints(static_cast<float>(hz), false);
    }
    if (ctx->audio) {
        ctx->audio->startPlayback(48000, 2);
    }

    const int32_t rc = vx_engine_start_loopback(
        ctx->engine, w, h, hz, makeHostCallbacks(ctx), makeClientCallbacks(ctx));
    if (rc != VX_OK && ctx->audio) {
        ctx->audio->stopAll();
    }
    return rc;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeStartHost(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint port) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || port < 0 || port > 65535) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_engine_start_host(
        ctx->engine, static_cast<uint16_t>(port), makeHostCallbacks(ctx));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeStopHost(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_engine_stop_host(ctx->engine);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeDisconnect(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const int32_t rc = vx_engine_disconnect(ctx->engine);
    if (ctx->audio) {
        ctx->audio->stopAll();
    }
    if (ctx->decoder) {
        ctx->decoder->resetSession();
    }
    return rc;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetSurface(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jobject surface, jfloat targetRefreshHz) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || !ctx->decoder || surface == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) {
        VX_JLOGE("ANativeWindow_fromSurface returned null");
        return VX_ERR_INVALID_ARG;
    }
    return ctx->decoder->setSurface(window, static_cast<float>(targetRefreshHz));
}

JNIEXPORT void JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeClearSurface(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || !ctx->decoder) {
        return;
    }
    // Synchronously drains & detaches AMediaCodec and releases ANativeWindow before returning.
    ctx->decoder->clearSurface();
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendPointer(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jfloat x, jfloat y, jint buttonMask, jfloat wheelX, jfloat wheelY, jboolean isRelative) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_pointer(
        ctx->engine, x, y, static_cast<uint32_t>(buttonMask),
        wheelX, wheelY, isRelative == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendKeyboard(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint keyCode, jint modifiers, jboolean pressed) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_keyboard(
        ctx->engine, static_cast<uint32_t>(keyCode),
        static_cast<uint32_t>(modifiers), pressed == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendComboKeys(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jintArray keyCodes, jint modifiers) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || keyCodes == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const jsize count = env->GetArrayLength(keyCodes);
    if (count <= 0 || count > 16) {
        return VX_ERR_INVALID_ARG;
    }
    std::array<jint, 16> raw{};
    env->GetIntArrayRegion(keyCodes, 0, count, raw.data());
    std::array<uint32_t, 16> codes{};
    for (jsize i = 0; i < count; ++i) {
        codes[static_cast<size_t>(i)] = static_cast<uint32_t>(raw[static_cast<size_t>(i)]);
    }
    return vx_client_send_combo_keys(
        ctx->engine, codes.data(), static_cast<size_t>(count), static_cast<uint32_t>(modifiers));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendGamepad(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint padId, jint buttons,
    jfloat lx, jfloat ly, jfloat rx, jfloat ry, jfloat lt, jfloat rt) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_gamepad(
        ctx->engine, static_cast<uint8_t>(padId & 0xFF), static_cast<uint32_t>(buttons),
        lx, ly, rx, ry, lt, rt);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeFeedTouch(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint touchMode, jint pointerId, jint phase,
    jfloat x, jfloat y, jfloat viewW, jfloat viewH, jlong timestampMs) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_feed_touch(
        ctx->engine,
        static_cast<uint32_t>(touchMode),
        static_cast<int32_t>(pointerId),
        static_cast<int32_t>(phase),
        x, y, viewW, viewH,
        static_cast<uint64_t>(timestampMs));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeTickTouchInertia(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jlong timestampMs) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_tick_touch_inertia(ctx->engine, static_cast<uint64_t>(timestampMs));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetTouchConfig(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jfloat sensitivity, jfloat scrollSpeed, jfloat inertiaDecay,
    jboolean naturalScroll, jboolean tapToClick) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_touch_config(
        ctx->engine, sensitivity, scrollSpeed, inertiaDecay,
        naturalScroll == JNI_TRUE, tapToClick == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeConfigureDisplay(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint monitorIdx, jint width, jint height, jint refreshHz,
    jboolean virtualDisplay, jboolean privacyBlank, jboolean yuv444, jboolean hdr) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    if (ctx->decoder && refreshHz > 0) {
        ctx->decoder->setDisplayHints(static_cast<float>(refreshHz), hdr == JNI_TRUE);
    }
    if (yuv444 == JNI_TRUE) {
        VX_JLOGW("Android HW AMediaCodec does not support YUV 4:4:4; clamping yuv444=false");
    }
    const uint32_t monitor = (monitorIdx < 0)
                                 ? VX_MONITOR_ALL_COMBINED
                                 : static_cast<uint32_t>(monitorIdx);
    return vx_client_configure_display(
        ctx->engine,
        monitor,
        static_cast<uint32_t>(std::max(0, width)),
        static_cast<uint32_t>(std::max(0, height)),
        static_cast<uint32_t>(std::max(0, refreshHz)),
        virtualDisplay == JNI_TRUE,
        privacyBlank == JNI_TRUE,
        false /* yuv444 clamped on Android HW surface decoder */,
        hdr == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeConfigureAudio(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jboolean muteHostSpeakers, jboolean enableMicPassthrough) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const bool enableMic = (enableMicPassthrough == JNI_TRUE);
    const int32_t rc = vx_client_configure_audio(
        ctx->engine, muteHostSpeakers == JNI_TRUE, enableMic);

    if (ctx->audio) {
        if (!enableMic) {
            ctx->audio->setMicPassthrough(false);
        } else if (rc == VX_OK) {
            const int32_t micRc = ctx->audio->setMicPassthrough(true);
            if (micRc != VX_OK) {
                VX_JLOGW("Mic passthrough requested but AAudio input unavailable (rc=%d)", micRc);
                return micRc;
            }
        }
    }
    return rc;
}

JNIEXPORT void JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetLocalAudioMuted(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jboolean muted) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || !ctx->audio) {
        return;
    }
    ctx->audio->setLocalMuted(muted == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeRequestKeyframe(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_request_keyframe(ctx->engine);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePushClipboard(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring utf8Text) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || utf8Text == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string text = jstringToUtf8(env, utf8Text);
    return vx_sync_push_clipboard_text(ctx->engine, text.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendFile(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring filePath, jstring saveDir) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || filePath == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string path = jstringToUtf8(env, filePath);
    if (saveDir == nullptr) {
        return vx_sync_send_file(ctx->engine, path.c_str(), nullptr);
    }
    const std::string dir = jstringToUtf8(env, saveDir);
    return vx_sync_send_file(ctx->engine, path.c_str(), dir.empty() ? nullptr : dir.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetReceiveDir(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring saveDir) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || saveDir == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string dir = jstringToUtf8(env, saveDir);
    return vx_sync_set_receive_dir(ctx->engine, dir.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeGetTelemetry(
    JNIEnv* env, jobject /*thiz*/, jlong handle,
    jintArray outInts, jfloatArray outFloats, jbooleanArray outBools) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr ||
        outInts == nullptr || outFloats == nullptr || outBools == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const jsize intLen = env->GetArrayLength(outInts);
    const jsize floatLen = env->GetArrayLength(outFloats);
    const jsize boolLen = env->GetArrayLength(outBools);
    if (intLen < 7 || floatLen < 8 || boolLen < 6) {
        return VX_ERR_BUFFER_TOO_SMALL;
    }

    VxTelemetrySnapshot snap{};
    const int32_t rc = vx_engine_get_telemetry(ctx->engine, &snap);
    if (rc != VX_OK) {
        return rc;
    }

    const jint ints[8] = {
        static_cast<jint>(snap.connection_state),
        static_cast<jint>(snap.fec_recovered_frames),
        static_cast<jint>(snap.remote_width),
        static_cast<jint>(snap.remote_height),
        static_cast<jint>(snap.remote_hz),
        static_cast<jint>(snap.active_monitor),
        static_cast<jint>(snap.monitor_count),
        static_cast<jint>(snap.connected_clients),
    };
    const jfloat floats[8] = {
        snap.current_fps,
        snap.encode_latency_ms,
        snap.decode_latency_ms,
        snap.network_rtt_ms,
        snap.bitrate_mbps,
        snap.packet_loss_pct,
        snap.file_transfer_progress,
        snap.file_transfer_mbps,
    };
    const jboolean bools[9] = {
        static_cast<jboolean>(snap.virtual_display_on ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.privacy_blank_on ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.yuv444_on ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.hdr_on ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.host_audio_muted ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.mic_passthrough_on ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.host_cursor_captured ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.reconnecting ? JNI_TRUE : JNI_FALSE),
        static_cast<jboolean>(snap.idle_vrr_active ? JNI_TRUE : JNI_FALSE),
    };

    env->SetIntArrayRegion(outInts, 0, intLen >= 8 ? 8 : 7, ints);
    env->SetFloatArrayRegion(outFloats, 0, 8, floats);
    env->SetBooleanArrayRegion(outBools, 0, boolLen >= 9 ? 9 : 6, bools);
    return VX_OK;
}

// --- Phase B P0+P1+P2 JNI Exports: Keymap/IME/Pen/Gyro, Capabilities/WOL/Power, Virtual Keymap, Remote FS & Rich Clipboard ---

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendKeyboardEx(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint keyDomain, jint keyCode, jint modifiers, jboolean pressed) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_keyboard_ex(
        ctx->engine,
        static_cast<uint32_t>(std::max(0, keyDomain)),
        static_cast<uint32_t>(keyCode),
        static_cast<uint32_t>(modifiers),
        pressed == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetKeymapPolicy(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jboolean autoSwapCmdCtrl) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_keymap_policy(ctx->engine, autoSwapCmdCtrl == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendText(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring utf8Text) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || utf8Text == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string text = jstringToUtf8(env, utf8Text);
    if (text.empty()) {
        return VX_OK;
    }
    return vx_client_send_text(ctx->engine, text.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendPen(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jfloat normX, jfloat normY, jfloat pressure,
    jfloat tiltX, jfloat tiltY, jfloat twist,
    jint buttons, jint phase, jboolean isEraser) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_pen(
        ctx->engine,
        normX, normY, pressure,
        tiltX, tiltY, twist,
        static_cast<uint32_t>(buttons),
        static_cast<uint32_t>(std::max(0, phase)),
        isEraser == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeFeedGyro(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jfloat pitchRate, jfloat yawRate, jfloat rollRate, jfloat dtSec, jint mode) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_feed_gyro(
        ctx->engine, pitchRate, yawRate, rollRate, dtSec,
        static_cast<uint32_t>(std::max(0, mode)));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetCapabilities(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jint nativeWidth, jint nativeHeight, jint nativeHz,
    jboolean supportsYuv444, jboolean supportsAv1, jboolean supportsHdr,
    jboolean autoMatchResolution, jboolean viewOnly) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    if (supportsYuv444 == JNI_TRUE) {
        VX_JLOGW("Clamping supports_yuv444=false on Android HW AMediaCodec 4:2:0 surface path");
    }
    if (ctx->decoder && nativeHz > 0) {
        ctx->decoder->setDisplayHints(static_cast<float>(nativeHz), supportsHdr == JNI_TRUE);
    }
    return vx_client_set_capabilities(
        ctx->engine,
        static_cast<uint32_t>(std::max(0, nativeWidth)),
        static_cast<uint32_t>(std::max(0, nativeHeight)),
        static_cast<uint32_t>(std::max(0, nativeHz)),
        false /* strictly 4:2:0 on Android HW AMediaCodec */,
        supportsAv1 == JNI_TRUE,
        supportsHdr == JNI_TRUE,
        autoMatchResolution == JNI_TRUE,
        viewOnly == JNI_TRUE);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSetReconnectPolicy(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
    jboolean enabled, jint maxDurationMs) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_set_reconnect_policy(
        ctx->engine,
        enabled == JNI_TRUE,
        static_cast<uint32_t>(std::max(0, maxDurationMs)));
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePollMonitorsJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    char* json = vx_client_poll_monitors_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendWol(
    JNIEnv* env, jobject /*thiz*/, jlong handle,
    jstring macAddress, jstring broadcastAddr, jstring viaRelayPeerId) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || macAddress == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string mac = jstringToUtf8(env, macAddress);
    const std::string bcast = jstringToUtf8(env, broadcastAddr);
    const std::string relayPeer = jstringToUtf8(env, viaRelayPeerId);
    return vx_net_send_wol(
        ctx->engine,
        mac.c_str(),
        bcast.empty() ? nullptr : bcast.c_str(),
        relayPeer.empty() ? nullptr : relayPeer.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSendPowerAction(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint powerAction) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || powerAction <= 0) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_client_send_power_action(ctx->engine, static_cast<uint32_t>(powerAction));
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapListProfilesJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    char* json = vx_keymap_list_profiles_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapGetActiveJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "{}", 2);
    }
    char* json = vx_keymap_get_active_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "{}", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapSetActive(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring profileId) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || profileId == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string id = jstringToUtf8(env, profileId);
    return vx_keymap_set_active(ctx->engine, id.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapSaveProfileJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring profileJson) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || profileJson == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string json = jstringToUtf8(env, profileJson);
    return vx_keymap_save_profile_json(ctx->engine, json.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapDeleteProfile(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring profileId) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || profileId == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string id = jstringToUtf8(env, profileId);
    return vx_keymap_delete_profile(ctx->engine, id.c_str());
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeKeymapTriggerWidget(
    JNIEnv* env, jobject /*thiz*/, jlong handle,
    jstring widgetId, jboolean pressed, jfloat axisX, jfloat axisY) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || widgetId == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string id = jstringToUtf8(env, widgetId);
    return vx_keymap_trigger_widget(
        ctx->engine, id.c_str(), pressed == JNI_TRUE, axisX, axisY);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeFsRequestListDir(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring remotePath) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string path = jstringToUtf8(env, remotePath);
    return vx_fs_request_list_dir(ctx->engine, path.c_str());
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeFsPollListingJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "{}", 2);
    }
    char* json = vx_fs_poll_listing_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "{}", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jlong JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSyncPushPath(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring localPath, jstring remoteSaveDir) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || localPath == nullptr) {
        return static_cast<jlong>(VX_ERR_INVALID_ARG);
    }
    const std::string path = jstringToUtf8(env, localPath);
    const std::string dir = jstringToUtf8(env, remoteSaveDir);
    uint64_t transferId = 0;
    const int32_t rc = vx_sync_push_path(
        ctx->engine,
        path.c_str(),
        dir.empty() ? nullptr : dir.c_str(),
        &transferId);
    if (rc != VX_OK) {
        return static_cast<jlong>(rc);
    }
    return static_cast<jlong>(transferId);
}

JNIEXPORT jlong JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSyncPullPath(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring remotePath, jstring localSaveDir) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || remotePath == nullptr) {
        return static_cast<jlong>(VX_ERR_INVALID_ARG);
    }
    const std::string path = jstringToUtf8(env, remotePath);
    const std::string dir = jstringToUtf8(env, localSaveDir);
    uint64_t transferId = 0;
    const int32_t rc = vx_sync_pull_path(
        ctx->engine,
        path.c_str(),
        dir.empty() ? nullptr : dir.c_str(),
        &transferId);
    if (rc != VX_OK) {
        return static_cast<jlong>(rc);
    }
    return static_cast<jlong>(transferId);
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSyncControlTransfer(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jlong transferId, jint action) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || transferId <= 0 || action <= 0) {
        return VX_ERR_INVALID_ARG;
    }
    return vx_sync_control_transfer(
        ctx->engine, static_cast<uint64_t>(transferId), static_cast<uint32_t>(action));
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeSyncPollTransfersJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    char* json = vx_sync_poll_transfers_json(ctx->engine);
    if (json == nullptr) {
        return utf8ToJString(env, "[]", 2);
    }
    jstring result = utf8ToJString(env, json, std::strlen(json));
    vx_string_free(json);
    return result;
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePushClipboardImage(
    JNIEnv* env, jobject /*thiz*/, jlong handle,
    jbyteArray data, jint width, jint height, jint format) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || data == nullptr || width <= 0 || height <= 0) {
        return VX_ERR_INVALID_ARG;
    }
    const jsize len = env->GetArrayLength(data);
    if (len <= 0) {
        return VX_ERR_INVALID_ARG;
    }
    std::vector<uint8_t> bytes(static_cast<size_t>(len));
    env->GetByteArrayRegion(data, 0, len, reinterpret_cast<jbyte*>(bytes.data()));
    return vx_sync_push_clipboard_image(
        ctx->engine,
        bytes.data(),
        bytes.size(),
        static_cast<uint32_t>(width),
        static_cast<uint32_t>(height),
        static_cast<uint32_t>(std::max(0, format)));
}

JNIEXPORT jint JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativePushClipboardFiles(
    JNIEnv* env, jobject /*thiz*/, jlong handle, jstring remotePathsJson) {
    auto* ctx = fromHandle(handle);
    if (ctx == nullptr || ctx->engine == nullptr || remotePathsJson == nullptr) {
        return VX_ERR_INVALID_ARG;
    }
    const std::string json = jstringToUtf8(env, remotePathsJson);
    return vx_sync_push_clipboard_files(ctx->engine, json.c_str());
}

JNIEXPORT jstring JNICALL
Java_com_velox_remote_data_VeloxNativeBridge_nativeGetDiagnosticsJson(
    JNIEnv* env, jobject /*thiz*/, jlong handle) {
    auto* ctx = fromHandle(handle);
    velox::android::DecoderDiagnostics dec{};
    velox::android::AudioDiagnostics aud{};
    if (ctx != nullptr) {
        if (ctx->decoder) {
            dec = ctx->decoder->diagnostics();
        }
        if (ctx->audio) {
            aud = ctx->audio->diagnostics();
        }
    } else {
        dec.api_level = android_get_device_api_level();
    }

    const float targetHz = std::isfinite(dec.target_refresh_hz) ? dec.target_refresh_hz : 60.0f;
    const float lastDecodeMs = std::isfinite(dec.last_decode_ms) ? dec.last_decode_ms : 0.0f;

    std::ostringstream ss;
    ss << "{"
       << "\"api_level\":" << dec.api_level << ","
       << "\"decoder\":{"
       << "\"surface_attached\":" << (dec.surface_attached ? "true" : "false") << ","
       << "\"codec_active\":" << (dec.codec_active ? "true" : "false") << ","
       << "\"mime\":\"" << jsonEscape(dec.mime_type) << "\","
       << "\"width\":" << dec.width << ","
       << "\"height\":" << dec.height << ","
       << "\"target_refresh_hz\":" << targetHz << ","
       << "\"low_latency_key\":" << (dec.low_latency_key_set ? "true" : "false") << ","
       << "\"vendor_low_latency\":" << (dec.vendor_low_latency_applied ? "true" : "false") << ","
       << "\"hdr_active\":" << (dec.hdr_active ? "true" : "false") << ","
       << "\"supports_yuv444\":" << (dec.supports_yuv444 ? "true" : "false") << ","
       << "\"yuv444_clamped\":" << (dec.yuv444_clamped ? "true" : "false") << ","
       << "\"last_decode_ms\":" << lastDecodeMs << ","
       << "\"decoded_frames\":" << dec.decoded_frames << ","
       << "\"dropped_frames\":" << dec.dropped_frames
       << "},"
       << "\"audio\":{"
       << "\"playback_active\":" << (aud.playback_active ? "true" : "false") << ","
       << "\"local_muted\":" << (aud.local_muted ? "true" : "false") << ","
       << "\"sample_rate\":" << aud.playback_sample_rate << ","
       << "\"channels\":" << aud.playback_channels << ","
       << "\"frames_per_burst\":" << aud.playback_frames_per_burst << ","
       << "\"playback_performance_mode\":\"" << aaudioPerfModeName(aud.playback_performance_mode) << "\","
       << "\"playback_sharing_mode\":\"" << aaudioSharingModeName(aud.playback_sharing_mode) << "\","
       << "\"playback_packets_decoded\":" << aud.playback_packets_decoded << ","
       << "\"playback_underruns\":" << aud.playback_underruns << ","
       << "\"mic_active\":" << (aud.mic_active ? "true" : "false") << ","
       << "\"mic_performance_mode\":\"" << aaudioPerfModeName(aud.mic_performance_mode) << "\","
       << "\"mic_sharing_mode\":\"" << aaudioSharingModeName(aud.mic_sharing_mode) << "\","
       << "\"mic_packets_sent\":" << aud.mic_packets_sent
       << "}"
       << "}";

    const std::string out = ss.str();
    return utf8ToJString(env, out);
}

}  // extern "C"
