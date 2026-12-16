#pragma once

#include <android/native_window.h>
#include <media/NdkMediaCodec.h>

#include <array>
#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "vx_core.h"

namespace velox::android {

struct DecoderDiagnostics {
    bool surface_attached = false;
    bool codec_active = false;
    bool low_latency_key_set = false;
    bool vendor_low_latency_applied = false;
    bool hdr_active = false;
    bool supports_yuv444 = false;
    bool yuv444_clamped = false;
    int32_t api_level = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    float target_refresh_hz = 60.0f;
    float last_decode_ms = 0.0f;
    uint64_t decoded_frames = 0;
    uint64_t dropped_frames = 0;
    std::string mime_type = "none";
};

/**
 * Zero-copy Android NDK hardware video decoder using AMediaCodec bound directly
 * to an ANativeWindow (from SurfaceView) with API 30+ AMEDIAFORMAT_KEY_LOW_LATENCY,
 * vendor SoC low-latency keys, HDR10 metadata, and seamless ANativeWindow refresh
 * rate pacing.
 */
class VxAndroidDecoder {
public:
    explicit VxAndroidDecoder(VxEngine* engine);
    ~VxAndroidDecoder();

    VxAndroidDecoder(const VxAndroidDecoder&) = delete;
    VxAndroidDecoder& operator=(const VxAndroidDecoder&) = delete;

    /**
     * Attaches a SurfaceView's ANativeWindow (takes ownership of the reference
     * acquired via ANativeWindow_fromSurface) and applies seamless frame-rate pacing.
     */
    int32_t setSurface(ANativeWindow* window, float targetRefreshHz);

    /**
     * Synchronously drains, stops, and detaches AMediaCodec, then releases the
     * ANativeWindow BEFORE returning so SurfaceFlinger never accesses a freed buffer.
     */
    void clearSurface();

    /**
     * Updates target display refresh rate and HDR preference on the active ANativeWindow.
     */
    void setDisplayHints(float targetRefreshHz, bool preferHdr);

    /**
     * Non-blocking frame submission invoked from Rust's on_video_frame callback.
     * Copies NAL payload into a bounded queue and returns immediately.
     */
    void submitFrame(const uint8_t* nalData, size_t nalLen,
                     uint32_t width, uint32_t height,
                     uint64_t ptsUs, uint32_t flags);

    /**
     * Flushes queued frames on disconnect while keeping any attached surface intact.
     */
    void resetSession();

    DecoderDiagnostics diagnostics() const;

private:
    struct EncodedFrame {
        std::vector<uint8_t> data;
        uint32_t width = 0;
        uint32_t height = 0;
        uint64_t pts_us = 0;
        uint32_t flags = 0;
        int64_t submit_time_ns = 0;
    };

    struct PtsTimestamp {
        uint64_t pts_us = 0;
        int64_t enqueue_ns = 0;
        bool valid = false;
    };

    static const char* mimeForFlags(uint32_t flags);
    static uint32_t codecMaskForFlags(uint32_t flags);
    static bool isConfigOnlyBuffer(const uint8_t* data, size_t len, uint32_t codecMask);
    static int64_t monotonicNowNs();

    void applyWindowFrameRateLocked(float refreshHz);
    bool configureCodecLocked(const char* mime, uint32_t width, uint32_t height,
                              uint32_t flags, bool tryVendorKeys);
    void stopCodecAndWorkersLocked();
    void startWorkersLocked();

    void inputLoop();
    void outputLoop();

    void recordPtsEnqueue(uint64_t ptsUs, int64_t nowNs);
    int64_t consumePtsEnqueue(uint64_t ptsUs);
    void requestKeyframeRateLimited();
    void requestYuv420FallbackRateLimited(uint32_t width, uint32_t height, bool hdr);

    VxEngine* engine_ = nullptr;

    // Serializes setSurface / clearSurface / resetSession / destructor.
    mutable std::mutex lifecycleMutex_;
    ANativeWindow* window_ = nullptr;
    AMediaCodec* codec_ = nullptr;

    uint32_t activeCodecMask_ = 0;
    uint32_t activeWidth_ = 0;
    uint32_t activeHeight_ = 0;
    bool activeHdr_ = false;
    std::string activeMime_ = "none";
    bool lowLatencyKeySet_ = false;
    bool vendorLowLatencyApplied_ = false;

    std::atomic<bool> preferHdr_{false};
    std::atomic<float> targetRefreshHz_{60.0f};

    // Input frame queue shared between Rust callback thread and decoder input thread.
    static constexpr size_t kMaxPendingFrames = 4;
    std::mutex queueMutex_;
    std::condition_variable queueCv_;
    std::deque<EncodedFrame> pendingFrames_;

    // Worker threads active only while a Surface is attached.
    std::atomic<bool> surfaceAttached_{false};
    std::atomic<bool> workersRunning_{false};
    std::atomic<bool> outputRunning_{false};
    std::atomic<bool> awaitingKeyframe_{true};
    std::atomic<bool> needsCodecReset_{false};

    // Protects codec_ between input thread reconfiguration and output thread draining.
    mutable std::mutex codecMutex_;
    std::thread inputThread_;
    std::thread outputThread_;

    // Lock-protected small ring mapping PTS -> enqueue monotonic timestamp for decode ms.
    static constexpr size_t kPtsRingSize = 64;
    std::mutex ptsMutex_;
    std::array<PtsTimestamp, kPtsRingSize> ptsRing_{};
    size_t ptsWriteIdx_ = 0;

    std::atomic<int64_t> lastPliRequestNs_{0};
    std::atomic<int64_t> lastYuv444FallbackNs_{0};
    std::atomic<bool> yuv444Clamped_{false};
    std::atomic<uint64_t> decodedFrames_{0};
    std::atomic<uint64_t> droppedFrames_{0};
    std::atomic<float> lastDecodeMs_{0.0f};
};

}  // namespace velox::android
