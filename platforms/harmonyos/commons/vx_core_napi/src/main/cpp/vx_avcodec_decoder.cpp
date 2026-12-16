#include "vx_avcodec_decoder.h"

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>
#include <native_buffer/buffer_common.h>

#include <algorithm>
#include <cstring>

#ifndef OH_AVCODEC_MIMETYPE_VIDEO_AV1
#define OH_AVCODEC_MIMETYPE_VIDEO_AV1 "video/av01"
#endif

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD002B01
#define LOG_TAG "VeloxAVCodec"

namespace velox::ohos {

namespace {
constexpr size_t kMaxPendingFrames = 4;
constexpr double kDefaultTargetFps = 120.0;

// ITU-T T.35 Country Code (China 0x26) + CUVA HDR Vivid Provider Codes (0x0004, 0x0005)
constexpr uint8_t kCuvaCountryCode = 0x26;
constexpr uint16_t kCuvaProviderCode = 0x0004;
constexpr uint16_t kCuvaProviderOrientedCode = 0x0005;

bool ParseCuvaT35Payload(const uint8_t* ptr, size_t len, std::vector<uint8_t>& outMeta) {
    if (ptr == nullptr || len < 6) {
        return false;
    }
    const uint8_t country = ptr[0];
    const uint16_t provider = static_cast<uint16_t>((ptr[1] << 8) | ptr[2]);
    const uint16_t oriented = static_cast<uint16_t>((ptr[3] << 8) | ptr[4]);
    if (country == kCuvaCountryCode && provider == kCuvaProviderCode &&
        oriented == kCuvaProviderOrientedCode) {
        outMeta.assign(ptr, ptr + len);
        return true;
    }
    return false;
}

// Removes Annex-B emulation prevention bytes (0x00 0x00 0x03 -> 0x00 0x00) inside an SEI NAL.
std::vector<uint8_t> RemoveEmulationPrevention(const uint8_t* data, size_t len) {
    std::vector<uint8_t> rbsp;
    rbsp.reserve(len);
    size_t zeroCount = 0;
    for (size_t i = 0; i < len; ++i) {
        const uint8_t b = data[i];
        if (zeroCount == 2 && b == 0x03) {
            zeroCount = 0;
            continue;
        }
        rbsp.push_back(b);
        zeroCount = (b == 0x00) ? (zeroCount + 1) : 0;
    }
    return rbsp;
}

bool ParseHevcSeiForHdrVivid(const uint8_t* data, size_t len, std::vector<uint8_t>& outMeta) {
    size_t i = 0;
    while (i + 4 < len) {
        size_t scLen = 0;
        if (data[i] == 0x00 && data[i + 1] == 0x00 && data[i + 2] == 0x01) {
            scLen = 3;
        } else if (i + 4 < len && data[i] == 0x00 && data[i + 1] == 0x00 &&
                   data[i + 2] == 0x00 && data[i + 3] == 0x01) {
            scLen = 4;
        } else {
            ++i;
            continue;
        }

        const size_t nalStart = i + scLen;
        size_t nalEnd = nalStart;
        while (nalEnd + 3 < len) {
            if (data[nalEnd] == 0x00 && data[nalEnd + 1] == 0x00 &&
                (data[nalEnd + 2] == 0x01 ||
                 (nalEnd + 3 < len && data[nalEnd + 2] == 0x00 && data[nalEnd + 3] == 0x01))) {
                break;
            }
            ++nalEnd;
        }
        if (nalEnd + 3 >= len) {
            nalEnd = len;
        }

        if (nalEnd > nalStart + 2) {
            const uint8_t nalType = static_cast<uint8_t>((data[nalStart] >> 1) & 0x3F);
            // HEVC PREFIX_SEI_NUT (39) or SUFFIX_SEI_NUT (40)
            if (nalType == 39 || nalType == 40) {
                std::vector<uint8_t> rbsp =
                    RemoveEmulationPrevention(data + nalStart + 2, nalEnd - (nalStart + 2));
                size_t pos = 0;
                while (pos < rbsp.size()) {
                    uint32_t payloadType = 0;
                    while (pos < rbsp.size() && rbsp[pos] == 0xFF) {
                        payloadType += 255;
                        ++pos;
                    }
                    if (pos >= rbsp.size()) {
                        break;
                    }
                    payloadType += rbsp[pos++];

                    uint32_t payloadSize = 0;
                    while (pos < rbsp.size() && rbsp[pos] == 0xFF) {
                        payloadSize += 255;
                        ++pos;
                    }
                    if (pos >= rbsp.size()) {
                        break;
                    }
                    payloadSize += rbsp[pos++];

                    if (pos + payloadSize > rbsp.size()) {
                        break;
                    }
                    // SEI payloadType == 4: user_data_registered_itu_t_t35
                    if (payloadType == 4 &&
                        ParseCuvaT35Payload(rbsp.data() + pos, payloadSize, outMeta)) {
                        return true;
                    }
                    pos += payloadSize;
                }
            }
        }
        i = nalEnd;
    }
    return false;
}

bool ReadLeb128(const uint8_t* data, size_t len, size_t& pos, uint64_t& value) {
    value = 0;
    for (int shift = 0; shift < 56 && pos < len; shift += 7) {
        const uint8_t byte = data[pos++];
        value |= static_cast<uint64_t>(byte & 0x7F) << shift;
        if ((byte & 0x80) == 0) {
            return true;
        }
    }
    return false;
}

bool ParseAv1ObuForHdrVivid(const uint8_t* data, size_t len, std::vector<uint8_t>& outMeta) {
    size_t pos = 0;
    while (pos < len) {
        const uint8_t header = data[pos++];
        const uint8_t obuType = static_cast<uint8_t>((header >> 3) & 0x0F);
        const bool hasExtension = ((header >> 2) & 0x01) != 0;
        const bool hasSizeField = ((header >> 1) & 0x01) != 0;

        if (hasExtension) {
            if (pos >= len) {
                break;
            }
            ++pos;
        }

        uint64_t obuSize = len - pos;
        if (hasSizeField) {
            if (!ReadLeb128(data, len, pos, obuSize)) {
                break;
            }
        }
        if (pos + obuSize > len) {
            break;
        }

        // AV1 OBU_METADATA (type 5) with METADATA_TYPE_ITUT_T35 (type 4)
        if (obuType == 5 && obuSize > 6) {
            size_t metaPos = pos;
            uint64_t metaType = 0;
            if (ReadLeb128(data, pos + static_cast<size_t>(obuSize), metaPos, metaType) &&
                metaType == 4) {
                const size_t remaining = (pos + static_cast<size_t>(obuSize)) - metaPos;
                if (ParseCuvaT35Payload(data + metaPos, remaining, outMeta)) {
                    return true;
                }
            }
        }
        pos += static_cast<size_t>(obuSize);
    }
    return false;
}

} // namespace

VxAvCodecDecoder::VxAvCodecDecoder() = default;

VxAvCodecDecoder::~VxAvCodecDecoder() {
    Stop();
}

void VxAvCodecDecoder::SetEngine(VxEngine* engine) {
    engine_.store(engine, std::memory_order_release);
}

void VxAvCodecDecoder::Start() {
    bool expected = false;
    if (!running_.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }
    feederThread_ = std::thread(&VxAvCodecDecoder::FeederLoop, this);
    OH_LOG_INFO(LOG_APP, "VxAvCodecDecoder worker thread started");
}

void VxAvCodecDecoder::Stop() {
    if (!running_.exchange(false, std::memory_order_acq_rel)) {
        return;
    }

    queueCv_.notify_all();
    if (feederThread_.joinable()) {
        feederThread_.join();
    }

    std::lock_guard<std::mutex> codecLock(codecMutex_);
    std::lock_guard<std::mutex> lock(stateMutex_);
    TeardownDecoderLocked();
    frameQueue_.clear();
    inputSlots_.clear();
    if (surfaceWindow_ != nullptr) {
        OH_NativeWindow_NativeObjectUnreference(surfaceWindow_);
        surfaceWindow_ = nullptr;
    }
    {
        std::lock_guard<std::mutex> ptsLock(ptsMutex_);
        submitTimestamps_.clear();
    }
    OH_LOG_INFO(LOG_APP, "VxAvCodecDecoder stopped");
}

void VxAvCodecDecoder::ResetSession() {
    std::lock_guard<std::mutex> codecLock(codecMutex_);
    std::lock_guard<std::mutex> lock(stateMutex_);
    frameQueue_.clear();
    inputSlots_.clear();
    waitingForKeyframe_.store(true, std::memory_order_release);
    if (decoder_ != nullptr) {
        OH_VideoDecoder_Flush(decoder_);
        OH_VideoDecoder_Start(decoder_);
    }
    {
        std::lock_guard<std::mutex> ptsLock(ptsMutex_);
        submitTimestamps_.clear();
    }
    decodedFrames_.store(0, std::memory_order_release);
    lastDecodeLatencyMs_.store(0.0f, std::memory_order_release);
    yuv444ClampedCount_.store(0, std::memory_order_release);
}

void VxAvCodecDecoder::PushEncodedFrame(const uint8_t* data, size_t len, uint32_t width,
                                        uint32_t height, uint64_t ptsUs, uint32_t flags) {
    if (data == nullptr || len == 0 || !running_.load(std::memory_order_acquire)) {
        return;
    }

    EncodedFrame frame;
    frame.payload.assign(data, data + len);
    frame.width = width;
    frame.height = height;
    frame.ptsUs = ptsUs;
    frame.flags = flags;
    frame.receivedAt = std::chrono::steady_clock::now();

    bool requestPli = false;
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        const bool incomingKey = (flags & VX_FRAME_KEYFRAME) != 0;
        if (incomingKey && frameQueue_.size() >= kMaxPendingFrames) {
            // Keep the freshest IDR keyframe cleanly by discarding older queued frames.
            frameQueue_.clear();
        } else if (frameQueue_.size() >= kMaxPendingFrames) {
            const bool frontIsKey = (frameQueue_.front().flags & VX_FRAME_KEYFRAME) != 0;
            if (frontIsKey && (decoder_ == nullptr || needReconfigure_.load(std::memory_order_acquire))) {
                // Never evict the pending initial IDR keyframe while OH_VideoDecoder is configuring!
                return;
            }
            frameQueue_.pop_front();
            if (frontIsKey) {
                waitingForKeyframe_.store(true, std::memory_order_release);
                requestPli = true;
            }
        }
        frameQueue_.push_back(std::move(frame));
    }
    queueCv_.notify_one();

