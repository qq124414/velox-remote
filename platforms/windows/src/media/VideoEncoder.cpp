#include "media/VideoEncoder.h"

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#include <d3d11_1.h>
#include <mfapi.h>
#include <mferror.h>

#include <algorithm>
#include <cstring>

namespace velox::media {

namespace {

// ---------------------------------------------------------------------------
// NVIDIA NVENC SDK v12.0 Binary-Compatible ABI Declarations (Zero-Header Build)
// Dynamically loaded at runtime via LoadLibraryW(L"nvEncodeAPI64.dll").
// ---------------------------------------------------------------------------
#if __has_include(<nvEncodeAPI.h>)
#include <nvEncodeAPI.h>
#else

#define NVENCAPI __stdcall
using NVENCSTATUS = int32_t;
constexpr NVENCSTATUS NV_ENC_SUCCESS = 0;

constexpr uint32_t kNvEncApiMajor = 12;
constexpr uint32_t kNvEncApiMinor = 0;
constexpr uint32_t kNvEncApiVersion = kNvEncApiMajor | (kNvEncApiMinor << 24);
constexpr uint32_t NvEncStructVersion(uint32_t ver) noexcept {
    return kNvEncApiVersion | (ver << 16) | (0x7u << 28);
}

constexpr uint32_t NVENC_INFINITE_GOPLENGTH = 0xFFFFFFFFu;
constexpr uint32_t NV_ENC_DEVICE_TYPE_DIRECTX = 0x0;
constexpr uint32_t NV_ENC_INPUT_RESOURCE_TYPE_DIRECTX = 0x0;
constexpr uint32_t NV_ENC_BUFFER_FORMAT_NV12 = 0x00000001;
constexpr uint32_t NV_ENC_BUFFER_FORMAT_YUV444 = 0x00000100;
constexpr uint32_t NV_ENC_BUFFER_FORMAT_YUV420_10BIT = 0x00001000;
constexpr uint32_t NV_ENC_BUFFER_FORMAT_ARGB = 0x01000000;
constexpr uint32_t NV_ENC_BUFFER_FORMAT_ABGR10 = 0x08000000;
constexpr uint32_t NV_ENC_PIC_STRUCT_FRAME = 0x01;
constexpr uint32_t NV_ENC_PIC_TYPE_IDR = 0x03;
constexpr uint32_t NV_ENC_PIC_FLAG_FORCEIDR = 0x02;
constexpr uint32_t NV_ENC_PIC_FLAG_OUTPUT_SPSPPS = 0x04;
constexpr uint32_t NV_ENC_PARAMS_RC_CBR = 0x02;
constexpr uint32_t NV_ENC_TUNING_INFO_ULTRA_LOW_LATENCY = 3;
constexpr uint32_t NV_ENC_MULTI_PASS_DISABLED = 0;

static constexpr GUID kNvEncCodecH264Guid = {
    0x6bc82762, 0x4e63, 0x4ca4, {0xaa, 0x85, 0x1e, 0x50, 0xf3, 0x21, 0xf6, 0xbf}};
static constexpr GUID kNvEncCodecHevcGuid = {
    0x790cdc88, 0x4522, 0x4d7b, {0x94, 0x25, 0xbd, 0xa9, 0x97, 0x5f, 0x76, 0x03}};
static constexpr GUID kNvEncCodecAv1Guid = {
    0x0a352289, 0x0aa7, 0x4759, {0x86, 0x2d, 0x5d, 0x15, 0xcd, 0x16, 0xd2, 0x54}};
static constexpr GUID kNvEncPresetP1Guid = {
    0xfc0a8d3e, 0x45f8, 0x4cf8, {0x80, 0xc7, 0x29, 0x88, 0x71, 0x59, 0x0e, 0xbf}};
static constexpr GUID kNvEncHevcProfileMainGuid = {
    0xb514c39a, 0xb55b, 0x40fa, {0x87, 0x8f, 0xf1, 0x25, 0x3b, 0x4d, 0xfd, 0xec}};
static constexpr GUID kNvEncHevcProfileMain10Guid = {
    0xfa4d2b6c, 0x3a5b, 0x411a, {0x80, 0x18, 0x0a, 0x3f, 0x5e, 0x3c, 0x9b, 0x55}};
static constexpr GUID kNvEncHevcProfileFrextGuid = {
    0x51ec32b5, 0x1b4c, 0x453c, {0x9c, 0xbd, 0xb6, 0x16, 0xbd, 0x62, 0x13, 0x41}};
static constexpr GUID kNvEncAv1ProfileMainGuid = {
    0x5f2a39f5, 0xf14e, 0x4f95, {0x9a, 0x9e, 0xb7, 0x6d, 0x56, 0x8f, 0xcf, 0x97}};
static constexpr GUID kNvEncH264ProfileHighGuid = {
    0xe7cbc309, 0x4f7a, 0x4b89, {0xaf, 0x2a, 0xd5, 0x37, 0xc9, 0x2b, 0xe3, 0x10}};
static constexpr GUID kNvEncH264ProfileHigh444Guid = {
    0x7ac663cb, 0xa598, 0x4960, {0xb8, 0x44, 0x33, 0x9b, 0x26, 0x1a, 0x7d, 0x52}};

struct NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS {
    uint32_t version;
    uint32_t deviceType;
    void* device;
    void* reserved;
    uint32_t apiVersion;
    uint32_t reserved1[253];
    void* reserved2[64];
};

struct NV_ENC_QP {
    uint32_t qpInterP;
    uint32_t qpInterB;
    uint32_t qpIntra;
};

struct NV_ENC_RC_PARAMS {
    uint32_t version;
    uint32_t rateControlMode;
    NV_ENC_QP constQP;
    uint32_t averageBitRate;
    uint32_t maxBitRate;
    uint32_t vbvBufferSize;
    uint32_t vbvInitialDelay;
    uint32_t enableMinQP : 1;
    uint32_t enableMaxQP : 1;
    uint32_t enableInitialRCQP : 1;
    uint32_t enableAQ : 1;
    uint32_t reservedBitField1 : 1;
    uint32_t enableLookahead : 1;
    uint32_t disableIadapt : 1;
    uint32_t disableBadapt : 1;
    uint32_t enableTemporalAQ : 1;
    uint32_t zeroReorderDelay : 1;
    uint32_t enableNonRefP : 1;
    uint32_t strictGOPTarget : 1;
    uint32_t aqStrength : 4;
    uint32_t reservedBitFields : 16;
    NV_ENC_QP minQP;
    NV_ENC_QP maxQP;
    NV_ENC_QP initialRCQP;
    uint32_t temporallayerIdxMask;
    uint8_t temporalLayerQP[8];
    uint8_t targetQuality;
    uint8_t targetQualityLSB;
    uint16_t lookaheadDepth;
    uint8_t lowDelayKeyFrameScale;
    uint8_t yDcQPIndexOffset;
    uint8_t uDcQPIndexOffset;
    uint8_t vDcQPIndexOffset;
    uint32_t qpMapMode;
    uint32_t multiPass;
    uint32_t alphaLayerBitrateRatio;
    int8_t cbQPIndexOffset;
    int8_t crQPIndexOffset;
    uint16_t reserved2;
    uint32_t reserved[4];
};

struct NV_ENC_CONFIG_HEVC_VUI_PARAMETERS {
    uint32_t overscanInfoPresentFlag;
    uint32_t overscanInfo;
    uint32_t videoSignalTypePresentFlag;
    uint32_t videoFormat;
    uint32_t videoFullRangeFlag;
    uint32_t colourDescriptionPresentFlag;
    uint32_t colourPrimaries;
    uint32_t transferCharacteristics;
    uint32_t colourMatrix;
    uint32_t chromaSampleLocationFlag;
    uint32_t chromaSampleLocationTop;
    uint32_t chromaSampleLocationBot;
    uint32_t bitstreamRestrictionFlag;
    uint32_t reserved[15];
};

struct NV_ENC_CONFIG_HEVC {
    uint32_t level;
    uint32_t tier;
    uint32_t minCUSize;
    uint32_t maxCUSize;
    uint32_t useConstrainedIntraPred : 1;
    uint32_t disableDeblockAcrossSliceBoundary : 1;
    uint32_t outputBufferingPeriodSEI : 1;
    uint32_t outputPictureTimingSEI : 1;
    uint32_t outputAUD : 1;
    uint32_t enableLTR : 1;
    uint32_t disableSPSPPS : 1;
    uint32_t repeatSPSPPS : 1;
    uint32_t enableIntraRefresh : 1;
    uint32_t chromaFormatIDC : 2;
    uint32_t pixelBitDepthMinus8 : 3;
    uint32_t enableFillerDataInsertion : 1;
    uint32_t enableConstrainedEncoding : 1;
    uint32_t enableAlphaLayerEncoding : 1;
    uint32_t singleSliceIntraRefresh : 1;
    uint32_t outputRecoveryPointSEI : 1;
    uint32_t outputTimeCodeSEI : 1;
    uint32_t reserved : 12;
    uint32_t idrPeriod;
    uint32_t intraRefreshPeriod;
    uint32_t intraRefreshCnt;
    uint32_t maxNumRefFramesInDPB;
    uint32_t ltrNumFrames;
    uint32_t vpsId;
    uint32_t spsId;
    uint32_t ppsId;
    uint32_t sliceMode;
    uint32_t sliceModeData;
    uint32_t maxTemporalLayersMinus1;
    NV_ENC_CONFIG_HEVC_VUI_PARAMETERS hevcVUIParameters;
    uint32_t ltrTrustMode;
    uint32_t useBFramesAsRef;
    uint32_t numRefL0;
    uint32_t numRefL1;
    uint32_t reserved1[214];
    void* reserved2[64];
};

struct NV_ENC_CONFIG_AV1 {
    uint32_t level;
    uint32_t tier;
    uint32_t minPartSize;
    uint32_t maxPartSize;
    uint32_t outputAnnexBFormat : 1;
    uint32_t enableTimingInfo : 1;
    uint32_t enableDecoderModelInfo : 1;
    uint32_t enableFrameIdNumbers : 1;
    uint32_t disableSeqHdr : 1;
    uint32_t repeatSeqHdr : 1;
    uint32_t enableIntraRefresh : 1;
    uint32_t chromaFormatIDC : 2;
    uint32_t enableBitstreamPadding : 1;
    uint32_t enableCustomTileConfig : 1;
    uint32_t enableFilmGrainParams : 1;
    uint32_t inputPixelBitDepthMinus8 : 3;
    uint32_t pixelBitDepthMinus8 : 3;
    uint32_t reserved : 14;
    uint32_t idrPeriod;
    uint32_t intraRefreshPeriod;
    uint32_t intraRefreshCnt;
    uint32_t maxNumRefFramesInDPB;
    uint32_t numTileColumns;
    uint32_t numTileRows;
    uint32_t colorPrimaries;
    uint32_t transferCharacteristics;
    uint32_t matrixCoefficients;
    uint32_t colorRange;
    uint32_t chromaSamplePosition;
    uint32_t reserved1[235];
    void* reserved2[64];
};

union NV_ENC_CODEC_CONFIG {
    NV_ENC_CONFIG_HEVC hevcConfig;
    NV_ENC_CONFIG_AV1 av1Config;
    uint32_t reserved[320];
};

struct NV_ENC_CONFIG {
    uint32_t version;
    GUID profileGUID;
    uint32_t gopLength;
    int32_t frameIntervalP;
    uint32_t monoChromeEncoding;
    uint32_t frameFieldMode;
    uint32_t mvPrecision;
    NV_ENC_RC_PARAMS rcParams;
    NV_ENC_CODEC_CONFIG encodeCodecConfig;
    uint32_t reserved[278];
    void* reserved2[64];
};

struct NV_ENC_PRESET_CONFIG {
    uint32_t version;
    NV_ENC_CONFIG presetCfg;
    uint32_t reserved1[255];
    void* reserved2[64];
};

struct NV_ENC_INITIALIZE_PARAMS {
    uint32_t version;
    GUID encodeGUID;
    GUID presetGUID;
    uint32_t encodeWidth;
    uint32_t encodeHeight;
    uint32_t darWidth;
    uint32_t darHeight;
    uint32_t frameRateNum;
    uint32_t frameRateDen;
    uint32_t enableEncodeAsync;
    uint32_t enablePTD;
    uint32_t reportSliceOffsets : 1;
    uint32_t enableSubFrameWrite : 1;
    uint32_t enableExternalMEHints : 1;
    uint32_t enableMEOnlyMode : 1;
    uint32_t enableWeightedPrediction : 1;
    uint32_t splitEncodeMode : 4;
    uint32_t enableOutputInVidmem : 1;
    uint32_t enableReconFrameOutput : 1;
    uint32_t enableOutputStats : 1;
    uint32_t enableUniDirectionalB : 1;
    uint32_t reservedBitFields : 19;
    uint32_t privDataSize;
    uint32_t reserved;
    void* privData;
    NV_ENC_CONFIG* encodeConfig;
    uint32_t maxEncodeWidth;
    uint32_t maxEncodeHeight;
    uint32_t maxMEHintCountsPerBlock[2];
    uint32_t tuningInfo;
    uint32_t bufferFormat;
    uint32_t numStateBuffers;
    uint32_t outputStatsLevel;
    uint32_t reserved1[284];
    void* reserved2[64];
};

struct NV_ENC_RECONFIGURE_PARAMS {
    uint32_t version;
    NV_ENC_INITIALIZE_PARAMS reInitEncodeParams;
    uint32_t resetEncoder : 1;
    uint32_t forceIDR : 1;
    uint32_t reserved : 30;
};

struct NV_ENC_CREATE_BITSTREAM_BUFFER {
    uint32_t version;
    uint32_t size;
    uint32_t memoryHeap;
    uint32_t reserved;
    void* bitstreamBuffer;
    void* bitstreamBufferPtr;
    uint32_t reserved1[58];
    void* reserved2[64];
};

struct NV_ENC_LOCK_BITSTREAM {
    uint32_t version;
    uint32_t doNotWait : 1;
    uint32_t ltrFrame : 1;
    uint32_t getRCStats : 1;
    uint32_t reservedBitFields : 29;
    void* outputBitstream;
    uint32_t* sliceOffsets;
    uint32_t frameIdx;
    uint32_t hwEncodeStatus;
    uint32_t numSlices;
    uint32_t bitstreamSizeInBytes;
    uint64_t outputTimeStamp;
    uint64_t outputDuration;
    void* bitstreamBufferPtr;
    uint32_t pictureType;
    uint32_t pictureStruct;
    uint32_t frameAvgQP;
    uint32_t frameSatd;
    uint32_t ltrFrameIdx;
    uint32_t ltrFrameBitmap;
    uint32_t temporalId;
    uint32_t reserved[12];
    uint32_t intraMBCount;
    uint32_t interMBCount;
    int32_t averageMVX;
    int32_t averageMVY;
    uint32_t reserved1[218];
    void* reserved2[64];
};

struct NV_ENC_REGISTER_RESOURCE {
    uint32_t version;
    uint32_t resourceType;
    uint32_t width;
    uint32_t height;
    uint32_t pitch;
    uint32_t subResourceIndex;
    void* resourceToRegister;
    void* registeredResource;
    uint32_t bufferFormat;
    uint32_t bufferUsage;
    void* pInputFencePoint;
    void* pChromaOffset;
    uint32_t reserved1[247];
    void* reserved2[62];
};

struct NV_ENC_MAP_INPUT_RESOURCE {
    uint32_t version;
    uint32_t subResourceIndex;
    void* inputResource;
    void* registeredResource;
    void* mappedResource;
    uint32_t mappedBufferFmt;
    uint32_t reserved1[251];
    void* reserved2[63];
};

struct NV_ENC_PIC_PARAMS {
    uint32_t version;
    uint32_t inputWidth;
    uint32_t inputHeight;
    uint32_t inputPitch;
    uint32_t encodePicFlags;
    uint32_t frameIdx;
    uint64_t inputTimeStamp;
    uint64_t inputDuration;
    void* inputBuffer;
    void* outputBitstream;
    void* completionEvent;
    uint32_t bufferFmt;
    uint32_t pictureStruct;
    uint32_t pictureType;
    uint32_t codecPicParams[256];
    uint32_t meHintCountsPerBlock[2];
    void* meExternalHints;
    uint32_t reserved1[6];
    void* reserved2[2];
    int8_t* qpDeltaMap;
    uint32_t qpDeltaMapSize;
    uint32_t reservedBitFields;
    uint16_t meHintRefPicDist[2];
    uint32_t reserved4;
    void* alphaBuffer;
    uint32_t reserved3[284];
    void* reserved5[58];
};

struct NV_ENCODE_API_FUNCTION_LIST {
    uint32_t version;
    uint32_t reserved;
    void* nvEncOpenEncodeSession;
    void* nvEncGetEncodeGUIDCount;
    void* nvEncGetEncodeProfileGUIDCount;
    void* nvEncGetEncodeProfileGUIDs;
    void* nvEncGetEncodeGUIDs;
    void* nvEncGetInputFormatCount;
    void* nvEncGetInputFormats;
    void* nvEncGetEncodeCaps;
    void* nvEncGetEncodePresetCount;
    void* nvEncGetEncodePresetGUIDs;
    void* nvEncGetEncodePresetConfig;
    NVENCSTATUS(NVENCAPI* nvEncInitializeEncoder)(void* encoder, NV_ENC_INITIALIZE_PARAMS* createEncodeParams);
    void* nvEncCreateInputBuffer;
    void* nvEncDestroyInputBuffer;
    NVENCSTATUS(NVENCAPI* nvEncCreateBitstreamBuffer)(void* encoder, NV_ENC_CREATE_BITSTREAM_BUFFER* createBuf);
    NVENCSTATUS(NVENCAPI* nvEncDestroyBitstreamBuffer)(void* encoder, void* bitstreamBuffer);
    NVENCSTATUS(NVENCAPI* nvEncEncodePicture)(void* encoder, NV_ENC_PIC_PARAMS* encodePicParams);
    NVENCSTATUS(NVENCAPI* nvEncLockBitstream)(void* encoder, NV_ENC_LOCK_BITSTREAM* lockBitstreamBufferParams);
    NVENCSTATUS(NVENCAPI* nvEncUnlockBitstream)(void* encoder, void* bitstreamBuffer);
    void* nvEncLockInputBuffer;
    void* nvEncUnlockInputBuffer;
    void* nvEncGetEncodeStats;
    void* nvEncGetSequenceParams;
    void* nvEncRegisterAsyncEvent;
    void* nvEncUnregisterAsyncEvent;
    NVENCSTATUS(NVENCAPI* nvEncMapInputResource)(void* encoder, NV_ENC_MAP_INPUT_RESOURCE* mapInputResParams);
    NVENCSTATUS(NVENCAPI* nvEncUnmapInputResource)(void* encoder, void* mappedInputBuffer);
    NVENCSTATUS(NVENCAPI* nvEncDestroyEncoder)(void* encoder);
    void* nvEncInvalidateRefFrames;
    NVENCSTATUS(NVENCAPI* nvEncOpenEncodeSessionEx)(NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS* openSessionExParams,
                                                    void** encoder);
    NVENCSTATUS(NVENCAPI* nvEncRegisterResource)(void* encoder, NV_ENC_REGISTER_RESOURCE* registerResParams);
    NVENCSTATUS(NVENCAPI* nvEncUnregisterResource)(void* encoder, void* registeredResource);
    NVENCSTATUS(NVENCAPI* nvEncReconfigureEncoder)(void* encoder, NV_ENC_RECONFIGURE_PARAMS* reInitEncodeParams);
    void* reserved1;
    void* nvEncCreateMVBuffer;
    void* nvEncDestroyMVBuffer;
    void* nvEncRunMotionEstimationOnly;
    void* nvEncGetLastErrorString;
    void* nvEncSetIOCudaStreams;
    NVENCSTATUS(NVENCAPI* nvEncGetEncodePresetConfigEx)(void* encoder, GUID encodeGUID, GUID presetGUID,
                                                        uint32_t tuningInfo, NV_ENC_PRESET_CONFIG* presetConfig);
    void* nvEncGetSequenceParamEx;
    void* reserved2[279];
};

using PFN_NvEncodeAPICreateInstance = NVENCSTATUS(NVENCAPI*)(NV_ENCODE_API_FUNCTION_LIST*);
using PFN_NvEncodeAPIGetMaxSupportedVersion = NVENCSTATUS(NVENCAPI*)(uint32_t*);

#endif // __has_include(<nvEncodeAPI.h>)

constexpr GUID kVeloxVideoFormatAV1 = {
    0x31305641, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};

GUID CodecToMfSubtype(VideoCodec codec) noexcept {
    switch (codec) {
        case VideoCodec::AV1:
            return kVeloxVideoFormatAV1;
        case VideoCodec::H264:
            return MFVideoFormat_H264;
        case VideoCodec::HEVC:
        default:
            return MFVideoFormat_HEVC;
    }
}

bool ProbeHardwareMfEncoder(GUID subtype) {
    MFT_REGISTER_TYPE_INFO out_info{MFMediaType_Video, subtype};
    IMFActivate** raw_activates = nullptr;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER, nullptr,
                           &out_info, &raw_activates, &count);
    if (FAILED(hr) || !raw_activates) {
        return false;
    }
    for (UINT32 i = 0; i < count; ++i) {
        wil::com_ptr<IMFActivate> guard;
        guard.attach(raw_activates[i]);
    }
    CoTaskMemFree(raw_activates);
    return count > 0;
}

// Emits an Annex-B HEVC PREFIX_SEI_NUT (type 39) containing Mastering Display Colour Volume
// (SEI 137: BT.2020 primaries, D65 white, 1000/0.0001 nits) + Content Light Level Info (SEI 144: 1000/400 nits)
// so downstream HDR10 decoders lock onto exact PQ mastering metadata from the first IDR frame.
void PrependHevcHdr10MasteringSei(std::vector<uint8_t>& annexb_data) {
    // Raw RBSP for PREFIX_SEI_NUT:
    // - SEI type 137 (0x89), size 24 (0x18): G(8500,39850), B(6550,2300), R(35400,14600), W(15635,16450),
    //   MaxLum 10,000,000 (0x00989680), MinLum 1 (0x00000001)
    // - SEI type 144 (0x90), size 4 (0x04): MaxCLL 1000 (0x03E8), MaxFALL 400 (0x0190)
    // - RBSP trailing bits: 0x80
    static constexpr uint8_t kHdr10SeiRbsp[] = {
        0x89, 0x18,
        0x21, 0x34, 0x9B, 0xAA, // Green (8500, 39850)
        0x19, 0x96, 0x08, 0xFC, // Blue  (6550, 2300)
        0x8A, 0x48, 0x39, 0x08, // Red   (35400, 14600)
        0x3D, 0x13, 0x40, 0x42, // White (15635, 16450)
        0x00, 0x98, 0x96, 0x80, // Max mastering luminance: 1000 cd/m^2 (in 0.0001 units)
        0x00, 0x00, 0x00, 0x01, // Min mastering luminance: 0.0001 cd/m^2
        0x90, 0x04,
        0x03, 0xE8, // MaxCLL: 1000 nits
        0x01, 0x90, // MaxFALL: 400 nits
        0x80        // rbsp_trailing_bits
    };

    std::vector<uint8_t> sei_nal;
    sei_nal.reserve(sizeof(kHdr10SeiRbsp) + 12);
    // Start code + HEVC NAL header for PREFIX_SEI_NUT (nal_unit_type = 39 -> (39<<1)=0x4E, nuh_temporal_id_plus1=1)
    sei_nal.push_back(0x00);
    sei_nal.push_back(0x00);
    sei_nal.push_back(0x00);
    sei_nal.push_back(0x01);
    sei_nal.push_back(0x4E);
    sei_nal.push_back(0x01);

    int zero_run = 0;
    for (uint8_t b : kHdr10SeiRbsp) {
        if (zero_run >= 2 && b <= 0x03) {
            sei_nal.push_back(0x03); // Emulation prevention byte
            zero_run = 0;
        }
        sei_nal.push_back(b);
        zero_run = (b == 0x00) ? (zero_run + 1) : 0;
    }

    annexb_data.insert(annexb_data.begin(), sei_nal.begin(), sei_nal.end());
}

std::string WideToUtf8(const wchar_t* wstr) {
    if (!wstr || !*wstr) return {};
    const int needed = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return {};
    std::string out(static_cast<size_t>(needed - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr, -1, out.data(), needed, nullptr, nullptr);
    return out;
}

} // namespace

struct VideoEncoder::NvencState {
    wil::unique_hmodule dll;
    NV_ENCODE_API_FUNCTION_LIST fn{};
    void* session = nullptr;
    void* bitstream_buf = nullptr;
    void* registered_resource = nullptr;
    ID3D11Texture2D* registered_texture_key = nullptr;
    NV_ENC_INITIALIZE_PARAMS init_params{};
    NV_ENC_CONFIG enc_config{};
    uint32_t nv_buffer_format = NV_ENC_BUFFER_FORMAT_NV12;
    DXGI_FORMAT dxgi_input_format = DXGI_FORMAT_NV12;
};

VideoEncoder::VideoEncoder() = default;

VideoEncoder::~VideoEncoder() {
    Shutdown();
}

double VideoEncoder::NowMs() noexcept {
    LARGE_INTEGER freq{};
    LARGE_INTEGER counter{};
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&counter);
    if (freq.QuadPart <= 0) return 0.0;
    return (static_cast<double>(counter.QuadPart) * 1000.0) / static_cast<double>(freq.QuadPart);
}

