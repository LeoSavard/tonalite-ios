// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance on the GPU. Reference: Sources/Develop/Depth.swift (`DepthRefine.refine`,
// `DepthEffects.apply`, `DepthMap.airlight`), which describes each step; keep the two identical. Ported from
// Tonalité's WGSL (tonality-editor, shaders/depth/effects.wgsl and shaders/client/depth_refine.wgsl,
// depth_down.wgsl, depth_gather.wgsl, depth_compose.wgsl, the owner's Apache-2.0 work).

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

constexpr sampler depthLinear(filter::linear, address::clamp_to_edge, coord::normalized);

// Develop's `DepthParams` for one texture.
struct DepthParams {
    float4 frame;   // xy: this texture's first pixel in the depth map's frame, in its pixels; zw: that frame's size
    float4 haze;    // rgb: the airlight; w: the optical depth at the farthest point, + adds haze, − removes it
    float4 blur;    // x: the largest radius in this texture's pixels; y: focus as nearness; z: half the band; w: 1 when blurring
    float4 scale;   // x: how many of this texture's pixels a low-resolution texel covers, each way
};

// How near the point at `p` (pixels of the texture being processed) is, 0 farthest … 1 nearest.
static inline float depthNearness(texture2d<float, access::sample> depth, float2 p, float4 frame) {
    return depth.sample(depthLinear, (p + frame.xy) / frame.zw, level(0.0f)).r;
}

// The blur radius at nearness `n`, in this texture's pixels.
static inline float depthCoc(float n, float4 blur) {
    return blur.x * max(abs(n - blur.y) - blur.z, 0.0f);
}

// The largest radius any point of the photo can have.
static inline float depthMaxCoc(float4 blur) {
    return blur.x * max(max(blur.y, 1.0f - blur.y) - blur.z, 0.0f);
}

// Haze along the line of sight: t = exp(−τ·(1 − nearness)); removing it inverts that, t floored at 0.2.
static inline float3 depthHaze(float3 c, float n, float4 haze) {
    if (haze.w == 0.0f) { return c; }
    if (haze.w > 0.0f) {
        const float t = exp(-haze.w * (1.0f - n));
        return c * t + haze.rgb * (1.0f - t);
    }
    const float t = max(exp(haze.w * (1.0f - n)), 0.2f);
    return max((c - haze.rgb * (1.0f - t)) / t, float3(0.0f));
}

// MARK: The airlight's samples

