// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/rcd_conv_tile.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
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
// ---- ingest/rcd_conv_tile.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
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
struct type_11 {
    float inner[960];
};
struct type_12 {
    float inner[3];
};
struct type_16 {
    metal::float2 inner[612];
};
struct type_17 {
    metal::float2 inner[306];
};
struct type_19 {
    float inner[4];
};

metal::uint2 pattern_slot(
    metal::uint2 p
) {
    uint i_5 = ((p.y % 6u) * 6u) + (p.x % 6u);
    return metal::uint2(i_5 / 4u, i_5 % 4u);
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
    bool local = {};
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
        local = _e71 > 0.0;
    } else {
        local = false;
    }
    bool _e75 = local;
    if (_e75) {
        uint _e76 = c;
        k_1[metal::min(unsigned(_e76), 2u)] = 1.0;
        metal::float3 _e79 = t_1;
        metal::float3 _e80 = k_1;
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
    bool local_1 = {};
    bool local_2 = {};
    bool local_3 = {};
    if (!((a >= clip_1))) {
        local_1 = b >= clip_1;
    } else {
        local_1 = true;
    }
    bool _e11 = local_1;
    if (!(_e11)) {
        local_2 = c_2 >= clip_1;
    } else {
        local_2 = true;
    }
    bool _e17 = local_2;
    if (!(_e17)) {
        local_3 = d >= clip_1;
    } else {
        local_3 = true;
    }
    bool _e23 = local_3;
    return _e23 ? 1.0 : 0.0;
}

float cfa(
    int x,
    int y,
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    metal::int2 _e3 = ipos;
    metal::int2 _e7 = conv_corner;
    metal::int2 l = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x, y)))) - as_type<metal::uint2>(_e7));
    float _e16 = conv_cfa.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l.y) * as_type<uint>(40))) + as_type<uint>(l.x))), 959u)];
    return _e16;
}

metal::float2 rcd_vh_taps(
    int i_2,
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    float _e2 = cfa(i_2, -3, ipos, conv_corner, conv_cfa);
    float _e4 = cfa(i_2, -2, ipos, conv_corner, conv_cfa);
    float _e9 = cfa(i_2, -1, ipos, conv_corner, conv_cfa);
    float _e12 = cfa(i_2, 0, ipos, conv_corner, conv_cfa);
    float _e17 = cfa(i_2, 1, ipos, conv_corner, conv_cfa);
    float _e20 = cfa(i_2, 2, ipos, conv_corner, conv_cfa);
    float _e25 = cfa(i_2, 3, ipos, conv_corner, conv_cfa);
    float _e28 = cfa(-3, i_2, ipos, conv_corner, conv_cfa);
    float _e30 = cfa(-2, i_2, ipos, conv_corner, conv_cfa);
    float _e35 = cfa(-1, i_2, ipos, conv_corner, conv_cfa);
    float _e38 = cfa(0, i_2, ipos, conv_corner, conv_cfa);
    float _e43 = cfa(1, i_2, ipos, conv_corner, conv_cfa);
    float _e46 = cfa(2, i_2, ipos, conv_corner, conv_cfa);
    float _e51 = cfa(3, i_2, ipos, conv_corner, conv_cfa);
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
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    metal::float2 _e1 = rcd_vh_taps(-1, ipos, conv_corner, conv_cfa);
    metal::float2 _e3 = rcd_vh_taps(0, ipos, conv_corner, conv_cfa);
    metal::float2 _e5 = rcd_vh_taps(1, ipos, conv_corner, conv_cfa);
    float _e6 = rcd_vh_from(_e1, _e3, _e5);
    return _e6;
}

int naga_neg(int val) {
    return as_type<int>(-as_type<uint>(val));
}

