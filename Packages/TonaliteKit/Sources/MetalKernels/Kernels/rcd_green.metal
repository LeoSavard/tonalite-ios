// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/rcd_green.wgsl` and the files it requires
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
// ---- ingest/rcd_g_at_rb.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("g@rb") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_green.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("g@rb") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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

float load(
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

float cfa(
    int x_1,
    int y_1,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex
) {
    float _e3 = load(cfa_tex, x_1, y_1, ipos, P);
    return _e3;
}

float vh(
    int x_2,
    int y_2,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    float _e3 = load(vh_tex, x_2, y_2, ipos, P);
    return _e3;
}

float lp(
    int x_3,
    int y_3,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> lp_tex
) {
    float _e3 = load(lp_tex, x_3, y_3, ipos, P);
    return _e3;
}

float rcd_green_1(
    int c_3,
    float wb_g,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    metal::texture2d<float, metal::access::sample> vh_tex,
    metal::texture2d<float, metal::access::sample> lp_tex
) {
    if (c_3 == 1) {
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
    float _e181 = lp(0, 0, ipos, P, lp_tex);
    float _e185 = lp(0, 0, ipos, P, lp_tex);
    float _e189 = lp(0, -2, ipos, P, lp_tex);
    float N_est = ((_e176 * 2.0) * _e181) / ((0.00001 + _e185) + _e189);
    float _e194 = cfa(0, 1, ipos, P, cfa_tex);
    float _e199 = lp(0, 0, ipos, P, lp_tex);
    float _e203 = lp(0, 0, ipos, P, lp_tex);
    float _e207 = lp(0, 2, ipos, P, lp_tex);
    float S_est = ((_e194 * 2.0) * _e199) / ((0.00001 + _e203) + _e207);
    float _e212 = cfa(-1, 0, ipos, P, cfa_tex);
    float _e217 = lp(0, 0, ipos, P, lp_tex);
    float _e221 = lp(0, 0, ipos, P, lp_tex);
    float _e225 = lp(-2, 0, ipos, P, lp_tex);
    float W_est = ((_e212 * 2.0) * _e217) / ((0.00001 + _e221) + _e225);
    float _e230 = cfa(1, 0, ipos, P, cfa_tex);
    float _e235 = lp(0, 0, ipos, P, lp_tex);
    float _e239 = lp(0, 0, ipos, P, lp_tex);
    float _e243 = lp(2, 0, ipos, P, lp_tex);
    float E_est = ((_e230 * 2.0) * _e235) / ((0.00001 + _e239) + _e243);
    float v_est = metal::clamp(((S_grad * N_est) + (N_grad * S_est)) / (N_grad + S_grad), 0.0, 65534.0);
    float h_est = metal::clamp(((W_grad * E_est) + (E_grad * W_est)) / (E_grad + W_grad), 0.0, 65534.0);
    return metal::mix(v_est, h_est, _e29) * wb_g;
}

struct rcd_greenInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_green(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> vh_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> lp_tex [[texture(2)]]
, metal::texture2d<float, metal::access::write> g_out [[texture(3)]]
) {
    metal::int2 ipos = {};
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
    metal::int2 _e23 = ipos;
    metal::int2 _e25 = ipos;
    int _e26 = rgGB(_e25);
    float _e30 = P.wb.y;
    float _e31 = rcd_green_1(_e26, _e30, ipos, P, cfa_tex, vh_tex, lp_tex);
    g_out.write(metal::float4(_e31, 0.0, 0.0, 0.0), metal::uint2(_e23));
    return;
}
