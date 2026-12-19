// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/mosaic_pack.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/mosaic_params.wgsl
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
// ---- ios/mosaic_pack.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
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
    uint differences;
    float difference_knee;
    uint picture;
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

float mosaic_code_f(
    uint v,
    float zero,
    float full_scale,
    metal::float2 range
) {
    float x_1 = metal::sqrt(metal::clamp((static_cast<float>(v) - zero) / (full_scale - zero), 0.0, 1.0));
    return range.x + (x_1 * (range.y - range.x));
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
    float x_2 = metal::clamp((code - range_2.x) / (range_2.y - range_2.x), 0.0, 1.0);
    return zero_2 + (((full_scale_2 - zero_2) * x_2) * x_2);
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
    float s,
    float knee_1,
    float span_1,
    float half_1
) {
    float a_1 = metal::abs(s);
    if (a_1 <= knee_1) {
        return s;
    }
    return metal::sign(s) * (knee_1 + (((a_1 - knee_1) * (span_1 - knee_1)) / (half_1 - knee_1)));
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

uint green_code(
    uint v_2,
    constant MosaicParams& P
) {
    float _e3 = P.curve_zero;
    float _e6 = P.full_scale;
    metal::float2 _e9 = P.luma_range;
    uint _e10 = mosaic_code(v_2, _e3, _e6, _e9);
    return _e10;
}

uint chroma_code(
    uint v_3,
    constant MosaicParams& P
) {
    float _e3 = P.curve_zero;
    float _e6 = P.full_scale;
    metal::float2 _e9 = P.chroma_range;
    uint _e10 = mosaic_code(v_3, _e3, _e6, _e9);
    return _e10 << 6u;
}

uint difference_code(
    uint v_4,
    uint greens,
    constant MosaicParams& P
) {
    float _e4 = P.curve_zero;
    float _e7 = P.full_scale;
    metal::float2 _e10 = P.luma_range;
    float _e11 = mosaic_code_f(v_4, _e4, _e7, _e10);
    float d_1 = _e11 - (0.25 * static_cast<float>(greens));
    float _e19 = P.chroma_range.y;
    float _e23 = P.chroma_range.x;
    float half_2 = 0.5 * (_e19 - _e23);
    float _e29 = P.difference_knee;
    float _e33 = P.luma_range.y;
    float _e37 = P.luma_range.x;
    float _e39 = mosaic_squeeze(d_1, _e29, _e33 - _e37, half_2);
    float _e43 = P.chroma_range.x;
    float _e49 = P.chroma_range.x;
    float _e53 = P.chroma_range.y;
    return naga_f2u32(metal::rint(metal::clamp((_e43 + half_2) + _e39, _e49, _e53))) << 6u;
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
    uint dy = 0u;
    uint dx = {};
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
    uint _e26 = P.picture;
    if (_e26 != 0u) {
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                uint _e61 = dy;
                dy = _e61 + 1u;
            }
            loop_init = false;
            uint _e31 = dy;
            if (_e31 < 2u) {
            } else {
                break;
            }
            {
                dx = 0u;
                bool loop_init_1 = true;
                while(true) {
                    if (!loop_init_1) {
                        uint _e58 = dx;
                        dx = _e58 + 1u;
                    }
                    loop_init_1 = false;
                    uint _e36 = dx;
                    if (_e36 < 2u) {
                    } else {
                        break;
                    }
                    {
                        uint _e40 = dx;
                        uint _e42 = dy;
                        uint _e45 = dx;
                        uint _e47 = dy;
                        uint _e49 = sensel(x_3 + _e45, y_1 + _e47, words);
                        uint _e50 = green_code(_e49, P);
                        luma.write(metal::uint4(_e50 << 6u, 0u, 0u, 0u), metal::uint2(metal::uint2(x_3 + _e40, y_1 + _e42)));
                    }
                }
            }
        }
        float _e66 = P.chroma_range.x;
        float _e70 = P.chroma_range.y;
        uint middle = naga_f2u32(metal::rint(0.5 * (_e66 + _e70))) << 6u;
        chroma.write(metal::uint4(middle, middle, 0u, 0u), metal::uint2(id.xy));
        return;
    }
    uint _e85 = sensel(x_3 + 1u, y_1, words);
    uint _e86 = green_code(_e85, P);
    uint _e89 = sensel(x_3, y_1 + 1u, words);
    uint _e90 = green_code(_e89, P);
    luma.write(metal::uint4(_e86 << 6u, 0u, 0u, 0u), metal::uint2(id.xy));
    uint _e104 = P.plane_size.x;
    luma.write(metal::uint4(_e90 << 6u, 0u, 0u, 0u), metal::uint2(metal::uint2(id.x + _e104, id.y)));
    uint _e116 = P.differences;
    if (_e116 == 0u) {
        uint _e125 = sensel(x_3 + 1u, y_1 + 1u, words);
        uint _e126 = chroma_code(_e125, P);
        uint _e127 = sensel(x_3, y_1, words);
        uint _e128 = chroma_code(_e127, P);
        chroma.write(metal::uint4(_e126, _e128, 0u, 0u), metal::uint2(id.xy));
        return;
    }
    uint _e140 = P.plane_size.x;
    uint right = ((id.x + 1u) < _e140) ? (x_3 + 2u) : x_3;
    uint _e151 = P.plane_size.y;
    uint below = ((id.y + 1u) < _e151) ? (y_1 + 2u) : y_1;
    uint left = (id.x > 0u) ? (x_3 - 1u) : (x_3 + 1u);
    uint above = (id.y > 0u) ? (y_1 - 1u) : (y_1 + 1u);
    uint _e173 = sensel(right, y_1 + 1u, words);
    uint _e174 = green_code(_e173, P);
    uint _e178 = sensel(x_3 + 1u, below, words);
    uint _e179 = green_code(_e178, P);
    uint red_greens = ((_e86 + _e90) + _e174) + _e179;
    uint _e182 = sensel(left, y_1, words);
    uint _e183 = green_code(_e182, P);
    uint _e185 = sensel(x_3, above, words);
    uint _e186 = green_code(_e185, P);
    uint blue_greens = ((_e86 + _e90) + _e183) + _e186;
    uint _e194 = sensel(x_3 + 1u, y_1 + 1u, words);
    uint _e195 = difference_code(_e194, red_greens, P);
    uint _e196 = sensel(x_3, y_1, words);
    uint _e197 = difference_code(_e196, blue_greens, P);
    chroma.write(metal::uint4(_e195, _e197, 0u, 0u), metal::uint2(id.xy));
    return;
}
