// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/rcd_hlg_biplanar.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`), with CHROMA = 1, with RCD_PACKED = 0; do not edit. Their notices follow, and hold for this translation.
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
// ---- uniforms/ingest_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ingest/common.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ingest/rcd_common.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ratio Corrected Demosaicing as implemented in vkdt src/pipe/modules/demosaic/rcd_conv.comp and rcd_fill.comp
// @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819. vkdt fills one shared-memory tile per workgroup; this port splits the same steps into full-resolution
// passes (conv → green → red/blue at blue/red → red/blue at green) so no workgroup memory is needed; the three
// steps after conv are also written as functions (rcd_g_at_rb.wgsl, rcd_rb_at_br.wgsl, rcd_rb_at_g.wgsl) that
// rcd_tile.wgsl runs in one tile.
//
// ---- ingest/rcd_g_at_rb.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("g@rb") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_rb_at_br.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@br") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_rb_at_g.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@g") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_tile.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ios/rcd_hlg_biplanar.wgsl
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
struct type_8 {
    float inner[1058];
};
struct type_9 {
    float inner[2116];
};
struct type_12 {
    metal::uint4 inner[9];
};
struct IngestParams {
    metal::uint2 in_size;
    metal::uint2 out_size;
    metal::float4 black;
    metal::float4 wb;
    float white;
    float clip;
    float desat;
    float _unused;
    uint sensor;
    uint _p0_;
    uint _p1_;
    uint _p2_;
    type_12 pattern;
};
struct type_14 {
    float inner[2];
};
struct type_19 {
    float inner[8];
};
constant bool RCD_PACKED = false;
constant uint CHROMA = 1u;

float hlg_oetf(
    float e
) {
    float x_10 = metal::clamp(e, 0.0, 1.0);
    if (x_10 <= 0.083333336) {
        return metal::sqrt(3.0 * x_10);
    }
    return (0.17883277 * metal::log((12.0 * x_10) - 0.28466892)) + 0.5599107;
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
    float y_11 = ((0.2627 * rgb.x) + (0.678 * rgb.y)) + (0.0593 * rgb.z);
    return metal::float3(y_11, (rgb.z - y_11) / 1.8814, (rgb.x - y_11) / 1.4746);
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

int rgGB(
    metal::int2 p
) {
    if ((as_type<int>(as_type<uint>(p.x) + as_type<uint>(p.y)) & 1) == 1) {
        return 1;
    }
    if ((p.y & 1) == 0) {
        return 0;
    }
    return 2;
}

metal::int2 clamp_px(
    metal::int2 p_1,
    metal::uint2 size
) {
    return metal::clamp(p_1, metal::int2(0), as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(size)) - as_type<metal::uint2>(metal::int2(1))));
}

metal::int2 rcd_at(
    int x,
    int y_1,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e7 = rcd_size;
    metal::int2 _e8 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x, y_1))), _e7);
    return _e8;
}

int rcd_half_index(
    metal::int2 q,
    thread metal::int2& rcd_corner
) {
    metal::int2 _e2 = rcd_corner;
    metal::int2 l = as_type<metal::int2>(as_type<metal::uint2>(q) - as_type<metal::uint2>(_e2));
    return as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l.y) * as_type<uint>(23))) + as_type<uint>(l.x / 2));
}

float rb(
    int c_2,
    int x_1,
    int y_2,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_lack,
    threadgroup type_8& rcd_own
) {
    metal::int2 _e3 = rcd_at(x_1, y_2, ipos, rcd_size);
    int _e4 = rgGB(_e3);
    if (_e4 == 1) {
        return 0.0;
    }
    int _e8 = rcd_half_index(_e3, rcd_corner);
    float _e11 = rcd_lack.inner[metal::min(unsigned(_e8), 1057u)];
    float _e14 = rcd_own.inner[metal::min(unsigned(_e8), 1057u)];
    return (_e4 == c_2) ? _e14 : _e11;
}

