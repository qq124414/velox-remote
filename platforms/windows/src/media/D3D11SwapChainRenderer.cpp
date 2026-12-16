#include "media/D3D11SwapChainRenderer.h"

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#if __has_include(<microsoft.ui.xaml.media.dxinterop.h>)
#include <microsoft.ui.xaml.media.dxinterop.h>
#else
// Official WinUI 3 (Windows App SDK) ISwapChainPanelNative COM ABI
struct __declspec(uuid("63aad0b8-7c24-40ff-85a8-640d944cc325")) __declspec(novtable) ISwapChainPanelNative : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE SetSwapChain(IDXGISwapChain* swapChain) = 0;
};
#endif

#include <d3dcompiler.h>
#include <mfapi.h>
#include <mferror.h>
#include <wincodec.h>

#ifdef _MSC_VER
#pragma comment(lib, "windowscodecs.lib")
#pragma comment(lib, "mfreadwrite.lib")
#endif

#include <algorithm>
#include <cstring>

namespace velox::media {

namespace {

constexpr size_t kMaxCachedCursors = 64;

constexpr GUID kVeloxVideoFormatAV1 = {
    0x31305641, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};

struct ScopedComApt {
    bool should_uninit = false;
    explicit ScopedComApt(DWORD flags = COINIT_MULTITHREADED) noexcept {
        const HRESULT hr = CoInitializeEx(nullptr, flags);
        should_uninit = (hr == S_OK || hr == S_FALSE);
    }
    ~ScopedComApt() {
        if (should_uninit) CoUninitialize();
    }
    ScopedComApt(const ScopedComApt&) = delete;
    ScopedComApt& operator=(const ScopedComApt&) = delete;
};

struct alignas(16) VideoShaderConstants {
    float uv_scale_x;
    float uv_scale_y;
    uint32_t array_slice;
    uint32_t shader_flags; // bit 0 = hdrOutputActive, bit 1 = y410ChannelOrder
    float quad_left;
    float quad_top;
    float quad_width;
    float quad_height;
};

struct alignas(16) CursorShaderConstants {
    float left_ndc;
    float top_ndc;
    float width_ndc;
    float height_ndc;
};

constexpr const char* kVeloxHlslShaders = R"HLSL(
cbuffer VideoCB : register(b0) {
    float2 uvScale;
    uint arraySlice;
    uint shaderFlags; // bit 0: hdrOutputActive, bit 1: Y410 (U,Y,V,A) vs AYUV (V,U,Y,A)
    float4 quadRect; // left, top, width, height in [0,1] normalized surface space
};

cbuffer CursorCB : register(b0) {
    float4 cursorNdc; // left_ndc, top_ndc, width_ndc, height_ndc
};

struct VSOut {
    float4 pos : SV_Position;
    float2 uv  : TEXCOORD0;
};

VSOut VSFullscreen(uint vid : SV_VertexID) {
    float2 unit = float2((vid & 1u) ? 1.0 : 0.0, (vid & 2u) ? 1.0 : 0.0);
    float2 surf = quadRect.xy + unit * quadRect.zw;
    VSOut o;
    o.pos = float4(surf.x * 2.0 - 1.0, 1.0 - surf.y * 2.0, 0.0, 1.0);
    o.uv = unit * uvScale;
    return o;
}

VSOut VSCursor(uint vid : SV_VertexID) {
    float2 unit = float2((vid & 1u) ? 1.0 : 0.0, (vid & 2u) ? 1.0 : 0.0);
    VSOut o;
    o.pos = float4(cursorNdc.x + unit.x * cursorNdc.z, cursorNdc.y - unit.y * cursorNdc.w, 0.0, 1.0);
    o.uv = unit;
    return o;
}

SamplerState LinearSamp : register(s0);
Texture2DArray<float>  YPlaneArr  : register(t0);
Texture2DArray<float2> UVPlaneArr : register(t1);
Texture2DArray<float4> PackedArr  : register(t0);
Texture2D<float4>      CursorTex  : register(t0);

float3 PQToLinearNits(float3 pq) {
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float3 p = pow(saturate(pq), 1.0 / m2);
    float3 num = max(p - c1, 0.0);
    float3 den = max(c2 - c3 * p, 1e-6);
    return pow(num / den, 1.0 / m1) * 10000.0;
}

float3 ToneMapBT2020ToSRGB(float3 bt2020Nits) {
    const float3x3 bt2020To709 = float3x3(
         1.6604910, -0.5876411, -0.0728499,
        -0.1245505,  1.1328999, -0.0083494,
        -0.0181508, -0.1005789,  1.1187297
    );
    float3 lin = max(mul(bt2020To709, bt2020Nits / 203.0), 0.0);
    float3 mapped = (lin * (2.51 * lin + 0.03)) / (lin * (2.43 * lin + 0.59) + 0.14);
    mapped = saturate(mapped);
    return pow(mapped, 1.0 / 2.2);
}

float4 PS_NV12_BT709(VSOut inp) : SV_Target {
    float y = YPlaneArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice));
    float2 uv = UVPlaneArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice)) - 0.5;
    float yLim = max(y - (16.0 / 255.0), 0.0) * (255.0 / 219.0);
    float u = uv.x * (255.0 / 224.0);
    float v = uv.y * (255.0 / 224.0);
    float3 rgb;
    rgb.r = yLim + 1.5748 * v;
    rgb.g = yLim - 0.187324 * u - 0.468124 * v;
    rgb.b = yLim + 1.8556 * u;
    return float4(saturate(rgb), 1.0);
}

float4 PS_P010_PQ(VSOut inp) : SV_Target {
    float y = YPlaneArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice));
    float2 uv = UVPlaneArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice)) - 0.5;
    float yLim = max(y - (64.0 / 1023.0), 0.0) * (1023.0 / 876.0);
    float u = uv.x * (1023.0 / 896.0);
    float v = uv.y * (1023.0 / 896.0);
    float3 pqRgb;
    pqRgb.r = yLim + 1.4746 * v;
    pqRgb.g = yLim - 0.164553 * u - 0.571353 * v;
    pqRgb.b = yLim + 1.8814 * u;
    pqRgb = saturate(pqRgb);
    if ((shaderFlags & 1u) != 0u) {
        return float4(pqRgb, 1.0);
    }
    return float4(ToneMapBT2020ToSRGB(PQToLinearNits(pqRgb)), 1.0);
}

