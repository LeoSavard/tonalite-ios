// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/mosaic_combined_hlg.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`), with CHROMA = 2; do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/grey_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- uniforms/mosaic_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ios/mosaic_curve.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Capture now, develop later (tonality-nle's docs/research/OPEN-GATE.md, "The mosaic, recorded"): a linear sensel ↔ a 10-bit code,
// 12 bits in 10, through the square root of (sensel − zero). With black − zero = r / a for the sensor's noise
// (variance r + a × (sensel − black)), it is the noise's generalised Anscombe transform: every code is the same
// fraction of the noise from black to white, so neither the 10-bit rounding nor the codec's loss falls more on the
// shadows than on the highlights ("12 bits in 10: the curve"). `range` is the codes for `zero` and for `full_scale`:
// video range for the HEVC encoder. A take written before the zero existed has it at 0.
//
// ---- ios/mosaic_blocks.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- raw/half.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The half-size develop (tonality-nle's docs/research/OPEN-GATE.md, "Half size, no demosaic"): one pixel of the picture for each
// 2 × 2 block of a Bayer mosaic. A block holds a red, a blue and two greens of its own, so no colour is
// interpolated across the picture and RCD, half of the full develop's time, does not run. 4224 × 3024 gives
// 2112 × 1512.
//
// A block's two greens lie either side of its middle, and their mean is there. Its red and its blue are each a
// quarter of a picture's pixel from the middle, on opposite sides: taken where they lie, every edge gets a red
// fringe on one side and a blue one on the other. With `aligned`, each is brought to the middle from the four
// nearest of its colour, weighted 9, 3, 3 and 1 over 16: the bilinear weights a quarter of the way, as chroma is
// re-sited between two 4:2:0 conventions. It is a fixed filter of four samples, not a demosaic: nothing is chosen
// by the picture's content.
//
// The including file says what a block holds. For block `b` of a BGGR mosaic (blue at the block's (0, 0), red at
// its (1, 1)), clamped by it to the frame, and normalised (0 at black, 1 at the sensor's white):
//   fn half_red(b: vec2i) -> f32
//   fn half_blue(b: vec2i) -> f32
//   fn half_green(b: vec2i) -> f32   the mean of its two greens
//
// ---- raw/grey.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- video/hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// HLG (ITU-R BT.2100) and BT.2020 Y′CbCr in 10 bits, narrow range: the signal an iPhone records and plays.
//
// ---- video/hlg_block.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ios/mosaic_combined_hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct GreyParams {
    metal::uint2 plane_size;
    uint aligned;
    uint colour;
    float black;
    float white;
    float floor;
    uint _pad0_;
    metal::float4 gains;
    float low;
    float high;
    float ratio;
    uint local;
    metal::float3x3 to_output;
};
struct MosaicParams {
    metal::uint2 plane_size;
    metal::uint2 origin;
    metal::uint2 out_size;
    float full_scale;
    float out_scale;
    metal::float2 luma_range;
    metal::float2 chroma_range;
    float curve_zero;
    uint differences;
    float difference_knee;
    uint picture;
};
struct GreyColour {
    metal::float4 rgb;
    metal::float4 sites;
};
struct type_10 {
    metal::float4 inner[4];
};
struct type_12 {
    GreyColour inner[9];
};
constant uint CHROMA = 2u;

float mosaic_value_f(
    float code,
    float zero,
    float full_scale,
    metal::float2 range
) {
    float x = metal::clamp((code - range.x) / (range.y - range.x), 0.0, 1.0);
    return zero + (((full_scale - zero) * x) * x);
}

float mosaic_unsqueeze(
    float s,
    float knee,
    float span,
    float half_
) {
    float a = metal::abs(s);
    if (a <= knee) {
        return s;
    }
    return metal::sign(s) * (knee + (((a - knee) * (span - knee)) / (half_ - knee)));
}

uint picture_code(
    metal::uint2 b,
    metal::uint2 d,
    metal::texture2d<uint, metal::access::sample> src_luma
) {
    uint clamped_lod_e7 = metal::min(uint(0), src_luma.get_num_mip_levels() - 1);
    metal::uint4 _e7 = src_luma.read(metal::min(metal::uint2((2u * b) + d), metal::uint2(src_luma.get_width(clamped_lod_e7), src_luma.get_height(clamped_lod_e7)) - 1), clamped_lod_e7);
    return _e7.x >> 6u;
}

