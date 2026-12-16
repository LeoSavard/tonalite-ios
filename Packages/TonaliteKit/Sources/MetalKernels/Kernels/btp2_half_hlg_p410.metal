// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/btp2_half_hlg.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`), with CHROMA = 2; do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/half_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- raw/btp2.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The iPhone's 'btp2' Bayer frames (`kCVPixelFormatType_96VersatileBayerPacked12`), as measured on the owner's
// iPhone and confirmed against Apple's ProRes RAW encoder (tonality-nle's docs/research/OPEN-GATE.md, "The frames:
// format"): 12-bit sensels, two in three bytes — the first's bits 11–4, the second's bits 11–4, then their bits
// 3–0, the first's in the low half — so a group of eight sensels in three little-endian 32-bit words.
//
// ---- ios/btp2_blocks.wgsl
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
// ---- video/hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// HLG (ITU-R BT.2100) and BT.2020 Y′CbCr in 10 bits, narrow range: the signal an iPhone records and plays.
//
// ---- video/hlg_block.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ios/btp2_half_hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct HalfParams {
    metal::uint2 plane_size;
    metal::uint2 in_size;
    metal::uint2 origin;
    uint aligned;
    uint _pad0_;
    float black;
    float white;
    uint _pad1_;
    uint _pad2_;
    metal::float3x3 to_output;
};
constant uint CHROMA = 2u;

uint btp2_byte(
    metal::uint3 w,
    uint i
) {
    return (w[metal::min(unsigned(i / 4u), 2u)] >> (8u * (i % 4u))) & 255u;
}

uint btp2_sensel(
    metal::uint3 w_1,
    uint k
) {
    uint pair = 3u * (k / 2u);
    uint _e8 = btp2_byte(w_1, pair + 2u);
    if ((k & 1u) == 0u) {
        uint _e13 = btp2_byte(w_1, pair);
        return (_e13 << 4u) | (_e8 & 15u);
    }
    uint _e21 = btp2_byte(w_1, pair + 1u);
    return (_e21 << 4u) | (_e8 >> 4u);
}

metal::float2 levels(
    constant HalfParams& P
) {
    float _e2 = P.black;
    float _e5 = P.white;
    return metal::float2(_e2, _e5);
}

float sample(
    uint x,
    uint y,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    uint g = 3u * (x / 8u);
    uint clamped_lod_e9 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e9 = words.read(metal::min(metal::uint2(metal::uint2(g, y)), metal::uint2(words.get_width(clamped_lod_e9), words.get_height(clamped_lod_e9)) - 1), clamped_lod_e9);
    uint clamped_lod_e16 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e16 = words.read(metal::min(metal::uint2(metal::uint2(g + 1u, y)), metal::uint2(words.get_width(clamped_lod_e16), words.get_height(clamped_lod_e16)) - 1), clamped_lod_e16);
    uint clamped_lod_e23 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e23 = words.read(metal::min(metal::uint2(metal::uint2(g + 2u, y)), metal::uint2(words.get_width(clamped_lod_e23), words.get_height(clamped_lod_e23)) - 1), clamped_lod_e23);
    metal::uint3 w_2 = metal::uint3(_e9.x, _e16.x, _e23.x);
    metal::float2 _e26 = levels(P);
    uint _e29 = btp2_sensel(w_2, x % 8u);
    return metal::max((static_cast<float>(_e29) - _e26.x) / (_e26.y - _e26.x), 0.0);
}

metal::uint2 blocks(
    constant HalfParams& P
) {
    metal::uint2 _e2 = P.plane_size;
    return _e2;
}

metal::uint2 first(
    metal::int2 b,
    constant HalfParams& P
) {
    metal::uint2 _e4 = blocks(P);
    return 2u * static_cast<metal::uint2>(metal::clamp(b, metal::int2(0), as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(_e4)) - as_type<metal::uint2>(metal::int2(1)))));
}

float half_blue(
    metal::int2 b_1,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    metal::uint2 _e1 = first(b_1, P);
    float _e4 = sample(_e1.x, _e1.y, words, P);
    return _e4;
}

float half_red(
    metal::int2 b_2,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    metal::uint2 _e1 = first(b_2, P);
    float _e8 = sample(_e1.x + 1u, _e1.y + 1u, words, P);
    return _e8;
}

float half_green(
    metal::int2 b_3,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    metal::uint2 _e1 = first(b_3, P);
    float _e6 = sample(_e1.x + 1u, _e1.y, words, P);
    float _e11 = sample(_e1.x, _e1.y + 1u, words, P);
    return 0.5 * (_e6 + _e11);
}

