#include "vx_android_audio.h"

#include <android/log.h>
#include <media/NdkMediaError.h>
#include <media/NdkMediaFormat.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>

#define VX_AUDIO_TAG "VeloxAudio"
#define VX_ALOGI(...) __android_log_print(ANDROID_LOG_INFO, VX_AUDIO_TAG, __VA_ARGS__)
#define VX_ALOGW(...) __android_log_print(ANDROID_LOG_WARN, VX_AUDIO_TAG, __VA_ARGS__)
#define VX_ALOGE(...) __android_log_print(ANDROID_LOG_ERROR, VX_AUDIO_TAG, __VA_ARGS__)

namespace velox::android {

namespace {

size_t nextPowerOfTwo(size_t n) {
    size_t p = 1;
    while (p < n) {
        p <<= 1;
    }
    return p;
}

// Builds RFC 7845 OpusHead identification header required as csd-0 by Android AMediaCodec audio/opus.
std::array<uint8_t, 19> buildOpusHead(uint32_t sampleRate, uint8_t channels) {
    std::array<uint8_t, 19> h{};
    std::memcpy(h.data(), "OpusHead", 8);
    h[8] = 1;                  // Version
    h[9] = channels;           // Channel count
    // Pre-skip: 312 samples @ 48 kHz (little-endian)
    h[10] = 0x38;
    h[11] = 0x01;
    // Input sample rate (little-endian)
    h[12] = static_cast<uint8_t>(sampleRate & 0xFFu);
    h[13] = static_cast<uint8_t>((sampleRate >> 8) & 0xFFu);
    h[14] = static_cast<uint8_t>((sampleRate >> 16) & 0xFFu);
    h[15] = static_cast<uint8_t>((sampleRate >> 24) & 0xFFu);
    // Output gain = 0 dB, channel mapping family = 0 (mono/stereo)
    h[16] = 0;
    h[17] = 0;
    h[18] = 0;
    return h;
}

constexpr int64_t kOpusPreSkipNs = 6'500'000LL;      // 312 samples @ 48kHz
constexpr int64_t kOpusSeekPrerollNs = 80'000'000LL;  // 80 ms per RFC 7845
constexpr int32_t kMicSampleRate = 48000;
constexpr int32_t kMicChannels = 1;
constexpr size_t kMicFrameSamples = 960;  // 20 ms mono @ 48 kHz

}  // namespace

LockFreePcmRing::LockFreePcmRing(size_t capacitySamples)
    : buffer_(nextPowerOfTwo(std::max<size_t>(capacitySamples, 1024)), 0),
      mask_(buffer_.size() - 1) {}

void LockFreePcmRing::clear() {
    readPos_.store(writePos_.load(std::memory_order_acquire), std::memory_order_release);
}

size_t LockFreePcmRing::availableRead() const {
    const size_t w = writePos_.load(std::memory_order_acquire);
    const size_t r = readPos_.load(std::memory_order_acquire);
    return w - r;
}

size_t LockFreePcmRing::write(const int16_t* src, size_t count) {
    if (src == nullptr || count == 0) {
        return 0;
    }
    const size_t cap = buffer_.size();
    const size_t w = writePos_.load(std::memory_order_relaxed);
    const size_t r = readPos_.load(std::memory_order_acquire);
    const size_t freeSpace = cap - (w - r);
    const size_t toWrite = std::min(count, freeSpace);

    const size_t firstPart = std::min(toWrite, cap - (w & mask_));
    std::memcpy(buffer_.data() + (w & mask_), src, firstPart * sizeof(int16_t));
    if (toWrite > firstPart) {
        std::memcpy(buffer_.data(), src + firstPart, (toWrite - firstPart) * sizeof(int16_t));
    }

    writePos_.store(w + toWrite, std::memory_order_release);
    return toWrite;
}

size_t LockFreePcmRing::read(int16_t* dst, size_t count) {
    if (dst == nullptr || count == 0) {
        return 0;
    }
    const size_t cap = buffer_.size();
    const size_t r = readPos_.load(std::memory_order_relaxed);
    const size_t w = writePos_.load(std::memory_order_acquire);
    const size_t avail = w - r;
    const size_t toRead = std::min(count, avail);

    const size_t firstPart = std::min(toRead, cap - (r & mask_));
    std::memcpy(dst, buffer_.data() + (r & mask_), firstPart * sizeof(int16_t));
    if (toRead > firstPart) {
        std::memcpy(dst + firstPart, buffer_.data(), (toRead - firstPart) * sizeof(int16_t));
    }

    readPos_.store(r + toRead, std::memory_order_release);
    return toRead;
}

VxAndroidAudio::VxAndroidAudio(VxEngine* engine) : engine_(engine) {}

VxAndroidAudio::~VxAndroidAudio() {
    stopAll();
}

void VxAndroidAudio::startPlayback(uint32_t sampleRate, uint16_t channels) {
    std::lock_guard<std::mutex> lock(playbackMutex_);
    if (playbackRunning_.load(std::memory_order_acquire)) {
        return;
    }
    playbackSampleRate_ = (sampleRate >= 8000 && sampleRate <= 48000)
                              ? static_cast<int32_t>(sampleRate)
                              : 48000;
    playbackChannels_ = (channels == 1 || channels == 2) ? static_cast<int32_t>(channels) : 2;
    playbackPcmRing_.clear();
    {
        std::lock_guard<std::mutex> qLock(playbackQueueMutex_);
        playbackQueue_.clear();
    }
    outputNeedsRestart_.store(false, std::memory_order_release);
    playbackRunning_.store(true, std::memory_order_release);

    openOpusDecoderLocked(playbackSampleRate_, playbackChannels_);
    openOutputStreamLocked(playbackSampleRate_, playbackChannels_);

    playbackThread_ = std::thread(&VxAndroidAudio::playbackDecodeLoop, this);
}

void VxAndroidAudio::stopPlayback() {
    playbackRunning_.store(false, std::memory_order_release);
    playbackQueueCv_.notify_all();

    if (playbackThread_.joinable()) {
        playbackThread_.join();
    }

    std::lock_guard<std::mutex> lock(playbackMutex_);
    closeOutputStreamLocked();
    closeOpusDecoderLocked();
    playbackPcmRing_.clear();
    {
        std::lock_guard<std::mutex> qLock(playbackQueueMutex_);
        playbackQueue_.clear();
    }
}

void VxAndroidAudio::enqueuePlaybackOpus(const uint8_t* opusData,
                                         size_t opusLen,
                                         uint32_t sampleRate,
                                         uint16_t channels,
                                         uint64_t ptsUs) {
    if (opusData == nullptr || opusLen == 0 || !playbackRunning_.load(std::memory_order_acquire)) {
        return;
    }

    OpusPacket pkt;
    pkt.data.assign(opusData, opusData + opusLen);
    pkt.sample_rate = (sampleRate >= 8000 && sampleRate <= 48000) ? sampleRate : 48000;
    pkt.channels = (channels == 1 || channels == 2) ? channels : 2;
    pkt.pts_us = ptsUs;

    {
        std::lock_guard<std::mutex> qLock(playbackQueueMutex_);
        if (playbackQueue_.size() >= kMaxPendingOpusPackets) {
            playbackQueue_.pop_front();
        }
        playbackQueue_.push_back(std::move(pkt));
    }
    playbackQueueCv_.notify_one();
}

void VxAndroidAudio::setLocalMuted(bool muted) {
    localMuted_.store(muted, std::memory_order_release);
}

int32_t VxAndroidAudio::setMicPassthrough(bool enabled) {
    if (!enabled) {
        micRunning_.store(false, std::memory_order_release);
        if (micThread_.joinable()) {
            micThread_.join();
        }
        std::lock_guard<std::mutex> lock(micMutex_);
        closeInputStreamLocked();
        closeOpusEncoderLocked();
        micPcmRing_.clear();
        return VX_OK;
    }

    std::lock_guard<std::mutex> lock(micMutex_);
    if (micRunning_.load(std::memory_order_acquire)) {
        return VX_OK;
    }

    micPcmRing_.clear();
    inputNeedsRestart_.store(false, std::memory_order_release);
    if (!openOpusEncoderLocked(kMicSampleRate, kMicChannels)) {
        return VX_ERR_INTERNAL;
    }
    if (!openInputStreamLocked(kMicSampleRate, kMicChannels)) {
        closeOpusEncoderLocked();
        return VX_ERR_IO;
    }

    micRunning_.store(true, std::memory_order_release);
    micThread_ = std::thread(&VxAndroidAudio::micEncodeLoop, this);
    return VX_OK;
}

void VxAndroidAudio::stopAll() {
    setMicPassthrough(false);
    stopPlayback();
}

bool VxAndroidAudio::openOutputStreamLocked(int32_t sampleRate, int32_t channels) {
    closeOutputStreamLocked();

    AAudioStreamBuilder* builder = nullptr;
    aaudio_result_t res = AAudio_createStreamBuilder(&builder);
    if (res != AAUDIO_OK || builder == nullptr) {
        VX_ALOGE("AAudio_createStreamBuilder (output) failed: %s", AAudio_convertResultToText(res));
        return false;
    }

    AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_OUTPUT);
    AAudioStreamBuilder_setPerformanceMode(builder, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setSharingMode(builder, AAUDIO_SHARING_MODE_EXCLUSIVE);
    AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setSampleRate(builder, sampleRate);
    AAudioStreamBuilder_setChannelCount(builder, channels);
    AAudioStreamBuilder_setUsage(builder, AAUDIO_USAGE_GAME);
    AAudioStreamBuilder_setContentType(builder, AAUDIO_CONTENT_TYPE_SONIFICATION);
    AAudioStreamBuilder_setDataCallback(builder, &VxAndroidAudio::outputDataCallback, this);
    AAudioStreamBuilder_setErrorCallback(builder, &VxAndroidAudio::outputErrorCallback, this);

    res = AAudioStreamBuilder_openStream(builder, &outputStream_);
    AAudioStreamBuilder_delete(builder);

    if (res != AAUDIO_OK || outputStream_ == nullptr) {
        VX_ALOGE("AAudio output openStream failed: %s", AAudio_convertResultToText(res));
        outputStream_ = nullptr;
        return false;
    }

    // Tune buffer size to 2 hardware bursts for minimal latency without glitching.
    const int32_t framesPerBurst = AAudioStream_getFramesPerBurst(outputStream_);
    if (framesPerBurst > 0) {
        AAudioStream_setBufferSizeInFrames(outputStream_, framesPerBurst * 2);
    }

    playbackFramesPerBurst_ = framesPerBurst;
    playbackSampleRate_ = AAudioStream_getSampleRate(outputStream_);
    playbackChannels_ = AAudioStream_getChannelCount(outputStream_);
    playbackPerfMode_ = AAudioStream_getPerformanceMode(outputStream_);
    playbackSharingMode_ = AAudioStream_getSharingMode(outputStream_);

    res = AAudioStream_requestStart(outputStream_);
    if (res != AAUDIO_OK) {
        VX_ALOGE("AAudio output requestStart failed: %s", AAudio_convertResultToText(res));
        closeOutputStreamLocked();
        return false;
    }

    VX_ALOGI("AAudio output started: %d Hz, %d ch, burst=%d, perfMode=%d, sharing=%d",
             playbackSampleRate_, playbackChannels_, playbackFramesPerBurst_,
             playbackPerfMode_, playbackSharingMode_);
    return true;
}

void VxAndroidAudio::closeOutputStreamLocked() {
    if (outputStream_ != nullptr) {
        AAudioStream_requestStop(outputStream_);
        AAudioStream_close(outputStream_);
        outputStream_ = nullptr;
    }
}

bool VxAndroidAudio::openOpusDecoderLocked(int32_t sampleRate, int32_t channels) {
    closeOpusDecoderLocked();

    AMediaCodec* dec = AMediaCodec_createDecoderByType("audio/opus");
    if (dec == nullptr) {
        VX_ALOGE("AMediaCodec_createDecoderByType(audio/opus) failed");
        return false;
    }

    AMediaFormat* fmt = AMediaFormat_new();
    AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, "audio/opus");
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, sampleRate);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, channels);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_MAX_INPUT_SIZE, 4096);

    const auto opusHead = buildOpusHead(static_cast<uint32_t>(sampleRate),
                                        static_cast<uint8_t>(channels));
    AMediaFormat_setBuffer(fmt, "csd-0", opusHead.data(), opusHead.size());
    AMediaFormat_setBuffer(fmt, "csd-1", &kOpusPreSkipNs, sizeof(kOpusPreSkipNs));
    AMediaFormat_setBuffer(fmt, "csd-2", &kOpusSeekPrerollNs, sizeof(kOpusSeekPrerollNs));

    media_status_t st = AMediaCodec_configure(dec, fmt, nullptr, nullptr, 0);
    AMediaFormat_delete(fmt);

    if (st != AMEDIA_OK) {
        VX_ALOGE("Opus AMediaCodec_configure failed: %d", static_cast<int>(st));
        AMediaCodec_delete(dec);
        return false;
    }

    st = AMediaCodec_start(dec);
    if (st != AMEDIA_OK) {
        VX_ALOGE("Opus AMediaCodec_start failed: %d", static_cast<int>(st));
        AMediaCodec_delete(dec);
        return false;
    }

    opusDecoder_ = dec;
    return true;
}

