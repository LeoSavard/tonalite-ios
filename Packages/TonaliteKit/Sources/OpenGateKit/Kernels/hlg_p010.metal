// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/hlg_p010.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/output_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// ---- video/hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// HLG (ITU-R BT.2100) and BT.2020 Y′CbCr in 10 bits, narrow range: the signal an iPhone records and plays.
//
// ---- ios/hlg_p010.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct OutputParams {
    metal::uint2 in_size;
    metal::uint2 out_size;
    metal::uint2 origin;
    uint _pad0_;
    uint _pad1_;
    metal::float3x3 to_output;
};

float hlg_oetf(
    float e
) {
    float x = metal::clamp(e, 0.0, 1.0);
    if (x <= 0.083333336) {
        return metal::sqrt(3.0 * x);
    }
    return (0.17883277 * metal::log((12.0 * x) - 0.28466892)) + 0.5599107;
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
uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

uint naga_div(uint lhs, uint rhs) {
    return lhs / metal::select(rhs, 1u, rhs == 0u);
}


struct hlg_p010_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hlg_p010_(
  metal::uint3 id [[thread_position_in_grid]]
, constant OutputParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> chroma [[texture(2)]]
) {
    bool local = {};
    metal::float2 c = metal::float2(0.0);
    uint k = 0u;
    uint _e7 = P.out_size.x;
    if (!(((2u * id.x) >= _e7))) {
        uint _e18 = P.out_size.y;
        local = (2u * id.y) >= _e18;
    } else {
        local = true;
    }
    bool _e21 = local;
    if (_e21) {
        return;
    }
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            uint _e80 = k;
            k = _e80 + 1u;
        }
        loop_init = false;
        uint _e27 = k;
        if (_e27 < 4u) {
        } else {
            break;
        }
        {
            uint _e33 = k;
            uint _e36 = k;
            metal::uint2 p = (2u * id.xy) + metal::uint2(naga_mod(_e33, 2u), naga_div(_e36, 2u));
            metal::uint2 _e44 = P.origin;
            metal::uint2 _e48 = P.in_size;
            uint clamped_lod_e54 = metal::min(uint(0), src.get_num_mip_levels() - 1);
            metal::float4 _e54 = src.read(metal::min(metal::uint2(metal::min(_e44 + p, _e48 - metal::uint2(1u))), metal::uint2(src.get_width(clamped_lod_e54), src.get_height(clamped_lod_e54)) - 1), clamped_lod_e54);
            metal::float3 cam = _e54.xyz;
            metal::float3x3 _e58 = P.to_output;
            metal::float3 _e63 = hlg_oetf3_(metal::max(_e58 * cam, metal::float3(0.0)));
            metal::float3 _e64 = ycbcr_2020_(_e63);
            uint _e67 = narrow_10_luma(_e64.x);
            luma.write(metal::uint4(_e67 << 6u, 0u, 0u, 0u), metal::uint2(p));
            metal::float2 _e74 = c;
            c = _e74 + (0.25 * _e64.yz);
        }
    }
    float _e85 = c.x;
    uint _e86 = narrow_10_chroma(_e85);
    float _e90 = c.y;
    uint _e91 = narrow_10_chroma(_e90);
    chroma.write(metal::uint4(_e86 << 6u, _e91 << 6u, 0u, 0u), metal::uint2(id.xy));
    return;
}