EncoderDiagnostics VideoEncoder::ProbeDiagnostics() {
    EncoderDiagnostics diag{};

    // Query primary non-software GPU adapter name
    wil::com_ptr<IDXGIFactory6> factory;
    if (SUCCEEDED(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)))) {
        wil::com_ptr<IDXGIAdapter1> adapter;
        if (SUCCEEDED(factory->EnumAdapters1(0, &adapter))) {
            DXGI_ADAPTER_DESC1 desc{};
            if (SUCCEEDED(adapter->GetDesc1(&desc))) {
                diag.gpu_adapter_name = WideToUtf8(desc.Description);
            }
        }
    }

    // Probe nvEncodeAPI64.dll presence and API creation
    wil::unique_hmodule nv_dll(LoadLibraryW(L"nvEncodeAPI64.dll"));
    if (nv_dll) {
        diag.nvenc_dll_present = true;
        auto create_fn = reinterpret_cast<PFN_NvEncodeAPICreateInstance>(
            GetProcAddress(nv_dll.get(), "NvEncodeAPICreateInstance"));
        if (create_fn) {
            NV_ENCODE_API_FUNCTION_LIST fn{};
            fn.version = NvEncStructVersion(2);
            if (create_fn(&fn) == NV_ENC_SUCCESS) {
                diag.nvenc_session_supported = true;
            }
        }
    }

    // Probe hardware MediaFoundation encoders (AMD AMF / Intel QSV / NVIDIA MFT)
    const HRESULT mf_hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (SUCCEEDED(mf_hr)) {
        auto mf_guard = wil::scope_exit([] { MFShutdown(); });
        diag.mf_hevc_hw = ProbeHardwareMfEncoder(MFVideoFormat_HEVC);
        diag.mf_av1_hw = ProbeHardwareMfEncoder(kVeloxVideoFormatAV1);
        diag.mf_h264_hw = ProbeHardwareMfEncoder(MFVideoFormat_H264);
    }

    if (diag.nvenc_session_supported) {
        diag.active_backend = EncoderBackend::Nvenc;
        diag.status_message = "NVENC Ultra-Low-Latency (P1, 0 B-frames) ready";
    } else if (diag.mf_hevc_hw || diag.mf_av1_hw || diag.mf_h264_hw) {
        diag.active_backend = EncoderBackend::MediaFoundationD3D11;
        diag.status_message = "MediaFoundation D3D11VA hardware encoder ready";
    } else {
        diag.status_message = "No hardware video encoder detected";
    }
    return diag;
}

