// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/mosaic_unpack.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/mosaic_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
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
// ---- ios/mosaic_unpack.wgsl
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

void put(
    uint x,
    uint y,
    uint code_1,
    metal::float2 range_2,
    constant MosaicParams& P,
    metal::texture2d<uint, metal::access::write> dst
) {
    bool local_1 = {};
    bool local_2 = {};
    uint _e7 = P.origin.x;
    if (!((x < _e7))) {
        uint _e15 = P.origin.y;
        local_1 = y < _e15;
    } else {
        local_1 = true;
    }
    bool _e18 = local_1;
    if (_e18) {
        return;
    }
    uint _e22 = P.origin.x;
    uint _e27 = P.origin.y;
    metal::uint2 p = metal::uint2(x - _e22, y - _e27);
    uint _e34 = P.out_size.x;
    if (!((p.x >= _e34))) {
        uint _e43 = P.out_size.y;
        local_2 = p.y >= _e43;
    } else {
        local_2 = true;
    }
    bool _e46 = local_2;
    if (_e46) {
        return;
    }
    float _e49 = P.curve_zero;
    float _e52 = P.full_scale;
    float _e53 = mosaic_value(code_1, _e49, _e52, range_2);
    float _e56 = P.out_scale;
    float v_1 = _e53 * _e56;
    dst.write(metal::uint4(naga_f2u32(metal::rint(v_1)), 0u, 0u, 0u), metal::uint2(p));
    return;
}

struct mosaic_unpackInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void mosaic_unpack(
  metal::uint3 id [[thread_position_in_grid]]
, constant MosaicParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> luma [[texture(0)]]
, metal::texture2d<uint, metal::access::sample> chroma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> dst [[texture(2)]]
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
    uint clamped_lod_e27 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
    metal::uint4 _e27 = luma.read(metal::min(metal::uint2(id.xy), metal::uint2(luma.get_width(clamped_lod_e27), luma.get_height(clamped_lod_e27)) - 1), clamped_lod_e27);
    uint even = _e27.x >> 6u;
    uint _e36 = P.plane_size.x;
    uint clamped_lod_e41 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
    metal::uint4 _e41 = luma.read(metal::min(metal::uint2(metal::uint2(id.x + _e36, id.y)), metal::uint2(luma.get_width(clamped_lod_e41), luma.get_height(clamped_lod_e41)) - 1), clamped_lod_e41);
    uint odd = _e41.x >> 6u;
    uint clamped_lod_e48 = metal::min(uint(0), chroma.get_num_mip_levels() - 1);
    metal::uint4 _e48 = chroma.read(metal::min(metal::uint2(id.xy), metal::uint2(chroma.get_width(clamped_lod_e48), chroma.get_height(clamped_lod_e48)) - 1), clamped_lod_e48);
    metal::uint2 rb = _e48.xy >> metal::uint2(6u);
    metal::float2 _e57 = P.luma_range;
    put(x_3 + 1u, y_1, even, _e57, P, dst);
    metal::float2 _e62 = P.luma_range;
    put(x_3, y_1 + 1u, odd, _e62, P, dst);
    metal::float2 _e70 = P.chroma_range;
    put(x_3 + 1u, y_1 + 1u, rb.x, _e70, P, dst);
    metal::float2 _e74 = P.chroma_range;
    put(x_3, y_1, rb.y, _e74, P, dst);
    return;
}
