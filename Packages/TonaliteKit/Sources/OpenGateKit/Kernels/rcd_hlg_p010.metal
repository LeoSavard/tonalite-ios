// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/rcd_hlg_p010.wgsl` and the files it requires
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
// ---- ios/rcd_hlg_p010.wgsl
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
struct type_7 {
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
    type_7 pattern;
};
struct type_13 {
    float inner[1058];
};
struct type_14 {
    float inner[2116];
};
struct type_15 {
    float inner[8];
};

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
    float c_1
) {
    return naga_f2u32(metal::clamp(metal::rint(512.0 + (896.0 * c_1)), 64.0, 960.0));
}

metal::uint2 pattern_slot(
    metal::uint2 p
) {
    uint i_3 = ((p.y % 6u) * 6u) + (p.x % 6u);
    return metal::uint2(i_3 / 4u, i_3 % 4u);
}

metal::int2 clamp_px(
    metal::int2 p_1,
    metal::uint2 size
) {
    return metal::clamp(p_1, metal::int2(0), as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(size)) - as_type<metal::uint2>(metal::int2(1))));
}

float hilite_weight(
    float m
) {
    float x_11 = metal::clamp(m, 0.0, 1.0);
    float x2_ = x_11 * x_11;
    return x2_ * x2_;
}

metal::float2 hilite_solve(
    metal::float3 u,
    metal::float3 t,
    metal::float3 k_1
) {
    metal::float3 kn = k_1 / metal::float3((k_1.x + k_1.y) + k_1.z);
    float mu = metal::dot(kn, u);
    float mt = metal::dot(kn, t);
    metal::float3 du = u - metal::float3(mu);
    metal::float3 dt = t - metal::float3(mt);
    float e_2 = 0.05 * mu;
    float a0_ = metal::min(mt / metal::max(mu, 0.000000001), 1.0);
    float a_1 = metal::clamp((metal::dot(kn * du, dt) + ((e_2 * e_2) * a0_)) / (metal::dot(kn * du, du) + (e_2 * e_2)), 0.0, 1.0);
    float b_1 = mt - (a_1 * mu);
    if (b_1 < 0.0) {
        return metal::float2(metal::min(metal::dot(kn * u, t) / metal::max(metal::dot(kn * u, u), 0.000000001), 1.0), 0.0);
    }
    return metal::float2(a_1, b_1);
}

metal::float3 hilite_fill(
    metal::float3 u_1,
    metal::float3 sum,
    metal::float3 n,
    metal::float3 top,
    metal::float3 wb,
    float clip
) {
    metal::float3 k_2 = {};
    metal::float3 t_1 = {};
    metal::float3 est = {};
    metal::float3 short_ = {};
    uint c_2 = 0u;
    bool local_1 = {};
    metal::float3 uw = u_1 * wb;
    float umax = metal::max(uw.x, metal::max(uw.y, uw.z));
    if (!((umax > 0.000001))) {
        return metal::float3(0.0);
    }
    metal::bool3 got = n > metal::float3(0.0);
    metal::float3 v = sum / metal::max(n, metal::float3(1.0));
    k_2 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top, v, got) * wb;
    est = uw;
    if (metal::any(got)) {
        metal::float3 _e35 = t_1;
        metal::float3 _e36 = k_2;
        metal::float2 _e37 = hilite_solve(uw, _e35, _e36);
        est = (_e37.x * uw) + metal::float3(_e37.y);
    }
    metal::float3 _e43 = t_1;
    metal::float3 _e44 = est;
    short_ = metal::select(_e43 - _e44, metal::float3(0.0), got);
    float _e53 = short_.y;
    uint _e54 = c_2;
    float _e56 = short_[metal::min(unsigned(_e54), 2u)];
    if (_e53 > _e56) {
        c_2 = 1u;
    }
    float _e60 = short_.z;
    uint _e61 = c_2;
    float _e63 = short_[metal::min(unsigned(_e61), 2u)];
    if (_e60 > _e63) {
        c_2 = 2u;
    }
    if (metal::any(got)) {
        uint _e69 = c_2;
        float _e71 = short_[metal::min(unsigned(_e69), 2u)];
        local_1 = _e71 > 0.0;
    } else {
        local_1 = false;
    }
    bool _e75 = local_1;
    if (_e75) {
        uint _e76 = c_2;
        k_2[metal::min(unsigned(_e76), 2u)] = 1.0;
        metal::float3 _e79 = t_1;
        metal::float3 _e80 = k_2;
        metal::float2 _e81 = hilite_solve(uw, _e79, _e80);
        est = (_e81.x * uw) + metal::float3(_e81.y);
    }
    if (metal::any(got)) {
        metal::float3 _e88 = est;
        metal::float3 _e89 = t_1;
        est = metal::max(_e88, _e89);
    } else {
        metal::float3 _e91 = t_1;
        metal::float3 _e92 = est;
        short_ = _e91 - _e92;
        metal::float3 _e94 = est;
        float _e96 = short_.x;
        float _e98 = short_.y;
        float _e100 = short_.z;
        est = _e94 + metal::float3(metal::max(metal::max(_e96, metal::max(_e98, _e100)), 0.0));
    }
    metal::float3 _e107 = est;
    return metal::min(_e107 / wb, metal::float3(16.0 * clip));
}

