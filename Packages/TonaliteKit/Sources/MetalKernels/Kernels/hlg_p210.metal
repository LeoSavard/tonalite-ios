// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/hlg_biplanar.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`), with CHROMA = 1; do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/output_params.wgsl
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
// ---- ios/hlg_biplanar.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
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
constant uint CHROMA = 1u;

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
    metal::texture2d<float, metal::access::sample> src,
    constant OutputParams& P
) {
    metal::uint2 _e4 = P.origin;
    metal::uint2 _e8 = P.in_size;
    uint clamped_lod_e14 = metal::min(uint(0), src.get_num_mip_levels() - 1);
    metal::float4 _e14 = src.read(metal::min(metal::uint2(metal::min(_e4 + p, _e8 - metal::uint2(1u))), metal::uint2(src.get_width(clamped_lod_e14), src.get_height(clamped_lod_e14)) - 1), clamped_lod_e14);
    return _e14.xyz;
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
    metal::uint2 b,
    metal::float3x3 to_output_1,
    uint chroma,
    metal::texture2d<float, metal::access::sample> src,
    constant OutputParams& P,
    metal::texture2d<uint, metal::access::write> luma,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    metal::float2 c_3 = metal::float2(0.0);
    uint k = 0u;
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            uint _e56 = k;
            k = _e56 + 1u;
        }
        loop_init = false;
        uint _e8 = k;
        if (_e8 < 4u) {
        } else {
            break;
        }
        {
            uint _e13 = k;
            uint _e16 = k;
            metal::uint2 p_2 = (2u * b) + metal::uint2(_e13 % 2u, _e16 / 2u);
            metal::float3 _e21 = block_rgb(p_2, src, P);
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
                    uint _e38 = k;
                    if ((_e38 % 2u) == 1u) {
                        metal::float2 _e46 = c_3;
                        metal::uint2 _e47 = hlg_chroma_codes(_e46);
                        put_chroma(metal::uint2(b.x, p_2.y), _e47, chroma_1);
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
        put_chroma(b, _e61, chroma_1);
        return;
    } else {
        return;
    }
}

struct hlg_p210_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hlg_p210_(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, constant OutputParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(1)]]
, metal::texture2d<uint, metal::access::write> chroma_1 [[texture(2)]]
) {
    bool local = {};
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
    metal::float3x3 _e25 = P.to_output;
    hlg_block(id.xy, _e25, CHROMA, src, P, luma, chroma_1);
    return;
}
