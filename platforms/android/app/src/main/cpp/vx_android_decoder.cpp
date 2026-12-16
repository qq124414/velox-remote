#include "vx_android_decoder.h"

#include <android/api-level.h>
#include <android/log.h>
#include <dlfcn.h>
#include <media/NdkMediaError.h>
#include <media/NdkMediaFormat.h>

#include <algorithm>
#include <chrono>
#include <cstring>

#define VX_LOG_TAG "VeloxDecoder"
#define VX_LOGI(...) __android_log_print(ANDROID_LOG_INFO, VX_LOG_TAG, __VA_ARGS__)
#define VX_LOGW(...) __android_log_print(ANDROID_LOG_WARN, VX_LOG_TAG, __VA_ARGS__)
#define VX_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, VX_LOG_TAG, __VA_ARGS__)

namespace velox::android {

namespace {

constexpr int32_t kColorStandardBt709 = 1;
constexpr int32_t kColorStandardBt2020 = 6;
constexpr int32_t kColorTransferSdr = 3;
constexpr int32_t kColorTransferSt2084Pq = 6;
constexpr int32_t kColorRangeLimited = 2;

#if __ANDROID_API__ < 31
constexpr int8_t kFrameRateFixedSource = 1;           // ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
constexpr int8_t kChangeFrameRateOnlyIfSeamless = 0;  // ANATIVEWINDOW_CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS

using SetFrameRateFn = int32_t (*)(ANativeWindow*, float, int8_t);
using SetFrameRateWithStrategyFn = int32_t (*)(ANativeWindow*, float, int8_t, int8_t);
#endif

constexpr int64_t kPliCooldownNs = 250LL * 1000LL * 1000LL;             // 250 ms
constexpr int64_t kYuv444FallbackCooldownNs = 1000LL * 1000LL * 1000LL;  // 1000 ms

}  // namespace

VxAndroidDecoder::VxAndroidDecoder(VxEngine* engine) : engine_(engine) {}

VxAndroidDecoder::~VxAndroidDecoder() {
    clearSurface();
}

int64_t VxAndroidDecoder::monotonicNowNs() {
    const auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::nanoseconds>(now).count();
}

const char* VxAndroidDecoder::mimeForFlags(uint32_t flags) {
    if ((flags & VX_CODEC_AV1) != 0) {
        return "video/av01";
    }
    if ((flags & VX_CODEC_H264) != 0) {
        return "video/avc";
    }
    return "video/hevc";
}

uint32_t VxAndroidDecoder::codecMaskForFlags(uint32_t flags) {
    if ((flags & VX_CODEC_AV1) != 0) {
        return VX_CODEC_AV1;
    }
    if ((flags & VX_CODEC_H264) != 0) {
        return VX_CODEC_H264;
    }
    return VX_CODEC_HEVC;
}

bool VxAndroidDecoder::isConfigOnlyBuffer(const uint8_t* data, size_t len, uint32_t codecMask) {
    if (data == nullptr || len < 5 || codecMask == VX_CODEC_AV1) {
        return false;
    }

    bool sawConfigNal = false;
    size_t i = 0;
    while (i + 4 < len) {
        size_t scLen = 0;
        if (data[i] == 0x00 && data[i + 1] == 0x00 && data[i + 2] == 0x01) {
            scLen = 3;
        } else if (data[i] == 0x00 && data[i + 1] == 0x00 &&
                   data[i + 2] == 0x00 && data[i + 3] == 0x01) {
            scLen = 4;
        }
        if (scLen == 0) {
            ++i;
            continue;
        }

        const size_t nalPos = i + scLen;
        if (nalPos >= len) {
            break;
        }
        const uint8_t hdr = data[nalPos];
        if (codecMask == VX_CODEC_HEVC) {
            const uint8_t nalType = (hdr >> 1) & 0x3F;
            // HEVC VPS (32), SPS (33), PPS (34)
            if (nalType >= 32 && nalType <= 34) {
                sawConfigNal = true;
            } else if (nalType < 32) {
                // VCL slice NAL present -> inline CSD + frame, do NOT mark CODEC_CONFIG.
                return false;
            }
        } else if (codecMask == VX_CODEC_H264) {
            const uint8_t nalType = hdr & 0x1F;
            // H.264 SPS (7), PPS (8)
            if (nalType == 7 || nalType == 8) {
                sawConfigNal = true;
            } else if (nalType >= 1 && nalType <= 5) {
                return false;
            }
        }
        i = nalPos + 1;
    }
    return sawConfigNal;
}

int32_t VxAndroidDecoder::setSurface(ANativeWindow* window, float targetRefreshHz) {
    std::lock_guard<std::mutex> lock(lifecycleMutex_);

    if (window == nullptr) {
        return VX_ERR_INVALID_ARG;
    }

    // Tear down any previous surface and codec synchronously before binding the new one.
    stopCodecAndWorkersLocked();
    if (window_ != nullptr) {
        ANativeWindow_release(window_);
        window_ = nullptr;
    }

    window_ = window;  // Caller transferred ownership from ANativeWindow_fromSurface.
    if (targetRefreshHz >= 24.0f && targetRefreshHz <= 240.0f) {
        targetRefreshHz_.store(targetRefreshHz, std::memory_order_release);
    }
    const float appliedHz = targetRefreshHz_.load(std::memory_order_acquire);
    applyWindowFrameRateLocked(appliedHz);

    {
        std::lock_guard<std::mutex> qLock(queueMutex_);
        pendingFrames_.clear();
    }
    awaitingKeyframe_.store(true, std::memory_order_release);
    needsCodecReset_.store(false, std::memory_order_release);
    surfaceAttached_.store(true, std::memory_order_release);

    startWorkersLocked();
    requestKeyframeRateLimited();

    VX_LOGI("Attached ANativeWindow (%dx%d), targetHz=%.1f",
            ANativeWindow_getWidth(window_),
            ANativeWindow_getHeight(window_),
            appliedHz);
    return VX_OK;
}

void VxAndroidDecoder::clearSurface() {
    std::lock_guard<std::mutex> lock(lifecycleMutex_);

    surfaceAttached_.store(false, std::memory_order_release);
    stopCodecAndWorkersLocked();

    if (window_ != nullptr) {
        ANativeWindow_release(window_);
        window_ = nullptr;
        VX_LOGI("Synchronously drained AMediaCodec and released ANativeWindow");
    }

    {
        std::lock_guard<std::mutex> qLock(queueMutex_);
        pendingFrames_.clear();
    }
    awaitingKeyframe_.store(true, std::memory_order_release);
}

void VxAndroidDecoder::setDisplayHints(float targetRefreshHz, bool preferHdr) {
    std::lock_guard<std::mutex> lock(lifecycleMutex_);
    preferHdr_.store(preferHdr, std::memory_order_release);
    if (targetRefreshHz >= 24.0f && targetRefreshHz <= 240.0f) {
        targetRefreshHz_.store(targetRefreshHz, std::memory_order_release);
        if (window_ != nullptr) {
            applyWindowFrameRateLocked(targetRefreshHz);
        }
    }
}

void VxAndroidDecoder::resetSession() {
    std::lock_guard<std::mutex> lock(lifecycleMutex_);
    {
        std::lock_guard<std::mutex> qLock(queueMutex_);
        pendingFrames_.clear();
    }
    {
        std::lock_guard<std::mutex> ptsLock(ptsMutex_);
        ptsRing_.fill(PtsTimestamp{});
        ptsWriteIdx_ = 0;
    }
    decodedFrames_.store(0, std::memory_order_relaxed);
    droppedFrames_.store(0, std::memory_order_relaxed);
    lastDecodeMs_.store(0.0f, std::memory_order_relaxed);
    yuv444Clamped_.store(false, std::memory_order_release);
    awaitingKeyframe_.store(true, std::memory_order_release);
    needsCodecReset_.store(true, std::memory_order_release);
    queueCv_.notify_all();
}

void VxAndroidDecoder::applyWindowFrameRateLocked(float refreshHz) {
    if (window_ == nullptr) {
        return;
    }
    const float clampedHz = std::clamp(refreshHz, 24.0f, 240.0f);

#if __ANDROID_API__ >= 31
    const int32_t rc = ANativeWindow_setFrameRateWithChangeStrategy(
        window_,
        clampedHz,
        ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE,
        ANATIVEWINDOW_CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS);
    if (rc != 0) {
        VX_LOGW("ANativeWindow_setFrameRateWithChangeStrategy(%.1fHz) rc=%d", clampedHz, rc);
    }
#else
    const int apiLevel = android_get_device_api_level();
    if (apiLevel >= 31) {
        static auto setFrameRateWithStrategy = reinterpret_cast<SetFrameRateWithStrategyFn>(
            dlsym(RTLD_DEFAULT, "ANativeWindow_setFrameRateWithChangeStrategy"));
        if (setFrameRateWithStrategy != nullptr) {
            const int32_t rc = setFrameRateWithStrategy(
                window_, clampedHz, kFrameRateFixedSource, kChangeFrameRateOnlyIfSeamless);
            if (rc != 0) {
                VX_LOGW("ANativeWindow_setFrameRateWithChangeStrategy(%.1fHz) rc=%d", clampedHz, rc);
            }
            return;
        }
    }
    if (apiLevel >= 30) {
        static auto setFrameRate = reinterpret_cast<SetFrameRateFn>(
            dlsym(RTLD_DEFAULT, "ANativeWindow_setFrameRate"));
        if (setFrameRate != nullptr) {
            const int32_t rc = setFrameRate(window_, clampedHz, kFrameRateFixedSource);
            if (rc != 0) {
                VX_LOGW("ANativeWindow_setFrameRate(%.1fHz) rc=%d", clampedHz, rc);
            }
        }
    }
#endif
}

bool VxAndroidDecoder::configureCodecLocked(const char* mime,
                                            uint32_t width,
                                            uint32_t height,
                                            uint32_t flags,
                                            bool tryVendorKeys) {
    if (window_ == nullptr || width == 0 || height == 0) {
        return false;
    }

    AMediaCodec* candidate = AMediaCodec_createDecoderByType(mime);
    if (candidate == nullptr) {
        VX_LOGE("AMediaCodec_createDecoderByType failed for %s", mime);
        return false;
    }

    AMediaFormat* fmt = AMediaFormat_new();
    AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, mime);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_WIDTH, static_cast<int32_t>(width));
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_HEIGHT, static_cast<int32_t>(height));
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_MAX_WIDTH,
                          std::max<int32_t>(static_cast<int32_t>(width), 3840));
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_MAX_HEIGHT,
                          std::max<int32_t>(static_cast<int32_t>(height), 2160));
    const float refreshHz = targetRefreshHz_.load(std::memory_order_acquire);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_FRAME_RATE,
                          static_cast<int32_t>(std::clamp(refreshHz, 30.0f, 240.0f)));
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_PRIORITY, 0);          // Real-time priority
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_OPERATING_RATE, 32767);  // Max hardware clock

    const int apiLevel = android_get_device_api_level();
    bool lowLatencySet = false;
    if (apiLevel >= 30) {
#if __ANDROID_API__ >= 30
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_LOW_LATENCY, 1);
#else
        AMediaFormat_setInt32(fmt, "low-latency", 1);
