#include "vx_ohaudio_engine.h"

#include <hilog/log.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>

#include <algorithm>
#include <cstring>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD002B02
#define LOG_TAG "VeloxOHAudio"

namespace velox::ohos {

namespace {
constexpr size_t kPlaybackRingBytes = 65536; // ~340 ms stereo 48 kHz S16LE ceiling
constexpr size_t kCaptureRingBytes = 32768;  // ~340 ms mono 48 kHz S16LE ceiling
constexpr size_t kMaxQueuedOpusPackets = 8;
constexpr uint32_t kDefaultSampleRate = 48000;
constexpr uint16_t kDefaultPlaybackChannels = 2;
constexpr uint16_t kMicChannels = 1;
constexpr int32_t kMicBitrateBps = 64000;
// 20 ms @ 48 kHz mono S16LE = 960 samples * 2 bytes = 1920 bytes
constexpr size_t kMicFrameBytes = 1920;
constexpr uint64_t kMicFrameDurationUs = 20000;
// Cap queued decoded playback PCM at ~45 ms (~8640 bytes @ 48kHz stereo S16LE) to prevent audio drift.
constexpr size_t kMaxPlaybackLatencyBytes = 11520;
} // namespace

SpscByteRing::SpscByteRing(size_t capacityBytes)
    : capacity_(capacityBytes + 1), buffer_(capacityBytes + 1, 0) {}

size_t SpscByteRing::AvailableRead() const {
    const size_t w = writePos_.load(std::memory_order_acquire);
    const size_t r = readPos_.load(std::memory_order_relaxed);
    return (w >= r) ? (w - r) : (capacity_ - r + w);
}

size_t SpscByteRing::AvailableWrite() const {
    return (capacity_ - 1) - AvailableRead();
}

size_t SpscByteRing::Write(const uint8_t* data, size_t len) {
    if (data == nullptr || len == 0) {
        return 0;
    }
    const size_t r = readPos_.load(std::memory_order_acquire);
    const size_t w = writePos_.load(std::memory_order_relaxed);
    const size_t freeSpace = (r > w) ? (r - w - 1) : (capacity_ - w + r - 1);
    const size_t toWrite = std::min(len, freeSpace);
    if (toWrite == 0) {
        return 0;
    }

    const size_t firstPart = std::min(toWrite, capacity_ - w);
    std::memcpy(buffer_.data() + w, data, firstPart);
    if (toWrite > firstPart) {
        std::memcpy(buffer_.data(), data + firstPart, toWrite - firstPart);
    }

    writePos_.store((w + toWrite) % capacity_, std::memory_order_release);
    return toWrite;
}

size_t SpscByteRing::Read(uint8_t* out, size_t len) {
    if (out == nullptr || len == 0) {
        return 0;
    }
    const size_t w = writePos_.load(std::memory_order_acquire);
    const size_t r = readPos_.load(std::memory_order_relaxed);
    const size_t avail = (w >= r) ? (w - r) : (capacity_ - r + w);
    const size_t toRead = std::min(len, avail);
    if (toRead == 0) {
        return 0;
    }

    const size_t firstPart = std::min(toRead, capacity_ - r);
    std::memcpy(out, buffer_.data() + r, firstPart);
    if (toRead > firstPart) {
        std::memcpy(out + firstPart, buffer_.data(), toRead - firstPart);
    }

    readPos_.store((r + toRead) % capacity_, std::memory_order_release);
    return toRead;
}

void SpscByteRing::Clear() {
    const size_t w = writePos_.load(std::memory_order_acquire);
    readPos_.store(w, std::memory_order_release);
}

VxOhAudioEngine::VxOhAudioEngine()
    : playbackRing_(kPlaybackRingBytes), captureRing_(kCaptureRingBytes) {}

VxOhAudioEngine::~VxOhAudioEngine() {
    Stop();
}

void VxOhAudioEngine::SetEngine(VxEngine* engine) {
    engine_.store(engine, std::memory_order_release);
}

void VxOhAudioEngine::Start() {
    bool expected = false;
    if (!running_.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }
    decodeThread_ = std::thread(&VxOhAudioEngine::DecodeLoop, this);
    micThread_ = std::thread(&VxOhAudioEngine::MicEncodeLoop, this);
    OH_LOG_INFO(LOG_APP, "VxOhAudioEngine worker threads started");
}

void VxOhAudioEngine::Stop() {
    if (!running_.exchange(false, std::memory_order_acq_rel)) {
        return;
    }
    micEnabled_.store(false, std::memory_order_release);
    decodeCv_.notify_all();
    micCv_.notify_all();

    if (decodeThread_.joinable()) {
        decodeThread_.join();
    }
    if (micThread_.joinable()) {
        micThread_.join();
    }

    {
        std::lock_guard<std::mutex> lock(playbackMutex_);
        TeardownPlaybackPipelineLocked();
        decodeQueue_.clear();
        decInputSlots_.clear();
        playbackRing_.Clear();
    }
    {
        std::lock_guard<std::mutex> lock(micMutex_);
        StopMicPipelineLocked();
        encInputSlots_.clear();
        captureRing_.Clear();
    }
    OH_LOG_INFO(LOG_APP, "VxOhAudioEngine stopped");
}

void VxOhAudioEngine::ResetSession() {
    SetMicPassthroughEnabled(false);
    std::lock_guard<std::mutex> lock(playbackMutex_);
    decodeQueue_.clear();
    playbackRing_.Clear();
    underruns_.store(0, std::memory_order_release);
}

void VxOhAudioEngine::PushRemoteOpusPacket(const uint8_t* opusData, size_t opusLen,
                                           uint32_t sampleRate, uint16_t channels,
                                           uint64_t ptsUs) {
    if (opusData == nullptr || opusLen == 0 || !running_.load(std::memory_order_acquire)) {
        return;
    }

    OpusPacket pkt;
    pkt.payload.assign(opusData, opusData + opusLen);
    pkt.sampleRate = (sampleRate > 0) ? sampleRate : kDefaultSampleRate;
    pkt.channels = (channels > 0) ? channels : kDefaultPlaybackChannels;
    pkt.ptsUs = ptsUs;

    {
        std::lock_guard<std::mutex> lock(playbackMutex_);
        if (decodeQueue_.size() >= kMaxQueuedOpusPackets) {
            decodeQueue_.pop_front();
        }
        decodeQueue_.push_back(std::move(pkt));
    }
    decodeCv_.notify_one();
}

void VxOhAudioEngine::SetLocalMuted(bool muted) {
    localMuted_.store(muted, std::memory_order_release);
}

bool VxOhAudioEngine::SetMicPassthroughEnabled(bool enabled) {
    std::lock_guard<std::mutex> lock(micMutex_);
    if (enabled) {
        if (micEnabled_.load(std::memory_order_acquire) && capturer_ != nullptr) {
            return true;
        }
        if (!StartMicPipelineLocked()) {
            micEnabled_.store(false, std::memory_order_release);
            return false;
        }
        micEnabled_.store(true, std::memory_order_release);
        micCv_.notify_one();
        return true;
    }

    micEnabled_.store(false, std::memory_order_release);
    StopMicPipelineLocked();
    micCv_.notify_all();
    return true;
}

AudioDiagnostics VxOhAudioEngine::GetDiagnostics() const {
    AudioDiagnostics diag;
    {
        std::lock_guard<std::mutex> lock(playbackMutex_);
        diag.rendererActive = (renderer_ != nullptr);
        diag.fastMode = rendererFastMode_;
        diag.sampleRate = playbackSampleRate_;
        diag.channels = playbackChannels_;
    }
    {
        std::lock_guard<std::mutex> lock(micMutex_);
        diag.capturerActive = (capturer_ != nullptr && micEnabled_.load(std::memory_order_acquire));
    }
    diag.underruns = underruns_.load(std::memory_order_acquire);
    return diag;
}

bool VxOhAudioEngine::EnsurePlaybackPipelineLocked(uint32_t sampleRate, uint16_t channels) {
    if (renderer_ != nullptr && opusDecoder_ != nullptr &&
        playbackSampleRate_ == sampleRate && playbackChannels_ == channels) {
        return true;
    }

    TeardownPlaybackPipelineLocked();

    // 1. Create OH_AudioCodec Opus decoder.
    OH_AVCodec* dec = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_OPUS, false);
    if (dec == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_CreateByMime(opus decoder) failed");
        return false;
    }