uint even_green(
    metal::uint2 b_1,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M
) {
    uint _e3 = M.picture;
    if (_e3 != 0u) {
        uint _e9 = picture_code(b_1, metal::uint2(1u, 0u), src_luma);
        return _e9;
    }
    uint clamped_lod_e12 = metal::min(uint(0), src_luma.get_num_mip_levels() - 1);
    metal::uint4 _e12 = src_luma.read(metal::min(metal::uint2(b_1), metal::uint2(src_luma.get_width(clamped_lod_e12), src_luma.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x >> 6u;
}

uint odd_green(
    metal::uint2 b_2,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M
) {
    uint _e3 = M.picture;
    if (_e3 != 0u) {
        uint _e9 = picture_code(b_2, metal::uint2(0u, 1u), src_luma);
        return _e9;
    }
    uint _e15 = M.plane_size.x;
    uint clamped_lod_e20 = metal::min(uint(0), src_luma.get_num_mip_levels() - 1);
    metal::uint4 _e20 = src_luma.read(metal::min(metal::uint2(metal::uint2(b_2.x + _e15, b_2.y)), metal::uint2(src_luma.get_width(clamped_lod_e20), src_luma.get_height(clamped_lod_e20)) - 1), clamped_lod_e20);
    return _e20.x >> 6u;
}

metal::float2 levels(
    constant GreyParams& G
) {
    float _e2 = G.black;
    float _e5 = G.white;
    return metal::float2(_e2, _e5);
}

float normal(
    float code_1,
    metal::float2 range_1,
    constant MosaicParams& M,
    constant GreyParams& G
) {
    float _e4 = M.curve_zero;
    float _e7 = M.full_scale;
    float _e8 = mosaic_value_f(code_1, _e4, _e7, range_1);
    float _e11 = M.out_scale;
    float v = _e8 * _e11;
    metal::float2 _e13 = levels(G);
    return metal::max((v - _e13.x) / (_e13.y - _e13.x), 0.0);
}

float rebuilt(
    float code_2,
    uint greens,
    constant MosaicParams& M
) {
    float _e5 = M.chroma_range.y;
    float _e9 = M.chroma_range.x;
    float half_1 = 0.5 * (_e5 - _e9);
    float _e16 = M.chroma_range.x;
    float d_1 = (code_2 - _e16) - half_1;
    float _e21 = M.difference_knee;
    float _e25 = M.luma_range.y;
    float _e29 = M.luma_range.x;
    float _e31 = mosaic_unsqueeze(d_1, _e21, _e25 - _e29, half_1);
    return _e31 + (0.25 * static_cast<float>(greens));
}

metal::uint2 inside(
    metal::int2 b_3,
    constant MosaicParams& M
) {
    metal::uint2 _e5 = M.plane_size;
    return static_cast<metal::uint2>(metal::clamp(b_3, metal::int2(0), as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(_e5)) - as_type<metal::uint2>(metal::int2(1)))));
}

float half_green(
    metal::int2 b_4,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G
) {
    metal::uint2 _e1 = inside(b_4, M);
    uint _e2 = even_green(_e1, src_luma, M);
    metal::float2 _e6 = M.luma_range;
    float _e7 = normal(static_cast<float>(_e2), _e6, M, G);
    uint _e8 = odd_green(_e1, src_luma, M);
    metal::float2 _e12 = M.luma_range;
    float _e13 = normal(static_cast<float>(_e8), _e12, M, G);
    return 0.5 * (_e7 + _e13);
}

float half_red(
    metal::int2 b_5,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    metal::uint2 _e1 = inside(b_5, M);
    uint _e4 = M.picture;
    if (_e4 != 0u) {
        uint _e10 = picture_code(_e1, metal::uint2(1u, 1u), src_luma);
        metal::float2 _e14 = M.luma_range;
        float _e15 = normal(static_cast<float>(_e10), _e14, M, G);
        return _e15;
    }
    uint clamped_lod_e18 = metal::min(uint(0), src_chroma.get_num_mip_levels() - 1);
    metal::uint4 _e18 = src_chroma.read(metal::min(metal::uint2(_e1), metal::uint2(src_chroma.get_width(clamped_lod_e18), src_chroma.get_height(clamped_lod_e18)) - 1), clamped_lod_e18);
    float code_4 = static_cast<float>(_e18.x >> 6u);
    uint _e25 = M.differences;
    if (_e25 == 0u) {
        metal::float2 _e30 = M.chroma_range;
        float _e31 = normal(code_4, _e30, M, G);
        return _e31;
    }
    uint _e42 = M.plane_size.x;
    uint right = ((_e1.x + 1u) < _e42) ? (_e1.x + 1u) : _e1.x;
    uint _e55 = M.plane_size.y;
    uint below = ((_e1.y + 1u) < _e55) ? (_e1.y + 1u) : _e1.y;
    uint _e58 = even_green(_e1, src_luma, M);
    uint _e59 = odd_green(_e1, src_luma, M);
    uint _e63 = odd_green(metal::uint2(right, _e1.y), src_luma, M);
    uint _e67 = even_green(metal::uint2(_e1.x, below), src_luma, M);
    uint greens_1 = ((_e58 + _e59) + _e63) + _e67;
    float _e69 = rebuilt(code_4, greens_1, M);
    metal::float2 _e72 = M.luma_range;
    float _e73 = normal(_e69, _e72, M, G);
    return _e73;
}

float half_blue(
    metal::int2 b_6,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    metal::uint2 _e1 = inside(b_6, M);
    uint _e4 = M.picture;
    if (_e4 != 0u) {
        uint _e10 = picture_code(_e1, metal::uint2(0u, 0u), src_luma);
        metal::float2 _e14 = M.luma_range;
        float _e15 = normal(static_cast<float>(_e10), _e14, M, G);
        return _e15;
    }
    uint clamped_lod_e18 = metal::min(uint(0), src_chroma.get_num_mip_levels() - 1);
    metal::uint4 _e18 = src_chroma.read(metal::min(metal::uint2(_e1), metal::uint2(src_chroma.get_width(clamped_lod_e18), src_chroma.get_height(clamped_lod_e18)) - 1), clamped_lod_e18);
    float code_5 = static_cast<float>(_e18.y >> 6u);
    uint _e25 = M.differences;
    if (_e25 == 0u) {
        metal::float2 _e30 = M.chroma_range;
        float _e31 = normal(code_5, _e30, M, G);
        return _e31;
    }
    uint left = (_e1.x > 0u) ? (_e1.x - 1u) : _e1.x;
    uint above = (_e1.y > 0u) ? (_e1.y - 1u) : _e1.y;
    uint _e48 = even_green(_e1, src_luma, M);
    uint _e49 = odd_green(_e1, src_luma, M);
    uint _e53 = even_green(metal::uint2(left, _e1.y), src_luma, M);
    uint _e57 = odd_green(metal::uint2(_e1.x, above), src_luma, M);
    uint greens_2 = ((_e48 + _e49) + _e53) + _e57;
    float _e59 = rebuilt(code_5, greens_2, M);
    metal::float2 _e62 = M.luma_range;
    float _e63 = normal(_e59, _e62, M, G);
    return _e63;
}

metal::float4 block_sensels(
    metal::int2 b_7,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    metal::uint2 _e1 = inside(b_7, M);
    uint _e2 = even_green(_e1, src_luma, M);
    metal::float2 _e6 = M.luma_range;
    float _e7 = normal(static_cast<float>(_e2), _e6, M, G);
    uint _e8 = odd_green(_e1, src_luma, M);
    metal::float2 _e12 = M.luma_range;
    float _e13 = normal(static_cast<float>(_e8), _e12, M, G);
    metal::float2 greens_3 = metal::float2(_e7, _e13);
    float _e15 = half_blue(b_7, src_luma, M, G, src_chroma);
    float _e16 = half_red(b_7, src_luma, M, G, src_chroma);
    return metal::float4(_e15, greens_3, _e16);
}

metal::float3 half_rgb(
    metal::int2 b_8,
    bool aligned,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    float red = {};
    float blue = {};
    float _e2 = half_red(b_8, src_luma, M, G, src_chroma);
    red = _e2;
    float _e4 = half_blue(b_8, src_luma, M, G, src_chroma);
    blue = _e4;
    if (aligned) {
        float _e6 = red;
        float _e13 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_8) - as_type<metal::uint2>(metal::int2(1, 0))), src_luma, M, G, src_chroma);
        float _e18 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_8) - as_type<metal::uint2>(metal::int2(0, 1))), src_luma, M, G, src_chroma);
        float _e27 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_8) - as_type<metal::uint2>(metal::int2(1, 1))), src_luma, M, G, src_chroma);
        red = (((9.0 * _e6) + (3.0 * (_e13 + _e18))) + _e27) / 16.0;
        float _e31 = blue;
        float _e38 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_8) + as_type<metal::uint2>(metal::int2(1, 0))), src_luma, M, G, src_chroma);
        float _e43 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_8) + as_type<metal::uint2>(metal::int2(0, 1))), src_luma, M, G, src_chroma);
        float _e52 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_8) + as_type<metal::uint2>(metal::int2(1, 1))), src_luma, M, G, src_chroma);
        blue = (((9.0 * _e31) + (3.0 * (_e38 + _e43))) + _e52) / 16.0;
    }
    float _e56 = red;
    float _e57 = half_green(b_8, src_luma, M, G);
    float _e58 = blue;
    return metal::float3(_e56, _e57, _e58);
}