    if (requestPli) {
        VxEngine* eng = engine_.load(std::memory_order_acquire);
        if (eng != nullptr) {
            vx_client_request_keyframe(eng);
        }
    }
}

void VxAvCodecDecoder::OnSurfaceAvailable(OHNativeWindow* window, uint32_t width,
                                          uint32_t height) {
    (void)width;
    (void)height;
    if (window == nullptr) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        if (surfaceWindow_ != nullptr) {
            OH_NativeWindow_NativeObjectUnreference(surfaceWindow_);
        }
        surfaceWindow_ = window;
        OH_NativeWindow_NativeObjectReference(surfaceWindow_);
        needReconfigure_.store(true, std::memory_order_release);
        waitingForKeyframe_.store(true, std::memory_order_release);
    }
    queueCv_.notify_all();

    VxEngine* eng = engine_.load(std::memory_order_acquire);
    if (eng != nullptr) {
        vx_client_request_keyframe(eng);
    }
}

void VxAvCodecDecoder::OnSurfaceResized(OHNativeWindow* window, uint32_t width,
                                        uint32_t height) {
    (void)window;
    (void)width;
    (void)height;
    // OH_VideoDecoder surface mode adapts cleanly via OH_SCALING_MODE_SCALE_FIT_V2 without
    // tearing down the hardware pipeline on foldable hinge unfold or window resize.
}