    OH_AVCodecCallback decCb{};
    decCb.onError = &VxOhAudioEngine::OnDecErrorCB;
    decCb.onStreamChanged = &VxOhAudioEngine::OnDecStreamChangedCB;
    decCb.onNeedInputBuffer = &VxOhAudioEngine::OnDecNeedInputCB;
    decCb.onNewOutputBuffer = &VxOhAudioEngine::OnDecNewOutputCB;

    if (OH_AudioCodec_RegisterCallback(dec, decCb, this) != AV_ERR_OK) {
        OH_AudioCodec_Destroy(dec);
        return false;
    }

    OH_AVFormat* fmt = OH_AVFormat_Create();
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_SAMPLE_RATE, static_cast<int32_t>(sampleRate));
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_CHANNEL_COUNT, static_cast<int32_t>(channels));
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, SAMPLE_S16LE);

    const int32_t cfgRet = OH_AudioCodec_Configure(dec, fmt);
    OH_AVFormat_Destroy(fmt);
    if (cfgRet != AV_ERR_OK || OH_AudioCodec_Prepare(dec) != AV_ERR_OK ||
        OH_AudioCodec_Start(dec) != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "Failed to start OH_AudioCodec Opus decoder: %{public}d", cfgRet);
        OH_AudioCodec_Destroy(dec);
        return false;
    }

    // 2. Create ultra-low-latency OHAudio renderer (AUDIOSTREAM_LATENCY_MODE_FAST).
    OH_AudioStreamBuilder* builder = nullptr;
    if (OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER) != AUDIOSTREAM_SUCCESS ||
        builder == nullptr) {
        OH_AudioCodec_Stop(dec);
        OH_AudioCodec_Destroy(dec);
        return false;
    }

    OH_AudioStreamBuilder_SetSamplingRate(builder, static_cast<int32_t>(sampleRate));
    OH_AudioStreamBuilder_SetChannelCount(builder, static_cast<int32_t>(channels));
    OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_FORMAT_S16LE);
    OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
    OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_FAST);
    OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME);
    OH_AudioStreamBuilder_SetFrameSizeInCallback(builder, static_cast<int32_t>(sampleRate / 100));

    OH_AudioRenderer_Callbacks rCb{};
    rCb.OH_AudioRenderer_OnWriteData = &VxOhAudioEngine::OnRendererWriteDataCB;
    rCb.OH_AudioRenderer_OnStreamEvent = &VxOhAudioEngine::OnRendererStreamEventCB;
    rCb.OH_AudioRenderer_OnInterruptEvent = &VxOhAudioEngine::OnRendererInterruptEventCB;
    rCb.OH_AudioRenderer_OnError = &VxOhAudioEngine::OnRendererErrorCB;
    OH_AudioStreamBuilder_SetRendererCallback(builder, rCb, this);

    OH_AudioRenderer* renderer = nullptr;
    const OH_AudioStream_Result genRes = OH_AudioStreamBuilder_GenerateRenderer(builder, &renderer);
    OH_AudioStreamBuilder_Destroy(builder);
    if (genRes != AUDIOSTREAM_SUCCESS || renderer == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioStreamBuilder_GenerateRenderer failed: %{public}d", genRes);
        OH_AudioCodec_Stop(dec);
        OH_AudioCodec_Destroy(dec);
        return false;
    }

    OH_AudioStream_LatencyMode actualMode = AUDIOSTREAM_LATENCY_MODE_NORMAL;
    OH_AudioRenderer_GetLatencyMode(renderer, &actualMode);

    if (OH_AudioRenderer_Start(renderer) != AUDIOSTREAM_SUCCESS) {
        OH_AudioRenderer_Release(renderer);
        OH_AudioCodec_Stop(dec);
        OH_AudioCodec_Destroy(dec);
        return false;
    }

    opusDecoder_ = dec;
    renderer_ = renderer;
    playbackSampleRate_ = sampleRate;
    playbackChannels_ = channels;
    rendererFastMode_ = (actualMode == AUDIOSTREAM_LATENCY_MODE_FAST);

    OH_LOG_INFO(LOG_APP,
                "OHAudio renderer started: %{public}uHz %{public}uch fastMode=%{public}d",
                sampleRate, channels, rendererFastMode_ ? 1 : 0);
    return true;
}

