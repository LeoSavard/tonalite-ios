// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Highlights by region's map, on the GPU. Reference: Sources/Develop/LocalMap.swift, which describes each step; keep
// the two identical. Ported from Tonalité's WGSL (tonality-editor, shaders/client/map_down.wgsl, guided_stats.wgsl,
// guided_box.wgsl and guided_coef.wgsl, the owner's Apache-2.0 work): the clarity band's self-guided filter of the
// frame's log luminance (He, Sun and Tang, "Guided Image Filtering", TPAMI 2013).

#include <metal_stdlib>
using namespace metal;

constant float3 kGuideLuma = float3(0.2627f, 0.6780f, 0.0593f);
constant float kLogFloor = 0.000244140625f;

// The frame averaged down by `k` in each direction, then its guide (log₂ luminance) and the guide's square: the
// self-guided filter's statistics, its input being its guide.
kernel void localmap_down(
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
    const float g = log2(max(dot(sum / max(n, 1.0f), kGuideLuma), kLogFloor));
    dst.write(float4(g, g * g, 0.0f, 0.0f), gid);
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

// The window's linear model: a = cov(I, I) / (var(I) + ε), b = mean(I) − a·mean(I).
kernel void localmap_coef(
    texture2d<float, access::read> means [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float &eps [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float4 m = means.read(gid);
    const float variance = max(m.y - m.x * m.x, 0.0f);
    const float covariance = m.y - m.x * m.x;
    const float a = covariance / (variance + eps);
    dst.write(float4(a, m.x - a * m.x, 0.0f, 0.0f), gid);
}