float4 PS_YUV444(VSOut inp) : SV_Target {
    // AYUV viewed as R8G8B8A8_UNORM: (R=V, G=U, B=Y, A=A)
    // Y410 viewed as R10G10B10A2_UNORM: (R=U, G=Y, B=V, A=A)
    float4 sample4 = PackedArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice));
    bool isY410 = (shaderFlags & 2u) != 0u;
    float y = isY410 ? sample4.y : sample4.z;
    float u = (isY410 ? sample4.x : sample4.y) - 0.5;
    float v = (isY410 ? sample4.z : sample4.x) - 0.5;
    float3 rgb;
    rgb.r = y + 1.5748 * v;
    rgb.g = y - 0.187324 * u - 0.468124 * v;
    rgb.b = y + 1.8556 * u;
    return float4(saturate(rgb), 1.0);
}

float4 PS_BGRA(VSOut inp) : SV_Target {
    return float4(PackedArr.Sample(LinearSamp, float3(inp.uv, (float)arraySlice)).rgb, 1.0);
}

float4 PS_Cursor(VSOut inp) : SV_Target {
    return CursorTex.Sample(LinearSamp, inp.uv);
}
)HLSL";

HRESULT CompileShader(const char* entry, const char* target, wil::com_ptr<ID3DBlob>& out_blob) {
    wil::com_ptr<ID3DBlob> err_blob;
    const UINT flags = D3DCOMPILE_ENABLE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL3;
    return D3DCompile(kVeloxHlslShaders, std::strlen(kVeloxHlslShaders), "VeloxStreamShaders.hlsl", nullptr, nullptr,
                      entry, target, flags, 0, &out_blob, &err_blob);
}

HRESULT EncodeBgraToPngStream(IStream* target_stream, const uint8_t* bgra, uint32_t width, uint32_t height,
                              uint32_t row_pitch) {
    if (!target_stream || !bgra || width == 0 || height == 0) return E_INVALIDARG;
    ScopedComApt com_apt(COINIT_MULTITHREADED);

    wil::com_ptr<IWICImagingFactory> wic;
    HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));
    if (FAILED(hr)) return hr;

    wil::com_ptr<IWICBitmapEncoder> encoder;
    hr = wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder);
    if (FAILED(hr)) return hr;

    hr = encoder->Initialize(target_stream, WICBitmapEncoderNoCache);
    if (FAILED(hr)) return hr;

    wil::com_ptr<IWICBitmapFrameEncode> frame;
    hr = encoder->CreateNewFrame(&frame, nullptr);
    if (FAILED(hr)) return hr;

    hr = frame->Initialize(nullptr);
    if (FAILED(hr)) return hr;
    hr = frame->SetSize(width, height);
    if (FAILED(hr)) return hr;

    WICPixelFormatGUID pix_fmt = GUID_WICPixelFormat32bppBGRA;
    hr = frame->SetPixelFormat(&pix_fmt);
    if (FAILED(hr)) return hr;

    hr = frame->WritePixels(height, row_pitch, row_pitch * height, const_cast<BYTE*>(bgra));
    if (FAILED(hr)) return hr;

    hr = frame->Commit();
    if (FAILED(hr)) return hr;
    return encoder->Commit();
}

} // namespace

D3D11SwapChainRenderer::~D3D11SwapChainRenderer() {
    Shutdown();
}

HRESULT D3D11SwapChainRenderer::CreateDeviceAndFactory() {
    if (device_ && context_ && factory_) {
        return S_OK;
    }

    HRESULT hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&factory_));
    if (FAILED(hr)) return hr;

    BOOL allow_tearing = FALSE;
    if (SUCCEEDED(factory_->CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING, &allow_tearing,
                                                sizeof(allow_tearing)))) {
        tearing_supported_ = (allow_tearing == TRUE);
    }

    constexpr D3D_FEATURE_LEVEL kLevels[] = {
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
    };
    D3D_FEATURE_LEVEL achieved = D3D_FEATURE_LEVEL_11_0;
    hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                           D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, kLevels,
                           ARRAYSIZE(kLevels), D3D11_SDK_VERSION, &device_, &achieved, &context_);
    if (FAILED(hr)) {
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, kLevels,
                               ARRAYSIZE(kLevels), D3D11_SDK_VERSION, &device_, &achieved, &context_);
        if (FAILED(hr)) return hr;
    }

    if (auto mt = device_.try_query<ID3D11Multithread>()) {
        mt->SetMultithreadProtected(TRUE);
    }
    return CreateShadersAndPipelineStates();
}