void VxOhAudioEngine::TeardownPlaybackPipelineLocked() {
    if (renderer_ != nullptr) {
        OH_AudioRenderer_Stop(renderer_);
        OH_AudioRenderer_Release(renderer_);
        renderer_ = nullptr;
    }
    if (opusDecoder_ != nullptr) {
        OH_AudioCodec_Stop(opusDecoder_);
        OH_AudioCodec_Destroy(opusDecoder_);
        opusDecoder_ = nullptr;
    }
    rendererFastMode_ = false;
    decInputSlots_.clear();
}

void VxOhAudioEngine::DecodeLoop() {
    while (running_.load(std::memory_order_acquire)) {
        OpusPacket pkt;
        AudioCodecSlot slot{};
        OH_AVCodec* dec = nullptr;

        {
            std::unique_lock<std::mutex> lock(playbackMutex_);
            decodeCv_.wait(lock, [this]() {
                if (!running_.load(std::memory_order_acquire)) {
                    return true;
                }
                if (decodeQueue_.empty()) {
                    return false;
                }
                if (opusDecoder_ == nullptr || renderer_ == nullptr) {
                    return true;
                }
                return !decInputSlots_.empty();
            });

            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            if (decodeQueue_.empty()) {
                continue;
            }

            const OpusPacket& front = decodeQueue_.front();
            if (!EnsurePlaybackPipelineLocked(front.sampleRate, front.channels)) {
                decodeQueue_.pop_front();
                continue;
            }
            if (decInputSlots_.empty()) {
                continue;
            }

            pkt = std::move(decodeQueue_.front());
            decodeQueue_.pop_front();
            slot = decInputSlots_.front();
            decInputSlots_.pop_front();
            dec = opusDecoder_;

            if (dec != nullptr && slot.buffer != nullptr) {
                uint8_t* dst = OH_AVBuffer_GetAddr(slot.buffer);
                const int32_t cap = OH_AVBuffer_GetCapacity(slot.buffer);
                if (dst != nullptr && cap >= static_cast<int32_t>(pkt.payload.size())) {
                    std::memcpy(dst, pkt.payload.data(), pkt.payload.size());
                    OH_AVCodecBufferAttr attr{};
                    attr.pts = static_cast<int64_t>(pkt.ptsUs);
                    attr.size = static_cast<int32_t>(pkt.payload.size());
                    attr.offset = 0;
                    attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
                    OH_AVBuffer_SetBufferAttr(slot.buffer, &attr);
                    OH_AudioCodec_PushInputBuffer(dec, slot.index);
                }
            }
        }
    }
}