#endif
        lowLatencySet = true;
    }

    if (tryVendorKeys) {
        // Qualcomm Snapdragon low-latency + decode-order output keys
        AMediaFormat_setInt32(fmt, "vendor.qti-ext-dec-low-latency.enable", 1);
        AMediaFormat_setInt32(fmt, "vendor.qti-ext-dec-picture-order.enable", 1);
        AMediaFormat_setInt32(fmt, "vendor.rtc-ext-dec-low-latency.enable", 1);
        // MediaTek / Samsung Exynos / generic vendor low-latency hints
        AMediaFormat_setInt32(fmt, "vendor.low-latency.enable", 1);
    }

    const bool isHdr = ((flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0) ||
                       preferHdr_.load(std::memory_order_acquire);
    if (isHdr) {
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_STANDARD, kColorStandardBt2020);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_TRANSFER, kColorTransferSt2084Pq);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_RANGE, kColorRangeLimited);
    } else {
        // Android hardware AMediaCodec Surface pipelines strictly output 4:2:0 SDR/HDR10.
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_STANDARD, kColorStandardBt709);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_TRANSFER, kColorTransferSdr);
        AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_COLOR_RANGE, kColorRangeLimited);
    }

    media_status_t st = AMediaCodec_configure(candidate, fmt, window_, nullptr, 0);
    AMediaFormat_delete(fmt);

    if (st != AMEDIA_OK) {
        VX_LOGW("AMediaCodec_configure failed (%d) for %s %ux%u (vendorKeys=%d)",
                static_cast<int>(st), mime, width, height, tryVendorKeys ? 1 : 0);
        AMediaCodec_delete(candidate);
        if (tryVendorKeys) {
            return configureCodecLocked(mime, width, height, flags, false);
        }
        return false;
    }

    st = AMediaCodec_start(candidate);
    if (st != AMEDIA_OK) {
        VX_LOGE("AMediaCodec_start failed (%d) for %s", static_cast<int>(st), mime);
        AMediaCodec_delete(candidate);
        return false;
    }

    codec_ = candidate;
    activeCodecMask_ = codecMaskForFlags(flags);
    activeWidth_ = width;
    activeHeight_ = height;
    activeHdr_ = isHdr;
    activeMime_ = mime;
    lowLatencyKeySet_ = lowLatencySet;
    vendorLowLatencyApplied_ = tryVendorKeys;

    VX_LOGI("Configured AMediaCodec %s %ux%u hdr=%d lowLatency=%d vendorKeys=%d",
            mime, width, height, isHdr ? 1 : 0, lowLatencySet ? 1 : 0, tryVendorKeys ? 1 : 0);
    return true;
}