void VxAvCodecDecoder::OnSurfaceDestroyed() {
    std::lock_guard<std::mutex> codecLock(codecMutex_);
    std::lock_guard<std::mutex> lock(stateMutex_);
    TeardownDecoderLocked();
    inputSlots_.clear();
    if (surfaceWindow_ != nullptr) {
        OH_NativeWindow_NativeObjectUnreference(surfaceWindow_);
        surfaceWindow_ = nullptr;
    }
    waitingForKeyframe_.store(true, std::memory_order_release);
    OH_LOG_INFO(LOG_APP, "Detached OH_VideoDecoder synchronously on surface destroy");
}

DecoderDiagnostics VxAvCodecDecoder::GetDiagnostics() const {
    std::lock_guard<std::mutex> codecLock(codecMutex_);
    std::lock_guard<std::mutex> lock(stateMutex_);
    DecoderDiagnostics diag;
    diag.active = (decoder_ != nullptr);
    diag.codec = CodecLabel(configuredCodec_);
    diag.lowLatency = lowLatencyEnabled_;
    diag.hdrMode = HdrModeLabel(configuredHdrMode_);
    diag.colorSpace = colorSpaceLabel_;
    diag.decodedFrames = decodedFrames_.load(std::memory_order_acquire);
    diag.lastDecodeLatencyMs = lastDecodeLatencyMs_.load(std::memory_order_acquire);
    diag.yuv444ClampedCount = yuv444ClampedCount_.load(std::memory_order_acquire);
    return diag;
}

