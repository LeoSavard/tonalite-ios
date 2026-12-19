// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/mosaic_grey_stats.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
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
// ---- ios/mosaic_grey_stats.wgsl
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
struct type_13 {
    metal::float4 inner[256];
};
struct type_14 {
    float inner[256];
};

float mosaic_code_f(
    uint v,
    float zero,
    float full_scale,
    metal::float2 range
) {
    float x = metal::sqrt(metal::clamp((static_cast<float>(v) - zero) / (full_scale - zero), 0.0, 1.0));
    return range.x + (x * (range.y - range.x));
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint mosaic_code(
    uint v_1,
    float zero_1,
    float full_scale_1,
    metal::float2 range_1
) {
    float _e4 = mosaic_code_f(v_1, zero_1, full_scale_1, range_1);
    return naga_f2u32(metal::rint(_e4));
}

float mosaic_value_f(
    float code,
    float zero_2,
    float full_scale_2,
    metal::float2 range_2
) {
    float x_1 = metal::clamp((code - range_2.x) / (range_2.y - range_2.x), 0.0, 1.0);
    return zero_2 + (((full_scale_2 - zero_2) * x_1) * x_1);
}

float mosaic_value(
    uint code_1,
    float zero_3,
    float full_scale_3,
    metal::float2 range_3
) {
    float _e5 = mosaic_value_f(static_cast<float>(code_1), zero_3, full_scale_3, range_3);
    return _e5;
}

float mosaic_squeeze(
    float d,
    float knee,
    float span,
    float half_
) {
    float a = metal::abs(d);
    if (a <= knee) {
        return d;
    }
    return metal::sign(d) * (knee + (((a - knee) * (half_ - knee)) / (span - knee)));
}

float mosaic_unsqueeze(
    float s_1,
    float knee_1,
    float span_1,
    float half_1
) {
    float a_1 = metal::abs(s_1);
    if (a_1 <= knee_1) {
        return s_1;
    }
    return metal::sign(s_1) * (knee_1 + (((a_1 - knee_1) * (span_1 - knee_1)) / (half_1 - knee_1)));
}

uint picture_code(
    metal::uint2 b,
    metal::uint2 d_1,
    metal::texture2d<uint, metal::access::sample> src_luma
) {
    uint clamped_lod_e7 = metal::min(uint(0), src_luma.get_num_mip_levels() - 1);
    metal::uint4 _e7 = src_luma.read(metal::min(metal::uint2((2u * b) + d_1), metal::uint2(src_luma.get_width(clamped_lod_e7), src_luma.get_height(clamped_lod_e7)) - 1), clamped_lod_e7);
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
    float code_2,
    metal::float2 range_4,
    constant MosaicParams& M,
    constant GreyParams& G
) {
    float _e4 = M.curve_zero;
    float _e7 = M.full_scale;
    float _e8 = mosaic_value_f(code_2, _e4, _e7, range_4);
    float _e11 = M.out_scale;
    float v_2 = _e8 * _e11;
    metal::float2 _e13 = levels(G);
    return metal::max((v_2 - _e13.x) / (_e13.y - _e13.x), 0.0);
}

float rebuilt(
    float code_3,
    uint greens,
    constant MosaicParams& M
) {
    float _e5 = M.chroma_range.y;
    float _e9 = M.chroma_range.x;
    float half_2 = 0.5 * (_e5 - _e9);
    float _e16 = M.chroma_range.x;
    float d_2 = (code_3 - _e16) - half_2;
    float _e21 = M.difference_knee;
    float _e25 = M.luma_range.y;
    float _e29 = M.luma_range.x;
    float _e31 = mosaic_unsqueeze(d_2, _e21, _e25 - _e29, half_2);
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

bool grey_counts(
    metal::float4 s_2,
    float low,
    float high,
    float ratio
) {
    bool local_2 = {};
    bool local_3 = {};
    if (!(metal::any(s_2 < metal::float4(low)))) {
        local_2 = metal::any(s_2 > metal::float4(high));
    } else {
        local_2 = true;
    }
    bool _e14 = local_2;
    if (_e14) {
        return false;
    }
    float g = 0.5 * (s_2.y + s_2.z);
    metal::float2 rb = metal::float2(s_2.w, s_2.x) / metal::float2(g);
    if (metal::all(rb >= metal::float2(1.0 / ratio))) {
        local_3 = metal::all(rb <= metal::float2(ratio));
    } else {
        local_3 = false;
    }
    bool _e37 = local_3;
    return _e37;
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
    bool local_4,
    float floor,
    metal::texture2d<uint, metal::access::sample> src_luma,
    constant MosaicParams& M,
    constant GreyParams& G,
    metal::texture2d<uint, metal::access::sample> src_chroma
) {
    type_10 out = {};
    bool local_5 = {};
    int k = 0;
    type_12 c = {};
    int j = 0;
    int k_1 = 0;
    float grey = {};
    metal::float3 picture = {};
    metal::float4 _e6 = grey_block(b_11, gains_2, src_luma, M, G, src_chroma);
    if (!(colour)) {
        local_5 = !(local_4);
    } else {
        local_5 = false;
    }
    bool _e13 = local_5;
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
            metal::float4 rgb = (((9.0 * _e78) + (3.0 * (_e85 + _e90))) + _e100) / metal::float4(16.0);
            int _e105 = k_1;
            grey = _e6[metal::min(unsigned(_e105), 3u)];
            if (local_4) {
                metal::float4 _e110 = c.inner[4].sites;
                metal::float4 _e117 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))), 8u)].sites;
                metal::float4 _e122 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(4) + as_type<uint>(dy))), 8u)].sites;
                metal::float4 _e132 = c.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(4) + as_type<uint>(dx))) + as_type<uint>(dy))), 8u)].sites;
                metal::float4 sites = (((9.0 * _e110) + (3.0 * (_e117 + _e122))) + _e132) / metal::float4(16.0);
                float _e137 = grey;
                int _e142 = k_1;
                grey = (((_e137 + floor) * (rgb.w + floor)) / (sites[metal::min(unsigned(_e142), 3u)] + floor)) - floor;
            }
            float _e147 = grey;
            picture = metal::float3(_e147);
            if (colour) {
                float _e150 = grey;
                picture = (((_e150 + floor) * (rgb.xyz + metal::float3(floor))) / metal::float3(rgb.w + floor)) - metal::float3(floor);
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

metal::float4 grey_tile(
    metal::float4 s_3,
    bool counts,
    uint li_1,
    threadgroup type_13& grey_tile_sums,
    threadgroup type_14& grey_tile_counts
) {
    uint step = 128u;
    grey_tile_sums.inner[metal::min(unsigned(li_1), 255u)] = counts ? s_3 : metal::float4(0.0);
    grey_tile_counts.inner[metal::min(unsigned(li_1), 255u)] = counts ? 1.0 : 0.0;
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            uint _e38 = step;
            step = _e38 >> 1u;
        }
        loop_init_3 = false;
        uint _e15 = step;
        if (_e15 > 0u) {
        } else {
            break;
        }
        {
            uint _e18 = step;
            if (li_1 < _e18) {
                metal::float4 _e22 = grey_tile_sums.inner[metal::min(unsigned(li_1), 255u)];
                uint _e24 = step;
                metal::float4 _e27 = grey_tile_sums.inner[metal::min(unsigned(li_1 + _e24), 255u)];
                grey_tile_sums.inner[metal::min(unsigned(li_1), 255u)] = _e22 + _e27;
                float _e31 = grey_tile_counts.inner[metal::min(unsigned(li_1), 255u)];
                uint _e33 = step;
                float _e36 = grey_tile_counts.inner[metal::min(unsigned(li_1 + _e33), 255u)];
                grey_tile_counts.inner[metal::min(unsigned(li_1), 255u)] = _e31 + _e36;
            }
            metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
        }
    }
    metal::float4 _e43 = grey_tile_sums.inner[0];
    return _e43;
}