uint32_t VideoEncoder::BuildVxFlags(bool is_keyframe) const noexcept {
    uint32_t flags = 0;
    switch (config_.codec) {
        case VideoCodec::AV1:
            flags |= VX_CODEC_AV1;
            break;
        case VideoCodec::H264:
            flags |= VX_CODEC_H264;
            break;
        case VideoCodec::HEVC:
        default:
            flags |= VX_CODEC_HEVC;
            break;
    }
    if (is_keyframe) flags |= VX_FRAME_KEYFRAME;
    if (config_.yuv444) flags |= VX_FRAME_YUV444;
    if (config_.hdr10) flags |= VX_FRAME_HDR10;
    return flags;
}

HRESULT VideoEncoder::Initialize(ID3D11Device* d3d_device, const VideoEncoderConfig& config, PacketCallback callback) {
    if (!d3d_device || config.width == 0 || config.height == 0) {
        return E_INVALIDARG;
    }
    Shutdown();

    std::scoped_lock lock(mutex_);
    callback_ = std::move(callback);
    device_ = d3d_device;
    device_->GetImmediateContext(&context_);
    video_device_ = device_.try_query<ID3D11VideoDevice>();
    video_context_ = context_.try_query<ID3D11VideoContext>();
    force_keyframe_.store(true, std::memory_order_release);
    frame_index_ = 0;

    auto try_init_config = [&](const VideoEncoderConfig& attempt_cfg) -> HRESULT {
        config_ = attempt_cfg;
        config_.width = std::max<uint32_t>(320u, config_.width & ~1u);
        config_.height = std::max<uint32_t>(240u, config_.height & ~1u);
        config_.fps = std::clamp(config_.fps, 15u, 240u);
        config_.bitrate_kbps = std::clamp(config_.bitrate_kbps, 2000u, 250000u);

        if (config_.prefer_nvenc) {
            if (SUCCEEDED(InitializeNvenc(d3d_device, config_))) {
                active_backend_ = EncoderBackend::Nvenc;
                return S_OK;
            }
            ShutdownNvenc();
        }

        HRESULT mf_hr = InitializeMediaFoundation(d3d_device, config_);
        if (SUCCEEDED(mf_hr)) {
            active_backend_ = EncoderBackend::MediaFoundationD3D11;
            return S_OK;
        }
        ShutdownMediaFoundation();
        return mf_hr;
    };

    HRESULT hr = try_init_config(config);
    if (SUCCEEDED(hr)) {
        return S_OK;
    }

    // Fallback 1: drop 4:4:4 / HDR10 to universally supported SDR 4:2:0 on the same codec.
    if (config.yuv444 || config.hdr10) {
        VideoEncoderConfig sdr_cfg = config;
        sdr_cfg.yuv444 = false;
        sdr_cfg.hdr10 = false;
        hr = try_init_config(sdr_cfg);
        if (SUCCEEDED(hr)) {
            return S_OK;
        }
    }

    // Fallback 2: drop to H.264 SDR 4:2:0 so Windows hosts without HEVC/AV1 hardware MFTs still stream video.
    if (config.codec != VideoCodec::H264) {
        VideoEncoderConfig h264_cfg = config;
        h264_cfg.codec = VideoCodec::H264;
        h264_cfg.yuv444 = false;
        h264_cfg.hdr10 = false;
        hr = try_init_config(h264_cfg);
        if (SUCCEEDED(hr)) {
            return S_OK;
        }
    }

    return hr;
}