metal::float3 hilite_wb(
    metal::float3 wb_1
) {
    if (!((metal::dot(wb_1, wb_1) > 0.001))) {
        return metal::float3(1.0);
    }
    return wb_1;
}

int rgGB(
    metal::int2 p_2
) {
    if ((as_type<int>(as_type<uint>(p_2.x) + as_type<uint>(p_2.y)) & 1) == 1) {
        return 1;
    }
    if ((p_2.y & 1) == 0) {
        return 0;
    }
    return 2;
}

metal::int2 rcd_rb_texel(
    metal::int2 q
) {
    return metal::int2(q.x / 2, q.y);
}

float discriminator(
    float c_3,
    float n_1
) {
    return (metal::abs(0.5 - c_3) < metal::abs(0.5 - n_1)) ? n_1 : c_3;
}

float rcd_clipped(
    float a,
    float b,
    float c_4,
    float d,
    float clip_1
) {
    bool local_2 = {};
    bool local_3 = {};
    bool local_4 = {};
    if (!((a >= clip_1))) {
        local_2 = b >= clip_1;
    } else {
        local_2 = true;
    }
    bool _e11 = local_2;
    if (!(_e11)) {
        local_3 = c_4 >= clip_1;
    } else {
        local_3 = true;
    }
    bool _e17 = local_3;
    if (!(_e17)) {
        local_4 = d >= clip_1;
    } else {
        local_4 = true;
    }
    bool _e23 = local_4;
    return _e23 ? 1.0 : 0.0;
}

float at(
    metal::texture2d<float, metal::access::sample> t_2,
    int x,
    int y_1,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::int2 _e4 = ipos;
    metal::uint2 _e9 = P.in_size;
    metal::int2 _e10 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e4) + as_type<metal::uint2>(metal::int2(x, y_1))), _e9);
    uint clamped_lod_e12 = metal::min(uint(0), t_2.get_num_mip_levels() - 1);
    metal::float4 _e12 = t_2.read(metal::min(metal::uint2(_e10), metal::uint2(t_2.get_width(clamped_lod_e12), t_2.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x;
}

float cfa(
    int x_1,
    int y_2,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex
) {
    float _e3 = at(cfa_tex, x_1, y_2, ipos, P);
    return _e3;
}

float vh(
    int x_2,
    int y_3,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    float _e3 = at(vh_tex, x_2, y_3, ipos, P);
    return _e3;
}

metal::float2 pqlp(
    int x_3,
    int y_4,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e8 = P.in_size;
    metal::int2 _e9 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x_3, y_4))), _e8);
    metal::int2 _e13 = rcd_rb_texel(_e9);
    uint clamped_lod_e15 = metal::min(uint(0), pqlp_tex.get_num_mip_levels() - 1);
    metal::float4 _e15 = pqlp_tex.read(metal::min(metal::uint2(_e13), metal::uint2(pqlp_tex.get_width(clamped_lod_e15), pqlp_tex.get_height(clamped_lod_e15)) - 1), clamped_lod_e15);
    int _e17 = rgGB(_e9);
    return (_e17 != 1) ? _e15.xy : metal::float2(0.0);
}