bool VxOhAudioEngine::StartMicPipelineLocked() {
    StopMicPipelineLocked();
    captureRing_.Clear();
    micPtsUs_ = 0;

    // 1. Create OH_AudioCodec Opus encoder for mic passthrough.
    OH_AVCodec* enc = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_OPUS, true);
    if (enc == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioCodec_CreateByMime(opus encoder) failed");
        return false;
    }

    OH_AVCodecCallback encCb{};
    encCb.onError = &VxOhAudioEngine::OnEncErrorCB;
    encCb.onStreamChanged = &VxOhAudioEngine::OnEncStreamChangedCB;
    encCb.onNeedInputBuffer = &VxOhAudioEngine::OnEncNeedInputCB;
    encCb.onNewOutputBuffer = &VxOhAudioEngine::OnEncNewOutputCB;

    if (OH_AudioCodec_RegisterCallback(enc, encCb, this) != AV_ERR_OK) {
        OH_AudioCodec_Destroy(enc);
        return false;
    }

    OH_AVFormat* fmt = OH_AVFormat_Create();
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_SAMPLE_RATE, static_cast<int32_t>(kDefaultSampleRate));
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_CHANNEL_COUNT, static_cast<int32_t>(kMicChannels));
    OH_AVFormat_SetLongValue(fmt, OH_MD_KEY_BITRATE, kMicBitrateBps);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, SAMPLE_S16LE);

    const int32_t cfgRet = OH_AudioCodec_Configure(enc, fmt);
    OH_AVFormat_Destroy(fmt);
    if (cfgRet != AV_ERR_OK || OH_AudioCodec_Prepare(enc) != AV_ERR_OK ||
        OH_AudioCodec_Start(enc) != AV_ERR_OK) {
        OH_LOG_ERROR(LOG_APP, "Failed to start OH_AudioCodec Opus encoder: %{public}d", cfgRet);
        OH_AudioCodec_Destroy(enc);
        return false;
    }

    // 2. Create ultra-low-latency OHAudio capturer (AUDIOSTREAM_LATENCY_MODE_FAST).
    OH_AudioStreamBuilder* builder = nullptr;
    if (OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_CAPTURER) != AUDIOSTREAM_SUCCESS ||
        builder == nullptr) {
        OH_AudioCodec_Stop(enc);
        OH_AudioCodec_Destroy(enc);
        return false;
    }

    OH_AudioStreamBuilder_SetSamplingRate(builder, static_cast<int32_t>(kDefaultSampleRate));
    OH_AudioStreamBuilder_SetChannelCount(builder, static_cast<int32_t>(kMicChannels));
    OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_FORMAT_S16LE);
    OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
    OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_FAST);
    OH_AudioStreamBuilder_SetCapturerInfo(builder, AUDIOSTREAM_SOURCE_TYPE_VOICE_COMMUNICATION);

    OH_AudioCapturer_Callbacks cCb{};
    cCb.OH_AudioCapturer_OnReadData = &VxOhAudioEngine::OnCapturerReadDataCB;
    cCb.OH_AudioCapturer_OnError = &VxOhAudioEngine::OnCapturerErrorCB;
    OH_AudioStreamBuilder_SetCapturerCallback(builder, cCb, this);

    OH_AudioCapturer* capturer = nullptr;
    const OH_AudioStream_Result genRes = OH_AudioStreamBuilder_GenerateCapturer(builder, &capturer);
    OH_AudioStreamBuilder_Destroy(builder);
    if (genRes != AUDIOSTREAM_SUCCESS || capturer == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_AudioStreamBuilder_GenerateCapturer failed: %{public}d", genRes);
        OH_AudioCodec_Stop(enc);
        OH_AudioCodec_Destroy(enc);
        return false;
    }

    if (OH_AudioCapturer_Start(capturer) != AUDIOSTREAM_SUCCESS) {
        OH_AudioCapturer_Release(capturer);
        OH_AudioCodec_Stop(enc);
        OH_AudioCodec_Destroy(enc);
        return false;
    }

    opusEncoder_ = enc;
    capturer_ = capturer;
    OH_LOG_INFO(LOG_APP, "OHAudio mic capturer + Opus encoder started (48kHz mono FAST)");
    return true;
}

