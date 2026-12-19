// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/btp2_colour.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/grey_params.wgsl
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
// ---- ios/btp2_colour.wgsl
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
    constant GreyParams& G
) {
    float _e2 = G.black;
    float _e5 = G.white;
    return metal::float2(_e2, _e5);
}

float sample(
    uint x,
    uint y,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    uint g = 3u * (x / 8u);
    uint clamped_lod_e9 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e9 = words.read(metal::min(metal::uint2(metal::uint2(g, y)), metal::uint2(words.get_width(clamped_lod_e9), words.get_height(clamped_lod_e9)) - 1), clamped_lod_e9);
    uint clamped_lod_e16 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e16 = words.read(metal::min(metal::uint2(metal::uint2(g + 1u, y)), metal::uint2(words.get_width(clamped_lod_e16), words.get_height(clamped_lod_e16)) - 1), clamped_lod_e16);
    uint clamped_lod_e23 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e23 = words.read(metal::min(metal::uint2(metal::uint2(g + 2u, y)), metal::uint2(words.get_width(clamped_lod_e23), words.get_height(clamped_lod_e23)) - 1), clamped_lod_e23);
    metal::uint3 w_2 = metal::uint3(_e9.x, _e16.x, _e23.x);
    metal::float2 _e26 = levels(G);
    uint _e29 = btp2_sensel(w_2, x % 8u);
    return metal::max((static_cast<float>(_e29) - _e26.x) / (_e26.y - _e26.x), 0.0);
}

metal::uint2 blocks(
    constant GreyParams& G
) {
    metal::uint2 _e2 = G.plane_size;
    return _e2;
}

metal::uint2 first(
    metal::int2 b,
    constant GreyParams& G
) {
    metal::uint2 _e4 = blocks(G);
    return 2u * static_cast<metal::uint2>(metal::clamp(b, metal::int2(0), as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(_e4)) - as_type<metal::uint2>(metal::int2(1)))));
}

float half_blue(
    metal::int2 b_1,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    metal::uint2 _e1 = first(b_1, G);
    float _e4 = sample(_e1.x, _e1.y, words, G);
    return _e4;
}

float half_red(
    metal::int2 b_2,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    metal::uint2 _e1 = first(b_2, G);
    float _e8 = sample(_e1.x + 1u, _e1.y + 1u, words, G);
    return _e8;
}

float half_green(
    metal::int2 b_3,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    metal::uint2 _e1 = first(b_3, G);
    float _e6 = sample(_e1.x + 1u, _e1.y, words, G);
    float _e11 = sample(_e1.x, _e1.y + 1u, words, G);
    return 0.5 * (_e6 + _e11);
}

metal::float4 block_sensels(
    metal::int2 b_4,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    metal::uint2 _e1 = first(b_4, G);
    float _e4 = sample(_e1.x, _e1.y, words, G);
    float _e9 = sample(_e1.x + 1u, _e1.y, words, G);
    float _e14 = sample(_e1.x, _e1.y + 1u, words, G);
    float _e21 = sample(_e1.x + 1u, _e1.y + 1u, words, G);
    return metal::float4(_e4, _e9, _e14, _e21);
}

metal::float3 half_rgb(
    metal::int2 b_5,
    bool aligned,
    metal::texture2d<uint, metal::access::sample> words,
    constant GreyParams& G
) {
    float red = {};
    float blue = {};
    float _e2 = half_red(b_5, words, G);
    red = _e2;
    float _e4 = half_blue(b_5, words, G);
    blue = _e4;
    if (aligned) {
        float _e6 = red;
        float _e13 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_5) - as_type<metal::uint2>(metal::int2(1, 0))), words, G);
        float _e18 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_5) - as_type<metal::uint2>(metal::int2(0, 1))), words, G);
        float _e27 = half_red(as_type<metal::int2>(as_type<metal::uint2>(b_5) - as_type<metal::uint2>(metal::int2(1, 1))), words, G);
        red = (((9.0 * _e6) + (3.0 * (_e13 + _e18))) + _e27) / 16.0;
        float _e31 = blue;
        float _e38 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_5) + as_type<metal::uint2>(metal::int2(1, 0))), words, G);
        float _e43 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_5) + as_type<metal::uint2>(metal::int2(0, 1))), words, G);
        float _e52 = half_blue(as_type<metal::int2>(as_type<metal::uint2>(b_5) + as_type<metal::uint2>(metal::int2(1, 1))), words, G);
        blue = (((9.0 * _e31) + (3.0 * (_e38 + _e43))) + _e52) / 16.0;
    }
    float _e56 = red;
    float _e57 = half_green(b_5, words, G);
    float _e58 = blue;
    return metal::float3(_e56, _e57, _e58);
}
metal::uint3 naga_f2u32(metal::float3 value) {
    return static_cast<metal::uint3>(metal::clamp(value, 0.0, 4294967000.0));
}


struct btp2_colourInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void btp2_colour(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, constant GreyParams& G [[buffer(0)]]
, metal::texture2d<uint, metal::access::write> dst [[texture(1)]]
) {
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
    uint _e22 = G.aligned;
    metal::float3 _e25 = half_rgb(static_cast<metal::int2>(id.xy), _e22 != 0u, words, G);
    metal::uint3 v = naga_f2u32(metal::rint(metal::clamp(_e25, metal::float3(0.0), metal::float3(1.0)) * 65535.0));
    dst.write(metal::uint4(v, 65535u), metal::uint2(id.xy));
    return;
}