void VxAndroidDecoder::stopCodecAndWorkersLocked() {
    workersRunning_.store(false, std::memory_order_release);
    outputRunning_.store(false, std::memory_order_release);
    queueCv_.notify_all();

    if (inputThread_.joinable()) {
        inputThread_.join();
    }
    if (outputThread_.joinable()) {
        outputThread_.join();
    }

    std::lock_guard<std::mutex> cLock(codecMutex_);
    if (codec_ != nullptr) {
        // Synchronously flush, stop, and delete AMediaCodec so SurfaceFlinger buffers
        // are completely released before clearSurface() returns.
        AMediaCodec_flush(codec_);
        AMediaCodec_stop(codec_);
        AMediaCodec_delete(codec_);
        codec_ = nullptr;
    }
    activeCodecMask_ = 0;
    activeWidth_ = 0;
    activeHeight_ = 0;
    activeHdr_ = false;
    activeMime_ = "none";
}

void VxAndroidDecoder::startWorkersLocked() {
    workersRunning_.store(true, std::memory_order_release);
    inputThread_ = std::thread(&VxAndroidDecoder::inputLoop, this);
}

void VxAndroidDecoder::submitFrame(const uint8_t* nalData,
                                   size_t nalLen,
                                   uint32_t width,
                                   uint32_t height,
                                   uint64_t ptsUs,
                                   uint32_t flags) {
    if (nalData == nullptr || nalLen == 0 || !surfaceAttached_.load(std::memory_order_acquire)) {
        return;
    }

    const bool isKeyframe = (flags & VX_FRAME_KEYFRAME) != 0;
    EncodedFrame frame;
    frame.data.assign(nalData, nalData + nalLen);
    frame.width = width;
    frame.height = height;
    frame.pts_us = ptsUs;
    frame.flags = flags;
    frame.submit_time_ns = monotonicNowNs();

    {
        std::lock_guard<std::mutex> lock(queueMutex_);
        if (isKeyframe && !pendingFrames_.empty()) {
            // Supersede stale queued frames immediately on a fresh IDR for minimal latency.
            droppedFrames_.fetch_add(pendingFrames_.size(), std::memory_order_relaxed);
            pendingFrames_.clear();
        } else if (pendingFrames_.size() >= kMaxPendingFrames) {
            pendingFrames_.pop_front();
            droppedFrames_.fetch_add(1, std::memory_order_relaxed);
        }
        pendingFrames_.push_back(std::move(frame));
    }
    queueCv_.notify_one();
}