metal::float3 half_rgb(
    metal::int2 b_4,
    bool aligned,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    float red = {};
    float blue = {};
    float _e2 = half_red(b_4, words, P);
    red = _e2;
    float _e4 = half_blue(b_4, words, P);
    blue = _e4;
    if (aligned) {
        float _e6 = red;
        float _e13 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_4) - as_type<metal::uint2>(metal::int2(1, 0))), words, P);
        float _e18 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_4) - as_type<metal::uint2>(metal::int2(0, 1))), words, P);
        float _e27 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_4) - as_type<metal::uint2>(metal::int2(1, 1))), words, P);
        red = (((9.0 * _e6) + (3.0 * (_e13 + _e18))) + _e27) / 16.0;
        float _e31 = blue;
        float _e38 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_4) + as_type<metal::uint2>(metal::int2(1, 0))), words, P);
        float _e43 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_4) + as_type<metal::uint2>(metal::int2(0, 1))), words, P);
        float _e52 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_4) + as_type<metal::uint2>(metal::int2(1, 1))), words, P);
        blue = (((9.0 * _e31) + (3.0 * (_e38 + _e43))) + _e52) / 16.0;
    }
    float _e56 = red;
    float _e57 = half_green(b_4, words, P);
    float _e58 = blue;
    return metal::float3(_e56, _e57, _e58);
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
    float y_2 = ((0.2627 * rgb.x) + (0.678 * rgb.y)) + (0.0593 * rgb.z);
    return metal::float3(y_2, (rgb.z - y_2) / 1.8814, (rgb.x - y_2) / 1.4746);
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
    float y_1
) {
    return naga_f2u32(metal::clamp(metal::rint(64.0 + (876.0 * y_1)), 64.0, 940.0));
}

uint narrow_10_chroma(
    float c
) {
    return naga_f2u32(metal::clamp(metal::rint(512.0 + (896.0 * c)), 64.0, 960.0));
}

metal::uint2 hlg_chroma_codes(
    metal::float2 c_1
) {
    uint _e2 = narrow_10_chroma(c_1.x);
    uint _e6 = narrow_10_chroma(c_1.y);
    return metal::uint2(_e2 << 6u, _e6 << 6u);
}

metal::float3 block_rgb(
    metal::uint2 p,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P
) {
    uint _e4 = P.aligned;
    metal::float3 _e7 = half_rgb(static_cast<metal::int2>(p), _e4 != 0u, words, P);
    return _e7;
}

void put_luma(
    metal::uint2 p_1,
    uint code,
    metal::texture2d<uint, metal::access::write> luma
) {
    luma.write(metal::uint4(code, 0u, 0u, 0u), metal::uint2(p_1));
    return;
}

void put_chroma(
    metal::uint2 c_2,
    metal::uint2 codes,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    chroma_1.write(metal::uint4(codes, 0u, 0u), metal::uint2(c_2));
    return;
}

void hlg_block(
    metal::uint2 b_5,
    metal::float3x3 to_output_1,
    uint chroma,
    metal::texture2d<uint, metal::access::sample> words,
    constant HalfParams& P,
    metal::texture2d<uint, metal::access::write> luma,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    metal::float2 c_3 = metal::float2(0.0);
    uint k_1 = 0u;
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            uint _e56 = k_1;
            k_1 = _e56 + 1u;
        }
        loop_init = false;
        uint _e8 = k_1;
        if (_e8 < 4u) {
        } else {
            break;
        }
        {
            uint _e13 = k_1;
            uint _e16 = k_1;
            metal::uint2 p_2 = (2u * b_5) + metal::uint2(_e13 % 2u, _e16 / 2u);
            metal::float3 _e21 = block_rgb(p_2, words, P);
            metal::float3 _e22 = hlg_ycc(_e21, to_output_1);
            uint _e24 = narrow_10_luma(_e22.x);
            put_luma(p_2, _e24 << 6u, luma);
            if (chroma == 2u) {
                metal::uint2 _e30 = hlg_chroma_codes(_e22.yz);
                put_chroma(p_2, _e30, chroma_1);
            } else {
                if (chroma == 1u) {
                    metal::float2 _e33 = c_3;
                    c_3 = _e33 + (0.5 * _e22.yz);
                    uint _e38 = k_1;
                    if ((_e38 % 2u) == 1u) {
                        metal::float2 _e46 = c_3;
                        metal::uint2 _e47 = hlg_chroma_codes(_e46);
                        put_chroma(metal::uint2(b_5.x, p_2.y), _e47, chroma_1);
                        c_3 = metal::float2(0.0);
                    }
                } else {
                    metal::float2 _e50 = c_3;
                    c_3 = _e50 + (0.25 * _e22.yz);
                }
            }
        }
    }
    if (chroma == 0u) {
        metal::float2 _e60 = c_3;
        metal::uint2 _e61 = hlg_chroma_codes(_e60);
        put_chroma(b_5, _e61, chroma_1);
        return;
    } else {
        return;
    }
}

struct btp2_half_hlg_p410_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void btp2_half_hlg_p410_(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, constant HalfParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> chroma_1 [[texture(2)]]
) {
    bool local = {};
    uint _e7 = P.plane_size.x;
    if (!(((2u * id.x) >= _e7))) {
        uint _e18 = P.plane_size.y;
        local = (2u * id.y) >= _e18;
    } else {
        local = true;
    }
    bool _e21 = local;
    if (_e21) {
        return;
    }
    metal::float3x3 _e25 = P.to_output;
    hlg_block(id.xy, _e25, CHROMA, words, P, luma, chroma_1);
    return;
}