int rcd_index(
    metal::int2 q_1,
    thread metal::int2& rcd_corner
) {
    metal::int2 _e2 = rcd_corner;
    metal::int2 l_1 = as_type<metal::int2>(as_type<metal::uint2>(q_1) - as_type<metal::uint2>(_e2));
    return as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l_1.y) * as_type<uint>(46))) + as_type<uint>(l_1.x));
}

float sg(
    int x_2,
    int y_3,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_9& rcd_g
) {
    metal::int2 _e3 = rcd_at(x_2, y_3, ipos, rcd_size);
    int _e4 = rcd_index(_e3, rcd_corner);
    float _e6 = rcd_g.inner[metal::min(unsigned(_e4), 2115u)];
    return _e6;
}

float at(
    metal::texture2d<float, metal::access::sample> t,
    int x_3,
    int y_4,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::int2 _e4 = ipos;
    metal::uint2 _e9 = P.in_size;
    metal::int2 _e10 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e4) + as_type<metal::uint2>(metal::int2(x_3, y_4))), _e9);
    uint clamped_lod_e12 = metal::min(uint(0), t.get_num_mip_levels() - 1);
    metal::float4 _e12 = t.read(metal::min(metal::uint2(_e10), metal::uint2(t.get_width(clamped_lod_e12), t.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x;
}

float vh(
    int x_4,
    int y_5,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    float _e3 = at(vh_tex, x_4, y_5, ipos, P);
    return _e3;
}

float discriminator(
    float c_3,
    float n
) {
    return (metal::abs(0.5 - c_3) < metal::abs(0.5 - n)) ? n : c_3;
}

metal::float3 rcd_rgb(
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_lack,
    threadgroup type_8& rcd_own,
    threadgroup type_9& rcd_g,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    type_14 out = {};
    int k = 0;
    metal::int2 _e1 = ipos;
    int _e2 = rgGB(_e1);
    if (_e2 != 1) {
        float _e8 = rb(0, 0, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
        float _e11 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
        float _e15 = rb(2, 0, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
        return metal::float3(_e8, _e11, _e15);
    }
    float _e20 = vh(0, 0, ipos, P, vh_tex);
    float _e23 = vh(-1, -1, ipos, P, vh_tex);
    float _e26 = vh(1, -1, ipos, P, vh_tex);
    float _e30 = vh(-1, 1, ipos, P, vh_tex);
    float _e34 = vh(1, 1, ipos, P, vh_tex);
    float vhn = 0.25 * (((_e23 + _e26) + _e30) + _e34);
    float _e38 = discriminator(_e20, vhn);
    float _e41 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e44 = sg(0, -2, ipos, rcd_size, rcd_corner, rcd_g);
    float N1_ = 0.00001 + metal::abs(_e41 - _e44);
    float _e50 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e53 = sg(0, 2, ipos, rcd_size, rcd_corner, rcd_g);
    float S1_ = 0.00001 + metal::abs(_e50 - _e53);
    float _e59 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e62 = sg(-2, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float W1_ = 0.00001 + metal::abs(_e59 - _e62);
    float _e68 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e71 = sg(2, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float E1_ = 0.00001 + metal::abs(_e68 - _e71);
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            int _e192 = k;
            k = as_type<int>(as_type<uint>(_e192) + as_type<uint>(1));
        }
        loop_init = false;
        int _e78 = k;
        if (_e78 < 2) {
        } else {
            break;
        }
        {
            int _e81 = k;
            int c_8 = (_e81 == 0) ? 0 : 2;
            float _e89 = rb(c_8, 0, -1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e92 = rb(c_8, 0, 1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float SNabs = metal::abs(_e89 - _e92);
            float _e97 = rb(c_8, -1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e100 = rb(c_8, 1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float EWabs = metal::abs(_e97 - _e100);
            float _e106 = rb(c_8, 0, -1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e109 = rb(c_8, 0, -3, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float N_grad = (N1_ + SNabs) + metal::abs(_e106 - _e109);
            float _e116 = rb(c_8, 0, 1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e119 = rb(c_8, 0, 3, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float S_grad = (S1_ + SNabs) + metal::abs(_e116 - _e119);
            float _e126 = rb(c_8, -1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e129 = rb(c_8, -3, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float W_grad = (W1_ + EWabs) + metal::abs(_e126 - _e129);
            float _e136 = rb(c_8, 1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e139 = rb(c_8, 3, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float E_grad = (E1_ + EWabs) + metal::abs(_e136 - _e139);
            float _e145 = rb(c_8, 0, -1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e148 = sg(0, -1, ipos, rcd_size, rcd_corner, rcd_g);
            float N_est = _e145 - _e148;
            float _e152 = rb(c_8, 0, 1, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e155 = sg(0, 1, ipos, rcd_size, rcd_corner, rcd_g);
            float S_est = _e152 - _e155;
            float _e159 = rb(c_8, -1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e162 = sg(-1, 0, ipos, rcd_size, rcd_corner, rcd_g);
            float W_est = _e159 - _e162;
            float _e166 = rb(c_8, 1, 0, ipos, rcd_size, rcd_corner, rcd_lack, rcd_own);
            float _e169 = sg(1, 0, ipos, rcd_size, rcd_corner, rcd_g);
            float E_est = _e166 - _e169;
            float v_est = ((N_grad * S_est) + (S_grad * N_est)) / (N_grad + S_grad);
            float h_est = ((E_grad * W_est) + (W_grad * E_est)) / (E_grad + W_grad);
            int _e181 = k;
            float _e185 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
            out.inner[metal::min(unsigned(_e181), 1u)] = metal::clamp(_e185 + metal::mix(v_est, h_est, _e38), 0.0, 65535.0);
        }
    }
    float _e195 = out.inner[0];
    float _e198 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e200 = out.inner[1];
    return metal::float3(_e195, _e198, _e200);
}

metal::float3 block_rgb(
    metal::uint2 p_2,
    thread metal::int2& ipos,
    constant OutputParams& O,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_lack,
    threadgroup type_8& rcd_own,
    threadgroup type_9& rcd_g,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    metal::uint2 _e4 = O.origin;
    metal::uint2 _e8 = O.in_size;
    ipos = static_cast<metal::int2>(metal::min(_e4 + p_2, _e8 - metal::uint2(1u)));
    metal::float3 _e14 = rcd_rgb(ipos, rcd_size, rcd_corner, rcd_lack, rcd_own, rcd_g, P, vh_tex);
    metal::float4 _e17 = P.wb;
    return _e14 / _e17.xyz;
}

void put_luma(
    metal::uint2 p_3,
    uint code,
    metal::texture2d<uint, metal::access::write> luma
) {
    luma.write(metal::uint4(code, 0u, 0u, 0u), metal::uint2(p_3));
    return;
}

void put_chroma(
    metal::uint2 c_4,
    metal::uint2 codes,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    chroma_1.write(metal::uint4(codes, 0u, 0u), metal::uint2(c_4));
    return;
}

void hlg_block(
    metal::uint2 b,
    metal::float3x3 to_output_1,
    uint chroma,
    thread metal::int2& ipos,
    constant OutputParams& O,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_lack,
    threadgroup type_8& rcd_own,
    threadgroup type_9& rcd_g,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<uint, metal::access::write> luma,
    metal::texture2d<uint, metal::access::write> chroma_1
) {
    metal::float2 c_5 = metal::float2(0.0);
    uint k_1 = 0u;
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            uint _e56 = k_1;
            k_1 = _e56 + 1u;
        }
        loop_init_1 = false;
        uint _e8 = k_1;
        if (_e8 < 4u) {
        } else {
            break;
        }
        {
            uint _e13 = k_1;
            uint _e16 = k_1;
            metal::uint2 p_4 = (2u * b) + metal::uint2(_e13 % 2u, _e16 / 2u);
            metal::float3 _e21 = block_rgb(p_4, ipos, O, rcd_size, rcd_corner, rcd_lack, rcd_own, rcd_g, P, vh_tex);
            metal::float3 _e22 = hlg_ycc(_e21, to_output_1);
            uint _e24 = narrow_10_luma(_e22.x);
            put_luma(p_4, _e24 << 6u, luma);
            if (chroma == 2u) {
                metal::uint2 _e30 = hlg_chroma_codes(_e22.yz);
                put_chroma(p_4, _e30, chroma_1);
            } else {
                if (chroma == 1u) {
                    metal::float2 _e33 = c_5;
                    c_5 = _e33 + (0.5 * _e22.yz);
                    uint _e38 = k_1;
                    if ((_e38 % 2u) == 1u) {
                        metal::float2 _e46 = c_5;
                        metal::uint2 _e47 = hlg_chroma_codes(_e46);
                        put_chroma(metal::uint2(b.x, p_4.y), _e47, chroma_1);
                        c_5 = metal::float2(0.0);
                    }
                } else {
                    metal::float2 _e50 = c_5;
                    c_5 = _e50 + (0.25 * _e22.yz);
                }
            }
        }
    }
    if (chroma == 0u) {
        metal::float2 _e60 = c_5;
        metal::uint2 _e61 = hlg_chroma_codes(_e60);
        put_chroma(b, _e61, chroma_1);
        return;
    } else {
        return;
    }
}

metal::int2 rcd_rb_texel(
    metal::int2 q_2
) {
    return metal::int2(q_2.x / 2, q_2.y);
}

metal::int2 rcd_pqlp_texel(
    metal::int2 q_3,
    bool packed
) {
    metal::int2 _e2 = rcd_rb_texel(q_3);
    return packed ? _e2 : q_3;
}

float cfa(
    int x_5,
    int y_6,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex
) {
    float _e3 = at(cfa_tex, x_5, y_6, ipos, P);
    return _e3;
}

metal::float2 pqlp(
    int x_6,
    int y_7,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e8 = P.in_size;
    metal::int2 _e9 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x_6, y_7))), _e8);
    metal::int2 _e14 = rcd_pqlp_texel(_e9, RCD_PACKED);
    uint clamped_lod_e16 = metal::min(uint(0), pqlp_tex.get_num_mip_levels() - 1);
    metal::float4 _e16 = pqlp_tex.read(metal::min(metal::uint2(_e14), metal::uint2(pqlp_tex.get_width(clamped_lod_e16), pqlp_tex.get_height(clamped_lod_e16)) - 1), clamped_lod_e16);
    int _e18 = rgGB(_e9);
    return (_e18 != 1) ? _e16.xy : metal::float2(0.0);
}

float lp(
    int x_7,
    int y_8,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::float2 _e2 = pqlp(x_7, y_8, ipos, P, pqlp_tex);
    return _e2.y;
}

float rcd_green(
    int c_6,
    float wb_g,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    if (c_6 == 1) {
        float _e6 = cfa(0, 0, ipos, P, cfa_tex);
        return _e6 * wb_g;
    }
    float _e11 = vh(0, 0, ipos, P, vh_tex);
    float _e14 = vh(-1, -1, ipos, P, vh_tex);
    float _e17 = vh(1, -1, ipos, P, vh_tex);
    float _e21 = vh(-1, 1, ipos, P, vh_tex);
    float _e25 = vh(1, 1, ipos, P, vh_tex);
    float vhn_1 = 0.25 * (((_e14 + _e17) + _e21) + _e25);
    float _e29 = discriminator(_e11, vhn_1);
    float _e32 = cfa(0, -1, ipos, P, cfa_tex);
    float _e35 = cfa(0, 1, ipos, P, cfa_tex);
    float _e41 = cfa(0, 0, ipos, P, cfa_tex);
    float _e44 = cfa(0, -2, ipos, P, cfa_tex);
    float _e50 = cfa(0, -1, ipos, P, cfa_tex);
    float _e53 = cfa(0, -3, ipos, P, cfa_tex);
    float _e59 = cfa(0, -2, ipos, P, cfa_tex);
    float _e62 = cfa(0, -4, ipos, P, cfa_tex);
    float N_grad_1 = (((0.00001 + metal::abs(_e32 - _e35)) + metal::abs(_e41 - _e44)) + metal::abs(_e50 - _e53)) + metal::abs(_e59 - _e62);
    float _e68 = cfa(0, -1, ipos, P, cfa_tex);
    float _e71 = cfa(0, 1, ipos, P, cfa_tex);
    float _e77 = cfa(0, 0, ipos, P, cfa_tex);
    float _e80 = cfa(0, 2, ipos, P, cfa_tex);
    float _e86 = cfa(0, 1, ipos, P, cfa_tex);
    float _e89 = cfa(0, 3, ipos, P, cfa_tex);
    float _e95 = cfa(0, 2, ipos, P, cfa_tex);
    float _e98 = cfa(0, 4, ipos, P, cfa_tex);
    float S_grad_1 = (((0.00001 + metal::abs(_e68 - _e71)) + metal::abs(_e77 - _e80)) + metal::abs(_e86 - _e89)) + metal::abs(_e95 - _e98);
    float _e104 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e107 = cfa(1, 0, ipos, P, cfa_tex);
    float _e113 = cfa(0, 0, ipos, P, cfa_tex);
    float _e116 = cfa(-2, 0, ipos, P, cfa_tex);
    float _e122 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e125 = cfa(-3, 0, ipos, P, cfa_tex);
    float _e131 = cfa(-2, 0, ipos, P, cfa_tex);
    float _e134 = cfa(-4, 0, ipos, P, cfa_tex);
    float W_grad_1 = (((0.00001 + metal::abs(_e104 - _e107)) + metal::abs(_e113 - _e116)) + metal::abs(_e122 - _e125)) + metal::abs(_e131 - _e134);
    float _e140 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e143 = cfa(1, 0, ipos, P, cfa_tex);
    float _e149 = cfa(0, 0, ipos, P, cfa_tex);
    float _e152 = cfa(2, 0, ipos, P, cfa_tex);
    float _e158 = cfa(1, 0, ipos, P, cfa_tex);
    float _e161 = cfa(3, 0, ipos, P, cfa_tex);
    float _e167 = cfa(2, 0, ipos, P, cfa_tex);
    float _e170 = cfa(4, 0, ipos, P, cfa_tex);
    float E_grad_1 = (((0.00001 + metal::abs(_e140 - _e143)) + metal::abs(_e149 - _e152)) + metal::abs(_e158 - _e161)) + metal::abs(_e167 - _e170);
    float _e176 = cfa(0, -1, ipos, P, cfa_tex);
    float _e181 = lp(0, 0, ipos, P, pqlp_tex);
    float _e185 = lp(0, 0, ipos, P, pqlp_tex);
    float _e189 = lp(0, -2, ipos, P, pqlp_tex);
    float N_est_1 = ((_e176 * 2.0) * _e181) / ((0.00001 + _e185) + _e189);
    float _e194 = cfa(0, 1, ipos, P, cfa_tex);
    float _e199 = lp(0, 0, ipos, P, pqlp_tex);
    float _e203 = lp(0, 0, ipos, P, pqlp_tex);
    float _e207 = lp(0, 2, ipos, P, pqlp_tex);
    float S_est_1 = ((_e194 * 2.0) * _e199) / ((0.00001 + _e203) + _e207);
    float _e212 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e217 = lp(0, 0, ipos, P, pqlp_tex);
    float _e221 = lp(0, 0, ipos, P, pqlp_tex);
    float _e225 = lp(-2, 0, ipos, P, pqlp_tex);
    float W_est_1 = ((_e212 * 2.0) * _e217) / ((0.00001 + _e221) + _e225);
    float _e230 = cfa(1, 0, ipos, P, cfa_tex);
    float _e235 = lp(0, 0, ipos, P, pqlp_tex);
    float _e239 = lp(0, 0, ipos, P, pqlp_tex);
    float _e243 = lp(2, 0, ipos, P, pqlp_tex);
    float E_est_1 = ((_e230 * 2.0) * _e235) / ((0.00001 + _e239) + _e243);
    float v_est_1 = metal::clamp(((S_grad_1 * N_est_1) + (N_grad_1 * S_est_1)) / (N_grad_1 + S_grad_1), 0.0, 65534.0);
    float h_est_1 = metal::clamp(((W_grad_1 * E_est_1) + (E_grad_1 * W_est_1)) / (E_grad_1 + W_grad_1), 0.0, 65534.0);
    return metal::mix(v_est_1, h_est_1, _e29) * wb_g;
}

float pq(
    int x_8,
    int y_9,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::float2 _e2 = pqlp(x_8, y_9, ipos, P, pqlp_tex);
    return _e2.x;
}

float opposite(
    int x_9,
    int y_10,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_own
) {
    metal::int2 _e2 = rcd_at(x_9, y_10, ipos, rcd_size);
    int _e4 = rcd_half_index(_e2, rcd_corner);
    float _e6 = rcd_own.inner[metal::min(unsigned(_e4), 1057u)];
    int _e7 = rgGB(_e2);
    metal::int2 _e9 = ipos;
    int _e10 = rgGB(_e9);
    return (_e7 == as_type<int>(as_type<uint>(2) - as_type<uint>(_e10))) ? _e6 : 0.0;
}

float rcd_other(
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_own,
    threadgroup type_9& rcd_g,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    float _e3 = pq(0, 0, ipos, P, pqlp_tex);
    float _e6 = pq(-1, -1, ipos, P, pqlp_tex);
    float _e9 = pq(1, -1, ipos, P, pqlp_tex);
    float _e13 = pq(-1, 1, ipos, P, pqlp_tex);
    float _e17 = pq(1, 1, ipos, P, pqlp_tex);
    float pqn = 0.25 * (((_e6 + _e9) + _e13) + _e17);
    float _e21 = discriminator(_e3, pqn);
    float _e24 = opposite(-1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e27 = opposite(1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e33 = opposite(-1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e36 = opposite(-3, -3, ipos, rcd_size, rcd_corner, rcd_own);
    float _e42 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e45 = sg(-2, -2, ipos, rcd_size, rcd_corner, rcd_g);
    float NW_grad = ((0.00001 + metal::abs(_e24 - _e27)) + metal::abs(_e33 - _e36)) + metal::abs(_e42 - _e45);
    float _e51 = opposite(1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e54 = opposite(-1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e60 = opposite(1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e63 = opposite(3, -3, ipos, rcd_size, rcd_corner, rcd_own);
    float _e69 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e72 = sg(2, -2, ipos, rcd_size, rcd_corner, rcd_g);
    float NE_grad = ((0.00001 + metal::abs(_e51 - _e54)) + metal::abs(_e60 - _e63)) + metal::abs(_e69 - _e72);
    float _e78 = opposite(1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e81 = opposite(-1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e87 = opposite(-1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e90 = opposite(-3, 3, ipos, rcd_size, rcd_corner, rcd_own);
    float _e96 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e99 = sg(-2, 2, ipos, rcd_size, rcd_corner, rcd_g);
    float SW_grad = ((0.00001 + metal::abs(_e78 - _e81)) + metal::abs(_e87 - _e90)) + metal::abs(_e96 - _e99);
    float _e105 = opposite(-1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e108 = opposite(1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e114 = opposite(1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e117 = opposite(3, 3, ipos, rcd_size, rcd_corner, rcd_own);
    float _e123 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e126 = sg(2, 2, ipos, rcd_size, rcd_corner, rcd_g);
    float SE_grad = ((0.00001 + metal::abs(_e105 - _e108)) + metal::abs(_e114 - _e117)) + metal::abs(_e123 - _e126);
    float _e132 = opposite(-1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e135 = sg(-1, -1, ipos, rcd_size, rcd_corner, rcd_g);
    float NW_est = _e132 - _e135;
    float _e139 = opposite(1, -1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e142 = sg(1, -1, ipos, rcd_size, rcd_corner, rcd_g);
    float NE_est = _e139 - _e142;
    float _e146 = opposite(-1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e149 = sg(-1, 1, ipos, rcd_size, rcd_corner, rcd_g);
    float SW_est = _e146 - _e149;
    float _e153 = opposite(1, 1, ipos, rcd_size, rcd_corner, rcd_own);
    float _e156 = sg(1, 1, ipos, rcd_size, rcd_corner, rcd_g);
    float SE_est = _e153 - _e156;
    float p_est = ((NW_grad * SE_est) + (SE_grad * NW_est)) / (NW_grad + SE_grad);
    float q_est = ((NE_grad * SW_est) + (SW_grad * NE_est)) / (NE_grad + SW_grad);
    float _e170 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    return metal::clamp(_e170 + metal::mix(p_est, q_est, _e21), 0.0, 65535.0);
}

metal::int2 rcd_rb_pixel(
    metal::int2 c_7,
    int side,
    int i
) {
    int half_ = side / 2;
    int y_12 = as_type<int>(as_type<uint>(c_7.y) + as_type<uint>(i / half_));
    int x_11 = as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(c_7.x) + as_type<uint>(as_type<int>(as_type<uint>(c_7.x) + as_type<uint>(y_12)) & 1))) + as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(i % half_))));
    return metal::int2(x_11, y_12);
}

void rcd_tile_fill(
    metal::int2 o,
    metal::uint2 size_1,
    metal::float3 wb,
    int lid_1,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_8& rcd_lack,
    threadgroup type_8& rcd_own,
    threadgroup type_9& rcd_g,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    type_19 sample = {};
    int r = 0;
    int r_1 = 0;
    int i_1 = {};
    bool local_1 = {};
    int i_2 = {};
    bool local_2 = {};
    rcd_size = size_1;
    rcd_corner = as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6))) & metal::int2(-2);
    metal::int2 last = as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(size_1)) - as_type<metal::uint2>(metal::int2(1)));
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            int _e43 = r;
            r = as_type<int>(as_type<uint>(_e43) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e20 = r;
        if (_e20 < 8) {
        } else {
            break;
        }
        {
            int _e23 = r;
            int i_3 = metal::min(as_type<int>(as_type<uint>(lid_1) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e23)))), 1935);
            ipos = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6)))) + as_type<metal::uint2>(metal::int2(i_3 % 44, i_3 / 44)));
            int _e37 = r;
            float _e41 = cfa(0, 0, ipos, P, cfa_tex);
            sample.inner[metal::min(unsigned(_e37), 7u)] = _e41;
        }
    }
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            int _e87 = r_1;
            r_1 = as_type<int>(as_type<uint>(_e87) + as_type<uint>(1));
        }
        loop_init_3 = false;
        int _e47 = r_1;
        if (_e47 < 8) {
        } else {
            break;
        }
        {
            int _e50 = r_1;
            int i_4 = as_type<int>(as_type<uint>(lid_1) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e50))));
            if (i_4 < 1936) {
                metal::int2 q_4 = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6)))) + as_type<metal::uint2>(metal::int2(i_4 % 44, i_4 / 44)));
                int _e63 = rgGB(q_4);
                if (_e63 != 1) {
                    int _e67 = rcd_half_index(q_4, rcd_corner);
                    int _e69 = r_1;
                    float _e71 = sample.inner[metal::min(unsigned(_e69), 7u)];
                    rcd_own.inner[metal::min(unsigned(_e67), 1057u)] = _e71 * ((_e63 == 0) ? wb.x : wb.z);
                } else {
                    int _e79 = rcd_index(q_4, rcd_corner);
                    int _e81 = r_1;
                    float _e83 = sample.inner[metal::min(unsigned(_e81), 7u)];
                    rcd_g.inner[metal::min(unsigned(_e79), 2115u)] = _e83 * wb.y;
                }
            }
        }
    }
    i_1 = lid_1;
    bool loop_init_4 = true;
    while(true) {
        if (!loop_init_4) {
            int _e117 = i_1;
            i_1 = as_type<int>(as_type<uint>(_e117) + as_type<uint>(256));
        }
        loop_init_4 = false;
        int _e91 = i_1;
        if (_e91 < 882) {
        } else {
            break;
        }
        {
            int _e97 = i_1;
            metal::int2 _e98 = rcd_rb_pixel(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(5))), 42, _e97);
            if (!(metal::any(_e98 < metal::int2(0)))) {
                local_1 = metal::any(_e98 > last);
            } else {
                local_1 = true;
            }
            bool _e109 = local_1;
            if (_e109) {
                continue;
            }
            ipos = _e98;
            int _e112 = rcd_index(_e98, rcd_corner);
            int _e114 = rgGB(_e98);
            float _e116 = rcd_green(_e114, wb.y, ipos, P, vh_tex, cfa_tex, pqlp_tex);
            rcd_g.inner[metal::min(unsigned(_e112), 2115u)] = _e116;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    i_2 = lid_1;
    bool loop_init_5 = true;
    while(true) {
        if (!loop_init_5) {
            int _e146 = i_2;
            i_2 = as_type<int>(as_type<uint>(_e146) + as_type<uint>(256));
        }
        loop_init_5 = false;
        int _e122 = i_2;
        if (_e122 < 722) {
        } else {
            break;
        }
        {
            int _e128 = i_2;
            metal::int2 _e129 = rcd_rb_pixel(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(3))), 38, _e128);
            if (!(metal::any(_e129 < metal::int2(0)))) {
                local_2 = metal::any(_e129 > last);
            } else {
                local_2 = true;
            }
            bool _e140 = local_2;
            if (_e140) {
                continue;
            }
            ipos = _e129;
            int _e143 = rcd_half_index(_e129, rcd_corner);
            float _e145 = rcd_other(ipos, rcd_size, rcd_corner, rcd_own, rcd_g, P, pqlp_tex);
            rcd_lack.inner[metal::min(unsigned(_e143), 1057u)] = _e145;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    return;
}