HRESULT D3D11SwapChainRenderer::CreateShadersAndPipelineStates() {
    wil::com_ptr<ID3DBlob> blob;

    HRESULT hr = CompileShader("VSFullscreen", "vs_5_0", blob);
    if (FAILED(hr)) return hr;
    hr = device_->CreateVertexShader(blob->GetBufferPointer(), blob->GetBufferSize(), nullptr, &vs_fullscreen_);
    if (FAILED(hr)) return hr;

    blob.reset();
    hr = CompileShader("VSCursor", "vs_5_0", blob);
    if (FAILED(hr)) return hr;
    hr = device_->CreateVertexShader(blob->GetBufferPointer(), blob->GetBufferSize(), nullptr, &vs_cursor_);
    if (FAILED(hr)) return hr;

    auto make_ps = [&](const char* entry, wil::com_ptr<ID3D11PixelShader>& target_ps) -> HRESULT {
        wil::com_ptr<ID3DBlob> ps_blob;
        HRESULT chr = CompileShader(entry, "ps_5_0", ps_blob);
        if (FAILED(chr)) return chr;
        return device_->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nullptr, &target_ps);
    };

    if (FAILED(hr = make_ps("PS_NV12_BT709", ps_nv12_bt709_))) return hr;
    if (FAILED(hr = make_ps("PS_P010_PQ", ps_p010_pq_))) return hr;
    if (FAILED(hr = make_ps("PS_YUV444", ps_yuv444_))) return hr;
    if (FAILED(hr = make_ps("PS_BGRA", ps_bgra_))) return hr;
    if (FAILED(hr = make_ps("PS_Cursor", ps_cursor_))) return hr;

    D3D11_SAMPLER_DESC samp{};
    samp.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    samp.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    samp.ComparisonFunc = D3D11_COMPARISON_NEVER;
    samp.MaxLOD = D3D11_FLOAT32_MAX;
    hr = device_->CreateSamplerState(&samp, &linear_sampler_);
    if (FAILED(hr)) return hr;

    D3D11_BLEND_DESC blend{};
    blend.RenderTarget[0].BlendEnable = TRUE;
    blend.RenderTarget[0].SrcBlend = D3D11_BLEND_SRC_ALPHA;
    blend.RenderTarget[0].DestBlend = D3D11_BLEND_INV_SRC_ALPHA;
    blend.RenderTarget[0].BlendOp = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].SrcBlendAlpha = D3D11_BLEND_ONE;
    blend.RenderTarget[0].DestBlendAlpha = D3D11_BLEND_INV_SRC_ALPHA;
    blend.RenderTarget[0].BlendOpAlpha = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
    hr = device_->CreateBlendState(&blend, &alpha_blend_state_);
    if (FAILED(hr)) return hr;

    D3D11_RASTERIZER_DESC rast{};
    rast.FillMode = D3D11_FILL_SOLID;
    rast.CullMode = D3D11_CULL_NONE;
    rast.DepthClipEnable = TRUE;
    hr = device_->CreateRasterizerState(&rast, &rasterizer_state_);
    if (FAILED(hr)) return hr;

    D3D11_BUFFER_DESC cb_desc{};
    cb_desc.Usage = D3D11_USAGE_DYNAMIC;
    cb_desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    cb_desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    cb_desc.ByteWidth = sizeof(VideoShaderConstants);
    hr = device_->CreateBuffer(&cb_desc, nullptr, &video_cbuffer_);
    if (FAILED(hr)) return hr;

    cb_desc.ByteWidth = sizeof(CursorShaderConstants);
    return device_->CreateBuffer(&cb_desc, nullptr, &cursor_cbuffer_);
}

HRESULT D3D11SwapChainRenderer::CreateRenderTargetView() {
    rtv_.reset();
    if (!swap_chain_) return E_UNEXPECTED;
    wil::com_ptr<ID3D11Texture2D> back_buffer;
    HRESULT hr = swap_chain_->GetBuffer(0, IID_PPV_ARGS(&back_buffer));
    if (FAILED(hr)) return hr;
    return device_->CreateRenderTargetView(back_buffer.get(), nullptr, &rtv_);
}

HRESULT D3D11SwapChainRenderer::ConfigureColorSpace(bool hdr10) {
    if (!swap_chain_) return E_UNEXPECTED;
    const DXGI_COLOR_SPACE_TYPE desired =
        hdr10 ? DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 : DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709;
    UINT support = 0;
    if (SUCCEEDED(swap_chain_->CheckColorSpaceSupport(desired, &support)) &&
        (support & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT) != 0) {
        HRESULT hr = swap_chain_->SetColorSpace1(desired);
        if (SUCCEEDED(hr)) {
            hdr_output_active_ = hdr10;
            if (hdr10) {
                if (auto sc4 = swap_chain_.try_query<IDXGISwapChain4>()) {
                    DXGI_HDR_METADATA_HDR10 meta{};
                    meta.RedPrimary[0] = 35400;
                    meta.RedPrimary[1] = 14600;
                    meta.GreenPrimary[0] = 8500;
                    meta.GreenPrimary[1] = 39850;
                    meta.BluePrimary[0] = 6550;
                    meta.BluePrimary[1] = 2300;
                    meta.WhitePoint[0] = 15635;
                    meta.WhitePoint[1] = 16450;
                    meta.MaxMasteringLuminance = 1000 * 10000;
                    meta.MinMasteringLuminance = 1;
                    meta.MaxContentLightLevel = 1000;
                    meta.MaxFrameAverageLightLevel = 400;
                    sc4->SetHDRMetaData(DXGI_HDR_METADATA_TYPE_HDR10, sizeof(meta), &meta);
                }
            }
            return S_OK;
        }
    }
    hdr_output_active_ = false;
    return S_FALSE;
}

HRESULT D3D11SwapChainRenderer::ApplyCompositionScale(float dpi_scale) {
    if (!composition_mode_ || !swap_chain_) return S_OK;
    dpi_scale_ = std::max(0.25f, dpi_scale);
    DXGI_MATRIX_3X2_F mat{};
    mat._11 = 1.0f / dpi_scale_;
    mat._22 = 1.0f / dpi_scale_;
    return swap_chain_->SetMatrixTransform(&mat);
}

HRESULT D3D11SwapChainRenderer::InitializeForHwnd(HWND hwnd, uint32_t width, uint32_t height, bool enable_hdr) {
    if (!hwnd) return E_INVALIDARG;
    std::scoped_lock lock(render_mutex_);
    HRESULT hr = CreateDeviceAndFactory();
    if (FAILED(hr)) return hr;

    swap_chain_.reset();
    rtv_.reset();
    frame_latency_waitable_.reset();

    surface_width_ = std::max<uint32_t>(1u, width);
    surface_height_ = std::max<uint32_t>(1u, height);
    composition_mode_ = false;

    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = surface_width_;
    desc.Height = surface_height_;
    desc.Format = enable_hdr ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = tearing_supported_ ? 3u : 2u;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    desc.Flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT |
                 (tearing_supported_ ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0u);

    wil::com_ptr<IDXGISwapChain1> sc1;
    hr = factory_->CreateSwapChainForHwnd(device_.get(), hwnd, &desc, nullptr, nullptr, &sc1);
    if (FAILED(hr)) return hr;

    factory_->MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);
    swap_chain_ = sc1.try_query<IDXGISwapChain3>();
    if (!swap_chain_) return E_NOINTERFACE;

    swap_chain_->SetMaximumFrameLatency(1);
    frame_latency_waitable_.reset(swap_chain_->GetFrameLatencyWaitableObject());

    hr = ConfigureColorSpace(enable_hdr);
    if (FAILED(hr)) return hr;
    return CreateRenderTargetView();
}

