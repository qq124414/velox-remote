#pragma once

#include <aaudio/AAudio.h>
#include <media/NdkMediaCodec.h>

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

struct AudioDiagnostics {
    bool playback_active = false;
    bool mic_active = false;
    bool local_muted = false;
    int32_t playback_sample_rate = 48000;
    int32_t playback_channels = 2;
    int32_t playback_frames_per_burst = 0;
    int32_t playback_performance_mode = AAUDIO_PERFORMANCE_MODE_NONE;
    int32_t playback_sharing_mode = AAUDIO_SHARING_MODE_SHARED;
    int32_t mic_performance_mode = AAUDIO_PERFORMANCE_MODE_NONE;
    int32_t mic_sharing_mode = AAUDIO_SHARING_MODE_SHARED;
    uint64_t playback_packets_decoded = 0;
    uint64_t playback_underruns = 0;
    uint64_t mic_packets_sent = 0;
};

/**
 * Lock-free single-producer, single-consumer ring buffer for real-time AAudio PCM callbacks.
 */
class LockFreePcmRing {
public:
    explicit LockFreePcmRing(size_t capacitySamples);

    void clear();
    size_t write(const int16_t* src, size_t count);
    size_t read(int16_t* dst, size_t count);
    size_t availableRead() const;

private:
    std::vector<int16_t> buffer_;
    const size_t mask_;
    std::atomic<size_t> writePos_{0};
    std::atomic<size_t> readPos_{0};
};

/**
 * Ultra-low-latency Android NDK audio engine using AAudio (LOW_LATENCY + EXCLUSIVE
 * with graceful OS fallback) and platform AMediaCodec ("audio/opus") for both
 * host audio playback and client microphone passthrough.
 */
class VxAndroidAudio {
public:
    explicit VxAndroidAudio(VxEngine* engine);
    ~VxAndroidAudio();

    VxAndroidAudio(const VxAndroidAudio&) = delete;
    VxAndroidAudio& operator=(const VxAndroidAudio&) = delete;

    /** Starts the Opus playback decode thread and AAudio output stream. */
    void startPlayback(uint32_t sampleRate = 48000, uint16_t channels = 2);

    /** Stops AAudio playback and Opus decoder cleanly. */
    void stopPlayback();

    /** Non-blocking Opus packet submission called from Rust on_audio_packet. */
    void enqueuePlaybackOpus(const uint8_t* opusData, size_t opusLen,
                             uint32_t sampleRate, uint16_t channels, uint64_t ptsUs);

    /** Mutes or unmutes local Android playback output without muting the remote host. */
    void setLocalMuted(bool muted);

    /** Enables or disables low-latency AAudio mic capture -> Opus encode -> vx_push_audio_packet. */
    int32_t setMicPassthrough(bool enabled);

    /** Stops both playback and mic capture cleanly (used on disconnect/destroy). */
    void stopAll();

    AudioDiagnostics diagnostics() const;

private:
    struct OpusPacket {
        std::vector<uint8_t> data;
        uint32_t sample_rate = 48000;
        uint16_t channels = 2;
        uint64_t pts_us = 0;
    };

    static aaudio_data_callback_result_t outputDataCallback(AAudioStream* stream,
                                                            void* userData,
                                                            void* audioData,
                                                            int32_t numFrames);
    static void outputErrorCallback(AAudioStream* stream,
                                    void* userData,
                                    aaudio_result_t error);

    static aaudio_data_callback_result_t inputDataCallback(AAudioStream* stream,
                                                           void* userData,
                                                           void* audioData,
                                                           int32_t numFrames);
    static void inputErrorCallback(AAudioStream* stream,
                                   void* userData,
                                   aaudio_result_t error);

    bool openOutputStreamLocked(int32_t sampleRate, int32_t channels);
    void closeOutputStreamLocked();
    bool openOpusDecoderLocked(int32_t sampleRate, int32_t channels);
    void closeOpusDecoderLocked();

    bool openInputStreamLocked(int32_t sampleRate, int32_t channels);
    void closeInputStreamLocked();
    bool openOpusEncoderLocked(int32_t sampleRate, int32_t channels);
    void closeOpusEncoderLocked();

    void playbackDecodeLoop();
    void micEncodeLoop();

    VxEngine* engine_ = nullptr;

    // Playback state
    mutable std::mutex playbackMutex_;
    AAudioStream* outputStream_ = nullptr;
    AMediaCodec* opusDecoder_ = nullptr;
    int32_t playbackSampleRate_ = 48000;
    int32_t playbackChannels_ = 2;
    int32_t playbackFramesPerBurst_ = 0;
    int32_t playbackPerfMode_ = AAUDIO_PERFORMANCE_MODE_NONE;
    int32_t playbackSharingMode_ = AAUDIO_SHARING_MODE_SHARED;

    static constexpr size_t kMaxPendingOpusPackets = 8;
    std::mutex playbackQueueMutex_;
    std::condition_variable playbackQueueCv_;
    std::deque<OpusPacket> playbackQueue_;

    // Power-of-two capacity: 32768 int16 samples (~341 ms stereo @ 48kHz)
    LockFreePcmRing playbackPcmRing_{32768};
    std::atomic<bool> playbackRunning_{false};
    std::atomic<bool> outputNeedsRestart_{false};
    std::atomic<bool> localMuted_{false};
    std::thread playbackThread_;

    // Microphone passthrough state
    mutable std::mutex micMutex_;
    AAudioStream* inputStream_ = nullptr;
    AMediaCodec* opusEncoder_ = nullptr;
    int32_t micSampleRate_ = 48000;
    int32_t micChannels_ = 1;
    int32_t micPerfMode_ = AAUDIO_PERFORMANCE_MODE_NONE;
    int32_t micSharingMode_ = AAUDIO_SHARING_MODE_SHARED;

    // Power-of-two capacity: 16384 int16 samples (~341 ms mono @ 48kHz)
    LockFreePcmRing micPcmRing_{16384};
    std::atomic<bool> micRunning_{false};
    std::atomic<bool> inputNeedsRestart_{false};
    std::thread micThread_;

    std::atomic<uint64_t> playbackPacketsDecoded_{0};
    std::atomic<uint64_t> playbackUnderruns_{0};
    std::atomic<uint64_t> micPacketsSent_{0};
};

}  // namespace velox::android