void VxOhAudioEngine::StopMicPipelineLocked() {
    if (capturer_ != nullptr) {
        OH_AudioCapturer_Stop(capturer_);
        OH_AudioCapturer_Release(capturer_);
        capturer_ = nullptr;
    }
    if (opusEncoder_ != nullptr) {
        OH_AudioCodec_Stop(opusEncoder_);
        OH_AudioCodec_Destroy(opusEncoder_);
        opusEncoder_ = nullptr;
    }
    encInputSlots_.clear();
}

void VxOhAudioEngine::MicEncodeLoop() {
    std::vector<uint8_t> pcmChunk(kMicFrameBytes, 0);
    while (running_.load(std::memory_order_acquire)) {
        std::unique_lock<std::mutex> lock(micMutex_);
        micCv_.wait(lock, [this]() {
            if (!running_.load(std::memory_order_acquire)) {
                return true;
            }
            return micEnabled_.load(std::memory_order_acquire) && opusEncoder_ != nullptr &&
                   !encInputSlots_.empty() && captureRing_.AvailableRead() >= kMicFrameBytes;
        });

        if (!running_.load(std::memory_order_acquire)) {
            break;
        }
        if (!micEnabled_.load(std::memory_order_acquire) || opusEncoder_ == nullptr ||
            encInputSlots_.empty() || captureRing_.AvailableRead() < kMicFrameBytes) {
            continue;
        }

        const size_t readBytes = captureRing_.Read(pcmChunk.data(), kMicFrameBytes);
        if (readBytes < kMicFrameBytes) {
            continue;
        }

        AudioCodecSlot slot = encInputSlots_.front();
        encInputSlots_.pop_front();

        uint8_t* dst = OH_AVBuffer_GetAddr(slot.buffer);
        const int32_t cap = OH_AVBuffer_GetCapacity(slot.buffer);
        if (dst != nullptr && cap >= static_cast<int32_t>(kMicFrameBytes)) {
            std::memcpy(dst, pcmChunk.data(), kMicFrameBytes);
            OH_AVCodecBufferAttr attr{};
            attr.pts = static_cast<int64_t>(micPtsUs_);
            attr.size = static_cast<int32_t>(kMicFrameBytes);
            attr.offset = 0;
            attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
            micPtsUs_ += kMicFrameDurationUs;
            OH_AVBuffer_SetBufferAttr(slot.buffer, &attr);
            OH_AudioCodec_PushInputBuffer(opusEncoder_, slot.index);
        }
    }
}