void VxAndroidDecoder::inputLoop() {
    while (workersRunning_.load(std::memory_order_acquire)) {
        EncodedFrame frame;
        {
            std::unique_lock<std::mutex> lock(queueMutex_);
            queueCv_.wait_for(lock, std::chrono::milliseconds(10), [this] {
                return !workersRunning_.load(std::memory_order_acquire) ||
                       !pendingFrames_.empty() ||
                       needsCodecReset_.load(std::memory_order_acquire);
            });
            if (!workersRunning_.load(std::memory_order_acquire)) {
                break;
            }
            if (needsCodecReset_.exchange(false, std::memory_order_acq_rel)) {
                lock.unlock();
                outputRunning_.store(false, std::memory_order_release);
                if (outputThread_.joinable()) {
                    outputThread_.join();
                }
                std::lock_guard<std::mutex> cLock(codecMutex_);
                if (codec_ != nullptr) {
                    AMediaCodec_flush(codec_);
                    AMediaCodec_stop(codec_);
                    AMediaCodec_delete(codec_);
                    codec_ = nullptr;
                }
                activeCodecMask_ = 0;
                awaitingKeyframe_.store(true, std::memory_order_release);
                continue;
            }
            if (pendingFrames_.empty()) {
                continue;
            }
            frame = std::move(pendingFrames_.front());
            pendingFrames_.pop_front();
        }

        const bool isKeyframe = (frame.flags & VX_FRAME_KEYFRAME) != 0;
        const uint32_t codecMask = codecMaskForFlags(frame.flags);
        const bool isHdr = ((frame.flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0) ||
                           preferHdr_.load(std::memory_order_acquire);

        // Defensive P2-14 guard: Android HW AMediaCodec Surface decoders do not support
        // YUV 4:4:4 profiles; drop incoming 4:4:4 frames safely and renegotiate 4:2:0.
        if ((frame.flags & VX_FRAME_YUV444) != 0) {
            yuv444Clamped_.store(true, std::memory_order_release);
            droppedFrames_.fetch_add(1, std::memory_order_relaxed);
            requestYuv420FallbackRateLimited(frame.width, frame.height, isHdr);
            continue;
        }
        bool formatChanged = false;
        {
            std::lock_guard<std::mutex> cLock(codecMutex_);
            formatChanged = (codec_ == nullptr) ||
                            (codecMask != activeCodecMask_) ||
                            (frame.width != activeWidth_) ||
                            (frame.height != activeHeight_) ||
                            (isHdr != activeHdr_);
        }

        if (awaitingKeyframe_.load(std::memory_order_acquire) || formatChanged) {
            if (!isKeyframe) {
                droppedFrames_.fetch_add(1, std::memory_order_relaxed);
                requestKeyframeRateLimited();
                continue;
            }

            if (formatChanged) {
                outputRunning_.store(false, std::memory_order_release);
                if (outputThread_.joinable()) {
                    outputThread_.join();
                }
                std::lock_guard<std::mutex> cLock(codecMutex_);
                if (codec_ != nullptr) {
                    AMediaCodec_flush(codec_);
                    AMediaCodec_stop(codec_);
                    AMediaCodec_delete(codec_);
                    codec_ = nullptr;
                }
                if (!configureCodecLocked(mimeForFlags(frame.flags),
                                          frame.width,
                                          frame.height,
                                          frame.flags,
                                          true)) {
                    droppedFrames_.fetch_add(1, std::memory_order_relaxed);
                    requestKeyframeRateLimited();
                    continue;
                }
                outputRunning_.store(true, std::memory_order_release);
                outputThread_ = std::thread(&VxAndroidDecoder::outputLoop, this);
            }
            awaitingKeyframe_.store(false, std::memory_order_release);
        }

        AMediaCodec* activeCodec = nullptr;
        {
            std::lock_guard<std::mutex> cLock(codecMutex_);
            activeCodec = codec_;
        }
        if (activeCodec == nullptr) {
            continue;
        }

        const ssize_t inIdx = AMediaCodec_dequeueInputBuffer(activeCodec, 5000 /* 5 ms */);
        if (inIdx < 0) {
            if (inIdx != AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
                VX_LOGW("AMediaCodec_dequeueInputBuffer error=%zd; resetting codec", inIdx);
                needsCodecReset_.store(true, std::memory_order_release);
                requestKeyframeRateLimited();
            } else {
                droppedFrames_.fetch_add(1, std::memory_order_relaxed);
            }
            continue;
        }

        size_t bufSize = 0;
        uint8_t* inBuf = AMediaCodec_getInputBuffer(activeCodec, static_cast<size_t>(inIdx), &bufSize);
        if (inBuf == nullptr || frame.data.size() > bufSize) {
            AMediaCodec_queueInputBuffer(activeCodec, static_cast<size_t>(inIdx), 0, 0, 0, 0);
            droppedFrames_.fetch_add(1, std::memory_order_relaxed);
            continue;
        }

        std::memcpy(inBuf, frame.data.data(), frame.data.size());
        const uint32_t codecFlags = isConfigOnlyBuffer(frame.data.data(), frame.data.size(), codecMask)
                                        ? AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG
                                        : 0u;

        recordPtsEnqueue(frame.pts_us, frame.submit_time_ns);
        const media_status_t qStatus = AMediaCodec_queueInputBuffer(
            activeCodec,
            static_cast<size_t>(inIdx),
            0,
            frame.data.size(),
            frame.pts_us,
            codecFlags);

        if (qStatus != AMEDIA_OK) {
            VX_LOGW("AMediaCodec_queueInputBuffer failed (%d); resetting codec",
                    static_cast<int>(qStatus));
            needsCodecReset_.store(true, std::memory_order_release);
            requestKeyframeRateLimited();
        }
    }

    outputRunning_.store(false, std::memory_order_release);
    if (outputThread_.joinable()) {
        outputThread_.join();
    }
}

void VxAndroidDecoder::outputLoop() {
    AMediaCodecBufferInfo info{};
    while (outputRunning_.load(std::memory_order_acquire) &&
           workersRunning_.load(std::memory_order_acquire)) {
        AMediaCodec* activeCodec = nullptr;
        {
            std::lock_guard<std::mutex> cLock(codecMutex_);
            activeCodec = codec_;
        }
        if (activeCodec == nullptr) {
            break;
        }

        const ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(activeCodec, &info, 8000 /* 8 ms */);
        if (outIdx >= 0) {
            const int64_t nowNs = monotonicNowNs();
            const int64_t enqueueNs = consumePtsEnqueue(static_cast<uint64_t>(info.presentationTimeUs));

            // Immediately release buffer directly to SurfaceView ANativeWindow (zero-copy render).
            const bool shouldRender = surfaceAttached_.load(std::memory_order_acquire);
            AMediaCodec_releaseOutputBuffer(activeCodec, static_cast<size_t>(outIdx), shouldRender);

            if (enqueueNs > 0 && nowNs >= enqueueNs) {
                const float decodeMs = static_cast<float>(nowNs - enqueueNs) / 1'000'000.0f;
                lastDecodeMs_.store(decodeMs, std::memory_order_relaxed);
                if (engine_ != nullptr) {
                    vx_client_report_decode_latency(engine_, decodeMs);
                }
            }
            decodedFrames_.fetch_add(1, std::memory_order_relaxed);
        } else if (outIdx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            AMediaFormat* outFmt = AMediaCodec_getOutputFormat(activeCodec);
            if (outFmt != nullptr) {
                int32_t outW = 0, outH = 0;
                AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_WIDTH, &outW);
                AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_HEIGHT, &outH);
                VX_LOGI("AMediaCodec output format changed: %dx%d", outW, outH);
                AMediaFormat_delete(outFmt);
            }
        } else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER ||
                   outIdx == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            continue;
        } else {
            VX_LOGW("AMediaCodec_dequeueOutputBuffer error=%zd; requesting reset", outIdx);
            needsCodecReset_.store(true, std::memory_order_release);
            requestKeyframeRateLimited();
            break;
        }
    }
}