VxAvCodecDecoder::VideoCodecKind VxAvCodecDecoder::CodecFromFlags(uint32_t flags) {
    if ((flags & VX_CODEC_AV1) != 0) {
        return VideoCodecKind::Av1;
    }
    if ((flags & VX_CODEC_H264) != 0) {
        return VideoCodecKind::H264;
    }
    return VideoCodecKind::Hevc;
}

const char* VxAvCodecDecoder::CodecMime(VideoCodecKind codec) {
    switch (codec) {
        case VideoCodecKind::Av1:
            return OH_AVCODEC_MIMETYPE_VIDEO_AV1;
        case VideoCodecKind::H264:
            return OH_AVCODEC_MIMETYPE_VIDEO_AVC;
        case VideoCodecKind::Hevc:
        default:
            return OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    }
}

const char* VxAvCodecDecoder::CodecLabel(VideoCodecKind codec) {
    switch (codec) {
        case VideoCodecKind::Hevc:
            return "HEVC";
        case VideoCodecKind::Av1:
            return "AV1";
        case VideoCodecKind::H264:
            return "H.264";
        case VideoCodecKind::None:
        default:
            return "none";
    }
}

const char* VxAvCodecDecoder::HdrModeLabel(HdrMode mode) {
    switch (mode) {
        case HdrMode::HdrVivid:
            return "HDR Vivid";
        case HdrMode::Hdr10:
            return "HDR10";
        case HdrMode::Sdr:
        default:
            return "SDR";
    }
}

bool VxAvCodecDecoder::ExtractHdrVividMetadata(VideoCodecKind codec, const uint8_t* data,
                                               size_t len,
                                               std::vector<uint8_t>& outCuvaMetadata) {
    if (codec == VideoCodecKind::Hevc) {
        return ParseHevcSeiForHdrVivid(data, len, outCuvaMetadata);
    }
    if (codec == VideoCodecKind::Av1) {
        return ParseAv1ObuForHdrVivid(data, len, outCuvaMetadata);
    }
    return false;
}

bool VxAvCodecDecoder::ConfigureDecoderLocked(VideoCodecKind codec, uint32_t width,
                                              uint32_t height, HdrMode hdrMode,
                                              OHNativeWindow* window) {
    TeardownDecoderLocked();
    if (window == nullptr || width == 0 || height == 0) {
        return false;
    }

    const char* mime = CodecMime(codec);

    auto createAndStart = [&](bool preferHardware, bool enableLowLatency, bool includeColorMeta) -> OH_AVCodec* {
        OH_AVCodec* dec = nullptr;
        if (preferHardware) {
            OH_AVCapability* capability = OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE);
            if (capability != nullptr) {
                const char* codecName = OH_AVCapability_GetName(capability);
                if (codecName != nullptr && codecName[0] != '\0') {
                    dec = OH_VideoDecoder_CreateByName(codecName);
                    OH_LOG_INFO(LOG_APP, "Creating hardware OH_VideoDecoder: %{public}s", codecName);
                }
            }
        }
        if (dec == nullptr) {
            dec = OH_VideoDecoder_CreateByMime(mime);
            OH_LOG_INFO(LOG_APP, "Creating OH_VideoDecoder by mime: %{public}s", mime);
        }
        if (dec == nullptr) {
            OH_LOG_ERROR(LOG_APP, "Failed to create OH_VideoDecoder for %{public}s", mime);
            return nullptr;
        }

        OH_AVCodecCallback cb{};
        cb.onError = &VxAvCodecDecoder::OnCodecErrorCB;
        cb.onStreamChanged = &VxAvCodecDecoder::OnStreamChangedCB;
        cb.onNeedInputBuffer = &VxAvCodecDecoder::OnNeedInputBufferCB;
        cb.onNewOutputBuffer = &VxAvCodecDecoder::OnNewOutputBufferCB;

        int32_t ret = OH_VideoDecoder_RegisterCallback(dec, cb, this);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_RegisterCallback failed: %{public}d", ret);
            OH_VideoDecoder_Destroy(dec);
            return nullptr;
        }

        OH_AVFormat* fmt = OH_AVFormat_Create();
        OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, static_cast<int32_t>(width));
        OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, static_cast<int32_t>(height));
        OH_AVFormat_SetDoubleValue(fmt, OH_MD_KEY_FRAME_RATE, kDefaultTargetFps);

        if (enableLowLatency) {
            OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
        }

        if (includeColorMeta) {
            if (hdrMode == HdrMode::Hdr10 || hdrMode == HdrMode::HdrVivid) {
                if (codec == VideoCodecKind::Hevc) {
                    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PROFILE, HEVC_PROFILE_MAIN_10);
                }
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_COLOR_PRIMARIES, COLOR_PRIMARY_BT2020);
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_TRANSFER_CHARACTERISTICS,
                                        TRANSFER_CHARACTERISTIC_PQ);
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_MATRIX_COEFFICIENTS,
                                        MATRIX_COEFFICIENT_BT2020_NCL);
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_RANGE_FLAG, 0);
#ifdef OH_MD_KEY_VIDEO_IS_HDR_VIVID
                if (hdrMode == HdrMode::HdrVivid) {
                    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_IS_HDR_VIVID, 1);
                }