/* ==================== OHAudio Real-Time Callbacks ==================== */

int32_t VxOhAudioEngine::OnRendererWriteDataCB(OH_AudioRenderer* renderer, void* userData,
                                               void* buffer, int32_t length) {
    (void)renderer;
    if (buffer == nullptr || length <= 0) {
        return 0;
    }
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    auto* outBytes = static_cast<uint8_t*>(buffer);
    const size_t requested = static_cast<size_t>(length);

    if (self == nullptr || self->localMuted_.load(std::memory_order_acquire)) {
        std::memset(outBytes, 0, requested);
        if (self != nullptr) {
            // Drain ring while muted so unmuting resumes at real-time edge.
            self->playbackRing_.Clear();
        }
        return 0;
    }

    const size_t readBytes = self->playbackRing_.Read(outBytes, requested);
    if (readBytes < requested) {
        std::memset(outBytes + readBytes, 0, requested - readBytes);
        if (readBytes > 0) {
            self->underruns_.fetch_add(1, std::memory_order_relaxed);
        }
    }
    return 0;
}

int32_t VxOhAudioEngine::OnRendererStreamEventCB(OH_AudioRenderer* renderer, void* userData,
                                                 OH_AudioStream_Event event) {
    (void)renderer;
    (void)userData;
    OH_LOG_INFO(LOG_APP, "OHAudio renderer stream event: %{public}d", static_cast<int32_t>(event));
    return 0;
}

int32_t VxOhAudioEngine::OnRendererInterruptEventCB(OH_AudioRenderer* renderer, void* userData,
                                                    OH_AudioInterrupt_ForceType type,
                                                    OH_AudioInterrupt_Hint hint) {
    (void)userData;
    OH_LOG_INFO(LOG_APP, "OHAudio interrupt type=%{public}d hint=%{public}d",
                static_cast<int32_t>(type), static_cast<int32_t>(hint));
    if (renderer != nullptr && hint == AUDIOSTREAM_INTERRUPT_HINT_RESUME) {
        OH_AudioRenderer_Start(renderer);
    }
    return 0;
}