void VxAndroidAudio::closeOpusDecoderLocked() {
    if (opusDecoder_ != nullptr) {
        AMediaCodec_flush(opusDecoder_);
        AMediaCodec_stop(opusDecoder_);
        AMediaCodec_delete(opusDecoder_);
        opusDecoder_ = nullptr;
    }
}

bool VxAndroidAudio::openInputStreamLocked(int32_t sampleRate, int32_t channels) {
    closeInputStreamLocked();

    AAudioStreamBuilder* builder = nullptr;
    aaudio_result_t res = AAudio_createStreamBuilder(&builder);
    if (res != AAUDIO_OK || builder == nullptr) {
        VX_ALOGE("AAudio_createStreamBuilder (input) failed: %s", AAudio_convertResultToText(res));
        return false;
    }

    AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_INPUT);
    AAudioStreamBuilder_setPerformanceMode(builder, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setSharingMode(builder, AAUDIO_SHARING_MODE_EXCLUSIVE);
    AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setSampleRate(builder, sampleRate);
    AAudioStreamBuilder_setChannelCount(builder, channels);
    AAudioStreamBuilder_setInputPreset(builder, AAUDIO_INPUT_PRESET_VOICE_COMMUNICATION);
    AAudioStreamBuilder_setDataCallback(builder, &VxAndroidAudio::inputDataCallback, this);
    AAudioStreamBuilder_setErrorCallback(builder, &VxAndroidAudio::inputErrorCallback, this);

    res = AAudioStreamBuilder_openStream(builder, &inputStream_);
    AAudioStreamBuilder_delete(builder);

    if (res != AAUDIO_OK || inputStream_ == nullptr) {
        VX_ALOGW("AAudio mic input openStream failed (permission or device unavailable): %s",
                 AAudio_convertResultToText(res));
        inputStream_ = nullptr;
        return false;
    }

    micSampleRate_ = AAudioStream_getSampleRate(inputStream_);
    micChannels_ = AAudioStream_getChannelCount(inputStream_);
    micPerfMode_ = AAudioStream_getPerformanceMode(inputStream_);
    micSharingMode_ = AAudioStream_getSharingMode(inputStream_);

    res = AAudioStream_requestStart(inputStream_);
    if (res != AAUDIO_OK) {
        VX_ALOGW("AAudio mic input requestStart failed: %s", AAudio_convertResultToText(res));
        closeInputStreamLocked();
        return false;
    }

    VX_ALOGI("AAudio mic input started: %d Hz, %d ch, perfMode=%d, sharing=%d",
             micSampleRate_, micChannels_, micPerfMode_, micSharingMode_);
    return true;
}

