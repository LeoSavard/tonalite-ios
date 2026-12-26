// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Retouch, one spot, over its box. Reference: Sources/Develop/Retouch.swift (`RetouchFilter.apply`), which describes
// each step; keep the two identical. Ported from Tonalité's WGSL (tonality-editor, shaders/client/retouch.wgsl, the
// owner's Apache-2.0 work). `src` is the photo as the spots before this one left it; this writes the box into `dst`
// (a scratch the box's size), which the host copies back.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct RetouchParams {
    float4 wb;          // the white balance's multipliers, for red eye's test; w unused
    float2 centre;      // the spot's centre and its source's, in pixels
    float2 takeFrom;
    float radius;       // pixels
    float feather;      // 0…1: the share of the radius the edge fades over
    float opacity;      // 0…1
    uint kind;          // 0 heal, 1 clone, 2 red eye
    uint2 origin;       // the box this dispatch covers: its corner and size, in pixels
    uint2 size;
};

constant uint kRetouchEdge = 64u;
constexpr sampler retouchSampler(filter::linear, address::clamp_to_edge, coord::pixel);

static inline float3 retouchLog(float3 c) { return log2(max(c, float3(1e-6f))); }

// The light just outside the disc around `c` in direction `u`: three samples across the edge's first tenth of a
// radius, so a single noisy pixel doesn't decide the membrane.
static inline float3 retouchRim(texture2d<float, access::sample> src, float2 c, float2 u, float radius) {
    return (retouchLog(src.sample(retouchSampler, c + u * radius * 1.02f).rgb)
            + retouchLog(src.sample(retouchSampler, c + u * radius * 1.06f).rgb)
            + retouchLog(src.sample(retouchSampler, c + u * radius * 1.10f).rgb)) / 3.0f;
}

kernel void retouch_spot(
    texture2d<float, access::sample> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant RetouchParams &R [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= R.size.x || gid.y >= R.size.y) { return; }
    const uint2 pix = R.origin + gid;
    if (pix.x >= src.get_width() || pix.y >= src.get_height()) { return; }
    const float2 p = float2(pix) + 0.5f;
    const float4 here = src.sample(retouchSampler, p);
    const float2 d = p - R.centre;
    const float r = length(d);
    if (r >= R.radius) {
        dst.write(here, gid);
        return;
    }
    const float edge = R.radius * clamp(1.0f - R.feather, 0.0f, 1.0f);
    const float w = R.opacity * (1.0f - smoothstep(edge, R.radius + 1e-3f, r));
    float3 out = here.rgb;
    if (R.kind == 2u) {
        // Red eye: in white-balanced light, where red stands well above green and blue, take it down to their mean.
        const float3 b = here.rgb * R.wb.rgb;
        const float t = smoothstep(1.2f, 1.8f, b.r / max(max(b.g, b.b), 1e-6f));
        out = float3(mix(b.r, 0.5f * (b.g + b.b), t), b.g, b.b) / R.wb.rgb;
    } else {
        const float3 source = src.sample(retouchSampler, p - R.centre + R.takeFrom).rgb;
        if (R.kind == 1u) {
            out = source;
        } else {
            // The Poisson kernel at (r, θ) for edge angle φ: (ρ² − r²) / (ρ² − 2ρr·cos(θ − φ) + r²), normalised.
            const float theta = atan2(d.y, d.x);
            float3 m = 0.0f;
            float total = 0.0f;
            for (uint k = 0u; k < kRetouchEdge; k++) {
                const float phi = 6.283185307f * (float(k) + 0.5f) / float(kRetouchEdge);
                const float2 u = float2(cos(phi), sin(phi));
                const float3 mismatch = retouchRim(src, R.centre, u, R.radius) - retouchRim(src, R.takeFrom, u, R.radius);
                const float rho = R.radius;
                const float poisson = (rho * rho - r * r) / max(rho * rho - 2.0f * rho * r * cos(theta - phi) + r * r, 1e-6f);
                m += poisson * mismatch;
                total += poisson;
            }
            out = max(source, float3(0.0f)) * exp2(m / total);
        }
    }
    dst.write(float4(mix(here.rgb, out, w), here.a), gid);
}
