// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/rcd_rb_diag.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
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
// ---- ingest/rcd_rb_at_br.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@br") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_rb_diag.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@br") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_5 {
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
    type_5 pattern;
};

metal::uint2 pattern_slot(
    metal::uint2 p
) {
    uint i = ((p.y % 6u) * 6u) + (p.x % 6u);
    return metal::uint2(i / 4u, i % 4u);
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
    float x_4 = metal::clamp(m, 0.0, 1.0);
    float x2_ = x_4 * x_4;
    return x2_ * x2_;
}

metal::float2 hilite_solve(
    metal::float3 u,
    metal::float3 t,
    metal::float3 k
) {
    metal::float3 kn = k / metal::float3((k.x + k.y) + k.z);
    float mu = metal::dot(kn, u);
    float mt = metal::dot(kn, t);
    metal::float3 du = u - metal::float3(mu);
    metal::float3 dt = t - metal::float3(mt);
    float e = 0.05 * mu;
    float a0_ = metal::min(mt / metal::max(mu, 0.000000001), 1.0);
    float a_1 = metal::clamp((metal::dot(kn * du, dt) + ((e * e) * a0_)) / (metal::dot(kn * du, du) + (e * e)), 0.0, 1.0);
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
    metal::float3 k_1 = {};
    metal::float3 t_1 = {};
    metal::float3 est = {};
    metal::float3 short_ = {};
    uint c = 0u;
    bool local_1 = {};
    metal::float3 uw = u_1 * wb;
    float umax = metal::max(uw.x, metal::max(uw.y, uw.z));
    if (!((umax > 0.000001))) {
        return metal::float3(0.0);
    }
    metal::bool3 got = n > metal::float3(0.0);
    metal::float3 v = sum / metal::max(n, metal::float3(1.0));
    k_1 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top, v, got) * wb;
    est = uw;
    if (metal::any(got)) {
        metal::float3 _e35 = t_1;
        metal::float3 _e36 = k_1;
        metal::float2 _e37 = hilite_solve(uw, _e35, _e36);
        est = (_e37.x * uw) + metal::float3(_e37.y);
    }
    metal::float3 _e43 = t_1;
    metal::float3 _e44 = est;
    short_ = metal::select(_e43 - _e44, metal::float3(0.0), got);
    float _e53 = short_.y;
    uint _e54 = c;
    float _e56 = short_[metal::min(unsigned(_e54), 2u)];
    if (_e53 > _e56) {
        c = 1u;
    }
    float _e60 = short_.z;
    uint _e61 = c;
    float _e63 = short_[metal::min(unsigned(_e61), 2u)];
    if (_e60 > _e63) {
        c = 2u;
    }
    if (metal::any(got)) {
        uint _e69 = c;
        float _e71 = short_[metal::min(unsigned(_e69), 2u)];
        local_1 = _e71 > 0.0;
    } else {
        local_1 = false;
    }
    bool _e75 = local_1;
    if (_e75) {
        metal::float3 _e76 = k_1;
        uint _e83 = c;
        k_1 = metal::select(_e76, metal::float3(1.0), metal::uint3(0u, 1u, 2u) == metal::uint3(_e83));
        metal::float3 _e87 = t_1;
        metal::float3 _e88 = k_1;
        metal::float2 _e89 = hilite_solve(uw, _e87, _e88);
        est = (_e89.x * uw) + metal::float3(_e89.y);
    }
    if (metal::any(got)) {
        metal::float3 _e96 = est;
        metal::float3 _e97 = t_1;
        est = metal::max(_e96, _e97);
    } else {
        metal::float3 _e99 = t_1;
        metal::float3 _e100 = est;
        short_ = _e99 - _e100;
        metal::float3 _e102 = est;
        float _e104 = short_.x;
        float _e106 = short_.y;
        float _e108 = short_.z;
        est = _e102 + metal::float3(metal::max(metal::max(_e104, metal::max(_e106, _e108)), 0.0));
    }
    metal::float3 _e115 = est;
    return metal::min(_e115 / wb, metal::float3(16.0 * clip));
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