void VxAndroidAudio::closeInputStreamLocked() {
    if (inputStream_ != nullptr) {
        AAudioStream_requestStop(inputStream_);
        AAudioStream_close(inputStream_);
        inputStream_ = nullptr;
    }
}

bool VxAndroidAudio::openOpusEncoderLocked(int32_t sampleRate, int32_t channels) {
    closeOpusEncoderLocked();

    AMediaCodec* enc = AMediaCodec_createEncoderByType("audio/opus");
    if (enc == nullptr) {
        VX_ALOGE("AMediaCodec_createEncoderByType(audio/opus) failed");
        return false;
    }

    AMediaFormat* fmt = AMediaFormat_new();
    AMediaFormat_setString(fmt, AMEDIAFORMAT_KEY_MIME, "audio/opus");
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, sampleRate);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, channels);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_BIT_RATE, 64000);
    AMediaFormat_setInt32(fmt, AMEDIAFORMAT_KEY_MAX_INPUT_SIZE, 4096);

    media_status_t st = AMediaCodec_configure(enc, fmt, nullptr, nullptr, AMEDIACODEC_CONFIGURE_FLAG_ENCODE);
    AMediaFormat_delete(fmt);

    if (st != AMEDIA_OK) {
        VX_ALOGE("Opus encoder AMediaCodec_configure failed: %d", static_cast<int>(st));
        AMediaCodec_delete(enc);
        return false;
    }

    st = AMediaCodec_start(enc);
    if (st != AMEDIA_OK) {
        VX_ALOGE("Opus encoder AMediaCodec_start failed: %d", static_cast<int>(st));
        AMediaCodec_delete(enc);
        return false;
    }

    opusEncoder_ = enc;
    return true;
}