HRESULT D3D11SwapChainRenderer::InitializeForSwapChainPanel(IUnknown* swap_chain_panel_unknown, uint32_t width,
                                                            uint32_t height, float dpi_scale, bool enable_hdr) {
    if (!swap_chain_panel_unknown) return E_INVALIDARG;
    std::scoped_lock lock(render_mutex_);
    HRESULT hr = CreateDeviceAndFactory();
    if (FAILED(hr)) return hr;

    wil::com_ptr<ISwapChainPanelNative> panel_native;
    hr = swap_chain_panel_unknown->QueryInterface(IID_PPV_ARGS(&panel_native));
    if (FAILED(hr)) return hr;

    swap_chain_.reset();
    rtv_.reset();
    frame_latency_waitable_.reset();

    surface_width_ = std::max<uint32_t>(1u, width);
    surface_height_ = std::max<uint32_t>(1u, height);
    composition_mode_ = true;

    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width = surface_width_;
    desc.Height = surface_height_;
    desc.Format = enable_hdr ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    desc.Flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;

    wil::com_ptr<IDXGISwapChain1> sc1;
    hr = factory_->CreateSwapChainForComposition(device_.get(), &desc, nullptr, &sc1);
    if (FAILED(hr)) return hr;

    swap_chain_ = sc1.try_query<IDXGISwapChain3>();
    if (!swap_chain_) return E_NOINTERFACE;

    swap_chain_->SetMaximumFrameLatency(1);
    frame_latency_waitable_.reset(swap_chain_->GetFrameLatencyWaitableObject());

    hr = panel_native->SetSwapChain(swap_chain_.get());
    if (FAILED(hr)) return hr;

    ApplyCompositionScale(dpi_scale);
    ConfigureColorSpace(enable_hdr);
    return CreateRenderTargetView();
}

HRESULT D3D11SwapChainRenderer::Resize(uint32_t width, uint32_t height, float dpi_scale) {
    std::scoped_lock lock(render_mutex_);
    if (!swap_chain_) return S_FALSE;
    surface_width_ = std::max<uint32_t>(1u, width);
    surface_height_ = std::max<uint32_t>(1u, height);

    rtv_.reset();
    if (context_) {
        context_->OMSetRenderTargets(0, nullptr, nullptr);
        context_->Flush();
    }

    const UINT flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT |
                       (!composition_mode_ && tearing_supported_ ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0u);
    const DXGI_FORMAT fmt = hdr_output_active_ ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_B8G8R8A8_UNORM;
    HRESULT hr = swap_chain_->ResizeBuffers(0, surface_width_, surface_height_, fmt, flags);
    if (FAILED(hr)) return hr;

    if (composition_mode_) {
        ApplyCompositionScale(dpi_scale);
    }
    return CreateRenderTargetView();
}

HRESULT D3D11SwapChainRenderer::SetHdrOutputEnabled(bool enable_hdr) {
    std::scoped_lock lock(render_mutex_);
    if (!swap_chain_) return S_FALSE;
    if (hdr_output_active_ == enable_hdr) return S_OK;

    rtv_.reset();
    if (context_) {
        context_->OMSetRenderTargets(0, nullptr, nullptr);
        context_->Flush();
    }

    const UINT flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT |
                       (!composition_mode_ && tearing_supported_ ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0u);
    const DXGI_FORMAT fmt = enable_hdr ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_B8G8R8A8_UNORM;
    HRESULT hr = swap_chain_->ResizeBuffers(0, surface_width_, surface_height_, fmt, flags);
    if (FAILED(hr)) return hr;

    ConfigureColorSpace(enable_hdr);
    return CreateRenderTargetView();
}

VideoViewportRect D3D11SwapChainRenderer::ComputeLetterboxRect(uint32_t video_w, uint32_t video_h, uint32_t surf_w,
                                                               uint32_t surf_h) const noexcept {
    if (video_w == 0 || video_h == 0 || surf_w == 0 || surf_h == 0) {
        return {0.0f, 0.0f, 1.0f, 1.0f};
    }
    const float surf_aspect = static_cast<float>(surf_w) / static_cast<float>(surf_h);
    const float vid_aspect = static_cast<float>(video_w) / static_cast<float>(video_h);
    VideoViewportRect r{0.0f, 0.0f, 1.0f, 1.0f};
    if (vid_aspect > surf_aspect) {
        r.height = surf_aspect / vid_aspect;
        r.top = (1.0f - r.height) * 0.5f;
    } else if (vid_aspect < surf_aspect) {
        r.width = vid_aspect / surf_aspect;
        r.left = (1.0f - r.width) * 0.5f;
    }
    return r;
}

VideoViewportRect D3D11SwapChainRenderer::GetVideoViewportRect() const noexcept {
    std::scoped_lock lock(render_mutex_);
    return current_video_rect_;
}

void D3D11SwapChainRenderer::UpdateHardwareCursor(float norm_x, float norm_y, bool visible, uint64_t shape_hash,
                                                  uint32_t width, uint32_t height, uint32_t hot_x, uint32_t hot_y,
                                                  std::span<const uint8_t> bgra) {
    std::scoped_lock lock(cursor_mutex_);
    cursor_state_.norm_x = std::clamp(norm_x, 0.0f, 1.0f);
    cursor_state_.norm_y = std::clamp(norm_y, 0.0f, 1.0f);
    cursor_state_.visible = visible;
    if (shape_hash != 0) {
        cursor_state_.shape_hash = shape_hash;
    }
    if (width > 0 && height > 0) {
        cursor_state_.width = width;
        cursor_state_.height = height;
        cursor_state_.hot_x = hot_x;
        cursor_state_.hot_y = hot_y;
    }
    if (!bgra.empty() && width > 0 && height > 0 && bgra.size() >= static_cast<size_t>(width) * height * 4) {
        cursor_state_.pending_bgra.assign(bgra.begin(), bgra.end());
        cursor_state_.shape_dirty = true;
    }
}

