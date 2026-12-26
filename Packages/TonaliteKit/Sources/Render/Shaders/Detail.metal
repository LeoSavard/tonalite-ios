// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sharpening and noise reduction, on the GPU. Reference: Sources/Develop/Detail.swift (`DetailFilter`), which
// describes each step; keep the two identical. Ported from Tonalité's WGSL (tonality-editor, shaders/detail/
// to_opponent.wgsl, atrous_blur.wgsl, shrink.wgsl, from_opponent.wgsl, rl_*.wgsl, sharpen_apply.wgsl and
// strength.wgsl, the owner's Apache-2.0 work). Each pass works on one tile of the picture with a margin around it
// (DetailKernel): the tile's texel (x, y) is the picture's (origin + x − margin, origin + y − margin), clamped to the
// picture.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

// The variance stabilization: `a` and `b` the noise model's gain and read, `c` 1 for the model's transform, 0 for
// the fixed one (y = 2·√(luminance + ε)). The model's is the generalized Anscombe transform less its value at no
// light, 2·y / (√(a·y + z) + √z) with z = ⅜·a² + b: the papers' form, 2·√(y/a + ⅜ + b/a²), adds b/a² to every pixel,
// which for noise that hardly grows with the light (a near 0, b not) leaves a float nothing for the picture
// (`NoiseModel.forward`; tonality-editor's S-50).
struct DetailStab {
    float a;
    float b;
    float c;
    float pad;
};

constant float kDetailStabEps = 0.0005f;
constant float kDetailInvRoot = 1.2247449f;  // √(3/2)

static inline int2 clampTo(int2 p, int2 size) { return clamp(p, int2(0), size - 1); }
// The picture's bounds in the tile's texels (x0, y0, x1, y1), inclusive: a read past the picture's edge takes the edge,
// as the reference clamps its indices, whatever the tile's margin holds there.
static inline int2 clampIn(int2 p, int4 bounds) { return clamp(p, bounds.xy, bounds.zw); }