void VxAndroidDecoder::recordPtsEnqueue(uint64_t ptsUs, int64_t nowNs) {
    std::lock_guard<std::mutex> lock(ptsMutex_);
    ptsRing_[ptsWriteIdx_] = PtsTimestamp{ptsUs, nowNs, true};
    ptsWriteIdx_ = (ptsWriteIdx_ + 1) % kPtsRingSize;
}

int64_t VxAndroidDecoder::consumePtsEnqueue(uint64_t ptsUs) {
    std::lock_guard<std::mutex> lock(ptsMutex_);
    for (auto& entry : ptsRing_) {
        if (entry.valid && entry.pts_us == ptsUs) {
            const int64_t ts = entry.enqueue_ns;
            entry.valid = false;
            return ts;
        }
    }
    return 0;
}

void VxAndroidDecoder::requestKeyframeRateLimited() {
    if (engine_ == nullptr) {
        return;
    }
    const int64_t nowNs = monotonicNowNs();
    int64_t prevNs = lastPliRequestNs_.load(std::memory_order_relaxed);
    if (nowNs - prevNs < kPliCooldownNs) {
        return;
    }
    if (lastPliRequestNs_.compare_exchange_strong(prevNs, nowNs, std::memory_order_acq_rel)) {
        vx_client_request_keyframe(engine_);
    }
}

