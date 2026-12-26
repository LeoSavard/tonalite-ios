// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The histogram of the developed photo as the screen shows it, as Tonalité computes it (tonality-editor,
// shaders/client/histogram.wgsl): Display P3 (the develop's own output; `toDisplay` is the identity), sRGB-encoded,
// 4 × 256 bins (red, green, blue, luma) and two counts, of pixels at white and at black. Only these 1,026 integers are
// read back.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct HistogramParams {
    uint2 stride;   // every stride-th pixel, across and down
    float hiT;      // display-linear "at white": the screen's brightest, less half a step
    float loT;      // display-linear "at black": half a step
};

static float encodeSRGB(float v) {
    v = max(v, 0.0f);
    return v <= 0.0031308f ? 12.92f * v : 1.055f * pow(v, 1.0f / 2.4f) - 0.055f;
}

static uint binOf(float e) {
    return min(uint(max(e, 0.0f) * 256.0f), 255u);
}

kernel void histogram(
    texture2d<float, access::read> developed [[texture(0)]],
    device atomic_uint *bins [[buffer(0)]],
    constant float3x3 &toDisplay [[buffer(1)]],
    constant HistogramParams &p [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 at = gid * p.stride;
    if (at.x >= developed.get_width() || at.y >= developed.get_height()) {
        return;
    }
    const float3 c = toDisplay * developed.read(at).rgb;
    const float3 e = float3(encodeSRGB(c.r), encodeSRGB(c.g), encodeSRGB(c.b));
    atomic_fetch_add_explicit(&bins[binOf(e.r)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[256u + binOf(e.g)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[512u + binOf(e.b)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[768u + binOf(dot(e, float3(0.2126f, 0.7152f, 0.0722f)))], 1u, memory_order_relaxed);
    const float m = max(c.r, max(c.g, c.b));
    if (m >= p.hiT) {
        atomic_fetch_add_explicit(&bins[1024u], 1u, memory_order_relaxed);
    }
    if (m <= p.loT) {
        atomic_fetch_add_explicit(&bins[1025u], 1u, memory_order_relaxed);
    }
}