metal::int2 rcd_pqlp_texel(
    metal::int2 q_1,
    bool packed
) {
    metal::int2 _e2 = rcd_rb_texel(q_1);
    return packed ? _e2 : q_1;
}

float discriminator(
    float c_1,
    float n_1
) {
    return (metal::abs(0.5 - c_1) < metal::abs(0.5 - n_1)) ? n_1 : c_1;
}

float rcd_clipped(
    float a,
    float b,
    float c_2,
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
        local_3 = c_2 >= clip_1;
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
    int y,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::int2 _e4 = ipos;
    metal::uint2 _e9 = P.in_size;
    metal::int2 _e10 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e4) + as_type<metal::uint2>(metal::int2(x, y))), _e9);
    uint clamped_lod_e12 = metal::min(uint(0), t_2.get_num_mip_levels() - 1);
    metal::float4 _e12 = t_2.read(metal::min(metal::uint2(_e10), metal::uint2(t_2.get_width(clamped_lod_e12), t_2.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x;
}

float pq(
    int x_1,
    int y_1,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pq_tex
) {
    float _e3 = at(pq_tex, x_1, y_1, ipos, P);
    return _e3;
}

float opposite(
    int x_2,
    int y_2,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread bool& red
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e8 = P.in_size;
    metal::int2 _e9 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x_2, y_2))), _e8);
    int _e10 = rgGB(_e9);
    uint clamped_lod_e13 = metal::min(uint(0), cfa_tex.get_num_mip_levels() - 1);
    metal::float4 _e13 = cfa_tex.read(metal::min(metal::uint2(_e9), metal::uint2(cfa_tex.get_width(clamped_lod_e13), cfa_tex.get_height(clamped_lod_e13)) - 1), clamped_lod_e13);
    float v_1 = _e13.x;
    bool _e16 = red;
    if (_e16) {
        float _e20 = P.wb.z;
        return (_e10 == 2) ? (v_1 * _e20) : 0.0;
    }
    float _e29 = P.wb.x;
    return (_e10 == 0) ? (v_1 * _e29) : 0.0;
}

float sg(
    int x_3,
    int y_3,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> g_tex
) {
    float _e3 = at(g_tex, x_3, y_3, ipos, P);
    return _e3;
}