void VxAndroidDecoder::requestYuv420FallbackRateLimited(uint32_t width, uint32_t height, bool hdr) {
    if (engine_ == nullptr) {
        return;
    }
    const int64_t nowNs = monotonicNowNs();
    int64_t prevNs = lastYuv444FallbackNs_.load(std::memory_order_relaxed);
    if (nowNs - prevNs < kYuv444FallbackCooldownNs) {
        return;
    }
    if (lastYuv444FallbackNs_.compare_exchange_strong(prevNs, nowNs, std::memory_order_acq_rel)) {
        const uint32_t hz = static_cast<uint32_t>(
            std::clamp(targetRefreshHz_.load(std::memory_order_acquire), 30.0f, 240.0f));
        VX_LOGW("Defensive guard: received VX_FRAME_YUV444 (%ux%u); requesting 4:2:0 fallback + IDR",
                width, height);
        vx_client_configure_display(
            engine_, 0, width, height, hz,
            false /* virtual_display */,
            false /* privacy_blank */,
            false /* yuv444 */,
            hdr);
        vx_client_request_keyframe(engine_);
    }
}

DecoderDiagnostics VxAndroidDecoder::diagnostics() const {
    std::lock_guard<std::mutex> lock(lifecycleMutex_);
    std::lock_guard<std::mutex> cLock(codecMutex_);
    DecoderDiagnostics diag;
    diag.surface_attached = surfaceAttached_.load(std::memory_order_acquire);
    diag.codec_active = (codec_ != nullptr);
    diag.low_latency_key_set = lowLatencyKeySet_;
    diag.vendor_low_latency_applied = vendorLowLatencyApplied_;
    diag.hdr_active = activeHdr_;
    diag.supports_yuv444 = false;
    diag.yuv444_clamped = yuv444Clamped_.load(std::memory_order_acquire);
    diag.api_level = android_get_device_api_level();
    diag.width = activeWidth_;
    diag.height = activeHeight_;
    diag.target_refresh_hz = targetRefreshHz_.load(std::memory_order_acquire);
    diag.last_decode_ms = lastDecodeMs_.load(std::memory_order_relaxed);
    diag.decoded_frames = decodedFrames_.load(std::memory_order_relaxed);
    diag.dropped_frames = droppedFrames_.load(std::memory_order_relaxed);
    diag.mime_type = activeMime_;
    return diag;
}

}  // namespace velox::android
