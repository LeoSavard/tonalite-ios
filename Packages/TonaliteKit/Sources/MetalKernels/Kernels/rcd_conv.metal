// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/rcd_conv.wgsl` and the files it requires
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
// ---- ingest/rcd_discr.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_conv.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/rcd_conv.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_conv.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
    float inner[3];
};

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
    float x_1 = metal::clamp(m, 0.0, 1.0);
    float x2_ = x_1 * x_1;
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
    float a_3 = metal::clamp((metal::dot(kn * du, dt) + ((e * e) * a0_)) / (metal::dot(kn * du, du) + (e * e)), 0.0, 1.0);
    float b_3 = mt - (a_3 * mu);
    if (b_3 < 0.0) {
        return metal::float2(metal::min(metal::dot(kn * u, t) / metal::max(metal::dot(kn * u, u), 0.000000001), 1.0), 0.0);
    }
    return metal::float2(a_3, b_3);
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

float cfa(
    int x,
    int y,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::int2 _e4 = ipos;
    metal::uint2 _e9 = P.in_size;
    metal::int2 _e10 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e4) + as_type<metal::uint2>(metal::int2(x, y))), _e9);
    uint clamped_lod_e12 = metal::min(uint(0), cfa_tex.get_num_mip_levels() - 1);
    metal::float4 _e12 = cfa_tex.read(metal::min(metal::uint2(_e10), metal::uint2(cfa_tex.get_width(clamped_lod_e12), cfa_tex.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x;
}

metal::float2 rcd_vh_taps(
    int i,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    float _e2 = cfa(i, -3, cfa_tex, ipos, P);
    float _e4 = cfa(i, -2, cfa_tex, ipos, P);
    float _e9 = cfa(i, -1, cfa_tex, ipos, P);
    float _e12 = cfa(i, 0, cfa_tex, ipos, P);
    float _e17 = cfa(i, 1, cfa_tex, ipos, P);
    float _e20 = cfa(i, 2, cfa_tex, ipos, P);
    float _e25 = cfa(i, 3, cfa_tex, ipos, P);
    float _e28 = cfa(-3, i, cfa_tex, ipos, P);
    float _e30 = cfa(-2, i, cfa_tex, ipos, P);
    float _e35 = cfa(-1, i, cfa_tex, ipos, P);
    float _e38 = cfa(0, i, cfa_tex, ipos, P);
    float _e43 = cfa(1, i, cfa_tex, ipos, P);
    float _e46 = cfa(2, i, cfa_tex, ipos, P);
    float _e51 = cfa(3, i, cfa_tex, ipos, P);
    return metal::float2((((((_e2 - (3.0 * _e4)) - _e9) + (6.0 * _e12)) - _e17) - (3.0 * _e20)) + _e25, (((((_e28 - (3.0 * _e30)) - _e35) + (6.0 * _e38)) - _e43) - (3.0 * _e46)) + _e51);
}

float rcd_vh_from(
    metal::float2 a_1,
    metal::float2 b_1,
    metal::float2 c_3
) {
    metal::float2 vhs = metal::float2(0.0);
    metal::float2 _e6 = vhs;
    vhs = _e6 + a_1;
    metal::float2 _e8 = vhs;
    vhs = _e8 + b_1;
    metal::float2 _e10 = vhs;
    vhs = _e10 + c_3;
    metal::float2 _e12 = vhs;
    metal::float2 _e13 = vhs;
    vhs = _e12 * _e13;
    float _e16 = vhs.x;
    float _e18 = vhs.x;
    float _e22 = vhs.y;
    return _e16 / ((0.00001 + _e18) + _e22);
}

float rcd_vh(
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::float2 _e1 = rcd_vh_taps(-1, cfa_tex, ipos, P);
    metal::float2 _e3 = rcd_vh_taps(0, cfa_tex, ipos, P);
    metal::float2 _e5 = rcd_vh_taps(1, cfa_tex, ipos, P);
    float _e6 = rcd_vh_from(_e1, _e3, _e5);
    return _e6;
}

int naga_neg(int val) {
    return as_type<int>(-as_type<uint>(val));
}

metal::float2 rcd_pq_taps(
    int i_1,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    float _e5 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-3) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e10 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-1) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e16 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(1) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e22 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(3) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e28 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-2) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e33 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(2) + as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e38 = cfa(i_1, i_1, cfa_tex, ipos, P);
    float _e46 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-3) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e51 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-1) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e57 = cfa(as_type<int>(as_type<uint>(-1) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(1) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e63 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(3) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e69 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(-2) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e74 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(i_1)), as_type<int>(as_type<uint>(2) - as_type<uint>(i_1)), cfa_tex, ipos, P);
    float _e80 = cfa(i_1, naga_neg(i_1), cfa_tex, ipos, P);
    return metal::float2(((((_e5 - _e10) - _e16) + _e22) - (3.0 * (_e28 + _e33))) + (6.0 * _e38), ((((_e46 - _e51) - _e57) + _e63) - (3.0 * (_e69 + _e74))) + (6.0 * _e80));
}