float grey_tile_count(
    threadgroup type_14& grey_tile_counts
) {
    float _e2 = grey_tile_counts.inner[0];
    return _e2;
}

struct mosaic_grey_statsInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void mosaic_grey_stats(
  metal::uint3 id [[thread_position_in_grid]]
, uint li [[thread_index_in_threadgroup]]
, metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::texture2d<uint, metal::access::sample> src_luma [[texture(0)]]
, constant MosaicParams& M [[buffer(0)]]
, constant GreyParams& G [[buffer(1)]]
, metal::texture2d<uint, metal::access::sample> src_chroma [[texture(1)]]
, threadgroup type_13& grey_tile_sums
, threadgroup type_14& grey_tile_counts
, metal::texture2d<float, metal::access::write> sums [[texture(2)]]
, metal::texture2d<float, metal::access::write> counts_1 [[texture(3)]]
) {
    bool local = {};
    metal::float4 s = metal::float4(0.0);
    bool local_1 = {};
    uint _e7 = G.plane_size.x;
    if (id.x < _e7) {
        uint _e15 = G.plane_size.y;
        local = id.y < _e15;
    } else {
        local = false;
    }
    bool inside_1 = local;
    if (inside_1) {
        metal::float4 _e24 = block_sensels(static_cast<metal::int2>(id.xy), src_luma, M, G, src_chroma);
        s = _e24;
    }
    metal::float4 _e25 = s;
    if (inside_1) {
        metal::float4 _e28 = s;
        float _e31 = G.low;
        float _e34 = G.high;
        float _e37 = G.ratio;
        bool _e38 = grey_counts(_e28, _e31, _e34, _e37);
        local_1 = _e38;
    } else {
        local_1 = false;
    }
    bool _e40 = local_1;
    metal::float4 _e41 = grey_tile(_e25, _e40, li, grey_tile_sums, grey_tile_counts);
    if (li == 0u) {
        sums.write(_e41, metal::uint2(tile.xy));
        float _e48 = grey_tile_count(grey_tile_counts);
        counts_1.write(metal::float4(_e48, 0.0, 0.0, 0.0), metal::uint2(tile.xy));
        return;
    } else {
        return;
    }
}