metal::float2 rcd_pq_taps(
    int i_3,
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    float _e5 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-3) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e10 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-1) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e16 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(1) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e22 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(3) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e28 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-2) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e33 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(2) + as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e38 = cfa(i_3, i_3, ipos, conv_corner, conv_cfa);
    float _e46 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-3) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e51 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-1) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e57 = cfa(as_type<int>(as_type<uint>(-1) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(1) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e63 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(3) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e69 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(-2) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e74 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(i_3)), as_type<int>(as_type<uint>(2) - as_type<uint>(i_3)), ipos, conv_corner, conv_cfa);
    float _e80 = cfa(i_3, naga_neg(i_3), ipos, conv_corner, conv_cfa);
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
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    metal::float2 _e1 = rcd_pq_taps(-1, ipos, conv_corner, conv_cfa);
    metal::float2 _e3 = rcd_pq_taps(0, ipos, conv_corner, conv_cfa);
    metal::float2 _e5 = rcd_pq_taps(1, ipos, conv_corner, conv_cfa);
    float _e6 = rcd_pq_from(_e1, _e3, _e5);
    return _e6;
}

float rcd_lp(
    thread metal::int2& ipos,
    thread metal::int2& conv_corner,
    threadgroup type_11& conv_cfa
) {
    float lp = 0.0;
    int j = -1;
    int i_4 = {};
    type_12 w = type_12 {{0.5, 1.0, 0.5}};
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
            i_4 = -1;
            bool loop_init_1 = true;
            while(true) {
                if (!loop_init_1) {
                    int _e32 = i_4;
                    i_4 = as_type<int>(as_type<uint>(_e32) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e13 = i_4;
                if (_e13 <= 1) {
                } else {
                    break;
                }
                {
                    float _e16 = lp;
                    int _e17 = j;
                    int _e21 = i_4;
                    int _e26 = i_4;
                    int _e27 = j;
                    float _e28 = cfa(_e26, _e27, ipos, conv_corner, conv_cfa);
                    lp = _e16 + ((w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e17) + as_type<uint>(1))), 2u)] * w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e21) + as_type<uint>(1))), 2u)]) * _e28);
                }
            }
        }
    }
    float _e37 = lp;
    return metal::max(0.000001, _e37);
}

metal::float2 vh_taps(
    metal::int2 q_1,
    metal::int2 o,
    threadgroup type_16& conv_vh_taps
) {
    metal::int2 l_1 = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(q_1) - as_type<metal::uint2>(o))) + as_type<metal::uint2>(metal::int2(1)));
    metal::float2 _e13 = conv_vh_taps.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l_1.y) * as_type<uint>(34))) + as_type<uint>(l_1.x))), 611u)];
    return _e13;
}

metal::float2 pq_taps(
    metal::int2 q_2,
    metal::int2 o_1,
    threadgroup type_17& conv_pq_taps
) {
    metal::int2 l_2 = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(q_2) - as_type<metal::uint2>(o_1))) + as_type<metal::uint2>(metal::int2(1)));
    metal::float2 _e15 = conv_pq_taps.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l_2.y) * as_type<uint>(17))) + as_type<uint>(l_2.x / 2))), 305u)];
    return _e15;
}

float tile_vh(
    metal::int2 q_3,
    metal::int2 o_2,
    threadgroup type_16& conv_vh_taps
) {
    metal::float2 _e6 = vh_taps(as_type<metal::int2>(as_type<metal::uint2>(q_3) + as_type<metal::uint2>(metal::int2(-1, 0))), o_2, conv_vh_taps);
    metal::float2 _e12 = vh_taps(as_type<metal::int2>(as_type<metal::uint2>(q_3) + as_type<metal::uint2>(metal::int2(0, -1))), o_2, conv_vh_taps);
    metal::float2 _e15 = vh_taps(q_3, o_2, conv_vh_taps);
    metal::float2 _e20 = vh_taps(as_type<metal::int2>(as_type<metal::uint2>(q_3) + as_type<metal::uint2>(metal::int2(1, 0))), o_2, conv_vh_taps);
    metal::float2 _e26 = vh_taps(as_type<metal::int2>(as_type<metal::uint2>(q_3) + as_type<metal::uint2>(metal::int2(0, 1))), o_2, conv_vh_taps);
    float _e29 = rcd_vh_from(metal::float2(_e6.x, _e12.y), _e15, metal::float2(_e20.x, _e26.y));
    return _e29;
}