HRESULT VideoEncoder::InitializeNvenc(ID3D11Device* d3d_device, const VideoEncoderConfig& config) {
    auto state = std::make_unique<NvencState>();
    state->dll.reset(LoadLibraryW(L"nvEncodeAPI64.dll"));
    if (!state->dll) {
        return HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
    }

    auto create_fn = reinterpret_cast<PFN_NvEncodeAPICreateInstance>(
        GetProcAddress(state->dll.get(), "NvEncodeAPICreateInstance"));
    if (!create_fn) {
        return E_NOINTERFACE;
    }

    state->fn.version = NvEncStructVersion(2);
    if (create_fn(&state->fn) != NV_ENC_SUCCESS || !state->fn.nvEncOpenEncodeSessionEx ||
        !state->fn.nvEncInitializeEncoder || !state->fn.nvEncEncodePicture) {
        return E_FAIL;
    }

    NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS open_params{};
    open_params.version = NvEncStructVersion(1);
    open_params.deviceType = NV_ENC_DEVICE_TYPE_DIRECTX;
    open_params.device = d3d_device;
    open_params.apiVersion = kNvEncApiVersion;
    if (state->fn.nvEncOpenEncodeSessionEx(&open_params, &state->session) != NV_ENC_SUCCESS || !state->session) {
        return E_FAIL;
    }

    GUID codec_guid = kNvEncCodecHevcGuid;
    GUID profile_guid = kNvEncHevcProfileMainGuid;
    if (config.codec == VideoCodec::AV1) {
        codec_guid = kNvEncCodecAv1Guid;
        profile_guid = kNvEncAv1ProfileMainGuid;
    } else if (config.codec == VideoCodec::H264) {
        codec_guid = kNvEncCodecH264Guid;
        profile_guid = config.yuv444 ? kNvEncH264ProfileHigh444Guid : kNvEncH264ProfileHighGuid;
    } else {
        if (config.yuv444) {
            profile_guid = kNvEncHevcProfileFrextGuid;
        } else if (config.hdr10) {
            profile_guid = kNvEncHevcProfileMain10Guid;
        }
    }

    // Select zero-copy D3D11 input format:
    // - YUV 4:4:4 feeds BGRA/ABGR10 directly so NVENC hardware performs native 4:4:4 CSC with zero extra pass
    // - 10-bit HDR10 feeds P010 (or ABGR10)
    // - Standard SDR feeds NV12
    if (config.hdr10 && config.yuv444) {
        state->dxgi_input_format = DXGI_FORMAT_R10G10B10A2_UNORM;
        state->nv_buffer_format = NV_ENC_BUFFER_FORMAT_ABGR10;
    } else if (config.hdr10) {
        state->dxgi_input_format = DXGI_FORMAT_P010;
        state->nv_buffer_format = NV_ENC_BUFFER_FORMAT_YUV420_10BIT;
    } else if (config.yuv444) {
        state->dxgi_input_format = DXGI_FORMAT_B8G8R8A8_UNORM;
        state->nv_buffer_format = NV_ENC_BUFFER_FORMAT_ARGB;
    } else {
        state->dxgi_input_format = DXGI_FORMAT_NV12;
        state->nv_buffer_format = NV_ENC_BUFFER_FORMAT_NV12;
    }

    NV_ENC_PRESET_CONFIG preset_cfg{};
    preset_cfg.version = NvEncStructVersion(4);
    preset_cfg.presetCfg.version = NvEncStructVersion(7);
    if (state->fn.nvEncGetEncodePresetConfigEx) {
        NVENCSTATUS st = state->fn.nvEncGetEncodePresetConfigEx(
            state->session, codec_guid, kNvEncPresetP1Guid, NV_ENC_TUNING_INFO_ULTRA_LOW_LATENCY, &preset_cfg);
        if (st != NV_ENC_SUCCESS) {
            state->fn.nvEncDestroyEncoder(state->session);
            state->session = nullptr;
            return E_FAIL;
        }
        state->enc_config = preset_cfg.presetCfg;
    }

    state->enc_config.version = NvEncStructVersion(7);
    state->enc_config.profileGUID = profile_guid;
    state->enc_config.gopLength = NVENC_INFINITE_GOPLENGTH;
    state->enc_config.frameIntervalP = 1; // Strictly 0 B-frames for sub-frame latency
    state->enc_config.rcParams.version = NvEncStructVersion(1);
    state->enc_config.rcParams.rateControlMode = NV_ENC_PARAMS_RC_CBR;
    state->enc_config.rcParams.averageBitRate = config.bitrate_kbps * 1000u;
    state->enc_config.rcParams.maxBitRate = config.bitrate_kbps * 1000u;
    state->enc_config.rcParams.vbvBufferSize = (config.bitrate_kbps * 1000u) / std::max<uint32_t>(1u, config.fps);
    state->enc_config.rcParams.vbvInitialDelay = state->enc_config.rcParams.vbvBufferSize;
    state->enc_config.rcParams.zeroReorderDelay = 1;
    state->enc_config.rcParams.enableLookahead = 0;
    state->enc_config.rcParams.multiPass = NV_ENC_MULTI_PASS_DISABLED;
    state->enc_config.rcParams.lowDelayKeyFrameScale = 1;

    if (config.codec == VideoCodec::HEVC) {
        auto& hevc = state->enc_config.encodeCodecConfig.hevcConfig;
        hevc.idrPeriod = NVENC_INFINITE_GOPLENGTH;
        hevc.repeatSPSPPS = 1;
        hevc.enableIntraRefresh = 1;
        hevc.intraRefreshPeriod = config.fps * 2;
        hevc.intraRefreshCnt = 15;
        hevc.chromaFormatIDC = config.yuv444 ? 3u : 1u;
        hevc.pixelBitDepthMinus8 = config.hdr10 ? 2u : 0u;
        hevc.hevcVUIParameters.videoSignalTypePresentFlag = 1;
        hevc.hevcVUIParameters.videoFullRangeFlag = config.yuv444 ? 1u : 0u;
        hevc.hevcVUIParameters.colourDescriptionPresentFlag = 1;
        hevc.hevcVUIParameters.colourPrimaries = config.hdr10 ? 9u : 1u;          // BT.2020 : BT.709
        hevc.hevcVUIParameters.transferCharacteristics = config.hdr10 ? 16u : 1u; // ST.2084 PQ : BT.709
        hevc.hevcVUIParameters.colourMatrix = config.hdr10 ? 9u : 1u;             // BT.2020 NCL : BT.709
    } else if (config.codec == VideoCodec::AV1) {
        auto& av1 = state->enc_config.encodeCodecConfig.av1Config;
        av1.idrPeriod = NVENC_INFINITE_GOPLENGTH;
        av1.repeatSeqHdr = 1;
        av1.enableIntraRefresh = 1;
        av1.intraRefreshPeriod = config.fps * 2;
        av1.intraRefreshCnt = 15;
        av1.chromaFormatIDC = config.yuv444 ? 3u : 1u;
        av1.inputPixelBitDepthMinus8 = config.hdr10 ? 2u : 0u;
        av1.pixelBitDepthMinus8 = config.hdr10 ? 2u : 0u;
        av1.colorPrimaries = config.hdr10 ? 9u : 1u;          // BT.2020 : BT.709
        av1.transferCharacteristics = config.hdr10 ? 16u : 1u; // SMPTE ST.2084 PQ : BT.709
        av1.matrixCoefficients = config.hdr10 ? 9u : 1u;       // BT.2020 NCL : BT.709
        av1.colorRange = config.yuv444 ? 1u : 0u;              // Full for 4:4:4, studio otherwise
        av1.chromaSamplePosition = config.hdr10 ? 2u : 0u;     // Top-left for HDR10 BT.2020
    }

    state->init_params.version = NvEncStructVersion(6);
    state->init_params.encodeGUID = codec_guid;
    state->init_params.presetGUID = kNvEncPresetP1Guid;
    state->init_params.encodeWidth = config.width;
    state->init_params.encodeHeight = config.height;
    state->init_params.darWidth = config.width;
    state->init_params.darHeight = config.height;
    state->init_params.frameRateNum = config.fps;
    state->init_params.frameRateDen = 1;
    state->init_params.enablePTD = 1;
    state->init_params.enableEncodeAsync = 0;
    state->init_params.tuningInfo = NV_ENC_TUNING_INFO_ULTRA_LOW_LATENCY;
    state->init_params.bufferFormat = state->nv_buffer_format;
    state->init_params.encodeConfig = &state->enc_config;
    state->init_params.maxEncodeWidth = config.width;
    state->init_params.maxEncodeHeight = config.height;

    if (state->fn.nvEncInitializeEncoder(state->session, &state->init_params) != NV_ENC_SUCCESS) {
        state->fn.nvEncDestroyEncoder(state->session);
        state->session = nullptr;
        return E_FAIL;
    }

    NV_ENC_CREATE_BITSTREAM_BUFFER bs{};
    bs.version = NvEncStructVersion(1);
    if (state->fn.nvEncCreateBitstreamBuffer(state->session, &bs) != NV_ENC_SUCCESS || !bs.bitstreamBuffer) {
        state->fn.nvEncDestroyEncoder(state->session);
        state->session = nullptr;
        return E_FAIL;
    }
    state->bitstream_buf = bs.bitstreamBuffer;
    nvenc_ = std::move(state);
    return S_OK;
}