#endif
                VxXComponentSurface::Instance().ApplyColorSpace(OH_COLORSPACE_BT2020_PQ_LIMIT,
                                                                "BT2020_PQ_LIMIT");
                colorSpaceLabel_ = "BT2020_PQ_LIMIT";
            } else {
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_COLOR_PRIMARIES, COLOR_PRIMARY_BT709);
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_TRANSFER_CHARACTERISTICS,
                                        TRANSFER_CHARACTERISTIC_BT709);
                OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_MATRIX_COEFFICIENTS,
                                        MATRIX_COEFFICIENT_BT709);
                VxXComponentSurface::Instance().ApplyColorSpace(OH_COLORSPACE_BT709_LIMIT, "BT709_LIMIT");
                colorSpaceLabel_ = "BT709_LIMIT";
            }
        } else {
            VxXComponentSurface::Instance().ApplyColorSpace(OH_COLORSPACE_BT709_LIMIT, "BT709_LIMIT");
            colorSpaceLabel_ = "BT709_LIMIT";
        }

        ret = OH_VideoDecoder_Configure(dec, fmt);
        OH_AVFormat_Destroy(fmt);
        if (ret != AV_ERR_OK) {
            OH_LOG_WARN(LOG_APP,
                        "OH_VideoDecoder_Configure failed (%{public}d) [hw=%{public}d ll=%{public}d color=%{public}d]",
                        ret, preferHardware ? 1 : 0, enableLowLatency ? 1 : 0, includeColorMeta ? 1 : 0);
            OH_VideoDecoder_Destroy(dec);
            return nullptr;
        }

        ret = OH_VideoDecoder_SetSurface(dec, window);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_SetSurface failed: %{public}d", ret);
            OH_VideoDecoder_Destroy(dec);
            return nullptr;
        }

        ret = OH_VideoDecoder_Prepare(dec);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_Prepare failed: %{public}d", ret);
            OH_VideoDecoder_Destroy(dec);
            return nullptr;
        }

        ret = OH_VideoDecoder_Start(dec);
        if (ret != AV_ERR_OK) {
            OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder_Start failed: %{public}d", ret);
            OH_VideoDecoder_Destroy(dec);
            return nullptr;
        }

        return dec;
    };

    bool lowLatencySet = true;
    OH_AVCodec* dec = createAndStart(/*preferHardware=*/true, /*enableLowLatency=*/true, /*includeColorMeta=*/true);
    if (dec == nullptr) {
        lowLatencySet = false;
        dec = createAndStart(/*preferHardware=*/true, /*enableLowLatency=*/false, /*includeColorMeta=*/true);
    }
    if (dec == nullptr) {
        lowLatencySet = false;
        dec = createAndStart(/*preferHardware=*/true, /*enableLowLatency=*/false, /*includeColorMeta=*/false);
    }
    if (dec == nullptr) {
        lowLatencySet = false;
        dec = createAndStart(/*preferHardware=*/false, /*enableLowLatency=*/false, /*includeColorMeta=*/false);
    }
    if (dec == nullptr) {
        OH_LOG_ERROR(LOG_APP, "All OH_VideoDecoder creation attempts failed for %{public}s %{public}ux%{public}u",
                     mime, width, height);
        return false;
    }

    decoder_ = dec;
    configuredCodec_ = codec;
    configuredHdrMode_ = hdrMode;
    configuredWidth_ = width;
    configuredHeight_ = height;
    lowLatencyEnabled_ = lowLatencySet;
    needReconfigure_.store(false, std::memory_order_release);

    OH_LOG_INFO(LOG_APP,
                "OH_VideoDecoder started: %{public}s %{public}ux%{public}u hdr=%{public}s lowLatency=%{public}d",
                CodecLabel(codec), width, height, HdrModeLabel(hdrMode), lowLatencySet ? 1 : 0);
    return true;
}

