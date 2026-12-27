// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A mask layer's mask, one value a pixel over the whole photo as shown (`MaskRaster.render` in Sources/Develop/
// Masks.swift, which describes it; keep the two identical). Ported from Tonalité's WGSL (tonality-editor,
// shaders/client/gradient.wgsl, brush.wgsl, brush_composite.wgsl, and crates/color/src/color_range.rs; the lens
// correction's part from shaders/client/lens_mask.wgsl: the green channel's geometry, no vignetting).

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

struct MaskRasterParams {
    uint kind;          // 0 none (a brush), 1 a linear gradient, 2 a radial one, 3 a colour range, 4 a model's mask
    uint slice;         // the layer, in the array
    uint strokes;
    uint within;        // colour: 1 when kept to the model's mask bound (skin), 2 when kept to one the photo hasn't
    float4 a;           // linear: from, to; radial: the centre (target pixels)
    float4 b;           // radial: the two semi-axes as vectors
    float4 shape;       // radial: inner; colour: hue (degrees), half width, feather, unused; a model's: its band
    float4 saturation;  // colour: from, to (0…100 of chroma over lightness × 200)
    float4 toSRGB[3];   // colour: the source to linear sRGB under the edit's white balance, columns
    float4 toLMS[3];    // linear sRGB → OKLab's LMS, columns
    float4 source;      // colour: the source's first pixel in the frame (x, y), the frame's size (z, w)
    float4 lensFrame;   // the lens correction, for a frame the target's size: the centre (x, y), the half-diagonal, the zoom
    float4 lens;        // knots per unit radius; 1 when the frame went through the correction
};

constant int kMaskLensKnots = 64;

// The correction's distortion at radius r (Lens.metal's `lensAt`, its first curve).
static float lensDistortion(constant float4 *knots, float rScale, float r) {
    const float x = clamp(r * rScale, 0.0f, float(kMaskLensKnots - 1));
    const int i = min(int(floor(x)), kMaskLensKnots - 2);
    return mix(knots[i].x, knots[i + 1].x, x - float(i));
}

struct MaskStroke {
    float4 brush;       // radius (target pixels), feather, flow, 1 to erase
    float4 bounds;      // the pixels it can reach: min x, min y, max x, max y
    uint2 segments;     // first, count
    uint2 unused;
};

static float3x3 columns(constant float4 *c) { return float3x3(c[0].xyz, c[1].xyz, c[2].xyz); }

static float gradientWeight(constant MaskRasterParams &p, float2 q) {
    if (p.kind == 1) {
        const float2 d = p.a.zw - p.a.xy;
        const float t = dot(q - p.a.xy, d) / max(dot(d, d), 1e-12f);
        return 1.0f - clamp(t, 0.0f, 1.0f);
    }
    const float2 v = q - p.a.xy;
    const float pa = dot(v, p.b.xy) / max(dot(p.b.xy, p.b.xy), 1e-12f);
    const float pb = dot(v, p.b.zw) / max(dot(p.b.zw, p.b.zw), 1e-12f);
    const float r = sqrt(pa * pa + pb * pb);
    const float inner = p.shape.x;
    if (inner >= 1.0f) { return r <= 1.0f ? 1.0f : 0.0f; }
    return clamp(1.0f - (r - inner) / (1.0f - inner), 0.0f, 1.0f);
}

// `ColorRange.weight` of linear sRGB clipped at 0, by OKLab lightness, chroma and hue.
static float colourWeight(constant MaskRasterParams &p, float3 srgb) {
    const float3 lms = columns(p.toLMS) * max(srgb, float3(0.0f));
    // Non-negative: linear sRGB clipped at 0 through a matrix of positive entries.
    const float3 c = pow(max(lms, float3(0.0f)), float3(1.0f / 3.0f));
    const float l = 0.2104542553f * c.x + 0.7936177850f * c.y - 0.0040720468f * c.z;
    const float a = 1.9779984951f * c.x - 2.4285922050f * c.y + 0.4505937099f * c.z;
    const float bb = 0.0259040371f * c.x + 0.7827717662f * c.y - 0.8086757660f * c.z;
    if (l < 0.2f) { return 0.0f; }
    float h = atan2(bb, a) * 57.29577951f;
    if (h < 0.0f) { h += 360.0f; }
    const float f = max(p.shape.z, 0.5f);
    const float half_ = p.shape.y;
    float d = fmod(h - p.shape.x + 540.0f, 360.0f);
    if (d < 0.0f) { d += 360.0f; }
    d = abs(d - 180.0f);
    const float wh = 1.0f - smoothstep(half_, half_ + f, d);
    const float sat = min(sqrt(a * a + bb * bb) / l * 200.0f, 200.0f);
    const float lo = p.saturation.x, hi = p.saturation.y;
    const float ws = smoothstep(lo - f, lo, sat) * (1.0f - smoothstep(hi, hi + f, sat));
    return wh * ws;
}