float lp(
    int x_4,
    int y_5,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::float2 _e2 = pqlp(x_4, y_5, ipos, P, pqlp_tex);
    return _e2.y;
}

float rcd_green(
    int c_5,
    float wb_g,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    if (c_5 == 1) {
        float _e6 = cfa(0, 0, ipos, P, cfa_tex);
        return _e6 * wb_g;
    }
    float _e11 = vh(0, 0, ipos, P, vh_tex);
    float _e14 = vh(-1, -1, ipos, P, vh_tex);
    float _e17 = vh(1, -1, ipos, P, vh_tex);
    float _e21 = vh(-1, 1, ipos, P, vh_tex);
    float _e25 = vh(1, 1, ipos, P, vh_tex);
    float vhn = 0.25 * (((_e14 + _e17) + _e21) + _e25);
    float _e29 = discriminator(_e11, vhn);
    float _e32 = cfa(0, -1, ipos, P, cfa_tex);
    float _e35 = cfa(0, 1, ipos, P, cfa_tex);
    float _e41 = cfa(0, 0, ipos, P, cfa_tex);
    float _e44 = cfa(0, -2, ipos, P, cfa_tex);
    float _e50 = cfa(0, -1, ipos, P, cfa_tex);
    float _e53 = cfa(0, -3, ipos, P, cfa_tex);
    float _e59 = cfa(0, -2, ipos, P, cfa_tex);
    float _e62 = cfa(0, -4, ipos, P, cfa_tex);
    float N_grad = (((0.00001 + metal::abs(_e32 - _e35)) + metal::abs(_e41 - _e44)) + metal::abs(_e50 - _e53)) + metal::abs(_e59 - _e62);
    float _e68 = cfa(0, -1, ipos, P, cfa_tex);
    float _e71 = cfa(0, 1, ipos, P, cfa_tex);
    float _e77 = cfa(0, 0, ipos, P, cfa_tex);
    float _e80 = cfa(0, 2, ipos, P, cfa_tex);
    float _e86 = cfa(0, 1, ipos, P, cfa_tex);
    float _e89 = cfa(0, 3, ipos, P, cfa_tex);
    float _e95 = cfa(0, 2, ipos, P, cfa_tex);
    float _e98 = cfa(0, 4, ipos, P, cfa_tex);
    float S_grad = (((0.00001 + metal::abs(_e68 - _e71)) + metal::abs(_e77 - _e80)) + metal::abs(_e86 - _e89)) + metal::abs(_e95 - _e98);
    float _e104 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e107 = cfa(1, 0, ipos, P, cfa_tex);
    float _e113 = cfa(0, 0, ipos, P, cfa_tex);
    float _e116 = cfa(-2, 0, ipos, P, cfa_tex);
    float _e122 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e125 = cfa(-3, 0, ipos, P, cfa_tex);
    float _e131 = cfa(-2, 0, ipos, P, cfa_tex);
    float _e134 = cfa(-4, 0, ipos, P, cfa_tex);
    float W_grad = (((0.00001 + metal::abs(_e104 - _e107)) + metal::abs(_e113 - _e116)) + metal::abs(_e122 - _e125)) + metal::abs(_e131 - _e134);
    float _e140 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e143 = cfa(1, 0, ipos, P, cfa_tex);
    float _e149 = cfa(0, 0, ipos, P, cfa_tex);
    float _e152 = cfa(2, 0, ipos, P, cfa_tex);
    float _e158 = cfa(1, 0, ipos, P, cfa_tex);
    float _e161 = cfa(3, 0, ipos, P, cfa_tex);
    float _e167 = cfa(2, 0, ipos, P, cfa_tex);
    float _e170 = cfa(4, 0, ipos, P, cfa_tex);
    float E_grad = (((0.00001 + metal::abs(_e140 - _e143)) + metal::abs(_e149 - _e152)) + metal::abs(_e158 - _e161)) + metal::abs(_e167 - _e170);
    float _e176 = cfa(0, -1, ipos, P, cfa_tex);
    float _e181 = lp(0, 0, ipos, P, pqlp_tex);
    float _e185 = lp(0, 0, ipos, P, pqlp_tex);
    float _e189 = lp(0, -2, ipos, P, pqlp_tex);
    float N_est = ((_e176 * 2.0) * _e181) / ((0.00001 + _e185) + _e189);
    float _e194 = cfa(0, 1, ipos, P, cfa_tex);
    float _e199 = lp(0, 0, ipos, P, pqlp_tex);
    float _e203 = lp(0, 0, ipos, P, pqlp_tex);
    float _e207 = lp(0, 2, ipos, P, pqlp_tex);
    float S_est = ((_e194 * 2.0) * _e199) / ((0.00001 + _e203) + _e207);
    float _e212 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e217 = lp(0, 0, ipos, P, pqlp_tex);
    float _e221 = lp(0, 0, ipos, P, pqlp_tex);
    float _e225 = lp(-2, 0, ipos, P, pqlp_tex);
    float W_est = ((_e212 * 2.0) * _e217) / ((0.00001 + _e221) + _e225);
    float _e230 = cfa(1, 0, ipos, P, cfa_tex);
    float _e235 = lp(0, 0, ipos, P, pqlp_tex);
    float _e239 = lp(0, 0, ipos, P, pqlp_tex);
    float _e243 = lp(2, 0, ipos, P, pqlp_tex);
    float E_est = ((_e230 * 2.0) * _e235) / ((0.00001 + _e239) + _e243);
    float v_est = metal::clamp(((S_grad * N_est) + (N_grad * S_est)) / (N_grad + S_grad), 0.0, 65534.0);
    float h_est = metal::clamp(((W_grad * E_est) + (E_grad * W_est)) / (E_grad + W_grad), 0.0, 65534.0);
    return metal::mix(v_est, h_est, _e29) * wb_g;
}

