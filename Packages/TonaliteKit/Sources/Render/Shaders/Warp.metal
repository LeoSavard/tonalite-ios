// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The warp pass: crop, straighten, keystone and quarter turns applied to a developed picture for an export or a
// thumbnail (Tonalité's shaders/server/warp.wgsl). One projective map, computed by `Geometry.warpMatrix`, takes
// each output pixel's centre to the texel it reads; the present kernel applies the same map on the screen. A panorama
// cropped from inside goes through its pane after it (Pane.swift). Bicubic (Catmull-Rom) reads, clamped at the edge, or
// going on from the other side of a picture that goes all the way round.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

static inline float4 catmull_rom(float t) {
    const float t2 = t * t, t3 = t2 * t;
    return float4(-0.5f * t3 + t2 - 0.5f * t, 1.5f * t3 - 2.5f * t2 + 1.0f, -1.5f * t3 + 2.0f * t2 + 0.5f * t, 0.5f * t3 - 0.5f * t2);
}

/// A pane held before a panorama (`Pane.Map.numbers`): 24 floats.
struct PaneParams {
    float4 turn[3];  // the pane's axes, right, down and ahead, in the panorama's
    float4 rect;     // the pane's corner (xy) and size (zw), at distance one
    float4 around;   // the picture's left and top (xy), one over its width and height (zw), in its projection's units
    float4 kind;     // 0 flat, 1 cylinder, 2 sphere, below 0 no pane; all the way round (0/1); its middle; the pane's curve
};

/// The picture's uv seen through the pane's point `p` (Pane.swift: `Map.direction`, then `Surround.point`; the same in
/// Present.metal), and whether there is one.
static inline float3 through_pane(constant PaneParams &q, float2 p) {
    const float2 at = q.rect.xy + p * q.rect.zw;
    const float d = q.kind.w;
    // Before a sphere the pane curves both ways; before the others from side to side.
    const float k = (at.x * at.x + (q.kind.x > 1.5f ? at.y * at.y : 0.0f)) / ((d + 1.0f) * (d + 1.0f));
    const float c = (-k * d + sqrt(max(0.0f, k * k * d * d - (k + 1.0f) * (k * d * d - 1.0f)))) / (k + 1.0f);
    const float s = (d + 1.0f) / (d + c);
    const float3 l = float3(at / s, c);
    const float3 v = q.turn[0].xyz * l.x + q.turn[1].xyz * l.y + q.turn[2].xyz * l.z;
    float2 xy;
    if (q.kind.x < 0.5f) {
        if (v.z <= 1e-6f) { return float3(0.0f); }
        xy = v.xy / v.z;
    } else {
        const float across = length(v.xz);
        if (q.kind.x < 1.5f && across <= 1e-6f) { return float3(0.0f); }
        const float turn = 2.0f * M_PI_F;
        const float a = atan2(v.x, v.z);
        xy = float2(a - round((a - q.kind.z) / turn) * turn, q.kind.x < 1.5f ? v.y / across : atan2(v.y, across));
    }
    float2 uv = (xy - q.around.xy) * q.around.zw;
    if (q.kind.y > 0.5f) { uv.x = saturate(uv.x); }
    return float3(uv, 1.0f);
}

static inline float4 tap(texture2d<float, access::read> src, int2 p, bool wraps) {
    const int2 size = int2(src.get_width(), src.get_height());
    if (wraps) { p.x = (p.x % size.x + size.x) % size.x; }
    return src.read(uint2(clamp(p, int2(0), size - 1)));
}

kernel void warp_catmull_rom(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float3x3 &m [[buffer(0)]],
    constant PaneParams &pane [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3 h = m * float3(float2(gid) + 0.5f, 1.0f);
    float2 p = h.xy / h.z - 0.5f;
    const bool wraps = pane.kind.x >= 0.0f && pane.kind.y > 0.5f;
    if (pane.kind.x >= 0.0f) {
        const float3 q = through_pane(pane, h.xy / h.z);
        if (q.z < 0.5f) {
            dst.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
            return;
        }
        p = q.xy * float2(src.get_width(), src.get_height()) - 0.5f;
    }
    const float2 base = floor(p);
    const float4 wx = catmull_rom(p.x - base.x);
    const float4 wy = catmull_rom(p.y - base.y);
    const int2 b = int2(base) - 1;
    float4 acc = 0.0f;
    for (int j = 0; j < 4; j++) {
        float4 row = 0.0f;
        for (int i = 0; i < 4; i++) {
            row += tap(src, b + int2(i, j), wraps) * wx[i];
        }
        acc += row * wy[j];
    }
    dst.write(max(acc, 0.0f), gid);
}