metal::float4 grey_block(
    metal::int2 b_9,
    metal::float4 gains,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    metal::float4 _e2 = block_sensels(b_9, src_luma, M, G, src_chroma);
    return _e2 * gains;
}

GreyColour grey_colour(
    metal::int2 b_10,
    metal::float4 gains_1,
    bool aligned_1,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    metal::float4 _e3 = grey_block(b_10, gains_1, src_luma, M, G, src_chroma);
    metal::float3 _e4 = half_rgb(b_10, aligned_1, src_luma, M, G, src_chroma);
    float green = 0.5 * (_e3.y + _e3.z);
    return GreyColour {metal::float4(_e4, 0.25 * (((_e3.x + _e3.y) + _e3.z) + _e3.w)), metal::float4(_e4.z * gains_1.x, green, green, _e4.x * gains_1.w)};
}

type_10 grey_pixels(
    metal::int2 b_11,
    metal::float4 gains_2,
    bool aligned_2,
    bool colour,
    bool local_1,
    float floor,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    type_10 out = {};
    bool local_2 = {};
    int k = 0;
    type_12 c = {};
    int j = 0;
    int k_1 = 0;
    float grey = {};
    metal::float3 picture = {};
    metal::float4 _e6 = grey_block(b_11, gains_2, src_luma, M, G, src_chroma);
    if (!(colour)) {
        local_2 = !(local_1);
    } else {
        local_2 = false;
    }
    bool _e13 = local_2;
    if (_e13) {
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                int _e28 = k;
                k = as_type<int>(as_type<uint>(_e28) + as_type<uint>(1));
            }
            loop_init = false;
            int _e16 = k;
            if (_e16 < 4) {
            } else {
                break;
            }
            {
                int _e19 = k;
                int _e21 = k;
                int _e24 = k;
                out.inner[metal::min(unsigned(_e19), 3u)] = metal::float4(metal::float3(_e6[metal::min(unsigned(_e21), 3u)]), _e6[metal::min(unsigned(_e24), 3u)]);
            }
        }
        type_10 _e30 = out;
        return _e30;
    }
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            int _e53 = j;
            j = as_type<int>(as_type<uint>(_e53) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e34 = j;
        if (_e34 < 9) {
        } else {
            break;
        }
        {
            int _e37 = j;
            int _e39 = j;
            int _e44 = j;
            GreyColour _e51 = grey_colour(as_type<metal::int2>(as_type<metal::uint2>(b_11) + as_type<metal::uint2>(metal::int2(as_type<int>(as_type<uint>(_e39 % 3) - as_type<uint>(1)), as_type<int>(as_type<uint>(_e44 / 3) - as_type<uint>(1))))), gains_2, aligned_2, src_luma, M, G, src_chroma);
            c.inner[metal::min(unsigned(_e37), 8u)] = _e51;
        }
    }
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            int _e168 = k_1;
            k_1 = as_type<int>(as_type<uint>(_e168) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e57 = k_1;
        if (_e57 < 4) {
        } else {
            break;
        }
        {
            int _e60 = k_1;
            int dx = ((_e60 % 2) == 0) ? -1 : 1;
            int _e68 = k_1;
            int dy = ((_e68 / 2) == 0) ? -3 : 3;
            metal::float4 _e78 = c.inner[4].rgb;
            metal::float4 _e85 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))), 8u)].rgb;
            metal::float4 _e90 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dy))), 8u)].rgb;
            metal::float4 _e100 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))) + as_type<uint>(dy))), 8u)].rgb;
            metal::float4 rgb_1 = (((9.0 * _e78) + (3.0 * (_e85 + _e90))) + _e100) / metal::float4(16.0);
            int _e105 = k_1;
            grey = _e6[metal::min(unsigned(_e105), 3u)];
            if (local_1) {
                metal::float4 _e110 = c.inner[4].sites;
                metal::float4 _e117 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))), 8u)].sites;
                metal::float4 _e122 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dy))), 8u)].sites;
                metal::float4 _e132 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))) + as_type<uint>(dy))), 8u)].sites;
                metal::float4 sites = (((9.0 * _e110) + (3.0 * (_e117 + _e122))) + _e132) / metal::float4(16.0);
                float _e137 = grey;
                int _e142 = k_1;
                grey = (((_e137 + floor) * (rgb_1.w + floor)) / (sites[metal::min(unsigned(_e142), 3u)] + floor)) - floor;
            }
            float _e147 = grey;
            picture = metal::float3(_e147);
            if (colour) {
                float _e150 = grey;
                picture = (((_e150 + floor) * (rgb_1.xyz + metal::float3(floor))) / metal::float3(rgb_1.w + floor)) - metal::float3(floor);
            }
            int _e162 = k_1;
            metal::float3 _e164 = picture;
            float _e165 = grey;
            out.inner[metal::min(unsigned(_e162), 3u)] = metal::float4(_e164, _e165);
        }
    }
    type_10 _e170 = out;
    return _e170;
}