// The photo read at each of the depth map's texels: the pixel the texel's centre falls in (`DepthMap.airlightPixel`).
kernel void depth_airlight(
    texture2d<float, access::read> photo [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    const uint2 full = uint2(photo.get_width(), photo.get_height());
    // (gid + ½) / size × full, floored, in whole numbers: single precision would land a pixel short on some centres.
    const uint2 at = (2u * gid + 1u) * full / (2u * size);
    dst.write(photo.read(min(at, full - 1u)), gid);
}

// MARK: The refinement

struct DepthRefineParams {
    float4 taps;        // x: the distance between taps, in the texture being made; y: the luminance sigma; z: 1 through a lens; w: the lens's knots per unit radius
    float4 lensFrame;   // the lens correction, for a frame `lensSize` big: the centre (x, y), the half-diagonal, the zoom
    float4 lensSize;    // xy: that frame's size
};

constant float3 kDepthLuma = float3(0.2627f, 0.6780f, 0.0593f);
constant int kDepthRefineRadius = 2;
constant int kDepthLensKnots = 64;

// The correction's distortion at radius r (Lens.metal's `lensAt`, its first curve).
static inline float depthLensDistortion(constant float4 *knots, float rScale, float r) {
    const float x = clamp(r * rScale, 0.0f, float(kDepthLensKnots - 1));
    const int i = min(int(floor(x)), kDepthLensKnots - 2);
    return mix(knots[i].x, knots[i + 1].x, x - float(i));
}

// The map at `uv` of the frame being made: read where the lens reads the picture, when the frame went through one.
static inline float depthRefineRead(
    texture2d<float, access::sample> depth, float2 uv, constant DepthRefineParams &p, constant float4 *knots)
{
    if (p.taps.z > 0.5f) {
        const float2 pixel = uv * p.lensSize.xy;
        const float2 u = (pixel - p.lensFrame.xy) / p.lensFrame.z * p.lensFrame.w;
        uv = (p.lensFrame.xy + u * depthLensDistortion(knots, p.taps.w, length(u)) * p.lensFrame.z) / p.lensSize.xy;
    }
    return depth.sample(depthLinear, uv, level(0.0f)).r;
}

kernel void depth_refine(
    texture2d<float, access::sample> photo [[texture(0)]],
    texture2d<float, access::sample> depth [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant DepthRefineParams &p [[buffer(0)]],
    constant float4 *knots [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    const float2 dims = float2(size);
    const float2 here = float2(gid) + 0.5f;
    // Taps under a pixel apart: the map is already at this resolution, nothing to repair.
    const float step = max(p.taps.x, 0.0f);
    if (step < 1.0f) {
        const float n = depthRefineRead(depth, here / dims, p, knots);
        dst.write(float4(n, n, n, 1.0f), gid);
        return;
    }
    const float centre = dot(photo.sample(depthLinear, here / dims, level(0.0f)).rgb, kDepthLuma);
    // The spatial term spans the taps rather than falling off within them: the texel being repaired is the one the
    // centre sits in, so its own value is no more trustworthy than its neighbours'.
    const float spatial = 1.5f * step;
    const float invSpatial = 1.0f / (2.0f * spatial * spatial);
    const float sigma = max(p.taps.y, 1e-4f);
    const float invRange = 1.0f / (2.0f * sigma * sigma);
    float sum = 0.0f;
    float weight = 0.0f;
    for (int dy = -kDepthRefineRadius; dy <= kDepthRefineRadius; dy++) {
        for (int dx = -kDepthRefineRadius; dx <= kDepthRefineRadius; dx++) {
            const float2 offset = float2(float(dx), float(dy)) * step;
            const float2 at = clamp(here + offset, float2(0.5f), dims - 0.5f) / dims;
            const float d = dot(photo.sample(depthLinear, at, level(0.0f)).rgb, kDepthLuma) - centre;
            const float w = exp(-dot(offset, offset) * invSpatial - d * d * invRange);
            sum += w * depthRefineRead(depth, at, p, knots);
            weight += w;
        }
    }
    // The centre tap always weighs 1, so `weight` is never zero.
    const float n = sum / weight;
    dst.write(float4(n, n, n, 1.0f), gid);
}

// MARK: The effects

// Pass 1 of 3, when blurring: the picture averaged down by `scale.x` each way, with the haze applied.
kernel void depth_down(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::sample> depth [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant DepthParams &D [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    const uint k = uint(D.scale.x);
    const uint2 full = uint2(src.get_width(), src.get_height());
    float3 acc = 0.0f;
    float count = 0.0f;
    for (uint j = 0u; j < k; j++) {
        for (uint i = 0u; i < k; i++) {
            const uint2 q = gid * k + uint2(i, j);
            if (q.x < full.x && q.y < full.y) {
                acc += src.read(q).rgb;
                count += 1.0f;
            }
        }
    }
    const float2 centre = (float2(gid) + 0.5f) * float(k);
    const float n = depthNearness(depth, centre, D.frame);
    dst.write(float4(depthHaze(acc / max(count, 1.0f), n, D.haze), 1.0f), gid);
}

constant uint kDepthSamples = 160u;
constant float kDepthGoldenAngle = 2.39996323f;

// Pass 2 of 3: the lens blur at low resolution, a gather that stands in for scattering (`DepthEffects.gather`).
kernel void depth_gather(
    texture2d<float, access::sample> small [[texture(0)]],
    texture2d<float, access::sample> depth [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant DepthParams &D [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    const float k = D.scale.x;
    const float2 dims = float2(size);
    const float2 p = float2(gid) + 0.5f;
    const float3 centre = small.read(gid).rgb;
    const float nP = depthNearness(depth, p * k, D.frame);
    const float cP = depthCoc(nP, D.blur) / k;
    const float radius = depthMaxCoc(D.blur) / k;
    if (radius < 0.5f) {
        dst.write(float4(centre, 0.0f), gid);
        return;
    }
    // Each sample stands for this much of the disc's area, in texels; the centre for its own texel.
    const float area = 3.14159265f * radius * radius / float(kDepthSamples);
    const float w0 = 1.0f / max(cP * cP, 1.0f);
    float3 sum = centre * w0;
    float total = w0;
    float front = 0.0f;
    for (uint i = 0u; i < kDepthSamples; i++) {
        const float r = radius * sqrt((float(i) + 0.5f) / float(kDepthSamples));
        const float a = float(i) * kDepthGoldenAngle;
        const float2 q = p + r * float2(cos(a), sin(a));
        const float nQ = depthNearness(depth, q * k, D.frame);
        const float cQ = depthCoc(nQ, D.blur) / k;
        const float reach = nQ >= nP ? cQ : min(cQ, cP);
        const float cover = clamp(reach - r + 0.5f, 0.0f, 1.0f);
        if (cover <= 0.0f) { continue; }
        const float w = area * cover / max(cQ * cQ, 1.0f);
        sum += small.sample(depthLinear, q / dims, level(0.0f)).rgb * w;
        total += w;
        if (nQ > nP + 0.02f && cQ > cP) { front += w; }
    }
    dst.write(float4(sum / total, front / total), gid);
}

// Pass 3 of 3 (the only one with haze and no blur): at full resolution, the haze on each pixel, then, when blurring,
// the low-resolution blur over it by how blurred this pixel is, and wherever a nearer blurred point spreads over it.
kernel void depth_compose(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::sample> blurred [[texture(1)]],
    texture2d<float, access::sample> depth [[texture(2)]],
    texture2d<float, access::write> dst [[texture(3)]],
    constant DepthParams &D [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const uint2 size = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    const float4 s = src.read(gid);
    const float2 p = float2(gid) + 0.5f;
    const float n = depthNearness(depth, p, D.frame);
    float3 c = depthHaze(s.rgb, n, D.haze);
    if (D.blur.w > 0.5f) {
        const float k = D.scale.x;
        const float4 b = blurred.sample(depthLinear, p / k / float2(blurred.get_width(), blurred.get_height()), level(0.0f));
        const float a = max(clamp(depthCoc(n, D.blur) / (2.0f * k), 0.0f, 1.0f), b.a);
        c = mix(c, b.rgb, a);
    }
    dst.write(float4(c, s.a), gid);
}
