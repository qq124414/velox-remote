#ifndef VX_OHAUDIO_ENGINE_H
#define VX_OHAUDIO_ENGINE_H

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <ohaudio/native_audiocapturer.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostreambuilder.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <thread>
#include <vector>

#include "vx_core.h"

namespace velox::ohos {

struct AudioDiagnostics {
    bool rendererActive = false;
    bool fastMode = false;
    bool capturerActive = false;
    uint32_t sampleRate = 48000;
    uint16_t channels = 2;
    uint64_t underruns = 0;
};

/**
 * Lock-free Single-Producer Single-Consumer (SPSC) byte ring buffer for real-time
 * OHAudio renderer/capturer callbacks (zero mutexes or heap allocations on audio threads).
 */
class SpscByteRing {
public:
    explicit SpscByteRing(size_t capacityBytes);

    size_t AvailableRead() const;
    size_t AvailableWrite() const;
    size_t Write(const uint8_t* data, size_t len);
    size_t Read(uint8_t* out, size_t len);
    void Clear();

private:
    const size_t capacity_;
    std::vector<uint8_t> buffer_;
    std::atomic<size_t> readPos_{0};
    std::atomic<size_t> writePos_{0};
};

/**
 * Official HarmonyOS NEXT Audio Kit (OHAudio) + AVCodec Kit (OH_AudioCodec Opus) engine.
 *
 * - Playback: OH_AudioRenderer configured with AUDIOSTREAM_LATENCY_MODE_FAST +
 *   AUDIOSTREAM_USAGE_GAME pulling S16LE PCM decoded by OH_AudioCodec (audio/opus).
 * - Mic Passthrough: OH_AudioCapturer configured with AUDIOSTREAM_LATENCY_MODE_FAST
 *   encoding S16LE PCM via OH_AudioCodec (audio/opus) and forwarding packets straight
 *   to vx_push_audio_packet(engine, ..., is_mic = true).
 */
class VxOhAudioEngine {
public:
    VxOhAudioEngine();
    ~VxOhAudioEngine();

    VxOhAudioEngine(const VxOhAudioEngine&) = delete;
    VxOhAudioEngine& operator=(const VxOhAudioEngine&) = delete;

    /** Bind active Rust VxEngine handle for mic passthrough packet injection */
    void SetEngine(VxEngine* engine);

    /** Start audio playback/decode threads */
    void Start();

    /** Stop renderer, capturer, codecs, and worker threads */
    void Stop();

    /** Flush audio buffers on disconnect without destroying worker threads */
    void ResetSession();

    /**
     * Non-blocking ingress invoked from Rust VxClientCallbacks::on_audio_packet.
     * Copies Opus payload into a bounded queue and signals decode worker.
     */
    void PushRemoteOpusPacket(const uint8_t* opusData, size_t opusLen, uint32_t sampleRate,
                              uint16_t channels, uint64_t ptsUs);

    /** Mute/unmute local HarmonyOS speaker playback independently of host mute */
    void SetLocalMuted(bool muted);

    /** Enable/disable ultra-low-latency mic capture -> Opus encode -> vx_push_audio_packet */
    bool SetMicPassthroughEnabled(bool enabled);

    /** Read live OHAudio / OH_AudioCodec runtime diagnostics */
    AudioDiagnostics GetDiagnostics() const;

private:
    struct OpusPacket {
        std::vector<uint8_t> payload;
        uint32_t sampleRate = 48000;
        uint16_t channels = 2;
        uint64_t ptsUs = 0;
    };

    struct AudioCodecSlot {
        uint32_t index = 0;
        OH_AVBuffer* buffer = nullptr;
    };

    /* Playback / Opus decode helpers */
    void DecodeLoop();
    bool EnsurePlaybackPipelineLocked(uint32_t sampleRate, uint16_t channels);
    void TeardownPlaybackPipelineLocked();

    /* Mic capture / Opus encode helpers */
    void MicEncodeLoop();
    bool StartMicPipelineLocked();
    void StopMicPipelineLocked();

    /* OHAudio Renderer callbacks */
    static int32_t OnRendererWriteDataCB(OH_AudioRenderer* renderer, void* userData,
                                         void* buffer, int32_t length);
    static int32_t OnRendererStreamEventCB(OH_AudioRenderer* renderer, void* userData,
                                           OH_AudioStream_Event event);
    static int32_t OnRendererInterruptEventCB(OH_AudioRenderer* renderer, void* userData,
                                              OH_AudioInterrupt_ForceType type,
                                              OH_AudioInterrupt_Hint hint);
    static int32_t OnRendererErrorCB(OH_AudioRenderer* renderer, void* userData,
                                     OH_AudioStream_Result error);

    /* OHAudio Capturer callbacks */
    static int32_t OnCapturerReadDataCB(OH_AudioCapturer* capturer, void* userData,
                                        void* buffer, int32_t length);
    static int32_t OnCapturerErrorCB(OH_AudioCapturer* capturer, void* userData,
                                     OH_AudioStream_Result error);

    /* OH_AudioCodec Opus Decoder callbacks */
    static void OnDecErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData);
    static void OnDecStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData);
    static void OnDecNeedInputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                 void* userData);
    static void OnDecNewOutputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                 void* userData);

    /* OH_AudioCodec Opus Encoder callbacks */
    static void OnEncErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData);
    static void OnEncStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData);
    static void OnEncNeedInputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                 void* userData);
    static void OnEncNewOutputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                 void* userData);

    std::atomic<VxEngine*> engine_{nullptr};
    std::atomic<bool> running_{false};
    std::atomic<bool> localMuted_{false};
    std::atomic<bool> micEnabled_{false};

    /* Playback state */
    std::thread decodeThread_;
    mutable std::mutex playbackMutex_;
    std::condition_variable decodeCv_;
    OH_AudioRenderer* renderer_ = nullptr;
    OH_AVCodec* opusDecoder_ = nullptr;
    uint32_t playbackSampleRate_ = 48000;
    uint16_t playbackChannels_ = 2;
    bool rendererFastMode_ = false;
    std::deque<OpusPacket> decodeQueue_;
    std::deque<AudioCodecSlot> decInputSlots_;
    SpscByteRing playbackRing_;
    std::atomic<uint64_t> underruns_{0};

    /* Mic capture + Opus encode state */
    std::thread micThread_;
    mutable std::mutex micMutex_;
    std::condition_variable micCv_;
    OH_AudioCapturer* capturer_ = nullptr;
    OH_AVCodec* opusEncoder_ = nullptr;
    std::deque<AudioCodecSlot> encInputSlots_;
    SpscByteRing captureRing_;
    uint64_t micPtsUs_ = 0;
};

} // namespace velox::ohos

#endif // VX_OHAUDIO_ENGINE_H