int32_t VxOhAudioEngine::OnRendererErrorCB(OH_AudioRenderer* renderer, void* userData,
                                           OH_AudioStream_Result error) {
    (void)renderer;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "OHAudio renderer error: %{public}d", static_cast<int32_t>(error));
    return 0;
}

int32_t VxOhAudioEngine::OnCapturerReadDataCB(OH_AudioCapturer* capturer, void* userData,
                                              void* buffer, int32_t length) {
    (void)capturer;
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    if (self == nullptr || buffer == nullptr || length <= 0 ||
        !self->micEnabled_.load(std::memory_order_acquire)) {
        return 0;
    }

    self->captureRing_.Write(static_cast<const uint8_t*>(buffer), static_cast<size_t>(length));
    if (self->captureRing_.AvailableRead() >= kMicFrameBytes) {
        self->micCv_.notify_one();
    }
    return 0;
}

int32_t VxOhAudioEngine::OnCapturerErrorCB(OH_AudioCapturer* capturer, void* userData,
                                           OH_AudioStream_Result error) {
    (void)capturer;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "OHAudio capturer error: %{public}d", static_cast<int32_t>(error));
    return 0;
}

/* ==================== OH_AudioCodec Opus Callbacks ==================== */

void VxOhAudioEngine::OnDecErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    (void)codec;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "Opus decoder error: %{public}d", errorCode);
}

void VxOhAudioEngine::OnDecStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData) {
    (void)codec;
    (void)format;
    (void)userData;
}

void VxOhAudioEngine::OnDecNeedInputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                       void* userData) {
    (void)codec;
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    if (self == nullptr || buffer == nullptr) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(self->playbackMutex_);
        self->decInputSlots_.push_back(AudioCodecSlot{index, buffer});
    }
    self->decodeCv_.notify_one();
}

void VxOhAudioEngine::OnDecNewOutputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                       void* userData) {
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    if (self != nullptr && buffer != nullptr) {
        OH_AVCodecBufferAttr attr{};
        if (OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0) {
            const uint8_t* pcmPtr = OH_AVBuffer_GetAddr(buffer);
            if (pcmPtr != nullptr) {
                if (self->playbackRing_.AvailableRead() > kMaxPlaybackLatencyBytes) {
                    self->playbackRing_.Clear();
                }
                self->playbackRing_.Write(pcmPtr + attr.offset, static_cast<size_t>(attr.size));
            }
        }
    }
    if (codec != nullptr) {
        OH_AudioCodec_FreeOutputBuffer(codec, index);
    }
}

void VxOhAudioEngine::OnEncErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    (void)codec;
    (void)userData;
    OH_LOG_ERROR(LOG_APP, "Opus encoder error: %{public}d", errorCode);
}

void VxOhAudioEngine::OnEncStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData) {
    (void)codec;
    (void)format;
    (void)userData;
}

void VxOhAudioEngine::OnEncNeedInputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                       void* userData) {
    (void)codec;
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    if (self == nullptr || buffer == nullptr) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(self->micMutex_);
        self->encInputSlots_.push_back(AudioCodecSlot{index, buffer});
    }
    self->micCv_.notify_one();
}

void VxOhAudioEngine::OnEncNewOutputCB(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer,
                                       void* userData) {
    auto* self = static_cast<VxOhAudioEngine*>(userData);
    if (self != nullptr && buffer != nullptr) {
        VxEngine* eng = self->engine_.load(std::memory_order_acquire);
        OH_AVCodecBufferAttr attr{};
        if (eng != nullptr && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK &&
            attr.size > 0) {
            const uint8_t* opusPtr = OH_AVBuffer_GetAddr(buffer);
            if (opusPtr != nullptr) {
                vx_push_audio_packet(eng, opusPtr + attr.offset, static_cast<size_t>(attr.size),
                                     kDefaultSampleRate, kMicChannels,
                                     static_cast<uint64_t>(attr.pts), true /* is_mic */);
            }
        }
    }
    if (codec != nullptr) {
        OH_AudioCodec_FreeOutputBuffer(codec, index);
    }
}

} // namespace velox::ohos
