// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus peaking's measure, over one tile of the photo at full resolution. Reference: Sources/Develop/FocusMeasure.swift
// (`FocusMeasure.energy`, `maxPooled`), which describes each step; keep the two identical. From Tonalité's
// crates/engine/src/focus.rs and `Mono::max_pooled` (tonality-editor, the owner's Apache-2.0 work), which run on the
// CPU over the whole picture: here the picture comes a tile at a time, so every window is cut at the picture's edges,
// not the tile's, and the tile is decoded with the measure's reach around it.
//
// Three work textures at least the tile's size plus the reach on every side (their first pixel at `workOrigin` in
// the picture, which may be outside it): the luminance, its sums along the rows and later the measure, the box blur.
// Then the measure's largest value under each pixel of the mask. Within the reach of the work textures' border the
// passes write values nothing reads: the measure is right over the tile itself.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct FocusParams {
    int2 frame;       // the whole picture's size
    int2 srcOrigin;   // where the decoded tile's first pixel sits in the picture
    int2 workOrigin;  // where the work textures' first pixel sits in the picture
    int2 block;       // the mask's first pixel this dispatch writes
};

constant float3 kFocusLuma = float3(0.2126f, 0.7152f, 0.0722f);
constant int kFocusWindow = 4;
constant int kFocusBlur = 2;

// The luminance of the picture as decoded; 0 outside the picture.
kernel void focus_luma(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant FocusParams &P [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int2 p = P.workOrigin + int2(gid);
    float l = 0.0f;
    if (all(p >= 0) && all(p < P.frame)) {
        const int2 q = clamp(p - P.srcOrigin, int2(0), int2(src.get_width(), src.get_height()) - 1);
        l = dot(src.read(uint2(q)).rgb, kFocusLuma);
    }
    dst.write(float4(l), gid);
}

// The box blur's sums along the rows: the luminance over the blur's columns that are in the picture.
kernel void focus_rows(
    texture2d<float, access::read> lum [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant FocusParams &P [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int px = P.workOrigin.x + int(gid.x);
    const int x0 = clamp(px - kFocusBlur, 0, P.frame.x), x1 = clamp(px + kFocusBlur + 1, 0, P.frame.x);
    const int last = int(lum.get_width()) - 1;
    float s = 0.0f;
    for (int x = x0; x < x1; x++) {
        const int tx = x - P.workOrigin.x;
        if (tx >= 0 && tx <= last) { s += lum.read(uint2(tx, gid.y)).r; }
    }
    dst.write(float4(s), gid);
}

// The box blur: the rows' sums over the blur's rows that are in the picture, over the samples counted.
kernel void focus_blur(
    texture2d<float, access::read> rows [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant FocusParams &P [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int2 p = P.workOrigin + int2(gid);
    const int2 from = clamp(p - kFocusBlur, int2(0), P.frame), to = clamp(p + kFocusBlur + 1, int2(0), P.frame);
    const int last = int(rows.get_height()) - 1;
    float s = 0.0f;
    for (int y = from.y; y < to.y; y++) {
        const int ty = y - P.workOrigin.y;
        if (ty >= 0 && ty <= last) { s += rows.read(uint2(gid.x, ty)).r; }
    }
    dst.write(float4(s / float(max((to.x - from.x) * (to.y - from.y), 1))), gid);
}

// The measure: the blur's Laplacian over the luminance's deviation in the window, then raw / (raw + 1). The
// deviation from the mean of the squared differences, which is the reference's mean of squares less the mean squared
// and holds in 32 bits.
kernel void focus_energy(
    texture2d<float, access::read> lum [[texture(0)]],
    texture2d<float, access::read> blurred [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant FocusParams &P [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int2 g = int2(gid);
    const int2 last = int2(lum.get_width(), lum.get_height()) - 1;
    #define FOCUS_B(dx, dy) blurred.read(uint2(clamp(g + int2(dx, dy), int2(0), last))).r
    const float laplacian = fabs(4.0f * FOCUS_B(0, 0) - FOCUS_B(-1, 0) - FOCUS_B(1, 0) - FOCUS_B(0, -1) - FOCUS_B(0, 1));
    #undef FOCUS_B
    const int2 p = P.workOrigin + g;
    const int before = kFocusWindow / 2;
    const int2 from = clamp(p - before, int2(0), P.frame), to = clamp(p - before + kFocusWindow, int2(0), P.frame);
    const float n = float(max((to.x - from.x) * (to.y - from.y), 1));
    float mean = 0.0f;
    for (int y = from.y; y < to.y; y++) {
        for (int x = from.x; x < to.x; x++) {
            mean += lum.read(uint2(clamp(int2(x, y) - P.workOrigin, int2(0), last))).r;
        }
    }
    mean /= n;
    float variance = 0.0f;
    for (int y = from.y; y < to.y; y++) {
        for (int x = from.x; x < to.x; x++) {
            const float d = lum.read(uint2(clamp(int2(x, y) - P.workOrigin, int2(0), last))).r - mean;
            variance += d * d;
        }
    }
    variance /= n;
    const float raw = laplacian / (sqrt(max(variance, 0.0f)) + 1e-3f);
    dst.write(float4(raw / (raw + 1.0f)), gid);
}

// The mask: each of its pixels the largest measure among the picture's pixels it covers (`FocusMeasure.spans`: from,
// to, along each edge).
kernel void focus_pool(
    texture2d<float, access::read> energy [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant FocusParams &P [[buffer(0)]],
    constant int2 *columns [[buffer(1)]],
    constant int2 *rows [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 d = P.block + int2(gid);
    if (d.x >= int(dst.get_width()) || d.y >= int(dst.get_height())) { return; }
    const int2 xs = columns[d.x], ys = rows[d.y];
    const int2 last = int2(energy.get_width(), energy.get_height()) - 1;
    float m = -INFINITY;
    for (int y = ys.x; y < ys.y; y++) {
        for (int x = xs.x; x < xs.y; x++) {
            m = max(m, energy.read(uint2(clamp(int2(x, y) - P.workOrigin, int2(0), last))).r);
        }
    }
    dst.write(float4(m, m, m, 1.0f), uint2(d));
}
