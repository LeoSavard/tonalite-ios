// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Shows a picture on the screen: scaled to fit, through the crop's map (Tonalité's view.wgsl: one projective map
// from the output, 0…1, to the developed picture's uv; the identity without a crop), multiplied by a gain, through
// `toDisplay`: the identity for the develop's output, which is in the screen's linear space already (the develop ends
// there), Rec. 2020 → the screen's for an undeveloped picture, the camera's rendering (PresentKernel's
// `PresentSource`). Values above 1 stay above 1: on an HDR screen (extended dynamic range) they are brighter than SDR
// white, up to the screen's headroom. With clipping shown (Tonalité's view.wgsl), a pixel at the screen's white is
// red and one at black blue. Only the columns in `span` are written: the split draws the compared version left of its
// line and the edit right of it, in two passes. With a mask shown (Tonalité's view.wgsl, the masks panel's Show), what
// the mask leaves out goes grey and dim. With focus peaking (Tonalité's view.wgsl, `PEAKING`), a pixel whose focus mask
// is at the threshold or above is drawn in the peaking colour, after the clipping marks, so clipping wins. A panorama
// looked at from inside, or cropped there, goes through its pane after the crop's map (Pane.swift). Reference:
// Evidence "present.*".

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct PresentParams {
    float2 origin;     // where the image's top-left corner lands, in destination pixels
    float2 size;       // the image's size on the destination, in pixels
    float gain;        // linear multiplier (2^stops)
    float nearest;     // 1: each image pixel a sharp square when enlarged (the loupe); 0: bilinear
    float4 background; // linear display RGB outside the image
    float4 clip;       // show at white (0/1), show at black (0/1), the at-white and at-black levels
    float4 span;       // the destination's columns this pass writes: x from, x to (exclusive); z 1 when the picture's alpha
                       // is its opacity, and the board shows through it; unused
    float4 mask;       // show a mask (0/1), inverted (0/1), its slice
    float4 maskPlace;  // the mask's uv from the source's: offset xy, scale zw (a loupe's tile is part of the frame)
    float4 peak;       // focus peaking: the peaking colour (linear, the display's), and the threshold (0: off)
};

/// A pane held before a panorama (`Pane.Map.numbers`): 24 floats.
struct PaneParams {
    float4 turn[3];  // the pane's axes, right, down and ahead, in the panorama's
    float4 rect;     // the pane's corner (xy) and size (zw), at distance one
    float4 around;   // the picture's left and top (xy), one over its width and height (zw), in its projection's units
    float4 kind;     // 0 flat, 1 cylinder, 2 sphere, below 0 no pane; all the way round (0/1); its middle; the pane's curve
};

/// The picture's uv seen through the pane's point `p` (Pane.swift: `Map.direction`, then `Surround.point`; the same in
/// Warp.metal), and whether there is one.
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

// Behind a transparent picture (the channels' tool with no fill): two encoded greys in squares, on the screen's own
// pixels, so they stay one size at every zoom (Tonalité's view.wgsl, `BOARD`).
constant float2 kBoard = float2(0.45f, 0.6f);
constant uint kBoardSide = 16;

static float3 overBoard(float3 c, float opacity, uint2 at) {
    const uint2 square = at / kBoardSide;
    const float grey = ((square.x + square.y) & 1u) == 1u ? kBoard.y : kBoard.x;
    const float3 v = max(c, 0.0f);
    const float3 e = mix(float3(grey), select(1.055f * pow(v, float3(1.0f / 2.4f)) - 0.055f, 12.92f * v, v <= 0.0031308f), opacity);
    return select(pow((e + 0.055f) / 1.055f, float3(2.4f)), e / 12.92f, e <= 0.04045f);
}

kernel void present_linear(
    texture2d<float, access::sample> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float3x3 &toDisplay [[buffer(0)]],
    constant PresentParams &p [[buffer(1)]],
    constant float3x3 &geometry [[buffer(2)]],
    constant PaneParams &pane [[buffer(3)]],
    texture2d_array<float, access::sample> masks [[texture(2)]],
    texture2d<float, access::sample> focus [[texture(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height() || float(gid.x) < p.span.x || float(gid.x) >= p.span.y) {
        return;
    }
    const float2 o = (float2(gid) + 0.5f - p.origin) / p.size;
    const float3 h = geometry * float3(o, 1.0f);
    float2 uv = h.xy / h.z;
    bool seen = all(o >= 0.0f) && all(o <= 1.0f) && h.z > 0.0f;
    if (seen && pane.kind.x >= 0.0f) {
        const float3 q = through_pane(pane, uv);
        uv = q.xy;
        seen = q.z > 0.5f;
    }
    float3 colour = p.background.rgb;
    if (seen && all(uv >= 0.0f) && all(uv <= 1.0f)) {
        constexpr sampler bilinear(filter::linear, address::clamp_to_edge, coord::normalized);
        constexpr sampler pixels(filter::nearest, address::clamp_to_edge, coord::normalized);
        const float4 picture = p.nearest > 0.5f ? src.sample(pixels, uv) : src.sample(bilinear, uv);
        float3 rgb = picture.rgb;
        if (p.mask.x > 0.5f) {
            float w = saturate(masks.sample(bilinear, p.maskPlace.xy + uv * p.maskPlace.zw, uint(p.mask.z)).r);
            if (p.mask.y > 0.5f) {
                w = 1.0f - w;
            }
            rgb = mix(float3(dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)) * 0.35f), rgb, w);
        }
        colour = toDisplay * (rgb * p.gain);
        const float m = max(colour.r, max(colour.g, colour.b));
        if (p.clip.x > 0.5f && m >= p.clip.z) {
            colour = float3(1.0f, 0.0f, 0.0f);
        } else if (p.clip.y > 0.5f && m <= p.clip.w) {
            colour = float3(0.0f, 0.0f, 1.0f);
        } else if (p.peak.w > 0.0f && focus.sample(bilinear, uv).r >= p.peak.w) {
            colour = p.peak.rgb;
        } else if (p.span.z > 0.5f && picture.a < 1.0f) {
            colour = overBoard(colour, max(picture.a, 0.0f), gid);
        }
    }
    dst.write(float4(colour, 1.0f), gid);
}
