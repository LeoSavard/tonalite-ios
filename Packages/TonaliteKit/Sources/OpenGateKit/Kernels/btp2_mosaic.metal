// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/btp2_mosaic.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/btp2_params.wgsl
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
// ---- ios/btp2_mosaic.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct Btp2Params {
    metal::uint2 out_size;
    metal::uint2 origin;
};

uint naga_div(uint lhs, uint rhs) {
    return lhs / metal::select(rhs, 1u, rhs == 0u);
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

uint btp2_byte(
    metal::uint3 w,
    uint i
) {
    return (w[metal::min(unsigned(naga_div(i, 4u)), 2u)] >> (8u * naga_mod(i, 4u))) & 255u;
}

uint btp2_sensel(
    metal::uint3 w_1,
    uint k
) {
    uint pair = 3u * naga_div(k, 2u);
    uint _e8 = btp2_byte(w_1, pair + 2u);
    if ((k & 1u) == 0u) {
        uint _e13 = btp2_byte(w_1, pair);
        return (_e13 << 4u) | (_e8 & 15u);
    }
    uint _e21 = btp2_byte(w_1, pair + 1u);
    return (_e21 << 4u) | (_e8 >> 4u);
}

struct btp2_mosaicInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void btp2_mosaic(
  metal::uint3 id [[thread_position_in_grid]]
, constant Btp2Params& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, metal::texture2d<uint, metal::access::write> dst [[texture(1)]]
) {
    bool local = {};
    uint _e5 = P.out_size.x;
    if (!((id.x >= _e5))) {
        uint _e14 = P.out_size.y;
        local = id.y >= _e14;
    } else {
        local = true;
    }
    bool _e17 = local;
    if (_e17) {
        return;
    }
    uint _e22 = P.origin.x;
    uint x = id.x + _e22;
    uint _e28 = P.origin.y;
    uint y = id.y + _e28;
    uint g = 3u * naga_div(x, 8u);
    uint clamped_lod_e37 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e37 = words.read(metal::min(metal::uint2(metal::uint2(g, y)), metal::uint2(words.get_width(clamped_lod_e37), words.get_height(clamped_lod_e37)) - 1), clamped_lod_e37);
    uint clamped_lod_e44 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e44 = words.read(metal::min(metal::uint2(metal::uint2(g + 1u, y)), metal::uint2(words.get_width(clamped_lod_e44), words.get_height(clamped_lod_e44)) - 1), clamped_lod_e44);
    uint clamped_lod_e51 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e51 = words.read(metal::min(metal::uint2(metal::uint2(g + 2u, y)), metal::uint2(words.get_width(clamped_lod_e51), words.get_height(clamped_lod_e51)) - 1), clamped_lod_e51);
    metal::uint3 w_2 = metal::uint3(_e37.x, _e44.x, _e51.x);
    uint _e58 = btp2_sensel(w_2, naga_mod(x, 8u));
    dst.write(metal::uint4(_e58, 0u, 0u, 0u), metal::uint2(id.xy));
    return;
}