float tile_pq(
    metal::int2 q_4,
    metal::int2 o_3,
    threadgroup type_17& conv_pq_taps
) {
    metal::float2 _e6 = pq_taps(as_type<metal::int2>(as_type<metal::uint2>(q_4) + as_type<metal::uint2>(metal::int2(-1, -1))), o_3, conv_pq_taps);
    metal::float2 _e12 = pq_taps(as_type<metal::int2>(as_type<metal::uint2>(q_4) + as_type<metal::uint2>(metal::int2(-1, 1))), o_3, conv_pq_taps);
    metal::float2 _e15 = pq_taps(q_4, o_3, conv_pq_taps);
    metal::float2 _e20 = pq_taps(as_type<metal::int2>(as_type<metal::uint2>(q_4) + as_type<metal::uint2>(metal::int2(1, 1))), o_3, conv_pq_taps);
    metal::float2 _e26 = pq_taps(as_type<metal::int2>(as_type<metal::uint2>(q_4) + as_type<metal::uint2>(metal::int2(1, -1))), o_3, conv_pq_taps);
    float _e29 = rcd_pq_from(metal::float2(_e6.x, _e12.y), _e15, metal::float2(_e20.x, _e26.y));
    return _e29;
}

struct rcd_conv_tileInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_conv_tile(
  metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::uint3 lid [[thread_position_in_threadgroup]]
, uint index [[thread_index_in_threadgroup]]
, threadgroup type_11& conv_cfa
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::write> vh_out [[texture(1)]]
, metal::texture2d<float, metal::access::write> pqlp_out [[texture(2)]]
, threadgroup type_16& conv_vh_taps
, threadgroup type_17& conv_pq_taps
) {
    metal::int2 ipos = {};
    metal::int2 conv_corner = {};
    type_19 sample = {};
    int r = 0;
    int r_1 = 0;
    int i = {};
    int i_1 = {};
    metal::int2 o_4 = as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(tile.xy)) * as_type<metal::uint2>(metal::int2(32, 16)));
    conv_corner = as_type<metal::int2>(as_type<metal::uint2>(o_4) - as_type<metal::uint2>(metal::int2(4)));
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            int _e45 = r;
            r = as_type<int>(as_type<uint>(_e45) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e16 = r;
        if (_e16 < 4) {
        } else {
            break;
        }
        {
            int _e20 = r;
            int i_6 = metal::min(as_type<int>(as_type<uint>(static_cast<int>(index)) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e20)))), 959);
            int _e26 = r;
            metal::int2 _e30 = conv_corner;
            metal::uint2 _e39 = P.in_size;
            metal::int2 _e40 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e30) + as_type<metal::uint2>(metal::int2(i_6 % 40, i_6 / 40))), _e39);
            uint clamped_lod_e42 = metal::min(uint(0), cfa_tex.get_num_mip_levels() - 1);
            metal::float4 _e42 = cfa_tex.read(metal::min(metal::uint2(_e40), metal::uint2(cfa_tex.get_width(clamped_lod_e42), cfa_tex.get_height(clamped_lod_e42)) - 1), clamped_lod_e42);
            sample.inner[metal::min(unsigned(_e26), 3u)] = _e42.x;
        }
    }
    bool loop_init_3 = true;
    while(true) {
        if (!loop_init_3) {
            int _e65 = r_1;
            r_1 = as_type<int>(as_type<uint>(_e65) + as_type<uint>(1));
        }
        loop_init_3 = false;
        int _e49 = r_1;
        if (_e49 < 4) {
        } else {
            break;
        }
        {
            int _e53 = r_1;
            int i_7 = as_type<int>(as_type<uint>(static_cast<int>(index)) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e53))));
            if (i_7 < 960) {
                int _e61 = r_1;
                float _e63 = sample.inner[metal::min(unsigned(_e61), 3u)];
                conv_cfa.inner[metal::min(unsigned(i_7), 959u)] = _e63;
            }
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    i = static_cast<int>(index);
    bool loop_init_4 = true;
    while(true) {
        if (!loop_init_4) {
            int _e89 = i;
            i = as_type<int>(as_type<uint>(_e89) + as_type<uint>(256));
        }
        loop_init_4 = false;
        int _e69 = i;
        if (_e69 < 612) {
        } else {
            break;
        }
        {
            int _e76 = i;
            int _e79 = i;
            ipos = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(o_4) - as_type<metal::uint2>(metal::int2(1)))) + as_type<metal::uint2>(metal::int2(_e76 % 34, _e79 / 34)));
            int _e85 = i;
            metal::float2 _e88 = rcd_vh_taps(0, ipos, conv_corner, conv_cfa);
            conv_vh_taps.inner[metal::min(unsigned(_e85), 611u)] = _e88;
        }
    }
    i_1 = static_cast<int>(index);
    bool loop_init_5 = true;
    while(true) {
        if (!loop_init_5) {
            int _e127 = i_1;
            i_1 = as_type<int>(as_type<uint>(_e127) + as_type<uint>(256));
        }
        loop_init_5 = false;
        int _e94 = i_1;
        if (_e94 < 306) {
        } else {
            break;
        }
        {
            int _e100 = i_1;
            int y_1 = as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(o_4.y) - as_type<uint>(1))) + as_type<uint>(_e100 / 17));
            int _e108 = i_1;
            ipos = metal::int2(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(o_4.x) - as_type<uint>(1))) + as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e108 % 17))))) + as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(o_4.x) - as_type<uint>(1))) + as_type<uint>(y_1)) & 1)), y_1);
            int _e123 = i_1;
            metal::float2 _e126 = rcd_pq_taps(0, ipos, conv_corner, conv_cfa);
            conv_pq_taps.inner[metal::min(unsigned(_e123), 305u)] = _e126;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    metal::int2 a_4 = as_type<metal::int2>(as_type<metal::uint2>(o_4) + as_type<metal::uint2>(metal::int2(as_type<int>(as_type<uint>(2) * as_type<uint>(static_cast<int>(lid.x))), static_cast<int>(lid.y))));
    metal::int2 rb = as_type<metal::int2>(as_type<metal::uint2>(a_4) + as_type<metal::uint2>(metal::int2(a_4.y & 1, 0)));
    metal::int2 g = as_type<metal::int2>(as_type<metal::uint2>(a_4) + as_type<metal::uint2>(metal::int2(as_type<int>(as_type<uint>(1) - as_type<uint>(a_4.y & 1)), 0)));
    float _e152 = tile_vh(rb, o_4, conv_vh_taps);
    float _e153 = tile_pq(rb, o_4, conv_pq_taps);
    ipos = rb;
    float _e155 = rcd_lp(ipos, conv_corner, conv_cfa);
    float _e156 = tile_vh(g, o_4, conv_vh_taps);
    metal::uint2 _e159 = P.out_size;
    metal::int2 size_1 = static_cast<metal::int2>(_e159);
    if (metal::all(rb < size_1)) {
        vh_out.write(metal::float4(_e152, 0.0, 0.0, 0.0), metal::uint2(rb));
        metal::int2 _e169 = rcd_rb_texel(rb);
        pqlp_out.write(metal::float4(_e153, _e155, 0.0, 0.0), metal::uint2(_e169));
    }
    if (metal::all(g < size_1)) {
        vh_out.write(metal::float4(_e156, 0.0, 0.0, 0.0), metal::uint2(g));
        return;
    } else {
        return;
    }
}
