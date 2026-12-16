#include <metal_stdlib>
using namespace metal;

struct VideoUniforms {
    float2 scale;
    float2 offset;
    uint32_t colorSpace;   // 0 = BT.709 SDR, 1 = BT.2020 PQ HDR10 / HDR Vivid
    uint32_t fullRange;    // 0 = video (limited) range, 1 = full range
    uint32_t is10Bit;      // 0 = 8-bit bi-planar, 1 = 10-bit (MSB-aligned in 16-bit)
    float edrHeadroom;     // NSScreen.maximumExtendedDynamicRangeColorComponentValue (>= 1.0)
    uint32_t targetLinear; // 0 = sRGB/bgra8Unorm target, 1 = extendedLinearDisplayP3 rgba16Float target
    uint32_t _pad0;
    uint32_t _pad1;
    uint32_t _pad2;
};

struct CursorUniforms {
    float2 originNDC;      // Top-left corner in NDC [-1, 1]
    float2 sizeNDC;        // Width (+right), Height (-down) in NDC
    float opacity;
    uint32_t targetLinear; // 1 when drawing onto extendedLinearDisplayP3 rgba16Float EDR target
    float2 _pad;
};

struct QuadOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex QuadOut videoVertexShader(
    uint vertexID [[vertex_id]],
    constant VideoUniforms& uniforms [[buffer(0)]]
) {
    constexpr float2 positions[4] = {
        float2(-1.0,  1.0),
        float2(-1.0, -1.0),
        float2( 1.0,  1.0),
        float2( 1.0, -1.0)
    };
    constexpr float2 texCoords[4] = {
        float2(0.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 0.0),
        float2(1.0, 1.0)
    };

    QuadOut out;
    float2 pos = positions[vertexID] * uniforms.scale + uniforms.offset;
    out.position = float4(pos, 0.0, 1.0);
    out.texCoord = texCoords[vertexID];
    return out;
}

static inline float3 srgbToLinear(float3 c) {
    float3 low = c / 12.92;
    float3 high = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
    return select(high, low, c <= 0.04045);
}

static inline float3 linearToSrgb(float3 c) {
    c = max(c, float3(0.0));
    float3 low = c * 12.92;
    float3 high = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
    return select(high, low, c <= 0.0031308);
}

static inline float3 pqToLinearNits(float3 pq) {
    constexpr float m1 = 0.1593017578125;
    constexpr float m2 = 78.84375;
    constexpr float c1 = 0.8359375;
    constexpr float c2 = 18.8515625;
    constexpr float c3 = 18.6875;

    float3 clamped = clamp(pq, float3(0.0), float3(1.0));
    float3 p = pow(clamped, float3(1.0 / m2));
    float3 num = max(p - c1, float3(0.0));
    float3 den = max(c2 - c3 * p, float3(1e-6));
    return pow(num / den, float3(1.0 / m1)) * 10000.0;
}

static inline float3 bt2020ToDisplayP3(float3 rgb2020) {
    float r =  1.34357825 * rgb2020.r - 0.28217967 * rgb2020.g - 0.06139858 * rgb2020.b;
    float g = -0.06529745 * rgb2020.r + 1.07578792 * rgb2020.g - 0.01049046 * rgb2020.b;
    float b =  0.00282179 * rgb2020.r - 0.01959849 * rgb2020.g + 1.01677670 * rgb2020.b;
    return float3(r, g, b);
}

static inline float3 bt709ToDisplayP3(float3 rgb709) {
    float r = 0.82246197 * rgb709.r + 0.17753803 * rgb709.g;
    float g = 0.03319420 * rgb709.r + 0.96680580 * rgb709.g;
    float b = 0.01708263 * rgb709.r + 0.07239744 * rgb709.g + 0.91051993 * rgb709.b;
    return float3(r, g, b);
}

static inline float3 toneMapToHeadroom(float3 linearEdr, float headroom) {
    float maxH = max(headroom, 1.0);
    float peak = max(linearEdr.r, max(linearEdr.g, linearEdr.b));
    if (peak <= maxH || peak <= 1e-6) {
        return linearEdr;
    }
    // Smooth shoulder compression preserving hue & saturation when highlights exceed panel EDR headroom.
    float knee = maxH * 0.85;
    float excess = peak - knee;
    float range = max(maxH - knee, 0.05);
    float mappedPeak = knee + (range * excess) / (range + excess);
    return linearEdr * (mappedPeak / peak);
}

