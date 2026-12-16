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
// ---- ingest/hilite_writeback.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/doub.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
struct type_15 {
    float inner[3];
};

metal::uint2 pattern_slot(
    metal::uint2 p
) {
    uint i_2 = ((p.y % 6u) * 6u) + (p.x % 6u);
    return metal::uint2(i_2 / 4u, i_2 % 4u);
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
    metal::float3 v_1 = sum / metal::max(n, metal::float3(1.0));
    k_1 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top, v_1, got) * wb;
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

float at(
    metal::int2 p_2,
    metal::texture2d<float, metal::access::sample> cfa,
    constant IngestParams& P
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

void hilite_writeback(
    metal::int2 ipos,
    metal::float3 estimate,
    uint sensor,
    float clip_1,
    metal::float3 wb_in,
    metal::texture2d<float, metal::access::sample> cfa,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::write> dst
) {
    metal::float3 upsm = {};
    metal::float3 wb_2 = {};
    type_13 c_1 = {};
    type_14 ch = type_14 {{1u, 0u, 1u, 2u, 1u, 2u, 1u, 0u, 1u}};
    type_15 sum_1 = type_15 {{0.0, 0.0, 0.0}};
    type_15 n_1 = type_15 {{0.0, 0.0, 0.0}};
    type_15 top_1 = type_15 {{0.0, 0.0, 0.0}};
    int i = 0;
    int i_1 = 0;
    metal::float4 c_2 = {};
    upsm = estimate;
    float softw = 0.97 * clip_1;
    metal::float3 _e8 = hilite_wb(wb_in);
    wb_2 = _e8;
    if (sensor == 1u) {
        if ((as_type<int>(as_type<uint>(ipos.x) + as_type<uint>(ipos.y)) & 1) == 0) {
            metal::float3 _e19 = upsm;
            upsm = _e19.zyx;
            metal::float3 _e21 = wb_2;
            wb_2 = _e21.zyx;
        }
        metal::int2 o = as_type<metal::int2>(as_type<uint>(3) * as_type<metal::uint2>(ipos));
        float _e25 = at(o, cfa, P);
        float _e30 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), cfa, P);
        float _e35 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), cfa, P);
        float _e40 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), cfa, P);
        float _e45 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), cfa, P);
        float _e50 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), cfa, P);
        float _e55 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), cfa, P);
        float _e60 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), cfa, P);
        float _e65 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), cfa, P);
        c_1 = type_13 {{_e25, _e30, _e35, _e40, _e45, _e50, _e55, _e60, _e65}};
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                int _e124 = i;
                i = as_type<int>(as_type<uint>(_e124) + as_type<uint>(1));
            }
            loop_init = false;
            int _e96 = i;
            if (_e96 < 9) {
            } else {
                break;
            }
            {
                int _e99 = i;
                uint k_2 = ch.inner[metal::min(unsigned(_e99), 8u)];
                float _e104 = top_1.inner[metal::min(unsigned(k_2), 2u)];
                int _e105 = i;
                float _e107 = c_1.inner[metal::min(unsigned(_e105), 8u)];
                top_1.inner[metal::min(unsigned(k_2), 2u)] = metal::max(_e104, _e107);
                int _e109 = i;
                float _e111 = c_1.inner[metal::min(unsigned(_e109), 8u)];
                if (_e111 < softw) {
                    float _e114 = sum_1.inner[metal::min(unsigned(k_2), 2u)];
                    int _e115 = i;
                    float _e117 = c_1.inner[metal::min(unsigned(_e115), 8u)];
                    sum_1.inner[metal::min(unsigned(k_2), 2u)] = _e114 + _e117;
                    float _e120 = n_1.inner[metal::min(unsigned(k_2), 2u)];
                    n_1.inner[metal::min(unsigned(k_2), 2u)] = _e120 + 1.0;
                }
            }
        }
        float _e127 = top_1.inner[0];
        float _e129 = top_1.inner[1];
        float _e131 = top_1.inner[2];
        if (metal::max(_e127, metal::max(_e129, _e131)) > softw) {
            metal::float3 _e135 = upsm;
            float _e137 = sum_1.inner[0];
            float _e139 = sum_1.inner[1];
            float _e141 = sum_1.inner[2];
            float _e144 = n_1.inner[0];
            float _e146 = n_1.inner[1];
            float _e148 = n_1.inner[2];
            float _e151 = top_1.inner[0];
            float _e153 = top_1.inner[1];
            float _e155 = top_1.inner[2];
            metal::float3 _e157 = wb_2;
            metal::float3 _e158 = hilite_fill(_e135, metal::float3(_e137, _e139, _e141), metal::float3(_e144, _e146, _e148), metal::float3(_e151, _e153, _e155), _e157, clip_1);
            bool loop_init_1 = true;
            while(true) {
                if (!loop_init_1) {
                    int _e183 = i_1;
                    i_1 = as_type<int>(as_type<uint>(_e183) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e161 = i_1;
                if (_e161 < 9) {
                } else {
                    break;
                }
                {
                    int _e164 = i_1;
                    int _e166 = i_1;
                    float _e168 = c_1.inner[metal::min(unsigned(_e166), 8u)];
                    int _e169 = i_1;
                    uint _e171 = ch.inner[metal::min(unsigned(_e169), 8u)];
                    int _e173 = i_1;
                    float _e175 = c_1.inner[metal::min(unsigned(_e173), 8u)];
                    int _e177 = i_1;
                    float _e179 = c_1.inner[metal::min(unsigned(_e177), 8u)];
                    c_1.inner[metal::min(unsigned(_e164), 8u)] = metal::mix(_e168, metal::max(_e158[metal::min(unsigned(_e171), 2u)], _e175), metal::smoothstep(softw, clip_1, _e179));
                }
            }
        }
        float _e186 = c_1.inner[0];
        put(o, _e186, dst);
        float _e192 = c_1.inner[1];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), _e192, dst);
        float _e198 = c_1.inner[2];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), _e198, dst);
        float _e204 = c_1.inner[3];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), _e204, dst);
        float _e210 = c_1.inner[4];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), _e210, dst);
        float _e216 = c_1.inner[5];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), _e216, dst);
        float _e222 = c_1.inner[6];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), _e222, dst);
        float _e228 = c_1.inner[7];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), _e228, dst);
        float _e234 = c_1.inner[8];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), _e234, dst);
        return;
    } else {
        metal::int2 o_1 = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(ipos));
        float _e241 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), cfa, P);
        float _e246 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), cfa, P);
        float _e251 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), cfa, P);
        float _e252 = at(o_1, cfa, P);
        c_2 = metal::float4(_e241, _e246, _e251, _e252);
        float _e256 = c_2.x;
        float _e258 = c_2.y;
        float _e261 = c_2.z;
        float _e263 = c_2.w;
        float maxrgb = metal::max(metal::max(_e256, _e258), metal::max(_e261, _e263));
        if (maxrgb > softw) {
            metal::float4 _e271 = c_2;
            metal::float4 m_1 = metal::select(metal::float4(0.0), metal::float4(1.0), _e271 < metal::float4(softw));
            float _e276 = c_2.w;
            float _e280 = c_2.x;
            float _e284 = c_2.z;
            float _e289 = c_2.y;
            metal::float3 sum_2 = metal::float3(_e276 * m_1.w, (_e280 * m_1.x) + (_e284 * m_1.z), _e289 * m_1.y);
            metal::float3 n_2 = metal::float3(m_1.w, m_1.x + m_1.z, m_1.y);
            float _e300 = c_2.w;
            float _e302 = c_2.x;
            float _e304 = c_2.z;
            float _e307 = c_2.y;
            metal::float3 top_2 = metal::float3(_e300, metal::max(_e302, _e304), _e307);
            metal::float3 _e309 = upsm;
            metal::float3 _e310 = wb_2;
            metal::float3 _e311 = hilite_fill(_e309, sum_2, n_2, top_2, _e310, clip_1);
            metal::float4 _e314 = c_2;
            metal::float4 t_2 = metal::smoothstep(metal::float4(softw), metal::float4(clip_1), _e314);
            metal::float4 _e316 = c_2;
            metal::float4 _e322 = c_2;
            c_2 = metal::mix(_e316, metal::max(metal::float4(_e311.y, _e311.z, _e311.y, _e311.x), _e322), t_2);
        }
        float _e326 = c_2.w;
        put(o_1, _e326, dst);
        float _e332 = c_2.z;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), _e332, dst);
        float _e338 = c_2.x;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), _e338, dst);
        float _e344 = c_2.y;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), _e344, dst);
        return;
    }
}

struct hilite_doubInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_doub(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> cfa [[texture(0)]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(2)]]
, metal::texture2d<float, metal::access::sample> coarse [[texture(1)]]
) {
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
    metal::int2 ipos_1 = static_cast<metal::int2>(id.xy);
    uint clamped_lod_e22 = metal::min(uint(0), coarse.get_num_mip_levels() - 1);
    metal::float4 _e22 = coarse.read(metal::min(metal::uint2(ipos_1), metal::uint2(coarse.get_width(clamped_lod_e22), coarse.get_height(clamped_lod_e22)) - 1), clamped_lod_e22);
    uint _e26 = P.sensor;
    float _e29 = P.clip;
    metal::float4 _e32 = P.wb;
    hilite_writeback(ipos_1, _e22.xyz, _e26, _e29, _e32.xyz, cfa, P, dst);
    return;
}