void VxAvCodecDecoder::TeardownDecoderLocked() {
    if (decoder_ != nullptr) {
        OH_VideoDecoder_Stop(decoder_);
        OH_VideoDecoder_Destroy(decoder_);
        decoder_ = nullptr;
    }
    configuredCodec_ = VideoCodecKind::None;
    configuredWidth_ = 0;
    configuredHeight_ = 0;
    lowLatencyEnabled_ = false;
    inputSlots_.clear();
}

void VxAvCodecDecoder::FeederLoop() {
    while (running_.load(std::memory_order_acquire)) {
        EncodedFrame frame;
        InputSlot slot{};
        OH_AVCodec* activeDecoder = nullptr;
        std::vector<uint8_t> cuvaMetadata;

        {
            std::unique_lock<std::mutex> lock(stateMutex_);
            queueCv_.wait(lock, [this]() {
                if (!running_.load(std::memory_order_acquire)) {
                    return true;
                }
                if (surfaceWindow_ == nullptr || frameQueue_.empty()) {
                    return false;
                }
                if (decoder_ == nullptr || needReconfigure_.load(std::memory_order_acquire)) {
                    return true;
                }
                return !inputSlots_.empty();
            });

            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            if (surfaceWindow_ == nullptr || frameQueue_.empty()) {
                continue;
            }

            const EncodedFrame& next = frameQueue_.front();

            // HarmonyOS NEXT hardware OH_VideoDecoder targets 4:2:0 (NV12 / P010) surfaces.
            // If a remote host unexpectedly transmits a YUV 4:4:4 frame, drop it safely without
            // feeding an unsupported profile into VDEC and trigger a rate-limited 4:2:0 reconfigure.
            if ((next.flags & VX_FRAME_YUV444) != 0) {
                const uint32_t frameW = next.width;
                const uint32_t frameH = next.height;
                frameQueue_.pop_front();
                waitingForKeyframe_.store(true, std::memory_order_release);
                lock.unlock();

                yuv444ClampedCount_.fetch_add(1, std::memory_order_relaxed);
                const auto now = std::chrono::steady_clock::now();
                if (lastYuv444FallbackAt_.time_since_epoch().count() == 0 ||
                    now - lastYuv444FallbackAt_ >= std::chrono::milliseconds(500)) {
                    lastYuv444FallbackAt_ = now;
                    OH_LOG_WARN(LOG_APP,
                                "Intercepted unsupported YUV 4:4:4 frame (%{public}ux%{public}u) — "
                                "requesting 4:2:0 fallback + IDR keyframe",
                                frameW, frameH);
                    VxEngine* eng = engine_.load(std::memory_order_acquire);
                    if (eng != nullptr) {
                        VxTelemetrySnapshot snap{};
                        if (vx_engine_get_telemetry(eng, &snap) == VX_OK) {
                            const uint32_t reqW = snap.remote_width > 0 ? snap.remote_width : frameW;
                            const uint32_t reqH = snap.remote_height > 0 ? snap.remote_height : frameH;
                            const uint32_t reqHz = snap.remote_hz > 0 ? snap.remote_hz : 60;
                            vx_client_configure_display(
                                eng, snap.active_monitor, reqW, reqH, reqHz,
                                snap.virtual_display_on, snap.privacy_blank_on,
                                /*yuv444=*/false, snap.hdr_on);
                        }
                        vx_client_request_keyframe(eng);
                    }
                }
                continue;
            }

            const VideoCodecKind codec = CodecFromFlags(next.flags);
            const bool isKey = (next.flags & VX_FRAME_KEYFRAME) != 0;

            HdrMode hdrMode = HdrMode::Sdr;
            if ((next.flags & VX_FRAME_HDR_VIVID) != 0) {
                hdrMode = HdrMode::HdrVivid;
            } else if ((next.flags & VX_FRAME_HDR10) != 0) {
                hdrMode = HdrMode::Hdr10;
            }
            if (ExtractHdrVividMetadata(codec, next.payload.data(), next.payload.size(),
                                        cuvaMetadata)) {
                hdrMode = HdrMode::HdrVivid;
            }

            const bool formatChanged =
                (decoder_ == nullptr) || needReconfigure_.load(std::memory_order_acquire) ||
                (codec != configuredCodec_) || (next.width != configuredWidth_) ||
                (next.height != configuredHeight_) || (hdrMode != configuredHdrMode_);

            if (formatChanged) {
                if (!isKey && waitingForKeyframe_.load(std::memory_order_acquire)) {
                    // Drop delta frames until first IDR keyframe arrives after surface/format change.
                    frameQueue_.pop_front();
                    continue;
                }
                OHNativeWindow* winCopy = surfaceWindow_;
                OH_NativeWindow_NativeObjectReference(winCopy);
                const uint32_t targetW = next.width;
                const uint32_t targetH = next.height;
                lock.unlock();

                std::lock_guard<std::mutex> codecLock(codecMutex_);
                const bool ok = ConfigureDecoderLocked(codec, targetW, targetH, hdrMode, winCopy);
                OH_NativeWindow_NativeObjectUnreference(winCopy);
                if (!ok) {
                    std::lock_guard<std::mutex> relock(stateMutex_);
                    if (!frameQueue_.empty()) {
                        frameQueue_.pop_front();
                    }
                }
                // Wait for AVCodec to supply our first input buffer slot.
                continue;
            }

            if (waitingForKeyframe_.load(std::memory_order_acquire)) {
                if (!isKey) {
                    frameQueue_.pop_front();
                    continue;
                }
                waitingForKeyframe_.store(false, std::memory_order_release);
            }

            if (inputSlots_.empty()) {
                continue;
            }

            frame = std::move(frameQueue_.front());
            frameQueue_.pop_front();
            slot = inputSlots_.front();
            inputSlots_.pop_front();
        }

        if (!cuvaMetadata.empty()) {
            VxXComponentSurface::Instance().ApplyHdrVividMetadata(cuvaMetadata.data(),
                                                                  cuvaMetadata.size());
        }

        std::lock_guard<std::mutex> codecLock(codecMutex_);
        activeDecoder = decoder_;
        if (activeDecoder == nullptr || slot.buffer == nullptr) {
            continue;
        }

        uint8_t* dstAddr = OH_AVBuffer_GetAddr(slot.buffer);
        const int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
        if (dstAddr == nullptr || capacity < static_cast<int32_t>(frame.payload.size())) {
            OH_LOG_WARN(LOG_APP, "AVBuffer capacity %{public}d too small for frame %{public}zu",
                        capacity, frame.payload.size());
            continue;
        }

        std::memcpy(dstAddr, frame.payload.data(), frame.payload.size());

        OH_AVCodecBufferAttr attr{};
        attr.pts = static_cast<int64_t>(frame.ptsUs);
        attr.size = static_cast<int32_t>(frame.payload.size());
        attr.offset = 0;
        attr.flags = ((frame.flags & VX_FRAME_KEYFRAME) != 0) ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME
                                                              : AVCODEC_BUFFER_FLAGS_NONE;

        OH_AVBuffer_SetBufferAttr(slot.buffer, &attr);

        {
            std::lock_guard<std::mutex> ptsLock(ptsMutex_);
            if (submitTimestamps_.size() > 64) {
                submitTimestamps_.clear();
            }
            submitTimestamps_[attr.pts] = frame.receivedAt;
        }

        const int32_t pushRet = OH_VideoDecoder_PushInputBuffer(activeDecoder, slot.index);
        if (pushRet != AV_ERR_OK) {
            OH_LOG_WARN(LOG_APP, "OH_VideoDecoder_PushInputBuffer failed: %{public}d", pushRet);
            needReconfigure_.store(true, std::memory_order_release);
            waitingForKeyframe_.store(true, std::memory_order_release);
            VxEngine* eng = engine_.load(std::memory_order_acquire);
            if (eng != nullptr) {
                vx_client_request_keyframe(eng);
            }
        }
    }
}