void D3D11SwapChainRenderer::UploadPendingCursorIfNeeded() {
    uint64_t hash = 0;
    uint32_t w = 0;
    uint32_t h = 0;
    uint32_t hot_x = 0;
    uint32_t hot_y = 0;
    std::vector<uint8_t> bgra;

    {
        std::scoped_lock lock(cursor_mutex_);
        if (!cursor_state_.shape_dirty || cursor_state_.pending_bgra.empty()) {
            return;
        }
        hash = cursor_state_.shape_hash;
        w = cursor_state_.width;
        h = cursor_state_.height;
        hot_x = cursor_state_.hot_x;
        hot_y = cursor_state_.hot_y;
        bgra = std::move(cursor_state_.pending_bgra);
        cursor_state_.shape_dirty = false;
    }

    if (!device_ || hash == 0 || w == 0 || h == 0) return;

    D3D11_TEXTURE2D_DESC td{};
    td.Width = w;
    td.Height = h;
    td.MipLevels = 1;
    td.ArraySize = 1;
    td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    td.SampleDesc.Count = 1;
    td.Usage = D3D11_USAGE_IMMUTABLE;
    td.BindFlags = D3D11_BIND_SHADER_RESOURCE;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = bgra.data();
    init.SysMemPitch = w * 4;

    CursorTextureEntry entry{};
    if (FAILED(device_->CreateTexture2D(&td, &init, &entry.texture))) return;
    if (FAILED(device_->CreateShaderResourceView(entry.texture.get(), nullptr, &entry.srv))) return;
    entry.width = w;
    entry.height = h;
    entry.hot_x = hot_x;
    entry.hot_y = hot_y;

    auto it = cursor_cache_.find(hash);
    if (it != cursor_cache_.end()) {
        cursor_lru_.erase(it->second.second);
        cursor_lru_.push_front(hash);
        it->second.first = std::move(entry);
        it->second.second = cursor_lru_.begin();
        return;
    }

    if (cursor_cache_.size() >= kMaxCachedCursors && !cursor_lru_.empty()) {
        const uint64_t evict_hash = cursor_lru_.back();
        cursor_lru_.pop_back();
        cursor_cache_.erase(evict_hash);
    }
    cursor_lru_.push_front(hash);
    cursor_cache_.emplace(hash, std::make_pair(std::move(entry), cursor_lru_.begin()));
}

void D3D11SwapChainRenderer::DrawHardwareCursor(const VideoViewportRect& video_rect, uint32_t video_w,
                                                uint32_t video_h) {
    UploadPendingCursorIfNeeded();

    float norm_x = 0.0f;
    float norm_y = 0.0f;
    bool visible = false;
    uint64_t hash = 0;
    {
        std::scoped_lock lock(cursor_mutex_);
        norm_x = cursor_state_.norm_x;
        norm_y = cursor_state_.norm_y;
        visible = cursor_state_.visible;
        hash = cursor_state_.shape_hash;
    }

    if (!visible || hash == 0 || video_w == 0 || video_h == 0) return;

    auto it = cursor_cache_.find(hash);
    if (it == cursor_cache_.end() || !it->second.first.srv) return;
    const auto& entry = it->second.first;

    const float px_w = (static_cast<float>(entry.width) / static_cast<float>(video_w)) * video_rect.width;
    const float px_h = (static_cast<float>(entry.height) / static_cast<float>(video_h)) * video_rect.height;
    const float hot_u = (static_cast<float>(entry.hot_x) / static_cast<float>(video_w)) * video_rect.width;
    const float hot_v = (static_cast<float>(entry.hot_y) / static_cast<float>(video_h)) * video_rect.height;

    const float surf_x = video_rect.left + norm_x * video_rect.width - hot_u;
    const float surf_y = video_rect.top + norm_y * video_rect.height - hot_v;

    CursorShaderConstants cb{};
    cb.left_ndc = surf_x * 2.0f - 1.0f;
    cb.top_ndc = 1.0f - surf_y * 2.0f;
    cb.width_ndc = px_w * 2.0f;
    cb.height_ndc = px_h * 2.0f;

    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (SUCCEEDED(context_->Map(cursor_cbuffer_.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped))) {
        std::memcpy(mapped.pData, &cb, sizeof(cb));
        context_->Unmap(cursor_cbuffer_.get(), 0);
    }

    constexpr float kBlendFactor[4] = {0, 0, 0, 0};
    context_->OMSetBlendState(alpha_blend_state_.get(), kBlendFactor, 0xFFFFFFFFu);
    context_->VSSetShader(vs_cursor_.get(), nullptr, 0);
    ID3D11Buffer* cbs[1] = {cursor_cbuffer_.get()};
    context_->VSSetConstantBuffers(0, 1, cbs);
    context_->PSSetShader(ps_cursor_.get(), nullptr, 0);
    ID3D11ShaderResourceView* srvs[2] = {entry.srv.get(), nullptr};
    context_->PSSetShaderResources(0, 2, srvs);
    context_->Draw(4, 0);
    context_->OMSetBlendState(nullptr, nullptr, 0xFFFFFFFFu);
}