float rcd_pq_from(
    metal::float2 a_2,
    metal::float2 b_2,
    metal::float2 c_4
) {
    metal::float2 pqs = metal::float2(0.00001);
    metal::float2 _e6 = pqs;
    pqs = _e6 + a_2;
    metal::float2 _e8 = pqs;
    pqs = _e8 + b_2;
    metal::float2 _e10 = pqs;
    pqs = _e10 + c_4;
    metal::float2 _e12 = pqs;
    metal::float2 _e13 = pqs;
    pqs = _e12 * _e13;
    float _e16 = pqs.x;
    float _e18 = pqs.x;
    float _e20 = pqs.y;
    return _e16 / (_e18 + _e20);
}

float rcd_pq(
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    metal::float2 _e1 = rcd_pq_taps(-1, cfa_tex, ipos, P);
    metal::float2 _e3 = rcd_pq_taps(0, cfa_tex, ipos, P);
    metal::float2 _e5 = rcd_pq_taps(1, cfa_tex, ipos, P);
    float _e6 = rcd_pq_from(_e1, _e3, _e5);
    return _e6;
}

float rcd_lp(
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos,
    constant IngestParams& P
) {
    float lp = 0.0;
    int j = -1;
    int i_2 = {};
    type_13 w = type_13 {{0.5, 1.0, 0.5}};
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            int _e35 = j;
            j = as_type<int>(as_type<uint>(_e35) + as_type<uint>(1));
        }
        loop_init = false;
        int _e8 = j;
        if (_e8 <= 1) {
        } else {
            break;
        }
        {
            i_2 = -1;
            bool loop_init_1 = true;
            while(true) {
                if (!loop_init_1) {
                    int _e32 = i_2;
                    i_2 = as_type<int>(as_type<uint>(_e32) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e13 = i_2;
                if (_e13 <= 1) {
                } else {
                    break;
                }
                {
                    float _e16 = lp;
                    int _e17 = j;
                    int _e21 = i_2;
                    int _e26 = i_2;
                    int _e27 = j;
                    float _e28 = cfa(_e26, _e27, cfa_tex, ipos, P);
                    lp = _e16 + ((w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e17) + as_type<uint>(1))), 2u)] * w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e21) + as_type<uint>(1))), 2u)]) * _e28);
                }
            }
        }
    }
    float _e37 = lp;
    return metal::max(0.000001, _e37);
}

struct rcd_convInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_conv(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::write> vh_out [[texture(1)]]
, metal::texture2d<float, metal::access::write> pq_out [[texture(2)]]
, metal::texture2d<float, metal::access::write> lp_out [[texture(3)]]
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
    float _e24 = rcd_vh(cfa_tex, ipos, P);
    vh_out.write(metal::float4(_e24, 0.0, 0.0, 0.0), metal::uint2(_e23));
    int _e31 = ipos.x;
    int _e34 = ipos.y;
    if ((as_type<int>(as_type<uint>(_e31) + as_type<uint>(_e34)) & 1) == 0) {
        metal::int2 _e42 = ipos;
        float _e43 = rcd_pq(cfa_tex, ipos, P);
        pq_out.write(metal::float4(_e43, 0.0, 0.0, 0.0), metal::uint2(_e42));
        metal::int2 _e50 = ipos;
        float _e51 = rcd_lp(cfa_tex, ipos, P);
        lp_out.write(metal::float4(_e51, 0.0, 0.0, 0.0), metal::uint2(_e50));
        return;
    } else {
        metal::int2 _e58 = ipos;
        pq_out.write(metal::float4(0.0), metal::uint2(_e58));
        metal::int2 _e63 = ipos;
        lp_out.write(metal::float4(0.0), metal::uint2(_e63));
        return;
    }
}
