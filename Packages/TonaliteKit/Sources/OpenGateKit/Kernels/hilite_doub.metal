// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/hilite_doub.wgsl` and the files it requires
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
// ---- ingest/hilite_doub.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/doub.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
    float inner[9];
};
struct type_14 {
    uint inner[9];
};

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

uint naga_div(uint lhs, uint rhs) {
    return lhs / metal::select(rhs, 1u, rhs == 0u);
}

uint colour_at(
    metal::uint2 p,
    type_5 pattern
) {
    uint i_2 = (naga_mod(p.y, 6u) * 6u) + naga_mod(p.x, 6u);
    return pattern.inner[metal::min(unsigned(naga_div(i_2, 4u)), 8u)][metal::min(unsigned(naga_mod(i_2, 4u)), 3u)];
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
    float x = metal::clamp(m, 0.0, 1.0);
    float x2_ = x * x;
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
    float a = metal::clamp((metal::dot(kn * du, dt) + ((e * e) * a0_)) / (metal::dot(kn * du, du) + (e * e)), 0.0, 1.0);
    float b = mt - (a * mu);
    if (b < 0.0) {
        return metal::float2(metal::min(metal::dot(kn * u, t) / metal::max(metal::dot(kn * u, u), 0.000000001), 1.0), 0.0);
    }
    return metal::float2(a, b);
}

metal::float3 hilite_fill(
    metal::float3 u_1,
    metal::float3 sum_1,
    metal::float3 n_1,
    metal::float3 top_1,
    metal::float3 wb_1,
    float clip
) {
    metal::float3 k_1 = {};
    metal::float3 t_1 = {};
    metal::float3 est = {};
    metal::float3 short_ = {};
    uint c_2 = 0u;
    bool local_1 = {};
    metal::float3 uw = u_1 * wb_1;
    float umax = metal::max(uw.x, metal::max(uw.y, uw.z));
    if (!((umax > 0.000001))) {
        return metal::float3(0.0);
    }
    metal::bool3 got = n_1 > metal::float3(0.0);
    metal::float3 v_1 = sum_1 / metal::max(n_1, metal::float3(1.0));
    k_1 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top_1, v_1, got) * wb_1;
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
    return metal::min(_e107 / wb_1, metal::float3(16.0 * clip));
}

metal::float3 hilite_wb(
    metal::float3 wb_2
) {
    if (!((metal::dot(wb_2, wb_2) > 0.001))) {
        return metal::float3(1.0);
    }
    return wb_2;
}

float at(
    metal::int2 p_2,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa
) {
    metal::uint2 _e4 = P.in_size;
    metal::int2 _e5 = clamp_px(p_2, _e4);
    uint clamped_lod_e7 = metal::min(uint(0), cfa.get_num_mip_levels() - 1);
    metal::float4 _e7 = cfa.read(metal::min(metal::uint2(_e5), metal::uint2(cfa.get_width(clamped_lod_e7), cfa.get_height(clamped_lod_e7)) - 1), clamped_lod_e7);
    return _e7.x;
}

void put(
    metal::int2 p_3,
    float v,
    metal::texture2d<float, metal::access::write> dst
) {
    dst.write(metal::float4(v, 0.0, 0.0, 0.0), metal::uint2(p_3));
    return;
}

