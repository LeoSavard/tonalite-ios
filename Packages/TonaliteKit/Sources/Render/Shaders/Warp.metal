// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The warp pass: crop, straighten, keystone and quarter turns applied to a developed picture for an export or a
// thumbnail (Tonalité's shaders/server/warp.wgsl). One projective map, computed by `Geometry.warpMatrix`, takes
// each output pixel's centre to the texel it reads; the present kernel applies the same map on the screen. Bicubic
// (Catmull-Rom) reads, clamped at the edge.

#include <metal_stdlib>
using namespace metal;

static inline float4 catmull_rom(float t) {
    const float t2 = t * t, t3 = t2 * t;
    return float4(-0.5f * t3 + t2 - 0.5f * t, 1.5f * t3 - 2.5f * t2 + 1.0f, -1.5f * t3 + 2.0f * t2 + 0.5f * t, 0.5f * t3 - 0.5f * t2);
}

static inline float4 tap(texture2d<float, access::read> src, int2 p) {
    const int2 size = int2(src.get_width(), src.get_height());
    return src.read(uint2(clamp(p, int2(0), size - 1)));
}

kernel void warp_catmull_rom(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float3x3 &m [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3 h = m * float3(float2(gid) + 0.5f, 1.0f);
    const float2 p = h.xy / h.z - 0.5f;
    const float2 base = floor(p);
    const float4 wx = catmull_rom(p.x - base.x);
    const float4 wy = catmull_rom(p.y - base.y);
    const int2 b = int2(base) - 1;
    float4 acc = 0.0f;
    for (int j = 0; j < 4; j++) {
        float4 row = 0.0f;
        for (int i = 0; i < 4; i++) {
            row += tap(src, b + int2(i, j)) * wx[i];
        }
        acc += row * wy[j];
    }
    dst.write(max(acc, 0.0f), gid);
}
