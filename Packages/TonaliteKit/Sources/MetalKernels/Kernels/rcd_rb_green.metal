// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/rcd_rb_green.wgsl` and the files it requires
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
// ---- ingest/rcd_rb_at_g.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@g") @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_rb_green.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@g") and its output step @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
struct type_13 {
    float inner[2];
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

metal::int2 px(
    int x,
    int y,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e8 = P.in_size;
    metal::int2 _e9 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x, y))), _e8);
    return _e9;
}

float rb(
    int c_3,
    int x_1,
    int y_1,
    thread metal::int2& ipos,
    metal::texture2d<float, metal::access::sample> rb_tex,
    constant IngestParams& P
) {
    metal::int2 _e4 = px(x_1, y_1, ipos, P);
    uint clamped_lod_e6 = metal::min(uint(0), rb_tex.get_num_mip_levels() - 1);
    metal::float4 v_1 = rb_tex.read(metal::min(metal::uint2(_e4), metal::uint2(rb_tex.get_width(clamped_lod_e6), rb_tex.get_height(clamped_lod_e6)) - 1), clamped_lod_e6);
    return (c_3 == 0) ? v_1.x : v_1.z;
}

float sg(
    int x_2,
    int y_2,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> g_tex
) {
    metal::int2 _e3 = px(x_2, y_2, ipos, P);
    uint clamped_lod_e5 = metal::min(uint(0), g_tex.get_num_mip_levels() - 1);
    metal::float4 _e5 = g_tex.read(metal::min(metal::uint2(_e3), metal::uint2(g_tex.get_width(clamped_lod_e5), g_tex.get_height(clamped_lod_e5)) - 1), clamped_lod_e5);
    return _e5.x;
}

float vh(
    int x_3,
    int y_3,
    thread metal::int2& ipos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    metal::int2 _e3 = px(x_3, y_3, ipos, P);
    uint clamped_lod_e5 = metal::min(uint(0), vh_tex.get_num_mip_levels() - 1);
    metal::float4 _e5 = vh_tex.read(metal::min(metal::uint2(_e3), metal::uint2(vh_tex.get_width(clamped_lod_e5), vh_tex.get_height(clamped_lod_e5)) - 1), clamped_lod_e5);
    return _e5.x;
}

metal::float3 rcd_rgb(
    thread metal::int2& ipos,
    metal::texture2d<float, metal::access::sample> rb_tex,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> g_tex,
    metal::texture2d<float, metal::access::sample> vh_tex
) {
    type_13 out = {};
    int k_2 = 0;
    metal::int2 _e1 = ipos;
    int _e2 = rgGB(_e1);
    if (_e2 != 1) {
        float _e8 = rb(0, 0, 0, ipos, rb_tex, P);
        float _e11 = sg(0, 0, ipos, P, g_tex);
        float _e15 = rb(2, 0, 0, ipos, rb_tex, P);
        return metal::float3(_e8, _e11, _e15);
    }
    float _e20 = vh(0, 0, ipos, P, vh_tex);
    float _e23 = vh(-1, -1, ipos, P, vh_tex);
    float _e26 = vh(1, -1, ipos, P, vh_tex);
    float _e30 = vh(-1, 1, ipos, P, vh_tex);
    float _e34 = vh(1, 1, ipos, P, vh_tex);
    float vhn = 0.25 * (((_e23 + _e26) + _e30) + _e34);
    float _e38 = discriminator(_e20, vhn);
    float _e41 = sg(0, 0, ipos, P, g_tex);
    float _e44 = sg(0, -2, ipos, P, g_tex);
    float N1_ = 0.00001 + metal::abs(_e41 - _e44);
    float _e50 = sg(0, 0, ipos, P, g_tex);
    float _e53 = sg(0, 2, ipos, P, g_tex);
    float S1_ = 0.00001 + metal::abs(_e50 - _e53);
    float _e59 = sg(0, 0, ipos, P, g_tex);
    float _e62 = sg(-2, 0, ipos, P, g_tex);
    float W1_ = 0.00001 + metal::abs(_e59 - _e62);
    float _e68 = sg(0, 0, ipos, P, g_tex);
    float _e71 = sg(2, 0, ipos, P, g_tex);
    float E1_ = 0.00001 + metal::abs(_e68 - _e71);
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            int _e192 = k_2;
            k_2 = as_type<int>(as_type<uint>(_e192) + as_type<uint>(1));
        }
        loop_init = false;
        int _e78 = k_2;
        if (_e78 < 2) {
        } else {
            break;
        }
        {
            int _e81 = k_2;
            int c_4 = (_e81 == 0) ? 0 : 2;
            float _e89 = rb(c_4, 0, -1, ipos, rb_tex, P);
            float _e92 = rb(c_4, 0, 1, ipos, rb_tex, P);
            float SNabs = metal::abs(_e89 - _e92);
            float _e97 = rb(c_4, -1, 0, ipos, rb_tex, P);
            float _e100 = rb(c_4, 1, 0, ipos, rb_tex, P);
            float EWabs = metal::abs(_e97 - _e100);
            float _e106 = rb(c_4, 0, -1, ipos, rb_tex, P);
            float _e109 = rb(c_4, 0, -3, ipos, rb_tex, P);
            float N_grad = (N1_ + SNabs) + metal::abs(_e106 - _e109);
            float _e116 = rb(c_4, 0, 1, ipos, rb_tex, P);
            float _e119 = rb(c_4, 0, 3, ipos, rb_tex, P);
            float S_grad = (S1_ + SNabs) + metal::abs(_e116 - _e119);
            float _e126 = rb(c_4, -1, 0, ipos, rb_tex, P);
            float _e129 = rb(c_4, -3, 0, ipos, rb_tex, P);
            float W_grad = (W1_ + EWabs) + metal::abs(_e126 - _e129);
            float _e136 = rb(c_4, 1, 0, ipos, rb_tex, P);
            float _e139 = rb(c_4, 3, 0, ipos, rb_tex, P);
            float E_grad = (E1_ + EWabs) + metal::abs(_e136 - _e139);
            float _e145 = rb(c_4, 0, -1, ipos, rb_tex, P);
            float _e148 = sg(0, -1, ipos, P, g_tex);
            float N_est = _e145 - _e148;
            float _e152 = rb(c_4, 0, 1, ipos, rb_tex, P);
            float _e155 = sg(0, 1, ipos, P, g_tex);
            float S_est = _e152 - _e155;
            float _e159 = rb(c_4, -1, 0, ipos, rb_tex, P);
            float _e162 = sg(-1, 0, ipos, P, g_tex);
            float W_est = _e159 - _e162;
            float _e166 = rb(c_4, 1, 0, ipos, rb_tex, P);
            float _e169 = sg(1, 0, ipos, P, g_tex);
            float E_est = _e166 - _e169;
            float v_est = ((N_grad * S_est) + (S_grad * N_est)) / (N_grad + S_grad);
            float h_est = ((E_grad * W_est) + (W_grad * E_est)) / (E_grad + W_grad);
            int _e181 = k_2;
            float _e185 = sg(0, 0, ipos, P, g_tex);
            out.inner[metal::min(unsigned(_e181), 1u)] = metal::clamp(_e185 + metal::mix(v_est, h_est, _e38), 0.0, 65535.0);
        }
    }
    float _e195 = out.inner[0];
    float _e198 = sg(0, 0, ipos, P, g_tex);
    float _e200 = out.inner[1];
    return metal::float3(_e195, _e198, _e200);
}