float pq(
    int x_5,
    int y_6,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex
) {
    metal::float2 _e2 = pqlp(x_5, y_6, ipos, P, pqlp_tex);
    return _e2.x;
}

metal::int2 rcd_at(
    int x_6,
    int y_7,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e7 = rcd_size;
    metal::int2 _e8 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x_6, y_7))), _e7);
    return _e8;
}

int rcd_half_index(
    metal::int2 q_1,
    thread metal::int2& rcd_corner
) {
    metal::int2 _e2 = rcd_corner;
    metal::int2 l = as_type<metal::int2>(as_type<metal::uint2>(q_1) - as_type<metal::uint2>(_e2));
    return as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l.y) * as_type<uint>(23))) + as_type<uint>(l.x / 2));
}

float opposite(
    int x_7,
    int y_8,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    threadgroup type_13& rcd_own,
    thread metal::int2& rcd_corner
) {
    metal::int2 _e2 = rcd_at(x_7, y_8, ipos, rcd_size);
    int _e4 = rcd_half_index(_e2, rcd_corner);
    float _e6 = rcd_own.inner[metal::min(unsigned(_e4), 1057u)];
    int _e7 = rgGB(_e2);
    metal::int2 _e9 = ipos;
    int _e10 = rgGB(_e9);
    return (_e7 == as_type<int>(as_type<uint>(2) - as_type<uint>(_e10))) ? _e6 : 0.0;
}

int rcd_index(
    metal::int2 q_2,
    thread metal::int2& rcd_corner
) {
    metal::int2 _e2 = rcd_corner;
    metal::int2 l_1 = as_type<metal::int2>(as_type<metal::uint2>(q_2) - as_type<metal::uint2>(_e2));
    return as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l_1.y) * as_type<uint>(46))) + as_type<uint>(l_1.x));
}

float sg(
    int x_8,
    int y_9,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    thread metal::int2& rcd_corner,
    threadgroup type_14& rcd_g
) {
    metal::int2 _e3 = rcd_at(x_8, y_9, ipos, rcd_size);
    int _e4 = rcd_index(_e3, rcd_corner);
    float _e6 = rcd_g.inner[metal::min(unsigned(_e4), 2115u)];
    return _e6;
}