kernel void mask_layer(
    texture2d_array<float, access::write> out [[texture(0)]],
    texture2d<float, access::read> source [[texture(1)]],
    constant MaskRasterParams &p [[buffer(0)]],
    constant MaskStroke *strokes [[buffer(1)]],
    constant float4 *segments [[buffer(2)]],
    texture2d<float, access::sample> model [[texture(2)]],
    constant float4 *lensKnots [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(out.get_width(), out.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    // This pixel of the frame being developed, which a colour range reads, and where it is in the picture before the
    // lens (`LensModel.Params.sources`, green), which the gradient, a model's mask and the strokes are placed on.
    const float2 pixel = float2(gid) + 0.5f;
    float2 q = pixel;
    if (p.lens.y > 0.5f) {
        const float2 u = (pixel - p.lensFrame.xy) / p.lensFrame.z * p.lensFrame.w;
        q = p.lensFrame.xy + u * lensDistortion(lensKnots, p.lens.x, length(u)) * p.lensFrame.z;
    }
    float b = 0.0f;
    if (p.kind == 1 || p.kind == 2) {
        b = gradientWeight(p, q);
    } else if (p.kind == 3) {
        // The source at this mask pixel's place in the frame: the frame's pixels it covers, averaged (at most 4 × 4),
        // none where the source doesn't reach (a loupe's tile covers part of the frame).
        const float2 scale = p.source.zw / float2(size);
        const float2 centre = pixel * scale - p.source.xy;
        const int k = clamp(int(round(max(scale.x, scale.y))), 1, 4);
        const int2 last = int2(source.get_width(), source.get_height()) - 1;
        if (centre.x >= 0.0f && centre.y >= 0.0f && centre.x <= float(last.x + 1) && centre.y <= float(last.y + 1)) {
            float3 sum = float3(0.0f);
            // Nudged before the floor: the fast division can make a whole scale a hair less than whole (96 / 96),
            // which would floor to the row before.
            const int2 start = int2(floor(centre - float(k) * 0.5f + 1e-3f));
            for (int j = 0; j < k; j++) {
                for (int i = 0; i < k; i++) {
                    sum += source.read(uint2(clamp(start + int2(i, j), int2(0), last))).rgb;
                }
            }
            b = colourWeight(p, columns(p.toSRGB) * (sum / float(k * k)));
        }
        // Kept to a model's mask (`ColorRange.within`): multiplied by it, read where it was made, before the lens.
        if (p.within == 1) {
            constexpr sampler bilinear(filter::linear, address::clamp_to_edge, coord::normalized);
            b *= saturate(model.sample(bilinear, q / float2(size)).r);
        } else if (p.within == 2) {
            b = 0.0f;  // kept to a mask the photo hasn't
        }
    } else if (p.kind == 4) {
        // `ModelMask.sample`: bilinear between its texels' centres, clamped to the edge.
        constexpr sampler bilinear(filter::linear, address::clamp_to_edge, coord::normalized);
        b = saturate(model.sample(bilinear, q / float2(size)).r);
        // `MaskRange.weight` (brush_composite.wgsl's `in_range`): only the band of the mask, when the layer has one.
        if (p.shape.w > 0.5f) {
            const float f = max(p.shape.z, 1e-4f);
            b = smoothstep(p.shape.x - f, p.shape.x, b) * (1.0f - smoothstep(p.shape.y, p.shape.y + f, b));
        }
    }
    for (uint s = 0; s < p.strokes; s++) {
        const MaskStroke st = strokes[s];
        if (q.x < st.bounds.x || q.y < st.bounds.y || q.x > st.bounds.z || q.y > st.bounds.w) { continue; }
        float d = INFINITY;
        for (uint g = 0; g < st.segments.y; g++) {
            const float4 seg = segments[st.segments.x + g];
            const float2 ab = seg.zw - seg.xy;
            const float t = clamp(dot(q - seg.xy, ab) / max(dot(ab, ab), 1e-8f), 0.0f, 1.0f);
            d = min(d, length(q - (seg.xy + ab * t)));
        }
        const float radius = st.brush.x;
        // At least a pixel of edge however hard the brush, so its outline is antialiased at every size.
        const float inner = min(radius * (1.0f - st.brush.y), radius - 1.0f);
        const float c = st.brush.z * (1.0f - smoothstep(inner, radius, d));
        b = st.brush.w > 0.5f ? b * (1.0f - c) : b + (1.0f - b) * c;
    }
    out.write(float4(b, 0.0f, 0.0f, 1.0f), gid, p.slice);
}

// MARK: A layer's edge (`MaskEdge.apply`; tonality-editor, shaders/client/mask_edge.wgsl)

// One edge pass: the layer's slice, the scale averaged down by, the blur's radius; its direction; the threshold and
// the ramp; the mask's size and the small one's.
struct MaskEdgeParams {
    float4 a;   // slice, scale, radius, unused
    float4 b;   // direction (x, y), threshold, ramp
    float4 c;   // the mask's width and height, the small one's
};

kernel void mask_edge_down(
    texture2d_array<float, access::read> masks [[texture(0)]],
    texture2d<float, access::write> small [[texture(1)]],
    constant MaskEdgeParams &e [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= small.get_width() || gid.y >= small.get_height()) { return; }
    const uint slice = uint(e.a.x), k = uint(e.a.y);
    const uint2 full = uint2(masks.get_width(), masks.get_height());
    float sum = 0.0f, n = 0.0f;
    for (uint j = 0; j < k; j++) {
        for (uint i = 0; i < k; i++) {
            const uint2 p = gid * k + uint2(i, j);
            if (p.x < full.x && p.y < full.y) {
                sum += masks.read(p, slice).r;
                n += 1.0f;
            }
        }
    }
    small.write(float4(sum / max(n, 1.0f)), gid);
}

kernel void mask_edge_blur(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant MaskEdgeParams &e [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float radius = e.a.z;
    const int reach = int(ceil(radius));
    const float sigma = max(radius * 0.5f, 0.5f);
    const int2 full = int2(src.get_width(), src.get_height());
    const int2 dir = int2(e.b.xy);
    float sum = 0.0f, total = 0.0f;
    for (int t = -reach; t <= reach; t++) {
        const float w = exp(-0.5f * float(t * t) / (sigma * sigma));
        const int2 p = clamp(int2(gid) + dir * t, int2(0), full - 1);
        sum += src.read(uint2(p)).r * w;
        total += w;
    }
    dst.write(float4(sum / total), gid);
}

kernel void mask_edge_threshold(
    texture2d<float, access::read> small [[texture(0)]],
    texture2d_array<float, access::write> masks [[texture(1)]],
    constant MaskEdgeParams &e [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const float2 size = e.c.xy, smallSize = e.c.zw;
    if (float(gid.x) >= size.x || float(gid.y) >= size.y) { return; }
    // Bilinear between the small texels' centres, clamped to the edge (`MaskRaster.sample`).
    const float2 uv = (float2(gid) + 0.5f) / size;
    const float2 f = clamp(uv * smallSize - 0.5f, float2(0.0f), smallSize - 1.0f);
    const uint2 p0 = uint2(f);
    const uint2 p1 = min(p0 + 1, uint2(smallSize) - 1);
    const float2 t = f - float2(p0);
    const float top = mix(small.read(p0).r, small.read(uint2(p1.x, p0.y)).r, t.x);
    const float bottom = mix(small.read(uint2(p0.x, p1.y)).r, small.read(p1).r, t.x);
    const float v = mix(top, bottom, t.y);
    const float half_ = max(e.b.w * 0.5f, 0.001f);
    masks.write(float4(smoothstep(e.b.z - half_, e.b.z + half_, v), 0.0f, 0.0f, 1.0f), gid, uint(e.a.x));
}
