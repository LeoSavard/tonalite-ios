// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens correction and defringe on the GPU. Reference: Sources/Develop/Lens.swift (`LensModel.remap`,
// `DefringeFilter.apply`), which describes each step; keep the two identical. Ported from Tonalité's WGSL
// (tonality-editor, shaders/client/lens.wgsl and defringe.wgsl, the owner's Apache-2.0 work).

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

// The radial model's parameters for one texture (Develop's `LensModel.Params`), in frame pixels.
struct LensParams {
    float2 center;
    float2 outOffset;
    float2 inOffset;
    float halfDiag;
    float zoom;
    float rScale;
    uint flags;
};

constant uint kLensChromatic = 2u;
constant int kLensKnots = 64;

// The four curves at radius r (knots evenly spaced; linear between them; held at the ends).
static inline float4 lensAt(constant float4 *knots, float rScale, float r) {
    const float x = clamp(r * rScale, 0.0f, float(kLensKnots - 1));
    const int i = min(int(floor(x)), kLensKnots - 2);
    const float t = x - float(i);
    return knots[i] + (knots[i + 1] - knots[i]) * t;
}

static inline float4 catmullRom(float t) {
    const float t2 = t * t, t3 = t2 * t;
    return float4(-0.5f * t3 + t2 - 0.5f * t, 1.5f * t3 - 2.5f * t2 + 1.0f, -1.5f * t3 + 2.0f * t2 + 0.5f * t, 0.5f * t3 - 0.5f * t2);
}

// A bicubic read of `src` at a frame position: taps clamped to the texture, the result floored at 0.
static inline float3 lensRead(texture2d<float, access::read> src, float2 frame, float2 inOffset) {
    const float2 q = frame - inOffset - 0.5f;
    const float2 base = floor(q);
    const float4 wx = catmullRom(q.x - base.x), wy = catmullRom(q.y - base.y);
    const int2 b = int2(base) - 1;
    const int2 last = int2(src.get_width(), src.get_height()) - 1;
    float3 acc = 0.0f;
    for (int j = 0; j < 4; j++) {
        float3 row = 0.0f;
        for (int i = 0; i < 4; i++) {
            const int2 p = clamp(b + int2(i, j), int2(0), last);
            row += src.read(uint2(p)).rgb * wx[i];
        }
        acc += row * wy[j];
    }
    return max(acc, 0.0f);
}

kernel void lens_remap(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant LensParams &p [[buffer(0)]],
    constant float4 *knots [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float2 pixel = float2(gid) + 0.5f + p.outOffset;
    const float2 u = (pixel - p.center) / p.halfDiag * p.zoom;
    const float4 k = lensAt(knots, p.rScale, length(u));
    const float2 g = u * k.x;
    const float2 green = p.center + g * p.halfDiag;
    const float gain = lensAt(knots, p.rScale, length((green - p.center) / p.halfDiag)).w;
    float3 c = lensRead(src, green, p.inOffset);
    if (p.flags & kLensChromatic) {
        c.r = lensRead(src, p.center + g * k.y * p.halfDiag, p.inOffset).r;
        c.b = lensRead(src, p.center + g * k.z * p.halfDiag, p.inOffset).b;
    }
    dst.write(float4(c * gain, 1.0f), gid);
}

// MARK: Defringe

struct DefringeParams {
    float4 purple;   // amount, hue from, hue to (radians), 0
    float4 green;
    int reach;
    int pad0, pad1, pad2;
};

constant float3 kDefringeLuma = float3(0.2627f, 0.6780f, 0.0593f);
constant float kTau = 6.283185307179586f;

static inline float3 defringeToSRGB(float3 c) {
    return float3(1.6604910021f * c.x - 0.5876411388f * c.y - 0.0728498633f * c.z,
                  -0.1245504745f * c.x + 1.1328998971f * c.y - 0.0083494226f * c.z,
                  -0.0181507634f * c.x - 0.100578898f * c.y + 1.1187296614f * c.z);
}

static inline float signedCbrt(float v) { return v < 0.0f ? -pow(-v, 1.0f / 3.0f) : pow(v, 1.0f / 3.0f); }

// OKLab hue (0…2π) and chroma of a linear Rec. 2020 colour.
static inline float2 defringeHueChroma(float3 c) {
    const float3 s = defringeToSRGB(c);
    const float l = 0.4122214708f * s.x + 0.5363325363f * s.y + 0.0514459929f * s.z;
    const float m = 0.2119034982f * s.x + 0.6806995451f * s.y + 0.1073969566f * s.z;
    const float q = 0.0883024619f * s.x + 0.2817188376f * s.y + 0.6299787005f * s.z;
    const float l3 = signedCbrt(l), m3 = signedCbrt(m), q3 = signedCbrt(q);
    const float a = 1.9779984951f * l3 - 2.4285922050f * m3 + 0.4505937099f * q3;
    const float b = 0.0259040371f * l3 + 0.7827717662f * m3 - 0.8086757660f * q3;
    float h = atan2(b, a);
    if (h < 0.0f) { h += kTau; }
    return float2(h, sqrt(a * a + b * b));
}

static inline float wrapTau(float x) { return fmod(x + kTau, kTau); }

static inline float inBand(float h, float from, float to) {
    const float soft = 0.1745f;
    const float width = wrapTau(to - from);
    if (wrapTau(h - from) <= width) { return 1.0f; }
    return max(1.0f - wrapTau(from - h) / soft, 0.0f) + max(1.0f - wrapTau(h - to) / soft, 0.0f);
}

static inline float defringeLogY(texture2d<float, access::read> src, int2 p, int2 last) {
    const float3 c = src.read(uint2(clamp(p, int2(0), last))).rgb;
    return log2(max(dot(c, kDefringeLuma), 1e-6f));
}

kernel void lens_defringe(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant DefringeParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3 c = src.read(gid).rgb;
    const float2 hc = defringeHueChroma(c);
    const float weight = p.purple.x * inBand(hc.x, p.purple.y, p.purple.z) + p.green.x * inBand(hc.x, p.green.y, p.green.z);
    if (weight <= 0.0f || hc.y < 0.01f) {
        dst.write(float4(c, 1.0f), gid);
        return;
    }
    const int2 last = int2(src.get_width(), src.get_height()) - 1;
    float2 lo = 1e9f, hi = -1e9f;
    for (int k = -p.reach; k <= p.reach; k++) {
        const float a = defringeLogY(src, int2(gid) + int2(k, 0), last);
        const float b = defringeLogY(src, int2(gid) + int2(0, k), last);
        lo = min(lo, float2(a, b));
        hi = max(hi, float2(a, b));
    }
    const float contrast = max(hi.x - lo.x, hi.y - lo.y);
    const float wgt = clamp(weight * smoothstep(0.7f, 1.5f, contrast), 0.0f, 1.0f);
    const float3 neutral = float3(dot(c, kDefringeLuma));
    dst.write(float4(c + (neutral - c) * wgt, 1.0f), gid);
}