fragment float4 videoFragmentBiPlanar(
    QuadOut in [[stage_in]],
    texture2d<float, access::sample> lumaTex [[texture(0)]],
    texture2d<float, access::sample> chromaTex [[texture(1)]],
    constant VideoUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);

    float yRaw = lumaTex.sample(s, in.texCoord).r;
    float2 cbcrRaw = chromaTex.sample(s, in.texCoord).rg;

    float y;
    float2 uv;

    if (uniforms.fullRange != 0u) {
        y = yRaw;
        uv = cbcrRaw - float2(0.5);
    } else if (uniforms.is10Bit != 0u) {
        // 10-bit video range MSB-aligned in 16-bit normalized storage (Y: 64..940, CbCr: 64..960)
        y = (yRaw - 0.062501) * 1.168950;
        uv = (cbcrRaw - float2(0.500008)) * 1.142857;
    } else {
        // 8-bit video range (Y: 16..235, CbCr: 16..240)
        y = (yRaw - 0.062745) * 1.164384;
        uv = (cbcrRaw - float2(0.501961)) * 1.138393;
    }

    float3 rgb;
    if (uniforms.colorSpace == 1u) {
        // ITU-R BT.2020 NCL Y'CbCr -> R'G'B' (PQ)
        float3 pqRgb;
        pqRgb.r = y + 1.474600 * uv.y;
        pqRgb.g = y - 0.164553 * uv.x - 0.571353 * uv.y;
        pqRgb.b = y + 1.881400 * uv.x;

        // ST.2084 PQ EOTF -> linear BT.2020 nits -> EDR luminance (203 nits = 1.0 SDR white)
        float3 linear2020Edr = pqToLinearNits(pqRgb) / 203.0;
        float3 linearP3 = bt2020ToDisplayP3(linear2020Edr);
        linearP3 = max(linearP3, float3(0.0));
        linearP3 = toneMapToHeadroom(linearP3, uniforms.edrHeadroom);

        if (uniforms.targetLinear != 0u) {
            rgb = linearP3;
        } else {
            rgb = linearToSrgb(clamp(linearP3, float3(0.0), float3(1.0)));
        }
    } else {
        // ITU-R BT.709 Y'CbCr -> R'G'B' (SDR NV12 & SDR YUV 4:4:4)
        float3 sdrRgb;
        sdrRgb.r = y + 1.574800 * uv.y;
        sdrRgb.g = y - 0.187324 * uv.x - 0.468124 * uv.y;
        sdrRgb.b = y + 1.855600 * uv.x;
        sdrRgb = clamp(sdrRgb, float3(0.0), float3(1.0));

        if (uniforms.targetLinear != 0u) {
            rgb = bt709ToDisplayP3(srgbToLinear(sdrRgb));
        } else {
            rgb = sdrRgb;
        }
    }

    return float4(rgb, 1.0);
}

fragment float4 videoFragmentBGRA(
    QuadOut in [[stage_in]],
    texture2d<float, access::sample> bgraTex [[texture(0)]],
    constant VideoUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = bgraTex.sample(s, in.texCoord);
    if (uniforms.targetLinear != 0u) {
        return float4(bt709ToDisplayP3(srgbToLinear(c.rgb)), 1.0);
    }
    return float4(c.rgb, 1.0);
}

vertex QuadOut cursorVertexShader(
    uint vertexID [[vertex_id]],
    constant CursorUniforms& uniforms [[buffer(0)]]
) {
    constexpr float2 unitCorner[4] = {
        float2(0.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 0.0),
        float2(1.0, 1.0)
    };

    float2 corner = unitCorner[vertexID];
    QuadOut out;
    out.position = float4(uniforms.originNDC + corner * uniforms.sizeNDC, 0.0, 1.0);
    out.texCoord = corner;
    return out;
}

fragment float4 cursorFragmentShader(
    QuadOut in [[stage_in]],
    texture2d<float, access::sample> cursorTex [[texture(0)]],
    constant CursorUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 sampleColor = cursorTex.sample(s, in.texCoord);
    float alpha = sampleColor.a * uniforms.opacity;
    if (alpha <= 0.001) {
        discard_fragment();
    }
    if (uniforms.targetLinear != 0u) {
        // Unpremultiply -> convert sRGB to linear Display P3 -> re-premultiply for EDR blend.
        float3 straight = sampleColor.rgb / max(sampleColor.a, 1e-4);
        float3 linearRgb = bt709ToDisplayP3(srgbToLinear(clamp(straight, float3(0.0), float3(1.0))));
        return float4(linearRgb * alpha, alpha);
    }
    return float4(sampleColor.rgb * uniforms.opacity, alpha);
}