void VxAvCodecDecoder::OnCodecErrorCB(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    (void)codec;
    if (userData != nullptr) {
        static_cast<VxAvCodecDecoder*>(userData)->HandleCodecError(errorCode);
    }
}

void VxAvCodecDecoder::OnStreamChangedCB(OH_AVCodec* codec, OH_AVFormat* format, void* userData) {
    (void)codec;
    if (userData != nullptr) {
        static_cast<VxAvCodecDecoder*>(userData)->HandleStreamChanged(format);
    }
}

void VxAvCodecDecoder::OnNeedInputBufferCB(OH_AVCodec* codec, uint32_t index,
                                           OH_AVBuffer* buffer, void* userData) {
    (void)codec;
    if (userData != nullptr) {
        static_cast<VxAvCodecDecoder*>(userData)->HandleNeedInputBuffer(index, buffer);
    }
}

void VxAvCodecDecoder::OnNewOutputBufferCB(OH_AVCodec* codec, uint32_t index,
                                           OH_AVBuffer* buffer, void* userData) {
    if (userData != nullptr) {
        static_cast<VxAvCodecDecoder*>(userData)->HandleNewOutputBuffer(codec, index, buffer);
    }
}

void VxAvCodecDecoder::HandleCodecError(int32_t errorCode) {
    OH_LOG_ERROR(LOG_APP, "OH_VideoDecoder runtime error %{public}d — scheduling recovery",
                 errorCode);
    needReconfigure_.store(true, std::memory_order_release);
    waitingForKeyframe_.store(true, std::memory_order_release);
    queueCv_.notify_all();

    VxEngine* eng = engine_.load(std::memory_order_acquire);
    if (eng != nullptr) {
        vx_client_request_keyframe(eng);
    }
}