HRESULT VideoEncoder::EncodeWithNvenc(ID3D11Texture2D* gpu_texture, uint64_t pts_us, bool force_idr) {
    if (!nvenc_ || !nvenc_->session || !gpu_texture) {
        return E_UNEXPECTED;
    }

    D3D11_TEXTURE2D_DESC src_desc{};
    gpu_texture->GetDesc(&src_desc);

    ID3D11Texture2D* encode_surface = gpu_texture;
    if (src_desc.Format != nvenc_->dxgi_input_format || src_desc.Width != config_.width ||
        src_desc.Height != config_.height) {
        HRESULT hr = EnsureColorConvertSurface(gpu_texture, nvenc_->dxgi_input_format);
        if (FAILED(hr)) return hr;
        hr = ConvertToEncoderInput(gpu_texture, converted_input_tex_.get(), config_.hdr10);
        if (FAILED(hr)) return hr;
        encode_surface = converted_input_tex_.get();
    }

    if (nvenc_->registered_texture_key != encode_surface) {
        if (nvenc_->registered_resource) {
            nvenc_->fn.nvEncUnregisterResource(nvenc_->session, nvenc_->registered_resource);
            nvenc_->registered_resource = nullptr;
        }
        NV_ENC_REGISTER_RESOURCE reg{};
        reg.version = NvEncStructVersion(4);
        reg.resourceType = NV_ENC_INPUT_RESOURCE_TYPE_DIRECTX;
        reg.width = config_.width;
        reg.height = config_.height;
        reg.resourceToRegister = encode_surface;
        reg.bufferFormat = nvenc_->nv_buffer_format;
        if (nvenc_->fn.nvEncRegisterResource(nvenc_->session, &reg) != NV_ENC_SUCCESS) {
            return E_FAIL;
        }
        nvenc_->registered_resource = reg.registeredResource;
        nvenc_->registered_texture_key = encode_surface;
    }

    NV_ENC_MAP_INPUT_RESOURCE map{};
    map.version = NvEncStructVersion(4);
    map.registeredResource = nvenc_->registered_resource;
    if (nvenc_->fn.nvEncMapInputResource(nvenc_->session, &map) != NV_ENC_SUCCESS) {
        return E_FAIL;
    }
    auto unmap_guard = wil::scope_exit([&] {
        if (map.mappedResource) {
            nvenc_->fn.nvEncUnmapInputResource(nvenc_->session, map.mappedResource);
        }
    });

    NV_ENC_PIC_PARAMS pic{};
    pic.version = NvEncStructVersion(6);
    pic.inputWidth = config_.width;
    pic.inputHeight = config_.height;
    pic.inputBuffer = map.mappedResource;
    pic.outputBitstream = nvenc_->bitstream_buf;
    pic.bufferFmt = map.mappedBufferFmt;
    pic.pictureStruct = NV_ENC_PIC_STRUCT_FRAME;
    pic.frameIdx = static_cast<uint32_t>(frame_index_++);
    pic.inputTimeStamp = pts_us;
    pic.inputDuration = 1000000ull / std::max<uint32_t>(1u, config_.fps);
    if (force_idr) {
        pic.encodePicFlags = NV_ENC_PIC_FLAG_FORCEIDR | NV_ENC_PIC_FLAG_OUTPUT_SPSPPS;
    }

    const double t0 = NowMs();
    if (nvenc_->fn.nvEncEncodePicture(nvenc_->session, &pic) != NV_ENC_SUCCESS) {
        return E_FAIL;
    }

    NV_ENC_LOCK_BITSTREAM lock_bs{};
    lock_bs.version = NvEncStructVersion(2);
    lock_bs.outputBitstream = nvenc_->bitstream_buf;
    if (nvenc_->fn.nvEncLockBitstream(nvenc_->session, &lock_bs) != NV_ENC_SUCCESS) {
        return E_FAIL;
    }
    auto unlock_guard = wil::scope_exit([&] {
        nvenc_->fn.nvEncUnlockBitstream(nvenc_->session, nvenc_->bitstream_buf);
    });

    const float encode_ms = static_cast<float>(std::max(0.0, NowMs() - t0));
    last_encode_ms_.store(encode_ms, std::memory_order_relaxed);

    if (lock_bs.bitstreamBufferPtr && lock_bs.bitstreamSizeInBytes > 0 && callback_) {
        EncodedPacket pkt{};
        const auto* bytes = static_cast<const uint8_t*>(lock_bs.bitstreamBufferPtr);
        pkt.annexb_data.assign(bytes, bytes + lock_bs.bitstreamSizeInBytes);
        pkt.width = config_.width;
        pkt.height = config_.height;
        pkt.pts_us = pts_us;
        const bool is_idr = (lock_bs.pictureType == NV_ENC_PIC_TYPE_IDR) || force_idr;
        if (is_idr && config_.hdr10 && config_.codec == VideoCodec::HEVC) {
            PrependHevcHdr10MasteringSei(pkt.annexb_data);
        }
        pkt.vx_flags = BuildVxFlags(is_idr);
        pkt.encode_latency_ms = encode_ms;
        callback_(pkt);
    }
    return S_OK;
}

