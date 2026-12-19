// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/mosaic_unpack.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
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
// ---- ios/mosaic_unpack.wgsl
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

void put(
    uint x,
    uint y,
    float code_2,
    metal::float2 range_4,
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
    float _e53 = mosaic_value_f(code_2, _e49, _e52, range_4);
    float _e56 = P.out_scale;
    float v_2 = _e53 * _e56;
    dst.write(metal::uint4(naga_f2u32(metal::rint(v_2)), 0u, 0u, 0u), metal::uint2(p));
    return;
}

uint even_green(
    metal::uint2 b,
    metal::texture2d<uint, metal::access::sample> luma
) {
    uint clamped_lod_e3 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
    metal::uint4 _e3 = luma.read(metal::min(metal::uint2(b), metal::uint2(luma.get_width(clamped_lod_e3), luma.get_height(clamped_lod_e3)) - 1), clamped_lod_e3);
    return _e3.x >> 6u;
}

uint odd_green(
    metal::uint2 b_1,
    constant MosaicParams& P,
    metal::texture2d<uint, metal::access::sample> luma
) {
    uint _e6 = P.plane_size.x;
    uint clamped_lod_e11 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
    metal::uint4 _e11 = luma.read(metal::min(metal::uint2(metal::uint2(b_1.x + _e6, b_1.y)), metal::uint2(luma.get_width(clamped_lod_e11), luma.get_height(clamped_lod_e11)) - 1), clamped_lod_e11);
    return _e11.x >> 6u;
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
                uint _e62 = dy;
                dy = _e62 + 1u;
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
                        uint _e59 = dx;
                        dx = _e59 + 1u;
                    }
                    loop_init_1 = false;
                    uint _e36 = dx;
                    if (_e36 < 2u) {
                    } else {
                        break;
                    }
                    {
                        uint _e39 = dx;
                        uint _e41 = dy;
                        uint _e44 = dx;
                        uint _e46 = dy;
                        uint clamped_lod_e50 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
                        metal::uint4 _e50 = luma.read(metal::min(metal::uint2(metal::uint2(x_3 + _e44, y_1 + _e46)), metal::uint2(luma.get_width(clamped_lod_e50), luma.get_height(clamped_lod_e50)) - 1), clamped_lod_e50);
                        metal::float2 _e57 = P.luma_range;
                        put(x_3 + _e39, y_1 + _e41, static_cast<float>(_e50.x >> 6u), _e57, P, dst);
                    }
                }
            }
        }
        return;
    }
    uint _e65 = even_green(id.xy, luma);
    uint _e67 = odd_green(id.xy, P, luma);
    uint clamped_lod_e71 = metal::min(uint(0), chroma.get_num_mip_levels() - 1);
    metal::uint4 _e71 = chroma.read(metal::min(metal::uint2(id.xy), metal::uint2(chroma.get_width(clamped_lod_e71), chroma.get_height(clamped_lod_e71)) - 1), clamped_lod_e71);
    metal::float2 rb = static_cast<metal::float2>(_e71.xy >> metal::uint2(6u));
    metal::float2 _e82 = P.luma_range;
    put(x_3 + 1u, y_1, static_cast<float>(_e65), _e82, P, dst);
    metal::float2 _e88 = P.luma_range;
    put(x_3, y_1 + 1u, static_cast<float>(_e67), _e88, P, dst);
    uint _e91 = P.differences;
    if (_e91 == 0u) {
        metal::float2 _e101 = P.chroma_range;
        put(x_3 + 1u, y_1 + 1u, rb.x, _e101, P, dst);
        metal::float2 _e105 = P.chroma_range;
        put(x_3, y_1, rb.y, _e105, P, dst);
        return;
    }
    uint _e116 = P.plane_size.x;
    uint right = ((id.x + 1u) < _e116) ? (id.x + 1u) : id.x;
    uint _e129 = P.plane_size.y;
    uint below = ((id.y + 1u) < _e129) ? (id.y + 1u) : id.y;
    uint left = (id.x > 0u) ? (id.x - 1u) : id.x;
    uint above = (id.y > 0u) ? (id.y - 1u) : id.y;
    uint _e151 = odd_green(metal::uint2(right, id.y), P, luma);
    uint _e155 = even_green(metal::uint2(id.x, below), luma);
    uint red_greens = ((_e65 + _e67) + _e151) + _e155;
    uint _e160 = even_green(metal::uint2(left, id.y), luma);
    uint _e164 = odd_green(metal::uint2(id.x, above), P, luma);
    uint blue_greens = ((_e65 + _e67) + _e160) + _e164;
    float _e169 = P.chroma_range.y;
    float _e173 = P.chroma_range.x;
    float half_2 = 0.5 * (_e169 - _e173);
    float _e180 = P.chroma_range.x;
    metal::float2 d_1 = (rb - metal::float2(_e180)) - metal::float2(half_2);
    float _e188 = P.luma_range.y;
    float _e192 = P.luma_range.x;
    float span_2 = _e188 - _e192;
    float _e201 = P.difference_knee;
    float _e202 = mosaic_unsqueeze(d_1.x, _e201, span_2, half_2);
    metal::float2 _e209 = P.luma_range;
    put(x_3 + 1u, y_1 + 1u, _e202 + (0.25 * static_cast<float>(red_greens)), _e209, P, dst);
    float _e213 = P.difference_knee;
    float _e214 = mosaic_unsqueeze(d_1.y, _e213, span_2, half_2);
    metal::float2 _e221 = P.luma_range;
    put(x_3, y_1, _e214 + (0.25 * static_cast<float>(blue_greens)), _e221, P, dst);
    return;
}
