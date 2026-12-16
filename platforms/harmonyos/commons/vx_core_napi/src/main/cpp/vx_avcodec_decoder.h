#ifndef VX_AVCODEC_DECODER_H
#define VX_AVCODEC_DECODER_H

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <native_window/external_window.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "vx_core.h"
#include "vx_xcomponent_surface.h"

namespace velox::ohos {

struct DecoderDiagnostics {
    bool active = false;
    std::string codec = "none";
    bool lowLatency = false;
    std::string hdrMode = "SDR";
    std::string colorSpace = "BT709_LIMIT";
    uint64_t decodedFrames = 0;
    float lastDecodeLatencyMs = 0.0f;
    uint64_t yuv444ClampedCount = 0;
};

/**
 * Hardware zero-copy HarmonyOS NEXT AVCodec Kit video decoder (OH_VideoDecoder).
 *
 * - Supports HEVC (H.265), AV1, and H.264 hardware decode directly onto XComponent's OHNativeWindow*.
 * - Enforces OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY = 1 for sub-frame latency.
 * - Inspects HEVC SEI (ITU-T T.35 CUVA) and AV1 Metadata OBUs for HDR Vivid / HDR10 dynamic
 *   metadata and propagates BT.2020 PQ color space to OHNativeWindow.
 * - Non-blocking PushEncodedFrame() decouples Rust Tokio callbacks from AVCodec input slots.
 * - Renders decoded frames immediately via OH_VideoDecoder_RenderOutputBuffer() and reports real
 *   decode duration via vx_client_report_decode_latency().
 */
class VxAvCodecDecoder final : public SurfaceLifecycleListener {
public:
    VxAvCodecDecoder();
    ~VxAvCodecDecoder() override;

    VxAvCodecDecoder(const VxAvCodecDecoder&) = delete;
    VxAvCodecDecoder& operator=(const VxAvCodecDecoder&) = delete;

    /** Bind active Rust VxEngine handle for latency reporting & PLI keyframe requests */
    void SetEngine(VxEngine* engine);

    /** Start background feeder worker thread */
    void Start();

    /** Stop background worker, flush queues, and destroy active OH_VideoDecoder */
    void Stop();

    /** Flush decoder buffers cleanly on disconnect / seek / reconfigure */
    void ResetSession();

    /**
     * Non-blocking ingress invoked directly from Rust VxClientCallbacks::on_video_frame.
     * Copies Annex-B / OBU payload into a bounded queue (max 4 frames) and never blocks Tokio.
     */
    void PushEncodedFrame(const uint8_t* data, size_t len, uint32_t width, uint32_t height,
                          uint64_t ptsUs, uint32_t flags);

    /** SurfaceLifecycleListener overrides (called by VxXComponentSurface) */
    void OnSurfaceAvailable(OHNativeWindow* window, uint32_t width, uint32_t height) override;
    void OnSurfaceResized(OHNativeWindow* window, uint32_t width, uint32_t height) override;
    void OnSurfaceDestroyed() override;

    /** Read live hardware decoder diagnostics */
    DecoderDiagnostics GetDiagnostics() const;

private:
    enum class VideoCodecKind : uint8_t {
        None = 0,
        Hevc,
        Av1,
        H264
    };

    enum class HdrMode : uint8_t {
        Sdr = 0,
        Hdr10,
        HdrVivid
    };

    struct EncodedFrame {
        std::vector<uint8_t> payload;
        uint32_t width = 0;
        uint32_t height = 0;
        uint64_t ptsUs = 0;
        uint32_t flags = 0;
        std::chrono::steady_clock::time_point receivedAt;
    };

    struct InputSlot {
        uint32_t index = 0;
        OH_AVBuffer* buffer = nullptr;
    };

    static VideoCodecKind CodecFromFlags(uint32_t flags);
    static const char* CodecMime(VideoCodecKind codec);
    static const char* CodecLabel(VideoCodecKind codec);
    static const char* HdrModeLabel(HdrMode mode);

    /** Parse HEVC SEI prefix/suffix or AV1 Metadata OBU for ITU-T T.35 CUVA HDR Vivid payload */
    static bool ExtractHdrVividMetadata(VideoCodecKind codec, const uint8_t* data, size_t len,
                                        std::vector<uint8_t>& outCuvaMetadata);

    void FeederLoop();
    bool ConfigureDecoderLocked(VideoCodecKind codec, uint32_t width, uint32_t height,
                                HdrMode hdrMode, OHNativeWindow* window);
    void TeardownDecoderLocked();

    static void OnCodecErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData);
    static void OnStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData);
    static void OnNeedInputBufferCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                    void* userData);
    static void OnNewOutputBufferCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                    void* userData);

    void HandleCodecError(int32_t errorCode);
    void HandleStreamChanged(OH_AVFormat* format);
    void HandleNeedInputBuffer(uint32_t index, OH_AVBuffer* buffer);
    void HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);

    std::atomic<VxEngine*> engine_{nullptr};
    std::atomic<bool> running_{false};
    std::atomic<bool> needReconfigure_{false};
    std::atomic<bool> waitingForKeyframe_{true};

    std::thread feederThread_;

    mutable std::mutex codecMutex_;
    mutable std::mutex stateMutex_;
    std::condition_variable queueCv_;

    OHNativeWindow* surfaceWindow_ = nullptr;
    OH_AVCodec* decoder_ = nullptr;
    VideoCodecKind configuredCodec_ = VideoCodecKind::None;
    HdrMode configuredHdrMode_ = HdrMode::Sdr;
    uint32_t configuredWidth_ = 0;
    uint32_t configuredHeight_ = 0;
    bool lowLatencyEnabled_ = false;
    std::string colorSpaceLabel_ = "BT709_LIMIT";

    std::deque<EncodedFrame> frameQueue_;
    std::deque<InputSlot> inputSlots_;

    std::mutex ptsMutex_;
    std::unordered_map<int64_t, std::chrono::steady_clock::time_point> submitTimestamps_;

    std::atomic<uint64_t> decodedFrames_{0};
    std::atomic<float> lastDecodeLatencyMs_{0.0f};
    std::atomic<uint64_t> yuv444ClampedCount_{0};
    std::chrono::steady_clock::time_point lastYuv444FallbackAt_{};
};

} // namespace velox::ohos

#endif // VX_AVCODEC_DECODER_H