float rcd_other(
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pqlp_tex,
    thread metal::uint2& rcd_size,
    threadgroup type_13& rcd_own,
    thread metal::int2& rcd_corner,
    threadgroup type_14& rcd_g
) {
    float _e3 = pq(0, 0, ipos, P, pqlp_tex);
    float _e6 = pq(-1, -1, ipos, P, pqlp_tex);
    float _e9 = pq(1, -1, ipos, P, pqlp_tex);
    float _e13 = pq(-1, 1, ipos, P, pqlp_tex);
    float _e17 = pq(1, 1, ipos, P, pqlp_tex);
    float pqn = 0.25 * (((_e6 + _e9) + _e13) + _e17);
    float _e21 = discriminator(_e3, pqn);
    float _e24 = opposite(-1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e27 = opposite(1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e33 = opposite(-1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e36 = opposite(-3, -3, ipos, rcd_size, rcd_own, rcd_corner);
    float _e42 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e45 = sg(-2, -2, ipos, rcd_size, rcd_corner, rcd_g);
    float NW_grad = ((0.00001 + metal::abs(_e24 - _e27)) + metal::abs(_e33 - _e36)) + metal::abs(_e42 - _e45);
    float _e51 = opposite(1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e54 = opposite(-1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e60 = opposite(1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e63 = opposite(3, -3, ipos, rcd_size, rcd_own, rcd_corner);
    float _e69 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e72 = sg(2, -2, ipos, rcd_size, rcd_corner, rcd_g);
    float NE_grad = ((0.00001 + metal::abs(_e51 - _e54)) + metal::abs(_e60 - _e63)) + metal::abs(_e69 - _e72);
    float _e78 = opposite(1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e81 = opposite(-1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e87 = opposite(-1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e90 = opposite(-3, 3, ipos, rcd_size, rcd_own, rcd_corner);
    float _e96 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e99 = sg(-2, 2, ipos, rcd_size, rcd_corner, rcd_g);
    float SW_grad = ((0.00001 + metal::abs(_e78 - _e81)) + metal::abs(_e87 - _e90)) + metal::abs(_e96 - _e99);
    float _e105 = opposite(-1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e108 = opposite(1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e114 = opposite(1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e117 = opposite(3, 3, ipos, rcd_size, rcd_own, rcd_corner);
    float _e123 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e126 = sg(2, 2, ipos, rcd_size, rcd_corner, rcd_g);
    float SE_grad = ((0.00001 + metal::abs(_e105 - _e108)) + metal::abs(_e114 - _e117)) + metal::abs(_e123 - _e126);
    float _e132 = opposite(-1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e135 = sg(-1, -1, ipos, rcd_size, rcd_corner, rcd_g);
    float NW_est = _e132 - _e135;
    float _e139 = opposite(1, -1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e142 = sg(1, -1, ipos, rcd_size, rcd_corner, rcd_g);
    float NE_est = _e139 - _e142;
    float _e146 = opposite(-1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e149 = sg(-1, 1, ipos, rcd_size, rcd_corner, rcd_g);
    float SW_est = _e146 - _e149;
    float _e153 = opposite(1, 1, ipos, rcd_size, rcd_own, rcd_corner);
    float _e156 = sg(1, 1, ipos, rcd_size, rcd_corner, rcd_g);
    float SE_est = _e153 - _e156;
    float p_est = ((NW_grad * SE_est) + (SE_grad * NW_est)) / (NW_grad + SE_grad);
    float q_est = ((NE_grad * SW_est) + (SW_grad * NE_est)) / (NE_grad + SW_grad);
    float _e170 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    return metal::clamp(_e170 + metal::mix(p_est, q_est, _e21), 0.0, 65535.0);
}

float rb(
    int c_6,
    int x_9,
    int y_10,
    thread metal::int2& ipos,
    thread metal::uint2& rcd_size,
    threadgroup type_13& rcd_own,
    thread metal::int2& rcd_corner,
    threadgroup type_13& rcd_lack
) {
    metal::int2 _e3 = rcd_at(x_9, y_10, ipos, rcd_size);
    int _e4 = rgGB(_e3);
    if (_e4 == 1) {
        return 0.0;
    }
    int _e8 = rcd_half_index(_e3, rcd_corner);
    float _e11 = rcd_lack.inner[metal::min(unsigned(_e8), 1057u)];
    float _e14 = rcd_own.inner[metal::min(unsigned(_e8), 1057u)];
    return (_e4 == c_6) ? _e14 : _e11;
}

metal::float3 rcd_rgb(
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex,
    thread metal::uint2& rcd_size,
    threadgroup type_13& rcd_own,
    thread metal::int2& rcd_corner,
    threadgroup type_14& rcd_g,
    threadgroup type_13& rcd_lack
) {
    metal::float2 out = metal::float2(0.0);
    int k_3 = 0;
    metal::int2 _e1 = ipos;
    int _e2 = rgGB(_e1);
    if (_e2 != 1) {
        float _e8 = rb(0, 0, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
        float _e11 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
        float _e15 = rb(2, 0, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
        return metal::float3(_e8, _e11, _e15);
    }
    float _e20 = vh(0, 0, ipos, P, vh_tex);
    float _e23 = vh(-1, -1, ipos, P, vh_tex);
    float _e26 = vh(1, -1, ipos, P, vh_tex);
    float _e30 = vh(-1, 1, ipos, P, vh_tex);
    float _e34 = vh(1, 1, ipos, P, vh_tex);
    float vhn_1 = 0.25 * (((_e23 + _e26) + _e30) + _e34);
    float _e38 = discriminator(_e20, vhn_1);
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
            int _e194 = k_3;
            k_3 = as_type<int>(as_type<uint>(_e194) + as_type<uint>(1));
        }
        loop_init = false;
        int _e80 = k_3;
        if (_e80 < 2) {
        } else {
            break;
        }
        {
            int _e83 = k_3;
            int c_8 = (_e83 == 0) ? 0 : 2;
            float _e91 = rb(c_8, 0, -1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e94 = rb(c_8, 0, 1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float SNabs = metal::abs(_e91 - _e94);
            float _e99 = rb(c_8, -1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e102 = rb(c_8, 1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float EWabs = metal::abs(_e99 - _e102);
            float _e108 = rb(c_8, 0, -1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e111 = rb(c_8, 0, -3, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float N_grad_1 = (N1_ + SNabs) + metal::abs(_e108 - _e111);
            float _e118 = rb(c_8, 0, 1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e121 = rb(c_8, 0, 3, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float S_grad_1 = (S1_ + SNabs) + metal::abs(_e118 - _e121);
            float _e128 = rb(c_8, -1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e131 = rb(c_8, -3, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float W_grad_1 = (W1_ + EWabs) + metal::abs(_e128 - _e131);
            float _e138 = rb(c_8, 1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e141 = rb(c_8, 3, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float E_grad_1 = (E1_ + EWabs) + metal::abs(_e138 - _e141);
            float _e147 = rb(c_8, 0, -1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e150 = sg(0, -1, ipos, rcd_size, rcd_corner, rcd_g);
            float N_est_1 = _e147 - _e150;
            float _e154 = rb(c_8, 0, 1, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e157 = sg(0, 1, ipos, rcd_size, rcd_corner, rcd_g);
            float S_est_1 = _e154 - _e157;
            float _e161 = rb(c_8, -1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e164 = sg(-1, 0, ipos, rcd_size, rcd_corner, rcd_g);
            float W_est_1 = _e161 - _e164;
            float _e168 = rb(c_8, 1, 0, ipos, rcd_size, rcd_own, rcd_corner, rcd_lack);
            float _e171 = sg(1, 0, ipos, rcd_size, rcd_corner, rcd_g);
            float E_est_1 = _e168 - _e171;
            float v_est_1 = ((N_grad_1 * S_est_1) + (S_grad_1 * N_est_1)) / (N_grad_1 + S_grad_1);
            float h_est_1 = ((E_grad_1 * W_est_1) + (W_grad_1 * E_est_1)) / (E_grad_1 + W_grad_1);
            int _e183 = k_3;
            float _e187 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
            out[metal::min(unsigned(_e183), 1u)] = metal::clamp(_e187 + metal::mix(v_est_1, h_est_1, _e38), 0.0, 65535.0);
        }
    }
    float _e197 = out.x;
    float _e200 = sg(0, 0, ipos, rcd_size, rcd_corner, rcd_g);
    float _e202 = out.y;
    return metal::float3(_e197, _e200, _e202);
}

metal::int2 rcd_rb_pixel(
    metal::int2 c_7,
    int side,
    int i
) {
    int half_ = side / 2;
    int y_12 = as_type<int>(as_type<uint>(c_7.y) + as_type<uint>(i / half_));
    int x_12 = as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(c_7.x) + as_type<uint>(as_type<int>(as_type<uint>(c_7.x) + as_type<uint>(y_12)) & 1))) + as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(i % half_))));
    return metal::int2(x_12, y_12);
}

void rcd_tile_fill(
    metal::int2 o,
    metal::uint2 size_1,
    metal::float3 wb_2,
    int lid_1,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<float, metal::access::sample> pqlp_tex,
    thread metal::uint2& rcd_size,
    threadgroup type_13& rcd_own,
    thread metal::int2& rcd_corner,
    threadgroup type_14& rcd_g,
    threadgroup type_13& rcd_lack
) {
    type_15 sample = {};
    int r = 0;
    int r_1 = 0;
    int i_1 = {};
    bool local_5 = {};
    int i_2 = {};
    bool local_6 = {};
    rcd_size = size_1;
    rcd_corner = as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6))) & metal::int2(-2);
    metal::int2 last = as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(size_1)) - as_type<metal::uint2>(metal::int2(1)));
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            int _e45 = r;
            r = as_type<int>(as_type<uint>(_e45) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e20 = r;
        if (_e20 < 8) {
        } else {
            break;
        }
        {
            int _e23 = r;
            int i_4 = metal::min(as_type<int>(as_type<uint>(lid_1) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e23)))), as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(44) * as_type<uint>(44))) - as_type<uint>(1)));
            ipos = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6)))) + as_type<metal::uint2>(metal::int2(i_4 % 44, i_4 / 44)));
            int _e39 = r;
            float _e43 = cfa(0, 0, ipos, P, cfa_tex);
            sample.inner[metal::min(unsigned(_e39), 7u)] = _e43;
        }
    }
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            int _e89 = r_1;
            r_1 = as_type<int>(as_type<uint>(_e89) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e49 = r_1;
        if (_e49 < 8) {
        } else {
            break;
        }
        {
            int _e52 = r_1;
            int i_5 = as_type<int>(as_type<uint>(lid_1) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e52))));
            if (i_5 < as_type<int>(as_type<uint>(44) * as_type<uint>(44))) {
                metal::int2 q_3 = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(6)))) + as_type<metal::uint2>(metal::int2(i_5 % 44, i_5 / 44)));
                int _e65 = rgGB(q_3);
                if (_e65 != 1) {
                    int _e69 = rcd_half_index(q_3, rcd_corner);
                    int _e71 = r_1;
                    float _e73 = sample.inner[metal::min(unsigned(_e71), 7u)];
                    rcd_own.inner[metal::min(unsigned(_e69), 1057u)] = _e73 * ((_e65 == 0) ? wb_2.x : wb_2.z);
                } else {
                    int _e81 = rcd_index(q_3, rcd_corner);
                    int _e83 = r_1;
                    float _e85 = sample.inner[metal::min(unsigned(_e83), 7u)];
                    rcd_g.inner[metal::min(unsigned(_e81), 2115u)] = _e85 * wb_2.y;
                }
            }
        }
    }
    i_1 = lid_1;
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            int _e121 = i_1;
            i_1 = as_type<int>(as_type<uint>(_e121) + as_type<uint>(256));
        }
        loop_init_3 = false;
        int _e93 = i_1;
        if (_e93 < (as_type<int>(as_type<uint>(42) * as_type<uint>(42)) / 2)) {
        } else {
            break;
        }
        {
            int _e101 = i_1;
            metal::int2 _e102 = rcd_rb_pixel(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(5))), 42, _e101);
            if (!(metal::any(_e102 < metal::int2(0)))) {
                local_5 = metal::any(_e102 > last);
            } else {
                local_5 = true;
            }
            bool _e113 = local_5;
            if (_e113) {
                continue;
            }
            ipos = _e102;
            int _e116 = rcd_index(_e102, rcd_corner);
            int _e118 = rgGB(_e102);
            float _e120 = rcd_green(_e118, wb_2.y, ipos, P, cfa_tex, vh_tex, pqlp_tex);
            rcd_g.inner[metal::min(unsigned(_e116), 2115u)] = _e120;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    i_2 = lid_1;
    bool loop_init_4 = true;
    while(true) {
        if (!loop_init_4) {
            int _e152 = i_2;
            i_2 = as_type<int>(as_type<uint>(_e152) + as_type<uint>(256));
        }
        loop_init_4 = false;
        int _e126 = i_2;
        if (_e126 < (as_type<int>(as_type<uint>(38) * as_type<uint>(38)) / 2)) {
        } else {
            break;
        }
        {
            int _e134 = i_2;
            metal::int2 _e135 = rcd_rb_pixel(as_type<metal::int2>(as_type<metal::uint2>(o) - as_type<metal::uint2>(metal::int2(3))), 38, _e134);
            if (!(metal::any(_e135 < metal::int2(0)))) {
                local_6 = metal::any(_e135 > last);
            } else {
                local_6 = true;
            }
            bool _e146 = local_6;
            if (_e146) {
                continue;
            }
            ipos = _e135;
            int _e149 = rcd_half_index(_e135, rcd_corner);
            float _e151 = rcd_other(ipos, P, pqlp_tex, rcd_size, rcd_own, rcd_corner, rcd_g);
            rcd_lack.inner[metal::min(unsigned(_e149), 1057u)] = _e151;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    return;
}

struct rcd_hlg_p010_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_hlg_p010_(
  metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::uint3 lid [[thread_position_in_threadgroup]]
, uint index [[thread_index_in_threadgroup]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> vh_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> pqlp_tex [[texture(2)]]
, threadgroup type_13& rcd_own
, threadgroup type_14& rcd_g
, threadgroup type_13& rcd_lack
, constant OutputParams& O [[buffer(1)]]
, metal::texture2d<uint, metal::access::write> luma [[texture(3)]]
, metal::texture2d<uint, metal::access::write> chroma [[texture(4)]]
) {
    metal::int2 ipos = {};
    metal::uint2 rcd_size = {};
    metal::int2 rcd_corner = {};
    bool local = {};
    metal::float2 c = metal::float2(0.0);
    uint k = 0u;
    metal::uint2 first = tile.xy * 32u;
    metal::uint2 _e8 = O.origin;
    metal::uint2 _e13 = P.in_size;
    metal::float4 _e16 = P.wb;
    rcd_tile_fill(static_cast<metal::int2>(_e8 + first), _e13, _e16.xyz, static_cast<int>(index), ipos, P, cfa_tex, vh_tex, pqlp_tex, rcd_size, rcd_own, rcd_corner, rcd_g, rcd_lack);
    metal::uint2 b_2 = (tile.xy * 16u) + lid.xy;
    uint _e30 = O.out_size.x;
    if (!(((2u * b_2.x) >= _e30))) {
        uint _e41 = O.out_size.y;
        local = (2u * b_2.y) >= _e41;
    } else {
        local = true;
    }
    bool _e44 = local;
    if (_e44) {
        return;
    }
    bool loop_init_5 = true;
    while(true) {
        if (!loop_init_5) {
            uint _e101 = k;
            k = _e101 + 1u;
        }
        loop_init_5 = false;
        uint _e50 = k;
        if (_e50 < 4u) {
        } else {
            break;
        }
        {
            uint _e55 = k;
            uint _e58 = k;
            metal::uint2 p_3 = (2u * b_2) + metal::uint2(_e55 % 2u, _e58 / 2u);
            metal::uint2 _e66 = O.origin;
            metal::uint2 _e70 = O.in_size;
            ipos = static_cast<metal::int2>(metal::min(_e66 + p_3, _e70 - metal::uint2(1u)));
            metal::float3 _e76 = rcd_rgb(ipos, P, vh_tex, rcd_size, rcd_own, rcd_corner, rcd_g, rcd_lack);
            metal::float4 _e79 = P.wb;
            metal::float3x3 _e84 = O.to_output;
            metal::float3 _e85 = hlg_ycc(_e76 / _e79.xyz, _e84);
            uint _e88 = narrow_10_luma(_e85.x);
            luma.write(metal::uint4(_e88 << 6u, 0u, 0u, 0u), metal::uint2(p_3));
            metal::float2 _e95 = c;
            c = _e95 + (0.25 * _e85.yz);
        }
    }
    float _e105 = c.x;
    uint _e106 = narrow_10_chroma(_e105);
    float _e110 = c.y;
    uint _e111 = narrow_10_chroma(_e110);
    chroma.write(metal::uint4(_e106 << 6u, _e111 << 6u, 0u, 0u), metal::uint2(b_2));
    return;
}