void VxAndroidAudio::closeOpusEncoderLocked() {
    if (opusEncoder_ != nullptr) {
        AMediaCodec_flush(opusEncoder_);
        AMediaCodec_stop(opusEncoder_);
        AMediaCodec_delete(opusEncoder_);
        opusEncoder_ = nullptr;
    }
}

aaudio_data_callback_result_t VxAndroidAudio::outputDataCallback(AAudioStream* stream,
                                                                 void* userData,
                                                                 void* audioData,
                                                                 int32_t numFrames) {
    auto* self = static_cast<VxAndroidAudio*>(userData);
    auto* out = static_cast<int16_t*>(audioData);
    const int32_t channels = AAudioStream_getChannelCount(stream);
    const size_t totalSamples = static_cast<size_t>(numFrames) * static_cast<size_t>(channels);

    if (self->localMuted_.load(std::memory_order_relaxed)) {
        // Drain queued PCM to keep latency aligned while outputting silence.
        self->playbackPcmRing_.read(out, totalSamples);
        std::memset(out, 0, totalSamples * sizeof(int16_t));
        return AAUDIO_CALLBACK_RESULT_CONTINUE;
    }

    const size_t readSamples = self->playbackPcmRing_.read(out, totalSamples);
    if (readSamples < totalSamples) {
        std::memset(out + readSamples, 0, (totalSamples - readSamples) * sizeof(int16_t));
        self->playbackUnderruns_.fetch_add(1, std::memory_order_relaxed);
    }
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void VxAndroidAudio::outputErrorCallback(AAudioStream* /*stream*/,
                                         void* userData,
                                         aaudio_result_t error) {
    auto* self = static_cast<VxAndroidAudio*>(userData);
    VX_ALOGW("AAudio output errorCallback: %s", AAudio_convertResultToText(error));
    if (error == AAUDIO_ERROR_DISCONNECTED) {
        self->outputNeedsRestart_.store(true, std::memory_order_release);
        self->playbackQueueCv_.notify_one();
    }
}

aaudio_data_callback_result_t VxAndroidAudio::inputDataCallback(AAudioStream* stream,
                                                                void* userData,
                                                                void* audioData,
                                                                int32_t numFrames) {
    auto* self = static_cast<VxAndroidAudio*>(userData);
    const auto* in = static_cast<const int16_t*>(audioData);
    const int32_t channels = AAudioStream_getChannelCount(stream);
    const size_t totalSamples = static_cast<size_t>(numFrames) * static_cast<size_t>(channels);
    self->micPcmRing_.write(in, totalSamples);
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void VxAndroidAudio::inputErrorCallback(AAudioStream* /*stream*/,
                                        void* userData,
                                        aaudio_result_t error) {
    auto* self = static_cast<VxAndroidAudio*>(userData);
    VX_ALOGW("AAudio input errorCallback: %s", AAudio_convertResultToText(error));
    if (error == AAUDIO_ERROR_DISCONNECTED) {
        self->inputNeedsRestart_.store(true, std::memory_order_release);
    }
}

void VxAndroidAudio::playbackDecodeLoop() {
    while (playbackRunning_.load(std::memory_order_acquire)) {
        if (outputNeedsRestart_.exchange(false, std::memory_order_acq_rel)) {
            std::lock_guard<std::mutex> lock(playbackMutex_);
            openOutputStreamLocked(playbackSampleRate_, playbackChannels_);
        }

        OpusPacket pkt;
        {
            std::unique_lock<std::mutex> qLock(playbackQueueMutex_);
            playbackQueueCv_.wait_for(qLock, std::chrono::milliseconds(15), [this] {
                return !playbackRunning_.load(std::memory_order_acquire) ||
                       !playbackQueue_.empty() ||
                       outputNeedsRestart_.load(std::memory_order_acquire);
            });
            if (!playbackRunning_.load(std::memory_order_acquire)) {
                break;
            }
            if (playbackQueue_.empty()) {
                continue;
            }
            pkt = std::move(playbackQueue_.front());
            playbackQueue_.pop_front();
        }

        std::lock_guard<std::mutex> lock(playbackMutex_);
        if (static_cast<int32_t>(pkt.sample_rate) != playbackSampleRate_ ||
            static_cast<int32_t>(pkt.channels) != playbackChannels_ ||
            opusDecoder_ == nullptr) {
            playbackSampleRate_ = static_cast<int32_t>(pkt.sample_rate);
            playbackChannels_ = static_cast<int32_t>(pkt.channels);
            openOpusDecoderLocked(playbackSampleRate_, playbackChannels_);
            openOutputStreamLocked(playbackSampleRate_, playbackChannels_);
        }

        if (opusDecoder_ == nullptr) {
            continue;
        }

        const ssize_t inIdx = AMediaCodec_dequeueInputBuffer(opusDecoder_, 4000);
        if (inIdx >= 0) {
            size_t inCap = 0;
            uint8_t* inBuf = AMediaCodec_getInputBuffer(opusDecoder_, static_cast<size_t>(inIdx), &inCap);
            if (inBuf != nullptr && pkt.data.size() <= inCap) {
                std::memcpy(inBuf, pkt.data.data(), pkt.data.size());
                AMediaCodec_queueInputBuffer(
                    opusDecoder_, static_cast<size_t>(inIdx), 0, pkt.data.size(), pkt.pts_us, 0);
            } else {
                AMediaCodec_queueInputBuffer(opusDecoder_, static_cast<size_t>(inIdx), 0, 0, 0, 0);
            }
        }

        AMediaCodecBufferInfo info{};
        for (int drainIter = 0; drainIter < 4; ++drainIter) {
            const ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(opusDecoder_, &info, 2000);
            if (outIdx >= 0) {
                size_t outCap = 0;
                uint8_t* outBuf = AMediaCodec_getOutputBuffer(opusDecoder_, static_cast<size_t>(outIdx), &outCap);
                if (outBuf != nullptr && info.offset >= 0 && info.size > 0 &&
                    (static_cast<size_t>(info.offset) + static_cast<size_t>(info.size)) <= outCap) {
                    const auto* pcm = reinterpret_cast<const int16_t*>(outBuf + info.offset);
                    const size_t sampleCount = static_cast<size_t>(info.size) / sizeof(int16_t);
                    playbackPcmRing_.write(pcm, sampleCount);
                    playbackPacketsDecoded_.fetch_add(1, std::memory_order_relaxed);
                }
                AMediaCodec_releaseOutputBuffer(opusDecoder_, static_cast<size_t>(outIdx), false);
            } else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
                break;
            }
        }
    }
}

void VxAndroidAudio::micEncodeLoop() {
    std::array<int16_t, kMicFrameSamples * kMicChannels> pcmFrame{};
    uint64_t ptsUs = 0;

    while (micRunning_.load(std::memory_order_acquire)) {
        if (inputNeedsRestart_.exchange(false, std::memory_order_acq_rel)) {
            std::lock_guard<std::mutex> lock(micMutex_);
            openInputStreamLocked(kMicSampleRate, kMicChannels);
        }

        if (micPcmRing_.availableRead() < pcmFrame.size()) {
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
            continue;
        }

        const size_t got = micPcmRing_.read(pcmFrame.data(), pcmFrame.size());
        if (got < pcmFrame.size()) {
            continue;
        }

        std::lock_guard<std::mutex> lock(micMutex_);
        if (opusEncoder_ == nullptr) {
            continue;
        }

        const ssize_t inIdx = AMediaCodec_dequeueInputBuffer(opusEncoder_, 4000);
        if (inIdx >= 0) {
            size_t inCap = 0;
            uint8_t* inBuf = AMediaCodec_getInputBuffer(opusEncoder_, static_cast<size_t>(inIdx), &inCap);
            const size_t byteLen = pcmFrame.size() * sizeof(int16_t);
            if (inBuf != nullptr && byteLen <= inCap) {
                std::memcpy(inBuf, pcmFrame.data(), byteLen);
                AMediaCodec_queueInputBuffer(
                    opusEncoder_, static_cast<size_t>(inIdx), 0, byteLen, ptsUs, 0);
                ptsUs += 20'000ULL;  // 20 ms frame step
            } else {
                AMediaCodec_queueInputBuffer(opusEncoder_, static_cast<size_t>(inIdx), 0, 0, 0, 0);
            }
        }

        AMediaCodecBufferInfo info{};
        for (int drainIter = 0; drainIter < 4; ++drainIter) {
            const ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(opusEncoder_, &info, 2000);
            if (outIdx >= 0) {
                const bool isConfig = (info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG) != 0;
                if (!isConfig && info.size > 0 && engine_ != nullptr) {
                    size_t outCap = 0;
                    uint8_t* outBuf = AMediaCodec_getOutputBuffer(
                        opusEncoder_, static_cast<size_t>(outIdx), &outCap);
                    if (outBuf != nullptr && info.offset >= 0 &&
                        (static_cast<size_t>(info.offset) + static_cast<size_t>(info.size)) <= outCap) {
                        vx_push_audio_packet(
                            engine_,
                            outBuf + info.offset,
                            static_cast<size_t>(info.size),
                            static_cast<uint32_t>(micSampleRate_),
                            static_cast<uint16_t>(micChannels_),
                            static_cast<uint64_t>(info.presentationTimeUs),
                            true /* is_mic */);
                        micPacketsSent_.fetch_add(1, std::memory_order_relaxed);
                    }
                }
                AMediaCodec_releaseOutputBuffer(opusEncoder_, static_cast<size_t>(outIdx), false);
            } else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
                break;
            }
        }
    }
}

AudioDiagnostics VxAndroidAudio::diagnostics() const {
    AudioDiagnostics d;
    {
        std::lock_guard<std::mutex> lock(playbackMutex_);
        d.playback_active = playbackRunning_.load(std::memory_order_acquire) && (outputStream_ != nullptr);
        d.local_muted = localMuted_.load(std::memory_order_acquire);
        d.playback_sample_rate = playbackSampleRate_;
        d.playback_channels = playbackChannels_;
        d.playback_frames_per_burst = playbackFramesPerBurst_;
        d.playback_performance_mode = playbackPerfMode_;
        d.playback_sharing_mode = playbackSharingMode_;
    }
    {
        std::lock_guard<std::mutex> lock(micMutex_);
        d.mic_active = micRunning_.load(std::memory_order_acquire) && (inputStream_ != nullptr);
        d.mic_performance_mode = micPerfMode_;
        d.mic_sharing_mode = micSharingMode_;
    }
    d.playback_packets_decoded = playbackPacketsDecoded_.load(std::memory_order_relaxed);
    d.playback_underruns = playbackUnderruns_.load(std::memory_order_relaxed);
    d.mic_packets_sent = micPacketsSent_.load(std::memory_order_relaxed);
    return d;
}

}  // namespace velox::android
