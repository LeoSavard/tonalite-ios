// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sky's edge on the GPU: Apple's sky matte brought to the frame's resolution by a colour guided filter, the frame
// as its guide (He, Sun and Tang, "Guided Image Filtering", TPAMI 2013), in its fast form (He and Sun, "Fast Guided
// Filter", 2015). Reference: Sources/Masks/SkyMatte.swift, which describes each step; keep the two identical. The
// window means are LocalMap.metal's `localmap_box`.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

// SkyMatte.guideGain.
constant float kSkyGuideGain = 2.0f;

// The guide of a channel: one stop up, clipped at 1, sRGB-encoded.
static float skyEncode(float v) {
    const float x = clamp(v * kSkyGuideGain, 0.0f, 1.0f);
    return x <= 0.0031308f ? 12.92f * x : 1.055f * precise::pow(x, 1.0f / 2.4f) - 0.055f;
}

static float3 skyGuide(float3 c) {
    return float3(skyEncode(c.r), skyEncode(c.g), skyEncode(c.b));
}

// `t` at `f` in texels, 0 the first texel's centre: bilinear, clamped at the edges.
static float4 skyBilinear(texture2d<float, access::read> t, float2 f) {
    const int2 last = int2(t.get_width(), t.get_height()) - 1;
    const float2 f0 = floor(f);
    const float2 w = f - f0;
    const int2 lo = clamp(int2(f0), int2(0), last);
    const int2 hi = clamp(int2(f0) + 1, int2(0), last);
    const float4 top = mix(t.read(uint2(lo.x, lo.y)), t.read(uint2(hi.x, lo.y)), w.x);
    const float4 bottom = mix(t.read(uint2(lo.x, hi.y)), t.read(uint2(hi.x, hi.y)), w.x);
    return mix(top, bottom, w.y);
}

// The guide and Apple's matte averaged down by `k` onto the grid, with the products the filter's statistics need:
// s0 the guide I and the input p, s1 I·p and I.r², s2 I.r·I.g, I.r·I.b, I.g², I.g·I.b, s3 I.b².
kernel void skymatte_down(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::read> matte [[texture(1)]],
    texture2d<float, access::write> s0 [[texture(2)]],
    texture2d<float, access::write> s1 [[texture(3)]],
    texture2d<float, access::write> s2 [[texture(4)]],
    texture2d<float, access::write> s3 [[texture(5)]],
    constant uint &k [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= s0.get_width() || gid.y >= s0.get_height()) { return; }
    const uint2 full = uint2(src.get_width(), src.get_height());
    const float2 toMatte = float2(matte.get_width(), matte.get_height()) / float2(full);
    float3 sumI = float3(0.0f);
    float sumP = 0.0f;
    float n = 0.0f;
    for (uint j = 0; j < k; j++) {
        for (uint i = 0; i < k; i++) {
            const uint2 p = gid * k + uint2(i, j);
            if (p.x < full.x && p.y < full.y) {
                sumI += skyGuide(src.read(p).rgb);
                sumP += skyBilinear(matte, (float2(p) + 0.5f) * toMatte - 0.5f).r;
                n += 1.0f;
            }
        }
    }
    const float3 I = sumI / n;
    const float P = sumP / n;
    s0.write(float4(I, P), gid);
    s1.write(float4(I * P, I.r * I.r), gid);
    s2.write(float4(I.r * I.g, I.r * I.b, I.g * I.g, I.g * I.b), gid);
    s3.write(float4(I.b * I.b, 0.0f, 0.0f, 0.0f), gid);
}

// Each window's linear model q = a·I + b from the window means: a = (Σ + εU)⁻¹ cov(I, p), b = mean(p) − a·mean(I).
// Written as (a, b).
kernel void skymatte_coef(
    texture2d<float, access::read> m0 [[texture(0)]],
    texture2d<float, access::read> m1 [[texture(1)]],
    texture2d<float, access::read> m2 [[texture(2)]],
    texture2d<float, access::read> m3 [[texture(3)]],
    texture2d<float, access::write> dst [[texture(4)]],
    constant float &eps [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float4 a = m0.read(gid), b = m1.read(gid), c = m2.read(gid), d = m3.read(gid);
    const float3 I = a.rgb;
    const float P = a.a;
    const float s00 = b.a - I.r * I.r + eps, s01 = c.x - I.r * I.g, s02 = c.y - I.r * I.b;
    const float s11 = c.z - I.g * I.g + eps, s12 = c.w - I.g * I.b, s22 = d.x - I.b * I.b + eps;
    const float3 cov = b.rgb - I * P;
    const float i00 = s11 * s22 - s12 * s12, i01 = s02 * s12 - s01 * s22, i02 = s01 * s12 - s02 * s11;
    const float i11 = s00 * s22 - s02 * s02, i12 = s01 * s02 - s00 * s12, i22 = s00 * s11 - s01 * s01;
    const float det = s00 * i00 + s01 * i01 + s02 * i02;
    const float3 model = float3(
        i00 * cov.r + i01 * cov.g + i02 * cov.b,
        i01 * cov.r + i11 * cov.g + i12 * cov.b,
        i02 * cov.r + i12 * cov.g + i22 * cov.b) / det;
    dst.write(float4(model, P - dot(model, I)), gid);
}

// The averaged models, read between the grid's texels, applied to each pixel's own guide.
kernel void skymatte_apply(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::read> coef [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant uint &k [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float4 m = skyBilinear(coef, (float2(gid) + 0.5f) / float(k) - 0.5f);
    const float q = dot(m.rgb, skyGuide(src.read(gid).rgb)) + m.a;
    dst.write(float4(clamp(q, 0.0f, 1.0f)), gid);
}