HRESULT VideoEncoder::ReconfigureNvenc(uint32_t target_kbps, uint32_t target_fps) {
    if (!nvenc_ || !nvenc_->session || !nvenc_->fn.nvEncReconfigureEncoder) {
        return E_UNEXPECTED;
    }
    nvenc_->enc_config.rcParams.averageBitRate = target_kbps * 1000u;
    nvenc_->enc_config.rcParams.maxBitRate = target_kbps * 1000u;
    nvenc_->enc_config.rcParams.vbvBufferSize = (target_kbps * 1000u) / std::max<uint32_t>(1u, target_fps);
    nvenc_->enc_config.rcParams.vbvInitialDelay = nvenc_->enc_config.rcParams.vbvBufferSize;
    nvenc_->init_params.frameRateNum = target_fps;
    nvenc_->init_params.encodeConfig = &nvenc_->enc_config;

    NV_ENC_RECONFIGURE_PARAMS reconf{};
    reconf.version = NvEncStructVersion(1);
    reconf.reInitEncodeParams = nvenc_->init_params;
    reconf.resetEncoder = 0;
    reconf.forceIDR = 0;
    return nvenc_->fn.nvEncReconfigureEncoder(nvenc_->session, &reconf) == NV_ENC_SUCCESS ? S_OK : E_FAIL;
}

void VideoEncoder::ShutdownNvenc() noexcept {
    if (!nvenc_) return;
    if (nvenc_->session) {
        if (nvenc_->registered_resource && nvenc_->fn.nvEncUnregisterResource) {
            nvenc_->fn.nvEncUnregisterResource(nvenc_->session, nvenc_->registered_resource);
        }
        if (nvenc_->bitstream_buf && nvenc_->fn.nvEncDestroyBitstreamBuffer) {
            nvenc_->fn.nvEncDestroyBitstreamBuffer(nvenc_->session, nvenc_->bitstream_buf);
        }
        if (nvenc_->fn.nvEncDestroyEncoder) {
            nvenc_->fn.nvEncDestroyEncoder(nvenc_->session);
        }
    }
    nvenc_.reset();
}

HRESULT VideoEncoder::InitializeMediaFoundation(ID3D11Device* d3d_device, const VideoEncoderConfig& config) {
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) return hr;
    mf_started_ = true;

    hr = MFCreateDXGIDeviceManager(&mf_reset_token_, &dxgi_manager_);
    if (FAILED(hr)) return hr;
    hr = dxgi_manager_->ResetDevice(d3d_device, mf_reset_token_);
    if (FAILED(hr)) return hr;

    const GUID out_subtype = CodecToMfSubtype(config.codec);
    MFT_REGISTER_TYPE_INFO out_info{MFMediaType_Video, out_subtype};
    IMFActivate** raw_activates = nullptr;
    UINT32 count = 0;
    hr = MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER, nullptr, &out_info,
                   &raw_activates, &count);
    if (FAILED(hr) || count == 0 || !raw_activates) {
        hr = MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER,
                       MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT | MFT_ENUM_FLAG_LOCALMFT |
                           MFT_ENUM_FLAG_SORTANDFILTER,
                       nullptr, &out_info, &raw_activates, &count);
    }
    if (FAILED(hr) || count == 0 || !raw_activates) {
        return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    }

    wil::com_ptr<IMFTransform> chosen;
    bool chosen_is_async = false;
    for (UINT32 i = 0; i < count; ++i) {
        wil::com_ptr<IMFActivate> act;
        act.attach(raw_activates[i]);
        if (chosen || !act) continue;

        wil::com_ptr<IMFTransform> candidate;
        if (FAILED(act->ActivateObject(IID_PPV_ARGS(&candidate))) || !candidate) continue;

        UINT32 async_flag = 0;
        wil::com_ptr<IMFAttributes> attrs;
        if (SUCCEEDED(candidate->GetAttributes(&attrs)) && attrs) {
            attrs->GetUINT32(MF_TRANSFORM_ASYNC, &async_flag);
            if (async_flag != 0) {
                attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE);
            }
            attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
        }

        // Prefer D3D11VA hardware MFTs; allow software MFTs that ignore SET_D3D_MANAGER as fallback.
        const HRESULT d3d_hr =
            candidate->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(dxgi_manager_.get()));
        if (SUCCEEDED(d3d_hr) || d3d_hr == E_NOTIMPL) {
            chosen = std::move(candidate);
            chosen_is_async = (async_flag != 0);
        }
    }
    CoTaskMemFree(raw_activates);

    if (!chosen) {
        return E_FAIL;
    }
    mf_encoder_ = std::move(chosen);
    mf_is_async_ = chosen_is_async;
    mf_need_input_count_ = 0;
    if (mf_is_async_) {
        mf_event_gen_ = mf_encoder_.try_query<IMFMediaEventGenerator>();
        if (!mf_event_gen_) {
            mf_is_async_ = false;
        }
    }

    DWORD in_id = 0;
    DWORD out_id = 0;
    if (SUCCEEDED(mf_encoder_->GetStreamIDs(1, &in_id, 1, &out_id))) {
        mf_input_stream_id_ = in_id;
        mf_output_stream_id_ = out_id;
    } else {
        mf_input_stream_id_ = 0;
        mf_output_stream_id_ = 0;
    }

    // Configure ultra-low-latency ICodecAPI properties (0 B-frames, low-delay rate control)
    codec_api_ = mf_encoder_.try_query<ICodecAPI>();
    if (codec_api_) {
        VARIANT v{};
        v.vt = VT_BOOL;
        v.boolVal = VARIANT_TRUE;
        codec_api_->SetValue(&CODECAPI_AVLowLatencyMode, &v);

        v.vt = VT_UI4;
        v.ulVal = 0;
        codec_api_->SetValue(&CODECAPI_AVEncMPVDefaultBPictureCount, &v);

        v.vt = VT_UI4;
        v.ulVal = eAVEncCommonRateControlMode_LowDelayVBR;
        if (FAILED(codec_api_->SetValue(&CODECAPI_AVEncCommonRateControlMode, &v))) {
            v.ulVal = eAVEncCommonRateControlMode_CBR;
            codec_api_->SetValue(&CODECAPI_AVEncCommonRateControlMode, &v);
        }

        v.vt = VT_UI4;
        v.ulVal = config.bitrate_kbps * 1000u;
        codec_api_->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &v);

        v.vt = VT_UI4;
        v.ulVal = config.fps * 4u;
        codec_api_->SetValue(&CODECAPI_AVEncMPVGOPSize, &v);
    }

    // Configure output bitstream MediaType
    wil::com_ptr<IMFMediaType> out_type;
    hr = MFCreateMediaType(&out_type);
    if (FAILED(hr)) return hr;
    out_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    out_type->SetGUID(MF_MT_SUBTYPE, out_subtype);
    out_type->SetUINT32(MF_MT_AVG_BITRATE, config.bitrate_kbps * 1000u);
    out_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    MFSetAttributeSize(out_type.get(), MF_MT_FRAME_SIZE, config.width, config.height);
    MFSetAttributeRatio(out_type.get(), MF_MT_FRAME_RATE, config.fps, 1);
    MFSetAttributeRatio(out_type.get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    if (config.hdr10) {
        out_type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT2020);
        out_type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_2084);
        out_type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT2020_10);
    }
    hr = mf_encoder_->SetOutputType(mf_output_stream_id_, out_type.get(), 0);
    if (FAILED(hr)) return hr;

    // Configure GPU input MediaType (P010 for HDR10, AYUV for 4:4:4 if accepted, else NV12)
    auto try_set_input = [&](GUID mf_fmt, DXGI_FORMAT dxgi_fmt) -> HRESULT {
        wil::com_ptr<IMFMediaType> in_type;
        HRESULT thr = MFCreateMediaType(&in_type);
        if (FAILED(thr)) return thr;
        in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        in_type->SetGUID(MF_MT_SUBTYPE, mf_fmt);
        in_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        MFSetAttributeSize(in_type.get(), MF_MT_FRAME_SIZE, config.width, config.height);
        MFSetAttributeRatio(in_type.get(), MF_MT_FRAME_RATE, config.fps, 1);
        MFSetAttributeRatio(in_type.get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
        thr = mf_encoder_->SetInputType(mf_input_stream_id_, in_type.get(), 0);
        if (SUCCEEDED(thr)) {
            converted_format_ = dxgi_fmt;
        }
        return thr;
    };

    if (config.hdr10) {
        hr = try_set_input(MFVideoFormat_P010, DXGI_FORMAT_P010);
        if (FAILED(hr)) hr = try_set_input(MFVideoFormat_NV12, DXGI_FORMAT_NV12);
    } else if (config.yuv444) {
        hr = try_set_input(MFVideoFormat_AYUV, DXGI_FORMAT_AYUV);
        if (FAILED(hr)) hr = try_set_input(MFVideoFormat_NV12, DXGI_FORMAT_NV12);
    } else {
        hr = try_set_input(MFVideoFormat_NV12, DXGI_FORMAT_NV12);
    }
    if (FAILED(hr)) return hr;

    hr = mf_encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    if (FAILED(hr)) return hr;
    mf_encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    mf_streaming_ = true;
    return S_OK;
}