HRESULT D3D11SwapChainRenderer::RenderVideoPassToTarget(ID3D11RenderTargetView* target_rtv, uint32_t target_w,
                                                        uint32_t target_h, ID3D11Texture2D* video_texture,
                                                        UINT subresource_index, uint32_t video_width,
                                                        uint32_t video_height, DXGI_FORMAT format, uint32_t /*vx_flags*/,
                                                        bool force_sdr_tonemap, bool draw_cursor) {
    if (!device_ || !context_ || !target_rtv || !video_texture) return E_UNEXPECTED;

    D3D11_TEXTURE2D_DESC tex_desc{};
    video_texture->GetDesc(&tex_desc);
    const DXGI_FORMAT actual_fmt = (format != DXGI_FORMAT_UNKNOWN) ? format : tex_desc.Format;
    const uint32_t eff_w = video_width > 0 ? std::min(video_width, tex_desc.Width) : tex_desc.Width;
    const uint32_t eff_h = video_height > 0 ? std::min(video_height, tex_desc.Height) : tex_desc.Height;

    wil::com_ptr<ID3D11ShaderResourceView> srv0;
    wil::com_ptr<ID3D11ShaderResourceView> srv1;
    ID3D11PixelShader* ps = ps_nv12_bt709_.get();

    auto make_array_srv = [&](DXGI_FORMAT view_fmt, wil::com_ptr<ID3D11ShaderResourceView>& out_srv) -> HRESULT {
        D3D11_SHADER_RESOURCE_VIEW_DESC sd{};
        sd.Format = view_fmt;
        sd.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DARRAY;
        sd.Texture2DArray.MostDetailedMip = 0;
        sd.Texture2DArray.MipLevels = 1;
        sd.Texture2DArray.FirstArraySlice = 0;
        sd.Texture2DArray.ArraySize = std::max<UINT>(1u, tex_desc.ArraySize);
        return device_->CreateShaderResourceView(video_texture, &sd, &out_srv);
    };

    HRESULT hr = S_OK;
    if (actual_fmt == DXGI_FORMAT_P010) {
        if (FAILED(hr = make_array_srv(DXGI_FORMAT_R16_UNORM, srv0))) return hr;
        if (FAILED(hr = make_array_srv(DXGI_FORMAT_R16G16_UNORM, srv1))) return hr;
        ps = ps_p010_pq_.get();
    } else if (actual_fmt == DXGI_FORMAT_NV12) {
        if (FAILED(hr = make_array_srv(DXGI_FORMAT_R8_UNORM, srv0))) return hr;
        if (FAILED(hr = make_array_srv(DXGI_FORMAT_R8G8_UNORM, srv1))) return hr;
        ps = ps_nv12_bt709_.get();
    } else if (actual_fmt == DXGI_FORMAT_AYUV || actual_fmt == DXGI_FORMAT_Y410) {
        const DXGI_FORMAT view_fmt =
            (actual_fmt == DXGI_FORMAT_Y410) ? DXGI_FORMAT_R10G10B10A2_UNORM : DXGI_FORMAT_R8G8B8A8_UNORM;
        if (FAILED(hr = make_array_srv(view_fmt, srv0))) return hr;
        ps = ps_yuv444_.get();
    } else {
        if (FAILED(hr = make_array_srv(actual_fmt, srv0))) return hr;
        ps = ps_bgra_.get();
    }

    const VideoViewportRect rect = draw_cursor ? ComputeLetterboxRect(eff_w, eff_h, target_w, target_h)
                                               : VideoViewportRect{0.0f, 0.0f, 1.0f, 1.0f};
    if (draw_cursor) {
        current_video_rect_ = rect;
    }

    const bool hdr_pass = !force_sdr_tonemap && hdr_output_active_;
    VideoShaderConstants vcb{};
    vcb.uv_scale_x = static_cast<float>(eff_w) / static_cast<float>(std::max<UINT>(1u, tex_desc.Width));
    vcb.uv_scale_y = static_cast<float>(eff_h) / static_cast<float>(std::max<UINT>(1u, tex_desc.Height));
    vcb.array_slice = subresource_index;
    vcb.shader_flags = (hdr_pass ? 1u : 0u) | (actual_fmt == DXGI_FORMAT_Y410 ? 2u : 0u);
    vcb.quad_left = rect.left;
    vcb.quad_top = rect.top;
    vcb.quad_width = rect.width;
    vcb.quad_height = rect.height;

    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (SUCCEEDED(context_->Map(video_cbuffer_.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped))) {
        std::memcpy(mapped.pData, &vcb, sizeof(vcb));
        context_->Unmap(video_cbuffer_.get(), 0);
    }

    constexpr float kClearColor[4] = {0.0f, 0.0f, 0.0f, 1.0f};
    ID3D11RenderTargetView* rtvs[1] = {target_rtv};
    context_->OMSetRenderTargets(1, rtvs, nullptr);
    context_->ClearRenderTargetView(target_rtv, kClearColor);

    D3D11_VIEWPORT vp{};
    vp.TopLeftX = 0.0f;
    vp.TopLeftY = 0.0f;
    vp.Width = static_cast<float>(target_w);
    vp.Height = static_cast<float>(target_h);
    vp.MinDepth = 0.0f;
    vp.MaxDepth = 1.0f;
    context_->RSSetViewports(1, &vp);
    context_->RSSetState(rasterizer_state_.get());

    context_->IASetInputLayout(nullptr);
    context_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    context_->VSSetShader(vs_fullscreen_.get(), nullptr, 0);
    ID3D11Buffer* cbs[1] = {video_cbuffer_.get()};
    context_->VSSetConstantBuffers(0, 1, cbs);
    context_->PSSetConstantBuffers(0, 1, cbs);
    context_->PSSetShader(ps, nullptr, 0);

    ID3D11SamplerState* samplers[1] = {linear_sampler_.get()};
    context_->PSSetSamplers(0, 1, samplers);
    ID3D11ShaderResourceView* srvs[2] = {srv0.get(), srv1.get()};
    context_->PSSetShaderResources(0, 2, srvs);
    context_->Draw(4, 0);

    if (draw_cursor) {
        DrawHardwareCursor(rect, eff_w, eff_h);
    }

    ID3D11ShaderResourceView* null_srvs[2] = {nullptr, nullptr};
    context_->PSSetShaderResources(0, 2, null_srvs);
    return S_OK;
}

