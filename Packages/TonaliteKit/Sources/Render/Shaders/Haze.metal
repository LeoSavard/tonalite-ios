// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Dehaze's map, on the GPU. Reference: Sources/Develop/Haze.swift, which describes each step; keep the two identical.
// Ported from Tonalité's WGSL (tonality-editor, shaders/client/haze_dark.wgsl, haze_min.wgsl, haze_air.wgsl and
// haze_trans.wgsl, the owner's Apache-2.0 work): the dark channel prior (He, Sun and Tang, CVPR 2009 / TPAMI 2011) on
// the frame averaged down (LocalMap.metal's `small`), its transmission refined by the guided filter's passes there.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

constant float3 kHazeLuma = float3(0.2627f, 0.6780f, 0.0593f);

// The dark channel before its patch minimum: each texel's white-balanced colour and its smallest channel divided by
// the airlight's — with an airlight of 1 the plain dark channel, which finds the airlight; with the airlight found,
// the normalised one, which gives the transmission.
kernel void haze_dark(
    texture2d<float, access::read> small [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    texture2d<float, access::read> air [[texture(2)]],
    constant float4 *wb [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3x3 m = float3x3(wb[0].xyz, wb[1].xyz, wb[2].xyz);
    const float3 c = max(m * small.read(gid).rgb, float3(0.0f));
    const float3 a = max(air.read(uint2(0, 0)).rgb, float3(1e-6f));
    const float3 n = c / a;
    dst.write(float4(c, min(n.r, min(n.g, n.b))), gid);
}

// The dark channel's minimum over a square patch, one axis per pass (`radiusAxis.y`: 0 across, 1 down),
// `radiusAxis.x` texels each way, the window clamped at the edges; the colour rides along unchanged.
kernel void haze_min(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant uint2 &radiusAxis [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 size = int2(dst.get_width(), dst.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    const int r = int(radiusAxis.x);
    const int2 dir = radiusAxis.y == 1 ? int2(0, 1) : int2(1, 0);
    const int2 last = size - 1;
    float m = 1e30f;
    for (int i = -r; i <= r; i++) {
        m = min(m, src.read(uint2(clamp(int2(gid) + dir * i, int2(0), last))).a);
    }
    dst.write(float4(src.read(gid).rgb, m), gid);
}

// The airlight, by one threadgroup over the whole map — the colour of the haziest place, where the patch-minimum
// dark channel is greatest (He et al. §4.4; ties go to the brighter), into a 1×1 texture. Kept on the GPU, so the
// passes need no read-back.
kernel void haze_air(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint li [[thread_index_in_threadgroup]])
{
    threadgroup float bestDark[256];
    threadgroup float bestLum[256];
    threadgroup float3 bestRGB[256];
    const uint2 size = uint2(src.get_width(), src.get_height());
    const uint n = size.x * size.y;
    float d = -1.0f;
    float l = -1.0f;
    float3 c = float3(1.0f);
    for (uint i = li; i < n; i += 256) {
        const float4 t = src.read(uint2(i % size.x, i / size.x));
        const float lum = dot(t.rgb, kHazeLuma);
        if (t.a > d || (t.a == d && lum > l)) {
            d = t.a;
            l = lum;
            c = t.rgb;
        }
    }
    bestDark[li] = d;
    bestLum[li] = l;
    bestRGB[li] = c;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128; s > 0; s >>= 1) {
        if (li < s) {
            const uint o = li + s;
            if (bestDark[o] > bestDark[li] || (bestDark[o] == bestDark[li] && bestLum[o] > bestLum[li])) {
                bestDark[li] = bestDark[o];
                bestLum[li] = bestLum[o];
                bestRGB[li] = bestRGB[o];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (li == 0) { dst.write(float4(max(bestRGB[0], float3(1e-6f)), 1.0f), uint2(0, 0)); }
}

// The coarse transmission from the normalised dark channel's patch minimum, t = 1 − ω·dark (He et al., eq. 12; ω
// keeps a trace of haze, as distance needs), for the guided filter to refine against the picture.
kernel void haze_trans(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float &omega [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float t = clamp(1.0f - omega * src.read(gid).a, 0.0f, 1.0f);
    dst.write(float4(t, t, t, 1.0f), gid);
}