float hlg_oetf(
    float e
) {
    float x_1 = metal::clamp(e, 0.0, 1.0);
    if (x_1 <= 0.083333336) {
        return metal::sqrt(3.0 * x_1);
    }
    return (0.17883277 * metal::log((12.0 * x_1) - 0.28466892)) + 0.5599107;
}

metal::float3 hlg_oetf3_(
    metal::float3 e_1
) {
    float _e2 = hlg_oetf(e_1.x);
    float _e4 = hlg_oetf(e_1.y);
    float _e6 = hlg_oetf(e_1.z);
    return metal::float3(_e2, _e4, _e6);
}

metal::float3 ycbcr_2020_(
    metal::float3 rgb
) {
    float y_1 = ((0.2627 * rgb.x) + (0.678 * rgb.y)) + (0.0593 * rgb.z);
    return metal::float3(y_1, (rgb.z - y_1) / 1.8814, (rgb.x - y_1) / 1.4746);
}

metal::float3 hlg_ycc(
    metal::float3 cam,
    metal::float3x3 to_output
) {
    metal::float3 _e6 = hlg_oetf3_(metal::max(to_output * cam, metal::float3(0.0)));
    metal::float3 _e7 = ycbcr_2020_(_e6);
    return _e7;
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint narrow_10_luma(
    float y
) {
    return naga_f2u32(metal::clamp(metal::rint(64.0 + (876.0 * y)), 64.0, 940.0));
}

uint narrow_10_chroma(
    float c_1
) {
    return naga_f2u32(metal::clamp(metal::rint(512.0 + (896.0 * c_1)), 64.0, 960.0));
}

metal::uint2 hlg_chroma_codes(
    metal::float2 c_2
) {
    uint _e2 = narrow_10_chroma(c_2.x);
    uint _e6 = narrow_10_chroma(c_2.y);
    return metal::uint2(_e2 << 6u, _e6 << 6u);
}

metal::float3 block_rgb(
    metal::uint2 p,
    thread type_10& pixels
) {
    metal::float4 _e12 = pixels.inner[metal::min(unsigned((p.x % 2u) + (2u * (p.y % 2u))), 3u)];
    return _e12.xyz;
}

void put_luma(
    metal::uint2 p_1,
    uint code_3,
    metal::texture2d<uint, metal::access::write> luma
) {
    luma.write(metal::uint4(code_3, 0u, 0u, 0u), metal::uint2(p_1));
    return;
}

void put_chroma(
    metal::uint2 c_3,
    metal::uint2 codes,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    chroma_1.write(metal::uint4(codes, 0u, 0u), metal::uint2(c_3));
    return;
}

void hlg_block(
    metal::uint2 b_12,
    metal::float3x3 to_output_1,
    uint chroma,
    thread type_10& pixels,
    metal::texture2d<uint, metal::access::write> luma,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    metal::float2 c_4 = metal::float2(0.0);
    uint k_2 = 0u;
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            uint _e56 = k_2;
            k_2 = _e56 + 1u;
        }
        loop_init_3 = false;
        uint _e8 = k_2;
        if (_e8 < 4u) {
        } else {
            break;
        }
        {
            uint _e13 = k_2;
            uint _e16 = k_2;
            metal::uint2 p_2 = (2u * b_12) + metal::uint2(_e13 % 2u, _e16 / 2u);
            metal::float3 _e21 = block_rgb(p_2, pixels);
            metal::float3 _e22 = hlg_ycc(_e21, to_output_1);
            uint _e24 = narrow_10_luma(_e22.x);
            put_luma(p_2, _e24 << 6u, luma);
            if (chroma == 2u) {
                metal::uint2 _e30 = hlg_chroma_codes(_e22.yz);
                put_chroma(p_2, _e30, chroma_1);
            } else {
                if (chroma == 1u) {
                    metal::float2 _e33 = c_4;
                    c_4 = _e33 + (0.5 * _e22.yz);
                    uint _e38 = k_2;
                    if ((_e38 % 2u) == 1u) {
                        metal::float2 _e46 = c_4;
                        metal::uint2 _e47 = hlg_chroma_codes(_e46);
                        put_chroma(metal::uint2(b_12.x, p_2.y), _e47, chroma_1);
                        c_4 = metal::float2(0.0);
                    }
                } else {
                    metal::float2 _e50 = c_4;
                    c_4 = _e50 + (0.25 * _e22.yz);
                }
            }
        }
    }
    if (chroma == 0u) {
        metal::float2 _e60 = c_4;
        metal::uint2 _e61 = hlg_chroma_codes(_e60);
        put_chroma(b_12, _e61, chroma_1);
        return;
    } else {
        return;
    }
}