HRESULT D3D11SwapChainRenderer::DrawFrameInternal(ID3D11Texture2D* video_texture, UINT subresource_index,
                                                  uint32_t video_width, uint32_t video_height, DXGI_FORMAT format,
                                                  uint32_t vx_flags) {
    if (!swap_chain_ || !rtv_ || !video_texture) return E_UNEXPECTED;

    if (frame_latency_waitable_) {
        WaitForSingleObjectEx(frame_latency_waitable_.get(), 16, TRUE);
    }

    const bool stream_hdr = (vx_flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0 || format == DXGI_FORMAT_P010;
    if (stream_hdr && !hdr_output_active_) {
        ConfigureColorSpace(true);
    }

    HRESULT hr = RenderVideoPassToTarget(rtv_.get(), surface_width_, surface_height_, video_texture, subresource_index,
                                         video_width, video_height, format, vx_flags, false, true);
    if (FAILED(hr)) return hr;

    const bool use_tearing =
        !composition_mode_ && tearing_supported_ && allow_tearing_enabled_.load(std::memory_order_relaxed);
    const UINT present_flags = use_tearing ? DXGI_PRESENT_ALLOW_TEARING : 0u;
    return swap_chain_->Present(0, present_flags);
}

HRESULT D3D11SwapChainRenderer::RenderVideoTexture(ID3D11Texture2D* video_texture, UINT subresource_index,
                                                   uint32_t video_width, uint32_t video_height, DXGI_FORMAT format,
                                                   uint32_t vx_flags) {
    std::scoped_lock lock(render_mutex_);
    last_video_tex_ = video_texture;
    last_subresource_index_ = subresource_index;
    last_video_width_ = video_width;
    last_video_height_ = video_height;
    last_video_format_ = format;
    last_video_flags_ = vx_flags;
    return DrawFrameInternal(video_texture, subresource_index, video_width, video_height, format, vx_flags);
}

HRESULT D3D11SwapChainRenderer::PresentCursorOnly() {
    std::scoped_lock lock(render_mutex_);
    if (!last_video_tex_) return S_FALSE;
    return DrawFrameInternal(last_video_tex_.get(), last_subresource_index_, last_video_width_, last_video_height_,
                             last_video_format_, last_video_flags_);
}

HRESULT D3D11SwapChainRenderer::CaptureCurrentFramePng(std::vector<uint8_t>& out_png_bytes) {
    out_png_bytes.clear();
    std::vector<uint8_t> bgra_copy;
    uint32_t w = 0;
    uint32_t h = 0;

    {
        std::scoped_lock lock(render_mutex_);
        if (!device_ || !context_ || !last_video_tex_) {
            return E_UNEXPECTED;
        }
        D3D11_TEXTURE2D_DESC src_desc{};
        last_video_tex_->GetDesc(&src_desc);
        w = last_video_width_ > 0 ? std::min(last_video_width_, src_desc.Width) : src_desc.Width;
        h = last_video_height_ > 0 ? std::min(last_video_height_, src_desc.Height) : src_desc.Height;
        if (w == 0 || h == 0) return E_FAIL;

        D3D11_TEXTURE2D_DESC rt_desc{};
        rt_desc.Width = w;
        rt_desc.Height = h;
        rt_desc.MipLevels = 1;
        rt_desc.ArraySize = 1;
        rt_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        rt_desc.SampleDesc.Count = 1;
        rt_desc.Usage = D3D11_USAGE_DEFAULT;
        rt_desc.BindFlags = D3D11_BIND_RENDER_TARGET;

        wil::com_ptr<ID3D11Texture2D> offscreen_rt;
        HRESULT hr = device_->CreateTexture2D(&rt_desc, nullptr, &offscreen_rt);
        if (FAILED(hr)) return hr;

        wil::com_ptr<ID3D11RenderTargetView> offscreen_rtv;
        hr = device_->CreateRenderTargetView(offscreen_rt.get(), nullptr, &offscreen_rtv);
        if (FAILED(hr)) return hr;

        hr = RenderVideoPassToTarget(offscreen_rtv.get(), w, h, last_video_tex_.get(), last_subresource_index_, w, h,
                                     last_video_format_, last_video_flags_, true, false);
        if (FAILED(hr)) return hr;

        D3D11_TEXTURE2D_DESC st_desc = rt_desc;
        st_desc.Usage = D3D11_USAGE_STAGING;
        st_desc.BindFlags = 0;
        st_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;

        wil::com_ptr<ID3D11Texture2D> staging;
        hr = device_->CreateTexture2D(&st_desc, nullptr, &staging);
        if (FAILED(hr)) return hr;

        context_->CopyResource(staging.get(), offscreen_rt.get());

        D3D11_MAPPED_SUBRESOURCE mapped{};
        hr = context_->Map(staging.get(), 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr)) return hr;
        auto unmap_guard = wil::scope_exit([&] { context_->Unmap(staging.get(), 0); });

        bgra_copy.resize(static_cast<size_t>(w) * h * 4);
        for (uint32_t row = 0; row < h; ++row) {
            std::memcpy(bgra_copy.data() + static_cast<size_t>(row) * w * 4,
                        static_cast<const uint8_t*>(mapped.pData) + static_cast<size_t>(row) * mapped.RowPitch,
                        static_cast<size_t>(w) * 4);
        }
    }

    wil::com_ptr<IStream> mem_stream;
    HRESULT hr = CreateStreamOnHGlobal(nullptr, TRUE, &mem_stream);
    if (FAILED(hr)) return hr;

    hr = EncodeBgraToPngStream(mem_stream.get(), bgra_copy.data(), w, h, w * 4);
    if (FAILED(hr)) return hr;

    HGLOBAL hglobal = nullptr;
    hr = GetHGlobalFromStream(mem_stream.get(), &hglobal);
    if (FAILED(hr) || !hglobal) return E_FAIL;

    STATSTG stat{};
    mem_stream->Stat(&stat, STATFLAG_NONAME);
    const size_t png_size = static_cast<size_t>(stat.cbSize.QuadPart);
    if (png_size == 0) return E_FAIL;

    void* ptr = GlobalLock(hglobal);
    if (!ptr) return E_FAIL;
    auto unlock_guard = wil::scope_exit([&] { GlobalUnlock(hglobal); });

    out_png_bytes.assign(static_cast<const uint8_t*>(ptr), static_cast<const uint8_t*>(ptr) + png_size);
    return S_OK;
}