HRESULT VideoEncoder::DrainSingleMfOutput(uint64_t pts_us, bool force_idr, double start_ms, bool& emitted) {
    emitted = false;
    if (!mf_encoder_) return E_UNEXPECTED;

    MFT_OUTPUT_STREAM_INFO out_stream_info{};
    mf_encoder_->GetOutputStreamInfo(mf_output_stream_id_, &out_stream_info);
    const bool mft_provides_sample =
        (out_stream_info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;

    MFT_OUTPUT_DATA_BUFFER out_buf{};
    out_buf.dwStreamID = mf_output_stream_id_;
    wil::com_ptr<IMFSample> alloc_sample;
    if (!mft_provides_sample) {
        HRESULT hr = MFCreateSample(&alloc_sample);
        if (FAILED(hr)) return hr;
        wil::com_ptr<IMFMediaBuffer> mem_buf;
        hr = MFCreateMemoryBuffer(std::max<DWORD>(out_stream_info.cbSize, 256 * 1024), &mem_buf);
        if (FAILED(hr)) return hr;
        alloc_sample->AddBuffer(mem_buf.get());
        out_buf.pSample = alloc_sample.get();
    }

    DWORD status = 0;
    HRESULT hr = mf_encoder_->ProcessOutput(0, 1, &out_buf, &status);
    wil::com_ptr<IMFCollection> events_guard;
    events_guard.attach(out_buf.pEvents);
    wil::com_ptr<IMFSample> owned_mft_sample;
    if (mft_provides_sample && out_buf.pSample) {
        owned_mft_sample.attach(out_buf.pSample);
    }

    if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT || hr == MF_E_TRANSFORM_STREAM_CHANGE) {
        return hr;
    }
    if (FAILED(hr)) {
        return hr;
    }

    IMFSample* out_sample = mft_provides_sample ? owned_mft_sample.get() : alloc_sample.get();
    if (out_sample && callback_) {
        wil::com_ptr<IMFMediaBuffer> contiguous;
        if (SUCCEEDED(out_sample->ConvertToContiguousBuffer(&contiguous)) && contiguous) {
            BYTE* ptr = nullptr;
            DWORD cur_len = 0;
            if (SUCCEEDED(contiguous->Lock(&ptr, nullptr, &cur_len)) && ptr && cur_len > 0) {
                auto unlock_guard = wil::scope_exit([&] { contiguous->Unlock(); });
                const float encode_ms = static_cast<float>(std::max(0.0, NowMs() - start_ms));
                last_encode_ms_.store(encode_ms, std::memory_order_relaxed);

                UINT32 clean_point = 0;
                out_sample->GetUINT32(MFSampleExtension_CleanPoint, &clean_point);
                EncodedPacket pkt{};
                pkt.annexb_data.assign(ptr, ptr + cur_len);
                pkt.width = config_.width;
                pkt.height = config_.height;
                pkt.pts_us = pts_us;
                const bool is_idr = (clean_point != 0 || force_idr);
                if (is_idr && config_.hdr10 && config_.codec == VideoCodec::HEVC) {
                    PrependHevcHdr10MasteringSei(pkt.annexb_data);
                }
                pkt.vx_flags = BuildVxFlags(is_idr);
                pkt.encode_latency_ms = encode_ms;
                callback_(pkt);
                emitted = true;
            }
        }
    }
    return S_OK;
}

HRESULT VideoEncoder::EncodeWithMediaFoundation(ID3D11Texture2D* gpu_texture, uint64_t pts_us, bool force_idr) {
    if (!mf_encoder_ || !gpu_texture) return E_UNEXPECTED;

    const DXGI_FORMAT target_fmt = (converted_format_ != DXGI_FORMAT_UNKNOWN) ? converted_format_ : DXGI_FORMAT_NV12;
    HRESULT hr = EnsureColorConvertSurface(gpu_texture, target_fmt);
    if (FAILED(hr)) return hr;
    hr = ConvertToEncoderInput(gpu_texture, converted_input_tex_.get(), config_.hdr10);
    if (FAILED(hr)) return hr;

    if (force_idr && codec_api_) {
        VARIANT v{};
        v.vt = VT_UI4;
        v.ulVal = 1;
        codec_api_->SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &v);
    }

    wil::com_ptr<IMFMediaBuffer> dxgi_buffer;
    hr = MFCreateDXGISurfaceBuffer(__uuidof(ID3D11Texture2D), converted_input_tex_.get(), 0, FALSE, &dxgi_buffer);
    if (FAILED(hr)) return hr;

    if (auto buf2d = dxgi_buffer.try_query<IMF2DBuffer>()) {
        DWORD len = 0;
        if (SUCCEEDED(buf2d->GetContiguousLength(&len))) {
            dxgi_buffer->SetCurrentLength(len);
        }
    }

    wil::com_ptr<IMFSample> in_sample;
    hr = MFCreateSample(&in_sample);
    if (FAILED(hr)) return hr;
    in_sample->AddBuffer(dxgi_buffer.get());
    in_sample->SetSampleTime(static_cast<LONGLONG>(pts_us * 10ull));
    in_sample->SetSampleDuration(static_cast<LONGLONG>(10000000ull / std::max<uint32_t>(1u, config_.fps)));

    const double t0 = NowMs();

    // Async Hardware MFTs (Intel QSV / AMD AMF / NVIDIA MFT) MUST be driven via IMFMediaEventGenerator.
    if (mf_is_async_ && mf_event_gen_) {
        for (int spin = 0; spin < 16 && mf_need_input_count_ == 0; ++spin) {
            wil::com_ptr<IMFMediaEvent> ev;
            hr = mf_event_gen_->GetEvent(0, &ev);
            if (FAILED(hr) || !ev) return hr;
            MediaEventType ev_type = MEUnknown;
            ev->GetType(&ev_type);
            if (ev_type == METransformNeedInput) {
                ++mf_need_input_count_;
            } else if (ev_type == METransformHaveOutput) {
                bool emitted = false;
                (void)DrainSingleMfOutput(pts_us, false, t0, emitted);
            } else if (ev_type == MEError) {
                return E_FAIL;
            }
        }
        if (mf_need_input_count_ == 0) {
            return MF_E_NOTACCEPTING;
        }
        --mf_need_input_count_;
        hr = mf_encoder_->ProcessInput(mf_input_stream_id_, in_sample.get(), 0);
        if (FAILED(hr)) return hr;

        // Pump output/input events: wait once for either output or next input demand, then drain non-blocking.
        bool got_output = false;
        for (int spin = 0; spin < 8; ++spin) {
            const DWORD flags = (spin == 0 && !got_output && mf_need_input_count_ == 0) ? 0u : MF_EVENT_FLAG_NO_WAIT;
            wil::com_ptr<IMFMediaEvent> ev;
            hr = mf_event_gen_->GetEvent(flags, &ev);
            if (hr == MF_E_NO_EVENTS_AVAILABLE) {
                break;
            }
            if (FAILED(hr) || !ev) {
                break;
            }
            MediaEventType ev_type = MEUnknown;
            ev->GetType(&ev_type);
            if (ev_type == METransformHaveOutput) {
                bool emitted = false;
                if (SUCCEEDED(DrainSingleMfOutput(pts_us, force_idr && !got_output, t0, emitted)) && emitted) {
                    got_output = true;
                }
            } else if (ev_type == METransformNeedInput) {
                ++mf_need_input_count_;
            } else if (ev_type == MEError) {
                return E_FAIL;
            }
        }
        return S_OK;
    }

    // Synchronous MFT fast path
    hr = mf_encoder_->ProcessInput(mf_input_stream_id_, in_sample.get(), 0);
    if (FAILED(hr)) return hr;

    for (;;) {
        bool emitted = false;
        hr = DrainSingleMfOutput(pts_us, force_idr, t0, emitted);
        if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) {
            return S_OK;
        }
        if (FAILED(hr)) {
            return hr;
        }
    }
    return S_OK;
}