struct rcd_hlg_p210_wideInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_hlg_p210_wide(
  metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::uint3 lid [[thread_position_in_threadgroup]]
, uint index [[thread_index_in_threadgroup]]
, constant OutputParams& O [[buffer(1)]]
, threadgroup type_8& rcd_lack
, threadgroup type_8& rcd_own
, threadgroup type_9& rcd_g
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> vh_tex [[texture(1)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(3)]]
, metal::texture2d<uint, metal::access::write> chroma_1 [[texture(4)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> pqlp_tex [[texture(2)]]
) {
    metal::int2 ipos = {};
    metal::uint2 rcd_size = {};
    metal::int2 rcd_corner = {};
    bool local = {};
    metal::uint2 first = tile.xy * 32u;
    metal::uint2 _e8 = O.origin;
    metal::uint2 _e13 = P.in_size;
    metal::float4 _e16 = P.wb;
    rcd_tile_fill(static_cast<metal::int2>(_e8 + first), _e13, _e16.xyz, static_cast<int>(index), ipos, rcd_size, rcd_corner, rcd_lack, rcd_own, rcd_g, P, vh_tex, cfa_tex, pqlp_tex);
    metal::uint2 b_1 = (tile.xy * 16u) + lid.xy;
    uint _e30 = O.out_size.x;
    if (!(((2u * b_1.x) >= _e30))) {
        uint _e41 = O.out_size.y;
        local = (2u * b_1.y) >= _e41;
    } else {
        local = true;
    }
    bool _e44 = local;
    if (_e44) {
        return;
    }
    metal::float3x3 _e47 = O.to_output;
    hlg_block(b_1, _e47, CHROMA, ipos, O, rcd_size, rcd_corner, rcd_lack, rcd_own, rcd_g, P, vh_tex, luma, chroma_1);
    return;
}