HRESULT D3D11SwapChainRenderer::SaveScreenshotPng(std::wstring_view output_path) {
    if (output_path.empty()) return E_INVALIDARG;
    std::vector<uint8_t> png_bytes;
    HRESULT hr = CaptureCurrentFramePng(png_bytes);
    if (FAILED(hr) || png_bytes.empty()) return hr;

    const std::wstring path_owned(output_path);
    wil::unique_hfile file(CreateFileW(path_owned.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                       FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!file) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    DWORD written = 0;
    if (!WriteFile(file.get(), png_bytes.data(), static_cast<DWORD>(png_bytes.size()), &written, nullptr) ||
        written != png_bytes.size()) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    return S_OK;
}

HRESULT D3D11SwapChainRenderer::StartRecordingMp4(std::wstring_view output_path, uint32_t width, uint32_t height,
                                                  uint32_t fps, VideoCodec codec) {
    if (output_path.empty() || width == 0 || height == 0) return E_INVALIDARG;
    StopRecordingMp4();

    std::scoped_lock lock(record_mutex_);
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) return hr;
    record_mf_started_ = true;

    wil::com_ptr<IMFAttributes> attrs;
    hr = MFCreateAttributes(&attrs, 2);
    if (FAILED(hr)) {
        MFShutdown();
        record_mf_started_ = false;
        return hr;
    }
    attrs->SetGUID(MF_TRANSCODE_CONTAINERTYPE, MFTranscodeContainerType_MPEG4);
    attrs->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, TRUE);

    const std::wstring path_owned(output_path);
    hr = MFCreateSinkWriterFromURL(path_owned.c_str(), nullptr, attrs.get(), &sink_writer_);
    if (FAILED(hr)) {
        MFShutdown();
        record_mf_started_ = false;
        return hr;
    }

    GUID subtype = MFVideoFormat_HEVC;
    if (codec == VideoCodec::H264) {
        subtype = MFVideoFormat_H264;
    } else if (codec == VideoCodec::AV1) {
        subtype = kVeloxVideoFormatAV1;
    }

    const uint32_t clamped_fps = std::clamp(fps, 15u, 240u);
    wil::com_ptr<IMFMediaType> media_type;
    hr = MFCreateMediaType(&media_type);
    if (FAILED(hr)) {
        sink_writer_.reset();
        MFShutdown();
        record_mf_started_ = false;
        return hr;
    }
    media_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    media_type->SetGUID(MF_MT_SUBTYPE, subtype);
    media_type->SetUINT32(MF_MT_AVG_BITRATE, 40000000);
    media_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    MFSetAttributeSize(media_type.get(), MF_MT_FRAME_SIZE, width, height);
    MFSetAttributeRatio(media_type.get(), MF_MT_FRAME_RATE, clamped_fps, 1);
    MFSetAttributeRatio(media_type.get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);

    hr = sink_writer_->AddStream(media_type.get(), &record_stream_index_);
    if (SUCCEEDED(hr)) {
        hr = sink_writer_->SetInputMediaType(record_stream_index_, media_type.get(), nullptr);
    }
    if (SUCCEEDED(hr)) {
        hr = sink_writer_->BeginWriting();
    }
    if (FAILED(hr)) {
        sink_writer_.reset();
        MFShutdown();
        record_mf_started_ = false;
        return hr;
    }

    record_seen_keyframe_ = false;
    record_base_pts_us_ = 0;
    record_fps_ = clamped_fps;
    recording_active_.store(true, std::memory_order_release);
    return S_OK;
}

HRESULT D3D11SwapChainRenderer::WriteRecordingVideoPacket(std::span<const uint8_t> annexb_nal, uint64_t pts_us,
                                                          bool is_keyframe) {
    if (!recording_active_.load(std::memory_order_acquire) || annexb_nal.empty()) {
        return S_FALSE;
    }
    std::scoped_lock lock(record_mutex_);
    if (!sink_writer_) return E_UNEXPECTED;

    if (!record_seen_keyframe_) {
        if (!is_keyframe) {
            return S_FALSE; // Wait for clean IDR start so MP4 is immediately playable
        }
        record_seen_keyframe_ = true;
        record_base_pts_us_ = pts_us;
    }

    wil::com_ptr<IMFMediaBuffer> buf;
    HRESULT hr = MFCreateMemoryBuffer(static_cast<DWORD>(annexb_nal.size()), &buf);
    if (FAILED(hr)) return hr;

    BYTE* dst = nullptr;
    hr = buf->Lock(&dst, nullptr, nullptr);
    if (FAILED(hr)) return hr;
    std::memcpy(dst, annexb_nal.data(), annexb_nal.size());
    buf->Unlock();
    buf->SetCurrentLength(static_cast<DWORD>(annexb_nal.size()));

    wil::com_ptr<IMFSample> sample;
    hr = MFCreateSample(&sample);
    if (FAILED(hr)) return hr;
    sample->AddBuffer(buf.get());

    const uint64_t rel_us = (pts_us >= record_base_pts_us_) ? (pts_us - record_base_pts_us_) : 0ull;
    sample->SetSampleTime(static_cast<LONGLONG>(rel_us * 10ull));
    sample->SetSampleDuration(static_cast<LONGLONG>(10000000ull / std::max<uint32_t>(1u, record_fps_)));
    if (is_keyframe) {
        sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
    }
    return sink_writer_->WriteSample(record_stream_index_, sample.get());
}

HRESULT D3D11SwapChainRenderer::StopRecordingMp4() {
    recording_active_.store(false, std::memory_order_release);
    std::scoped_lock lock(record_mutex_);
    HRESULT hr = S_OK;
    if (sink_writer_) {
        hr = sink_writer_->Finalize();
        sink_writer_.reset();
    }
    if (record_mf_started_) {
        MFShutdown();
        record_mf_started_ = false;
    }
    record_seen_keyframe_ = false;
    return hr;
}

void D3D11SwapChainRenderer::Shutdown() {
    (void)StopRecordingMp4();
    std::scoped_lock lock(render_mutex_);
    last_video_tex_.reset();
    cursor_cache_.clear();
    cursor_lru_.clear();
    rtv_.reset();
    swap_chain_.reset();
    frame_latency_waitable_.reset();
    video_cbuffer_.reset();
    cursor_cbuffer_.reset();
    rasterizer_state_.reset();
    alpha_blend_state_.reset();
    linear_sampler_.reset();
    ps_cursor_.reset();
    ps_bgra_.reset();
    ps_yuv444_.reset();
    ps_p010_pq_.reset();
    ps_nv12_bt709_.reset();
    vs_cursor_.reset();
    vs_fullscreen_.reset();
    context_.reset();
    device_.reset();
    factory_.reset();
}

} // namespace velox::media