void VxAvCodecDecoder::HandleStreamChanged(OH_AVFormat* format) {
    if (format == nullptr) {
        return;
    }
    int32_t w = 0;
    int32_t h = 0;
    OH_AVFormat_GetIntValue(format, OH_MD_KEY_WIDTH, &w);
    OH_AVFormat_GetIntValue(format, OH_MD_KEY_HEIGHT, &h);
    OH_LOG_INFO(LOG_APP, "OH_VideoDecoder output stream format changed: %{public}dx%{public}d",
                w, h);
}

void VxAvCodecDecoder::HandleNeedInputBuffer(uint32_t index, OH_AVBuffer* buffer) {
    if (buffer == nullptr) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        inputSlots_.push_back(InputSlot{index, buffer});
    }
    queueCv_.notify_one();
}

void VxAvCodecDecoder::HandleNewOutputBuffer(OH_AVCodec* codec, uint32_t index,
                                             OH_AVBuffer* buffer) {
    if (codec == nullptr) {
        return;
    }

    int64_t ptsUs = 0;
    if (buffer != nullptr) {
        OH_AVCodecBufferAttr attr{};
        if (OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK) {
            ptsUs = attr.pts;
        }
    }

    // Render immediately zero-copy straight to XComponent's OHNativeWindow.
    const int32_t ret = OH_VideoDecoder_RenderOutputBuffer(codec, index);
    if (ret != AV_ERR_OK) {
        OH_LOG_WARN(LOG_APP, "OH_VideoDecoder_RenderOutputBuffer failed: %{public}d", ret);
        OH_VideoDecoder_FreeOutputBuffer(codec, index);
        return;
    }

    decodedFrames_.fetch_add(1, std::memory_order_relaxed);

    // Measure genuine glass-to-surface hardware decode latency and report to Rust telemetry.
    float decodeMs = 0.0f;
    bool hasSample = false;
    {
        std::lock_guard<std::mutex> ptsLock(ptsMutex_);
        auto it = submitTimestamps_.find(ptsUs);
        if (it != submitTimestamps_.end()) {
            const auto elapsedUs = std::chrono::duration_cast<std::chrono::microseconds>(
                                       std::chrono::steady_clock::now() - it->second)
                                       .count();
            decodeMs = static_cast<float>(elapsedUs) / 1000.0f;
            submitTimestamps_.erase(it);
            hasSample = true;
        }
    }

    if (hasSample && decodeMs >= 0.0f && decodeMs < 500.0f) {
        lastDecodeLatencyMs_.store(decodeMs, std::memory_order_release);
        VxEngine* eng = engine_.load(std::memory_order_acquire);
        if (eng != nullptr) {
            vx_client_report_decode_latency(eng, decodeMs);
        }
    }
}

} // namespace velox::ohos