HRESULT VideoEncoder::ReconfigureMediaFoundation(uint32_t target_kbps, uint32_t target_fps) {
    if (!codec_api_) return E_UNEXPECTED;
    VARIANT v{};
    v.vt = VT_UI4;
    v.ulVal = target_kbps * 1000u;
    codec_api_->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &v);
    v.ulVal = target_fps * 4u;
    codec_api_->SetValue(&CODECAPI_AVEncMPVGOPSize, &v);
    return S_OK;
}

void VideoEncoder::ShutdownMediaFoundation() noexcept {
    if (mf_encoder_ && mf_streaming_) {
        mf_encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        mf_encoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        mf_streaming_ = false;
    }
    mf_event_gen_.reset();
    mf_is_async_ = false;
    mf_need_input_count_ = 0;
    codec_api_.reset();
    mf_encoder_.reset();
    dxgi_manager_.reset();
    if (mf_started_) {
        MFShutdown();
        mf_started_ = false;
    }
}

HRESULT VideoEncoder::EnsureColorConvertSurface(ID3D11Texture2D* src_texture, DXGI_FORMAT target_format) {
    D3D11_TEXTURE2D_DESC src_desc{};
    src_texture->GetDesc(&src_desc);

    if (!converted_input_tex_ || converted_format_ != target_format) {
        converted_input_tex_.reset();
        D3D11_TEXTURE2D_DESC dst_desc{};
        dst_desc.Width = config_.width;
        dst_desc.Height = config_.height;
        dst_desc.MipLevels = 1;
        dst_desc.ArraySize = 1;
        dst_desc.Format = target_format;
        dst_desc.SampleDesc.Count = 1;
        dst_desc.Usage = D3D11_USAGE_DEFAULT;
        dst_desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
        HRESULT hr = device_->CreateTexture2D(&dst_desc, nullptr, &converted_input_tex_);
        if (FAILED(hr)) {
            dst_desc.BindFlags = D3D11_BIND_RENDER_TARGET;
            hr = device_->CreateTexture2D(&dst_desc, nullptr, &converted_input_tex_);
            if (FAILED(hr)) return hr;
        }
        converted_format_ = target_format;
    }

    if (!video_device_ || !video_context_) {
        return E_NOINTERFACE;
    }

    if (!vp_ || !vp_enum_ || vp_src_w_ != src_desc.Width || vp_src_h_ != src_desc.Height ||
        vp_src_fmt_ != src_desc.Format) {
        vp_.reset();
        vp_enum_.reset();

        D3D11_VIDEO_PROCESSOR_CONTENT_DESC content_desc{};
        content_desc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
        content_desc.InputWidth = src_desc.Width;
        content_desc.InputHeight = src_desc.Height;
        content_desc.OutputWidth = config_.width;
        content_desc.OutputHeight = config_.height;
        content_desc.Usage = D3D11_VIDEO_USAGE_OPTIMAL_SPEED;

        HRESULT hr = video_device_->CreateVideoProcessorEnumerator(&content_desc, &vp_enum_);
        if (FAILED(hr)) return hr;
        hr = video_device_->CreateVideoProcessor(vp_enum_.get(), 0, &vp_);
        if (FAILED(hr)) return hr;

        vp_src_w_ = src_desc.Width;
        vp_src_h_ = src_desc.Height;
        vp_src_fmt_ = src_desc.Format;
    }

    return S_OK;
}

HRESULT VideoEncoder::ConvertToEncoderInput(ID3D11Texture2D* src_texture, ID3D11Texture2D* dst_texture, bool hdr10) {
    if (!video_device_ || !video_context_ || !vp_ || !vp_enum_) {
        return E_UNEXPECTED;
    }

    if (auto vc1 = video_context_.try_query<ID3D11VideoContext1>()) {
        D3D11_TEXTURE2D_DESC src_desc{};
        src_texture->GetDesc(&src_desc);
        const DXGI_COLOR_SPACE_TYPE in_cs =
            (src_desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT)
                ? DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709
                : (hdr10 ? DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 : DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
        const DXGI_COLOR_SPACE_TYPE out_cs =
            hdr10 ? DXGI_COLOR_SPACE_YCBCR_STUDIO_G2084_LEFT_P2020 : DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709;
        vc1->VideoProcessorSetStreamColorSpace1(vp_.get(), 0, in_cs);
        vc1->VideoProcessorSetOutputColorSpace1(vp_.get(), out_cs);
    }

    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC in_view_desc{};
    in_view_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    in_view_desc.Texture2D.MipSlice = 0;
    wil::com_ptr<ID3D11VideoProcessorInputView> in_view;
    HRESULT hr = video_device_->CreateVideoProcessorInputView(src_texture, vp_enum_.get(), &in_view_desc, &in_view);
    if (FAILED(hr)) return hr;

    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC out_view_desc{};
    out_view_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    out_view_desc.Texture2D.MipSlice = 0;
    wil::com_ptr<ID3D11VideoProcessorOutputView> out_view;
    hr = video_device_->CreateVideoProcessorOutputView(dst_texture, vp_enum_.get(), &out_view_desc, &out_view);
    if (FAILED(hr)) return hr;

    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = in_view.get();

    return video_context_->VideoProcessorBlt(vp_.get(), out_view.get(), 0, 1, &stream);
}

HRESULT VideoEncoder::EncodeTexture(ID3D11Texture2D* gpu_texture, uint64_t pts_us) {
    std::scoped_lock lock(mutex_);
    if (!gpu_texture || active_backend_ == EncoderBackend::None) {
        return E_UNEXPECTED;
    }
    const bool force_idr = force_keyframe_.exchange(false, std::memory_order_acq_rel);
    if (active_backend_ == EncoderBackend::Nvenc) {
        return EncodeWithNvenc(gpu_texture, pts_us, force_idr);
    }
    return EncodeWithMediaFoundation(gpu_texture, pts_us, force_idr);
}

void VideoEncoder::ForceKeyframe() noexcept {
    force_keyframe_.store(true, std::memory_order_release);
}

HRESULT VideoEncoder::ReconfigureBitrate(uint32_t target_kbps, uint32_t target_fps) {
    std::scoped_lock lock(mutex_);
    config_.bitrate_kbps = std::clamp(target_kbps, 2000u, 250000u);
    config_.fps = std::clamp(target_fps, 15u, 240u);
    if (active_backend_ == EncoderBackend::Nvenc) {
        return ReconfigureNvenc(config_.bitrate_kbps, config_.fps);
    }
    if (active_backend_ == EncoderBackend::MediaFoundationD3D11) {
        return ReconfigureMediaFoundation(config_.bitrate_kbps, config_.fps);
    }
    return S_FALSE;
}

void VideoEncoder::Shutdown() {
    std::scoped_lock lock(mutex_);
    ShutdownNvenc();
    ShutdownMediaFoundation();
    converted_input_tex_.reset();
    vp_.reset();
    vp_enum_.reset();
    video_context_.reset();
    video_device_.reset();
    context_.reset();
    device_.reset();
    active_backend_ = EncoderBackend::None;
    converted_format_ = DXGI_FORMAT_UNKNOWN;
    vp_src_w_ = 0;
    vp_src_h_ = 0;
    vp_src_fmt_ = DXGI_FORMAT_UNKNOWN;
}

} // namespace velox::media