struct mosaic_combined_hlg_p410_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void mosaic_combined_hlg_p410_(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<uint, metal::access::sample> src_luma [[texture(0)]]
, constant MosaicParams& M [[buffer(0)]]
, constant GreyParams& G [[buffer(1)]]
, metal::texture2d<uint, metal::access::sample> src_chroma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(2)]]
, metal::texture2d<uint, metal::access::write> chroma_1 [[texture(3)]]
) {
    type_10 pixels = {};
    bool local = {};
    uint _e5 = G.plane_size.x;
    if (!((id.x >= _e5))) {
        uint _e14 = G.plane_size.y;
        local = id.y >= _e14;
    } else {
        local = true;
    }
    bool _e17 = local;
    if (_e17) {
        return;
    }
    metal::float4 _e23 = G.gains;
    uint _e26 = G.aligned;
    uint _e31 = G.colour;
    uint _e36 = G.local;
    float _e41 = G.floor;
    type_10 _e42 = grey_pixels(static_cast<metal::int2>(id.xy), _e23, _e26 != 0u, _e31 != 0u, _e36 != 0u, _e41, src_luma, M, G, src_chroma);
    pixels = _e42;
    metal::float3x3 _e46 = G.to_output;
    hlg_block(id.xy, _e46, CHROMA, pixels, luma, chroma_1);
    return;
}