struct rcd_rb_greenInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_rb_green(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> rb_tex [[texture(2)]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> g_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> vh_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> norm_tex [[texture(3)]]
, metal::texture2d<float, metal::access::write> rgb_out [[texture(4)]]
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
    metal::float3 _e21 = rcd_rgb(ipos, rb_tex, P, g_tex, vh_tex);
    metal::int2 _e25 = px(0, 0, ipos, P);
    uint clamped_lod_e27 = metal::min(uint(0), norm_tex.get_num_mip_levels() - 1);
    metal::float4 _e27 = norm_tex.read(metal::min(metal::uint2(_e25), metal::uint2(norm_tex.get_width(clamped_lod_e27), norm_tex.get_height(clamped_lod_e27)) - 1), clamped_lod_e27);
    metal::int2 _e32 = px(1, 0, ipos, P);
    uint clamped_lod_e34 = metal::min(uint(0), norm_tex.get_num_mip_levels() - 1);
    metal::float4 _e34 = norm_tex.read(metal::min(metal::uint2(_e32), metal::uint2(norm_tex.get_width(clamped_lod_e34), norm_tex.get_height(clamped_lod_e34)) - 1), clamped_lod_e34);
    metal::int2 _e39 = px(0, 1, ipos, P);
    uint clamped_lod_e41 = metal::min(uint(0), norm_tex.get_num_mip_levels() - 1);
    metal::float4 _e41 = norm_tex.read(metal::min(metal::uint2(_e39), metal::uint2(norm_tex.get_width(clamped_lod_e41), norm_tex.get_height(clamped_lod_e41)) - 1), clamped_lod_e41);
    metal::int2 _e46 = px(1, 1, ipos, P);
    uint clamped_lod_e48 = metal::min(uint(0), norm_tex.get_num_mip_levels() - 1);
    metal::float4 _e48 = norm_tex.read(metal::min(metal::uint2(_e46), metal::uint2(norm_tex.get_width(clamped_lod_e48), norm_tex.get_height(clamped_lod_e48)) - 1), clamped_lod_e48);
    float _e52 = P.clip;
    float _e53 = rcd_clipped(_e27.x, _e34.x, _e41.x, _e48.x, _e52);
    metal::int2 _e56 = ipos;
    metal::float4 _e59 = P.wb;
    rgb_out.write(metal::float4(_e21 / _e59.xyz, _e53), metal::uint2(_e56));
    return;
}
