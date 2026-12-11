// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/mosaic_pack.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/mosaic_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// ---- raw/btp2.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// The iPhone's 'btp2' Bayer frames (`kCVPixelFormatType_96VersatileBayerPacked12`), as measured on the owner's
// iPhone 17 Pro and confirmed against Apple's ProRes RAW encoder (docs/research/OPEN-GATE.md, "The frames:
// format"): 12-bit sensels, two in three bytes — the first's bits 11–4, the second's bits 11–4, then their bits
// 3–0, the first's in the low half — so a group of eight sensels in three little-endian 32-bit words.
//
// ---- ios/mosaic_curve.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// Capture now, develop later (docs/research/OPEN-GATE.md, "The mosaic, recorded"): a linear sensel ↔ a 10-bit code,
// 12 bits in 10, through the square root of (sensel − zero). With black − zero = r / a for the sensor's noise
// (variance r + a × (sensel − black)), it is the noise's generalised Anscombe transform: every code is the same
// fraction of the noise from black to white, so neither the 10-bit rounding nor the codec's loss falls more on the
// shadows than on the highlights ("12 bits in 10: the curve"). `range` is the codes for `zero` and for `full_scale`:
// video range for the HEVC encoder. A take written before the zero existed has it at 0.
//
// ---- ios/mosaic_pack.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct MosaicParams {
    metal::uint2 plane_size;
    metal::uint2 origin;
    metal::uint2 out_size;
    float full_scale;
    float out_scale;
    metal::float2 luma_range;
    metal::float2 chroma_range;
    float curve_zero;
    float _pad0_;
    uint _pad10_;
    uint _pad11_;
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

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint mosaic_code(
    uint v,
    float zero,
    float full_scale,
    metal::float2 range
) {
    float x_1 = metal::sqrt(metal::clamp((static_cast<float>(v) - zero) / (full_scale - zero), 0.0, 1.0));
    return naga_f2u32(metal::rint(range.x + (x_1 * (range.y - range.x))));
}

float mosaic_value(
    uint code,
    float zero_1,
    float full_scale_1,
    metal::float2 range_1
) {
    float x_2 = metal::clamp((static_cast<float>(code) - range_1.x) / (range_1.y - range_1.x), 0.0, 1.0);
    return zero_1 + (((full_scale_1 - zero_1) * x_2) * x_2);
}

uint sensel(
    uint x,
    uint y,
    metal::texture2d<uint, metal::access::sample> words
) {
    uint g = 3u * (x / 8u);
    uint clamped_lod_e9 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e9 = words.read(metal::min(metal::uint2(metal::uint2(g, y)), metal::uint2(words.get_width(clamped_lod_e9), words.get_height(clamped_lod_e9)) - 1), clamped_lod_e9);
    uint clamped_lod_e16 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e16 = words.read(metal::min(metal::uint2(metal::uint2(g + 1u, y)), metal::uint2(words.get_width(clamped_lod_e16), words.get_height(clamped_lod_e16)) - 1), clamped_lod_e16);
    uint clamped_lod_e23 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e23 = words.read(metal::min(metal::uint2(metal::uint2(g + 2u, y)), metal::uint2(words.get_width(clamped_lod_e23), words.get_height(clamped_lod_e23)) - 1), clamped_lod_e23);
    metal::uint3 w_2 = metal::uint3(_e9.x, _e16.x, _e23.x);
    uint _e28 = btp2_sensel(w_2, x % 8u);
    return _e28;
}

uint luma_code(
    uint v_1,
    constant MosaicParams& P
) {
    float _e3 = P.curve_zero;
    float _e6 = P.full_scale;
    metal::float2 _e9 = P.luma_range;
    uint _e10 = mosaic_code(v_1, _e3, _e6, _e9);
    return _e10 << 6u;
}

uint chroma_code(
    uint v_2,
    constant MosaicParams& P
) {
    float _e3 = P.curve_zero;
    float _e6 = P.full_scale;
    metal::float2 _e9 = P.chroma_range;
    uint _e10 = mosaic_code(v_2, _e3, _e6, _e9);
    return _e10 << 6u;
}

struct mosaic_packInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void mosaic_pack(
  metal::uint3 id [[thread_position_in_grid]]
, constant MosaicParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> chroma [[texture(2)]]
) {
    bool local = {};
    uint _e5 = P.plane_size.x;
    if (!((id.x >= _e5))) {
        uint _e14 = P.plane_size.y;
        local = id.y >= _e14;
    } else {
        local = true;
    }
    bool _e17 = local;
    if (_e17) {
        return;
    }
    uint x_3 = 2u * id.x;
    uint y_1 = 2u * id.y;
    uint _e28 = sensel(x_3 + 1u, y_1, words);
    uint _e29 = luma_code(_e28, P);
    luma.write(metal::uint4(_e29, 0u, 0u, 0u), metal::uint2(id.xy));
    uint _e39 = P.plane_size.x;
    uint _e45 = sensel(x_3, y_1 + 1u, words);
    uint _e46 = luma_code(_e45, P);
    luma.write(metal::uint4(_e46, 0u, 0u, 0u), metal::uint2(metal::uint2(id.x + _e39, id.y)));
    uint _e57 = sensel(x_3 + 1u, y_1 + 1u, words);
    uint _e58 = chroma_code(_e57, P);
    uint _e59 = sensel(x_3, y_1, words);
    uint _e60 = chroma_code(_e59, P);
    chroma.write(metal::uint4(_e58, _e60, 0u, 0u), metal::uint2(id.xy));
    return;
}