float rcd_other(
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> pq_tex,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread bool& red,
    metal::texture2d<float, metal::access::sample> g_tex
) {
    float _e3 = pq(0, 0, ipos, P, pq_tex);
    float _e6 = pq(-1, -1, ipos, P, pq_tex);
    float _e9 = pq(1, -1, ipos, P, pq_tex);
    float _e13 = pq(-1, 1, ipos, P, pq_tex);
    float _e17 = pq(1, 1, ipos, P, pq_tex);
    float pqn = 0.25 * (((_e6 + _e9) + _e13) + _e17);
    float _e21 = discriminator(_e3, pqn);
    float _e24 = opposite(-1, -1, ipos, P, cfa_tex, red);
    float _e27 = opposite(1, 1, ipos, P, cfa_tex, red);
    float _e33 = opposite(-1, -1, ipos, P, cfa_tex, red);
    float _e36 = opposite(-3, -3, ipos, P, cfa_tex, red);
    float _e42 = sg(0, 0, ipos, P, g_tex);
    float _e45 = sg(-2, -2, ipos, P, g_tex);
    float NW_grad = ((0.00001 + metal::abs(_e24 - _e27)) + metal::abs(_e33 - _e36)) + metal::abs(_e42 - _e45);
    float _e51 = opposite(1, -1, ipos, P, cfa_tex, red);
    float _e54 = opposite(-1, 1, ipos, P, cfa_tex, red);
    float _e60 = opposite(1, -1, ipos, P, cfa_tex, red);
    float _e63 = opposite(3, -3, ipos, P, cfa_tex, red);
    float _e69 = sg(0, 0, ipos, P, g_tex);
    float _e72 = sg(2, -2, ipos, P, g_tex);
    float NE_grad = ((0.00001 + metal::abs(_e51 - _e54)) + metal::abs(_e60 - _e63)) + metal::abs(_e69 - _e72);
    float _e78 = opposite(1, -1, ipos, P, cfa_tex, red);
    float _e81 = opposite(-1, 1, ipos, P, cfa_tex, red);
    float _e87 = opposite(-1, 1, ipos, P, cfa_tex, red);
    float _e90 = opposite(-3, 3, ipos, P, cfa_tex, red);
    float _e96 = sg(0, 0, ipos, P, g_tex);
    float _e99 = sg(-2, 2, ipos, P, g_tex);
    float SW_grad = ((0.00001 + metal::abs(_e78 - _e81)) + metal::abs(_e87 - _e90)) + metal::abs(_e96 - _e99);
    float _e105 = opposite(-1, -1, ipos, P, cfa_tex, red);
    float _e108 = opposite(1, 1, ipos, P, cfa_tex, red);
    float _e114 = opposite(1, 1, ipos, P, cfa_tex, red);
    float _e117 = opposite(3, 3, ipos, P, cfa_tex, red);
    float _e123 = sg(0, 0, ipos, P, g_tex);
    float _e126 = sg(2, 2, ipos, P, g_tex);
    float SE_grad = ((0.00001 + metal::abs(_e105 - _e108)) + metal::abs(_e114 - _e117)) + metal::abs(_e123 - _e126);
    float _e132 = opposite(-1, -1, ipos, P, cfa_tex, red);
    float _e135 = sg(-1, -1, ipos, P, g_tex);
    float NW_est = _e132 - _e135;
    float _e139 = opposite(1, -1, ipos, P, cfa_tex, red);
    float _e142 = sg(1, -1, ipos, P, g_tex);
    float NE_est = _e139 - _e142;
    float _e146 = opposite(-1, 1, ipos, P, cfa_tex, red);
    float _e149 = sg(-1, 1, ipos, P, g_tex);
    float SW_est = _e146 - _e149;
    float _e153 = opposite(1, 1, ipos, P, cfa_tex, red);
    float _e156 = sg(1, 1, ipos, P, g_tex);
    float SE_est = _e153 - _e156;
    float p_est = ((NW_grad * SE_est) + (SE_grad * NW_est)) / (NW_grad + SE_grad);
    float q_est = ((NE_grad * SW_est) + (SW_grad * NE_est)) / (NE_grad + SW_grad);
    float _e170 = sg(0, 0, ipos, P, g_tex);
    return metal::clamp(_e170 + metal::mix(p_est, q_est, _e21), 0.0, 65535.0);
}

struct rcd_rb_diagInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_rb_diag(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> pq_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> g_tex [[texture(2)]]
, metal::texture2d<float, metal::access::write> rb_out [[texture(3)]]
) {
    metal::int2 ipos = {};
    bool red = {};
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
    ipos = static_cast<metal::int2>(id.xy);
    metal::int2 _e22 = ipos;
    int _e23 = rgGB(_e22);
    if (_e23 == 1) {
        metal::int2 _e28 = ipos;
        rb_out.write(metal::float4(0.0), metal::uint2(_e28));
        return;
    }
    red = _e23 == 0;
    float _e37 = at(cfa_tex, 0, 0, ipos, P);
    float _e41 = P.wb.z;
    float _e45 = P.wb.x;
    bool _e47 = red;
    float own = _e37 * (_e47 ? _e45 : _e41);
    float _e50 = rcd_other(ipos, P, pq_tex, cfa_tex, red, g_tex);
    bool _e52 = red;
    if (_e52) {
        metal::int2 _e55 = ipos;
        rb_out.write(metal::float4(own, 0.0, _e50, 1.0), metal::uint2(_e55));
        return;
    } else {
        metal::int2 _e61 = ipos;
        rb_out.write(metal::float4(_e50, 0.0, own, 1.0), metal::uint2(_e61));
        return;
    }
}