// Linear RGB → stabilized opponent channels (2·s, (r−g)/s', (b−g)/s'), reading the picture at `offset` + gid.
kernel void detail_to_opponent(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant DetailStab &stab [[buffer(0)]],
    constant int2 &offset [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int2 size = int2(src.get_width(), src.get_height());
    const float3 c = src.read(uint2(clampTo(int2(gid) + offset, size))).rgb;
    const float lum = max((c.r + c.g + c.b) / 3.0f, 0.0f);
    float3 o;
    if (stab.c > 0.5f) {
        const float a = max(stab.a, 1e-12f);
        const float zero = 0.375f * a * a + max(stab.b, 0.0f);
        // The noise's standard deviation at this level, as the transform has it.
        const float root = sqrt(a * lum + zero);
        o = float3(2.0f * lum / (root + sqrt(zero)), (c.r - c.g) / root, (c.b - c.g) / root);
    } else {
        const float s = sqrt(lum + kDetailStabEps);
        o = float3(2.0f * s, (c.r - c.g) / s, (c.b - c.g) / s);
    }
    dst.write(float4(o, 1.0f), gid);
}

// The picture itself, placed as the opponent tile is: the linear source for sharpening without noise reduction.
kernel void detail_crop(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant int2 &offset [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const int2 size = int2(src.get_width(), src.get_height());
    dst.write(float4(src.read(uint2(clampTo(int2(gid) + offset, size))).rgb, 1.0f), gid);
}

// One axis of the à-trous B3-spline smoothing: taps at ±step and ±2·step, weights 1 4 6 4 1 / 16, the picture's
// edges clamped. `stepAxis.y`: 0 across, 1 down.
kernel void detail_atrous(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant uint2 &stepAxis [[buffer(0)]],
    constant int4 &bounds [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 size = int2(dst.get_width(), dst.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    const int step = int(stepAxis.x);
    const int2 dir = stepAxis.y == 1 ? int2(0, step) : int2(step, 0);
    const float w[5] = {1.0f, 4.0f, 6.0f, 4.0f, 1.0f};
    float3 acc = float3(0.0f);
    for (int k = -2; k <= 2; k++) {
        acc += w[k + 2] * src.read(uint2(clampIn(int2(gid) + dir * k, bounds))).rgb;
    }
    dst.write(float4(acc / 16.0f, 1.0f), gid);
}

static inline float softThreshold(float v, float t) { return sign(v) * max(abs(v) - t, 0.0f); }

// Detail per layer (`DetailStrength`; Tonalité's shaders/detail/strength.wgsl): each mask layer's noise reduction and
// sharpening, added to the global amounts where its mask is.
struct DetailLayers {
    float4 layers[8];  // per mask layer: noise reduction and sharpening to add (−1…1), its amount (0…1), 1 inverted
    float4 frame;      // where the picture's first pixel sits in the frame the masks cover (x, y), the frame's size
    float4 base;       // the global noise reduction and sharpening (0…1), how many layers; unused
};

// The tile's strengths (`DetailStrength.at`): the luminance's noise reduction in red and the sharpening in green,
// 0…1, the masks read where the develop reads them. `offset`: the tile's first texel in the picture; `picture`: the
// picture's size.
kernel void detail_strength(
    texture2d_array<float, access::sample> masks [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant DetailLayers &L [[buffer(0)]],
    constant int2 &offset [[buffer(1)]],
    constant int2 &picture [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    constexpr sampler maskSampler(filter::linear, address::clamp_to_edge, coord::normalized);
    const int2 p = clampTo(int2(gid) + offset, picture);
    const float2 uv = (float2(p) + 0.5f + L.frame.xy) / L.frame.zw;
    float2 s = L.base.xy;
    const uint count = min(min(uint(L.base.z), 8u), uint(masks.get_array_size()));
    for (uint i = 0; i < count; i++) {
        const float4 l = L.layers[i];
        if (l.z <= 0.0f) { continue; }
        float w = clamp(masks.sample(maskSampler, uv, i, level(0)).r, 0.0f, 1.0f);
        if (l.w > 0.5f) { w = 1.0f - w; }
        s += w * l.z * l.xy;
    }
    dst.write(float4(clamp(s, float2(0.0f), float2(1.0f)), 0.0f, 1.0f), gid);
}

// One band's details (fine − coarse), soft-thresholded (`thresholds.x` for the luminance, `.y` for the two chroma
// channels), added to the details kept so far (none yet when `thresholds.z` is 1: the first band). With
// `thresholds.w` at 1 the luminance's threshold is the one at full strength, scaled at each pixel by the strengths'
// red (`detail_strength`).
kernel void detail_shrink(
    texture2d<float, access::read> fine [[texture(0)]],
    texture2d<float, access::read> coarse [[texture(1)]],
    texture2d<float, access::read> accIn [[texture(2)]],
    texture2d<float, access::write> accOut [[texture(3)]],
    texture2d<float, access::read> strength [[texture(4)]],
    constant float4 &thresholds [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= accOut.get_width() || gid.y >= accOut.get_height()) { return; }
    const float3 d = fine.read(gid).rgb - coarse.read(gid).rgb;
    const float luma = thresholds.w > 0.5f ? thresholds.x * strength.read(gid).r : thresholds.x;
    const float3 kept = float3(softThreshold(d.x, luma), softThreshold(d.y, thresholds.y), softThreshold(d.z, thresholds.y));
    const float3 before = thresholds.z > 0.5f ? float3(0.0f) : accIn.read(gid).rgb;
    accOut.write(float4(before + kept, 1.0f), gid);
}

// Mäkitalo and Foi's exact unbiased inverse of the generalized Anscombe transform, in the reference's form
// (`NoiseModel.inverse`): the light for the denoised value `t` of detail_to_opponent's transform, `zero` being
// ⅜·a² + b; the papers' large terms are cancelled on paper, not in a float.
static inline float detailUnbiased(float t, float a, float zero) {
    const float sz = sqrt(zero);
    float y = t * (0.25f * a * t + sz);
    const float ad = a * t + 2.0f * sz;
    if (ad >= a) {
        const float q = a / ad;
        y += a * (0.25f + q * (0.25f * kDetailInvRoot + q * (-1.375f + q * 0.625f * kDetailInvRoot)));
    }
    return max(y, 0.0f);
}

// The coarse residual plus the kept details, back to linear RGB.
kernel void detail_from_opponent(
    texture2d<float, access::read> coarse [[texture(0)]],
    texture2d<float, access::read> acc [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    constant DetailStab &stab [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3 o = coarse.read(gid).rgb + acc.read(gid).rgb;
    const float s = max(o.x / 2.0f, 0.0f);
    float lum, scale;
    if (stab.c > 0.5f) {
        const float a = max(stab.a, 1e-12f);
        const float zero = 0.375f * a * a + max(stab.b, 0.0f);
        lum = detailUnbiased(o.x, a, zero);
        // detail_to_opponent's root for the denoised value.
        scale = max(0.5f * a * o.x + sqrt(zero), 0.0f);
    } else {
        lum = s * s - kDetailStabEps;
        scale = s;
    }
    const float c1 = o.y * scale, c2 = o.z * scale;
    const float g = lum - (c1 + c2) / 3.0f;
    dst.write(float4(g + c1, g, g + c2, 1.0f), gid);
}

// The luminance (the mean of R, G and B, not below 0): what Richardson–Lucy observes and starts from.
kernel void detail_luma(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float3 c = src.read(gid).rgb;
    dst.write(float4(max((c.r + c.g + c.b) / 3.0f, 0.0f)), gid);
}

// One axis of a Gaussian blur of a single channel: `p.x` sigma, `p.y` the radius in texels, `p.z` 1 for down; the
// picture's edges clamped.
kernel void detail_gauss(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float4 &p [[buffer(0)]],
    constant int4 &bounds [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 size = int2(dst.get_width(), dst.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    const int r = int(p.y);
    const int2 dir = p.z > 0.5f ? int2(0, 1) : int2(1, 0);
    const float twoSigma2 = 2.0f * p.x * p.x;
    float acc = 0.0f, wsum = 0.0f;
    for (int k = -r; k <= r; k++) {
        const float w = exp(-float(k * k) / twoSigma2);
        acc += w * src.read(uint2(clampIn(int2(gid) + dir * k, bounds))).r;
        wsum += w;
    }
    dst.write(float4(acc / wsum), gid);
}

// The observed luminance over the blurred estimate, damped to a quarter … four times.
kernel void detail_ratio(
    texture2d<float, access::read> observed [[texture(0)]],
    texture2d<float, access::read> blurred [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    const float r = observed.read(gid).r / max(blurred.read(gid).r, 1e-6f);
    dst.write(float4(clamp(r, 0.25f, 4.0f)), gid);
}

// The estimate times the blurred ratio: one Richardson–Lucy step.
kernel void detail_update(
    texture2d<float, access::read> estimate [[texture(0)]],
    texture2d<float, access::read> correction [[texture(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
    dst.write(float4(estimate.read(gid).r * correction.read(gid).r), gid);
}

// The tile's inner part into the picture: each pixel's colour scaled so its luminance moves `p.amount` of the way
// from the observed to the sharpened estimate (hue untouched). `origin` is where the tile's inner part starts in the
// picture, `margin` the tile's border. An amount below 0: the amount at each pixel is the strengths' green
// (`detail_strength`).
struct DetailApply {
    float amount;
    int margin;
    int2 origin;
};

kernel void detail_apply(
    texture2d<float, access::read> rgb [[texture(0)]],
    texture2d<float, access::read> observed [[texture(1)]],
    texture2d<float, access::read> estimate [[texture(2)]],
    texture2d<float, access::write> dst [[texture(3)]],
    texture2d<float, access::read> strength [[texture(4)]],
    constant DetailApply &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    const int2 at = p.origin + int2(gid);
    if (at.x >= int(dst.get_width()) || at.y >= int(dst.get_height())) { return; }
    const uint2 t = uint2(int2(gid) + p.margin);
    if (t.x >= rgb.get_width() || t.y >= rgb.get_height()) { return; }
    float3 c = rgb.read(t).rgb;
    const float amount = p.amount < 0.0f ? strength.read(t).g : p.amount;
    if (amount > 0.0f) {
        const float y = observed.read(t).r;
        const float e = max(estimate.read(t).r, 0.0f);
        const float target = y + (e - y) * amount;
        const float k = y > 1e-6f ? target / y : 1.0f;
        c *= k;
    }
    dst.write(float4(c, 1.0f), uint2(at));
}