struct hilite_doubInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_doub(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa [[texture(0)]]
, metal::texture2d<float, metal::access::sample> coarse [[texture(1)]]
, metal::texture2d<float, metal::access::write> dst [[texture(2)]]
) {
    bool local = {};
    metal::float3 upsm = {};
    metal::float3 wb = {};
    type_13 c = {};
    type_14 ch = type_14 {{1u, 0u, 1u, 2u, 1u, 2u, 1u, 0u, 1u}};
    metal::float3 sum = metal::float3(0.0);
    metal::float3 n = metal::float3(0.0);
    metal::float3 top = metal::float3(0.0);
    int i = 0;
    int i_1 = 0;
    metal::float4 c_1 = {};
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
    metal::int2 ipos = static_cast<metal::int2>(id.xy);
    uint clamped_lod_e22 = metal::min(uint(0), coarse.get_num_mip_levels() - 1);
    metal::float4 _e22 = coarse.read(metal::min(metal::uint2(ipos), metal::uint2(coarse.get_width(clamped_lod_e22), coarse.get_height(clamped_lod_e22)) - 1), clamped_lod_e22);
    upsm = _e22.xyz;
    float white = P.clip;
    float softw = 0.97 * white;
    metal::float4 _e32 = P.wb;
    metal::float3 _e34 = hilite_wb(_e32.xyz);
    wb = _e34;
    uint _e38 = P.sensor;
    if (_e38 == 1u) {
        if ((as_type<int>(as_type<uint>(ipos.x) + as_type<uint>(ipos.y)) & 1) == 0) {
            metal::float3 _e48 = upsm;
            upsm = _e48.zyx;
            metal::float3 _e50 = wb;
            wb = _e50.zyx;
        }
        metal::int2 o = as_type<metal::int2>(as_type<uint>(3) * as_type<metal::uint2>(ipos));
        float _e54 = at(o, P, cfa);
        float _e59 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), P, cfa);
        float _e64 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), P, cfa);
        float _e69 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), P, cfa);
        float _e74 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), P, cfa);
        float _e79 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), P, cfa);
        float _e84 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), P, cfa);
        float _e89 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), P, cfa);
        float _e94 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), P, cfa);
        c = type_13 {{_e54, _e59, _e64, _e69, _e74, _e79, _e84, _e89, _e94}};
        uint2 loop_bound = uint2(4294967295u);
        bool loop_init = true;
        while(true) {
            if (metal::all(loop_bound == uint2(0u))) { break; }
            loop_bound -= uint2(loop_bound.y == 0u, 1u);
            if (!loop_init) {
                int _e147 = i;
                i = as_type<int>(as_type<uint>(_e147) + as_type<uint>(1));
            }
            loop_init = false;
            int _e119 = i;
            if (_e119 < 9) {
            } else {
                break;
            }
            {
                int _e122 = i;
                uint k_2 = ch.inner[metal::min(unsigned(_e122), 8u)];
                float _e127 = top[metal::min(unsigned(k_2), 2u)];
                int _e128 = i;
                float _e130 = c.inner[metal::min(unsigned(_e128), 8u)];
                top[metal::min(unsigned(k_2), 2u)] = metal::max(_e127, _e130);
                int _e132 = i;
                float _e134 = c.inner[metal::min(unsigned(_e132), 8u)];
                if (_e134 < softw) {
                    float _e137 = sum[metal::min(unsigned(k_2), 2u)];
                    int _e138 = i;
                    float _e140 = c.inner[metal::min(unsigned(_e138), 8u)];
                    sum[metal::min(unsigned(k_2), 2u)] = _e137 + _e140;
                    float _e143 = n[metal::min(unsigned(k_2), 2u)];
                    n[metal::min(unsigned(k_2), 2u)] = _e143 + 1.0;
                }
            }
        }
        float _e150 = top.x;
        float _e152 = top.y;
        float _e154 = top.z;
        if (metal::max(_e150, metal::max(_e152, _e154)) > softw) {
            metal::float3 _e158 = upsm;
            metal::float3 _e159 = sum;
            metal::float3 _e160 = n;
            metal::float3 _e161 = top;
            metal::float3 _e162 = wb;
            metal::float3 _e163 = hilite_fill(_e158, _e159, _e160, _e161, _e162, white);
            uint2 loop_bound_1 = uint2(4294967295u);
            bool loop_init_1 = true;
            while(true) {
                if (metal::all(loop_bound_1 == uint2(0u))) { break; }
                loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
                if (!loop_init_1) {
                    int _e188 = i_1;
                    i_1 = as_type<int>(as_type<uint>(_e188) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e166 = i_1;
                if (_e166 < 9) {
                } else {
                    break;
                }
                {
                    int _e169 = i_1;
                    int _e171 = i_1;
                    float _e173 = c.inner[metal::min(unsigned(_e171), 8u)];
                    int _e174 = i_1;
                    uint _e176 = ch.inner[metal::min(unsigned(_e174), 8u)];
                    int _e178 = i_1;
                    float _e180 = c.inner[metal::min(unsigned(_e178), 8u)];
                    int _e182 = i_1;
                    float _e184 = c.inner[metal::min(unsigned(_e182), 8u)];
                    c.inner[metal::min(unsigned(_e169), 8u)] = metal::mix(_e173, metal::max(_e163[metal::min(unsigned(_e176), 2u)], _e180), metal::smoothstep(softw, white, _e184));
                }
            }
        }
        float _e191 = c.inner[0];
        put(o, _e191, dst);
        float _e197 = c.inner[1];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), _e197, dst);
        float _e203 = c.inner[2];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), _e203, dst);
        float _e209 = c.inner[3];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), _e209, dst);
        float _e215 = c.inner[4];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), _e215, dst);
        float _e221 = c.inner[5];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), _e221, dst);
        float _e227 = c.inner[6];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), _e227, dst);
        float _e233 = c.inner[7];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), _e233, dst);
        float _e239 = c.inner[8];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), _e239, dst);
        return;
    } else {
        metal::int2 o_1 = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(ipos));
        float _e246 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), P, cfa);
        float _e251 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), P, cfa);
        float _e256 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), P, cfa);
        float _e257 = at(o_1, P, cfa);
        c_1 = metal::float4(_e246, _e251, _e256, _e257);
        float _e261 = c_1.x;
        float _e263 = c_1.y;
        float _e266 = c_1.z;
        float _e268 = c_1.w;
        float maxrgb = metal::max(metal::max(_e261, _e263), metal::max(_e266, _e268));
        if (maxrgb > softw) {
            metal::float4 _e276 = c_1;
            metal::float4 m_1 = metal::select(metal::float4(0.0), metal::float4(1.0), _e276 < metal::float4(softw));
            float _e281 = c_1.w;
            float _e285 = c_1.x;
            float _e289 = c_1.z;
            float _e294 = c_1.y;
            metal::float3 sum_2 = metal::float3(_e281 * m_1.w, (_e285 * m_1.x) + (_e289 * m_1.z), _e294 * m_1.y);
            metal::float3 n_2 = metal::float3(m_1.w, m_1.x + m_1.z, m_1.y);
            float _e305 = c_1.w;
            float _e307 = c_1.x;
            float _e309 = c_1.z;
            float _e312 = c_1.y;
            metal::float3 top_2 = metal::float3(_e305, metal::max(_e307, _e309), _e312);
            metal::float3 _e314 = upsm;
            metal::float3 _e315 = wb;
            metal::float3 _e316 = hilite_fill(_e314, sum_2, n_2, top_2, _e315, white);
            metal::float4 _e319 = c_1;
            metal::float4 t_2 = metal::smoothstep(metal::float4(softw), metal::float4(white), _e319);
            metal::float4 _e321 = c_1;
            metal::float4 _e327 = c_1;
            c_1 = metal::mix(_e321, metal::max(metal::float4(_e316.y, _e316.z, _e316.y, _e316.x), _e327), t_2);
        }
        float _e331 = c_1.w;
        put(o_1, _e331, dst);
        float _e337 = c_1.z;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), _e337, dst);
        float _e343 = c_1.x;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), _e343, dst);
        float _e349 = c_1.y;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), _e349, dst);
        return;
    }
}
