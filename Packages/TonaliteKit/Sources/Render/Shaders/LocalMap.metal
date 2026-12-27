// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The local-contrast map, on the GPU: what Texture and Clarity read, and Highlights by region. Reference:
// Sources/Develop/LocalMap.swift, which describes each step; keep the two identical. Ported from Tonalité's WGSL
// (tonality-editor, shaders/client/map_down.wgsl, guided_stats.wgsl, guided_box.wgsl, guided_coef.wgsl and
// local_pack.wgsl, the owner's Apache-2.0 work): two self-guided filters of the frame's log luminance (He, Sun and
// Tang, "Guided Image Filtering", TPAMI 2013), the texture band's and the clarity band's, packed side by side. The
// guided passes are general — an input filtered against the guide — so the haze map (Haze.metal) refines its
// transmission with them.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

constant float3 kGuideLuma = float3(0.2627f, 0.6780f, 0.0593f);
constant float kLogFloor = 0.000244140625f;

// The frame averaged down by `k` in each direction: the maps' source (`small`).
kernel void localmap_small(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant uint &k [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const uint2 full = uint2(src.get_width(), src.get_height());
    float3 sum = float3(0.0f);
    float n = 0.0f;
    for (uint j = 0; j < k; j++) {
        for (uint i = 0; i < k; i++) {
            const uint2 p = gid * k + uint2(i, j);
            if (p.x < full.x && p.y < full.y) {
                sum += src.read(p).rgb;
                n += 1.0f;
            }
        }
    }
    dst.write(float4(sum / max(n, 1.0f), 1.0f), gid);
}

// The guided filter's statistics per texel: the guide I (the small frame's log₂ luminance), the input p, I·p and
// I·I. Self-guided (`selfGuided` 1) the input is the guide itself; otherwise `input`'s first channel.
kernel void localmap_stats(
    texture2d<float, access::read> small [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    texture2d<float, access::read> input [[texture(2)]],
    constant uint &selfGuided [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float i = log2(max(dot(small.read(gid).rgb, kGuideLuma), kLogFloor));
    const float p = selfGuided == 1 ? i : input.read(gid).x;
    dst.write(float4(i, p, i * p, i * i), gid);
}

// A box mean of radius `r` along one axis (0 across, 1 down); at the edge the window is cut, and the mean is over
// what remains.
kernel void localmap_box(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant uint2 &radiusAxis [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 size = int2(dst.get_width(), dst.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    const int r = int(radiusAxis.x);
    const int2 step = radiusAxis.y == 1 ? int2(0, 1) : int2(1, 0);
    float4 sum = float4(0.0f);
    float n = 0.0f;
    for (int k = -r; k <= r; k++) {
        const int2 at = int2(gid) + step * k;
        if (all(at >= int2(0)) && all(at < size)) {
            sum += src.read(uint2(at));
            n += 1.0f;
        }
    }
    dst.write(sum / n, gid);
}

// The window's linear model: a = cov(I, p) / (var(I) + ε), b = mean(p) − a·mean(I).
kernel void localmap_coef(
    texture2d<float, access::read> means [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float &eps [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float4 m = means.read(gid);
    const float variance = max(m.w - m.x * m.x, 0.0f);
    const float covariance = m.z - m.x * m.y;
    const float a = covariance / (variance + eps);
    dst.write(float4(a, m.y - a * m.x, 0.0f, 0.0f), gid);
}

// The texture band's coefficients (a, b) and the clarity band's, side by side in one texel for develop to read.
kernel void localmap_pack(
    texture2d<float, access::read> fine [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    texture2d<float, access::read> mid [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    dst.write(float4(fine.read(gid).xy, mid.read(gid).xy), gid);
}
