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
struct type_12 {
    float inner[9];
};
struct type_13 {
    uint inner[9];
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
    type_12 c_1 = {};
    type_13 ch = type_13 {{1u, 0u, 1u, 2u, 1u, 2u, 1u, 0u, 1u}};
    metal::float3 sum_1 = metal::float3(0.0);
    metal::float3 n_1 = metal::float3(0.0);
    metal::float3 top_1 = metal::float3(0.0);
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
        c_1 = type_12 {{_e25, _e30, _e35, _e40, _e45, _e50, _e55, _e60, _e65}};
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                int _e118 = i;
                i = as_type<int>(as_type<uint>(_e118) + as_type<uint>(1));
            }
            loop_init = false;
            int _e90 = i;
            if (_e90 < 9) {
            } else {
                break;
            }
            {
                int _e93 = i;
                uint k_2 = ch.inner[metal::min(unsigned(_e93), 8u)];
                float _e98 = top_1[metal::min(unsigned(k_2), 2u)];
                int _e99 = i;
                float _e101 = c_1.inner[metal::min(unsigned(_e99), 8u)];
                top_1[metal::min(unsigned(k_2), 2u)] = metal::max(_e98, _e101);
                int _e103 = i;
                float _e105 = c_1.inner[metal::min(unsigned(_e103), 8u)];
                if (_e105 < softw) {
                    float _e108 = sum_1[metal::min(unsigned(k_2), 2u)];
                    int _e109 = i;
                    float _e111 = c_1.inner[metal::min(unsigned(_e109), 8u)];
                    sum_1[metal::min(unsigned(k_2), 2u)] = _e108 + _e111;
                    float _e114 = n_1[metal::min(unsigned(k_2), 2u)];
                    n_1[metal::min(unsigned(k_2), 2u)] = _e114 + 1.0;
                }
            }
        }
        float _e121 = top_1.x;
        float _e123 = top_1.y;
        float _e125 = top_1.z;
        if (metal::max(_e121, metal::max(_e123, _e125)) > softw) {
            metal::float3 _e129 = upsm;
            metal::float3 _e130 = sum_1;
            metal::float3 _e131 = n_1;
            metal::float3 _e132 = top_1;
            metal::float3 _e133 = wb_2;
            metal::float3 _e134 = hilite_fill(_e129, _e130, _e131, _e132, _e133, clip_1);
            bool loop_init_1 = true;
            while(true) {
                if (!loop_init_1) {
                    int _e159 = i_1;
                    i_1 = as_type<int>(as_type<uint>(_e159) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e137 = i_1;
                if (_e137 < 9) {
                } else {
                    break;
                }
                {
                    int _e140 = i_1;
                    int _e142 = i_1;
                    float _e144 = c_1.inner[metal::min(unsigned(_e142), 8u)];
                    int _e145 = i_1;
                    uint _e147 = ch.inner[metal::min(unsigned(_e145), 8u)];
                    int _e149 = i_1;
                    float _e151 = c_1.inner[metal::min(unsigned(_e149), 8u)];
                    int _e153 = i_1;
                    float _e155 = c_1.inner[metal::min(unsigned(_e153), 8u)];
                    c_1.inner[metal::min(unsigned(_e140), 8u)] = metal::mix(_e144, metal::max(_e134[metal::min(unsigned(_e147), 2u)], _e151), metal::smoothstep(softw, clip_1, _e155));
                }
            }
        }
        float _e162 = c_1.inner[0];
        put(o, _e162, dst);
        float _e168 = c_1.inner[1];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), _e168, dst);
        float _e174 = c_1.inner[2];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), _e174, dst);
        float _e180 = c_1.inner[3];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), _e180, dst);
        float _e186 = c_1.inner[4];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), _e186, dst);
        float _e192 = c_1.inner[5];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), _e192, dst);
        float _e198 = c_1.inner[6];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), _e198, dst);
        float _e204 = c_1.inner[7];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), _e204, dst);
        float _e210 = c_1.inner[8];
        put(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), _e210, dst);
        return;
    } else {
        metal::int2 o_1 = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(ipos));
        float _e217 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), cfa, P);
        float _e222 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), cfa, P);
        float _e227 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), cfa, P);
        float _e228 = at(o_1, cfa, P);
        c_2 = metal::float4(_e217, _e222, _e227, _e228);
        float _e232 = c_2.x;
        float _e234 = c_2.y;
        float _e237 = c_2.z;
        float _e239 = c_2.w;
        float maxrgb = metal::max(metal::max(_e232, _e234), metal::max(_e237, _e239));
        if (maxrgb > softw) {
            metal::float4 _e247 = c_2;
            metal::float4 m_1 = metal::select(metal::float4(0.0), metal::float4(1.0), _e247 < metal::float4(softw));
            float _e252 = c_2.w;
            float _e256 = c_2.x;
            float _e260 = c_2.z;
            float _e265 = c_2.y;
            metal::float3 sum_2 = metal::float3(_e252 * m_1.w, (_e256 * m_1.x) + (_e260 * m_1.z), _e265 * m_1.y);
            metal::float3 n_2 = metal::float3(m_1.w, m_1.x + m_1.z, m_1.y);
            float _e276 = c_2.w;
            float _e278 = c_2.x;
            float _e280 = c_2.z;
            float _e283 = c_2.y;
            metal::float3 top_2 = metal::float3(_e276, metal::max(_e278, _e280), _e283);
            metal::float3 _e285 = upsm;
            metal::float3 _e286 = wb_2;
            metal::float3 _e287 = hilite_fill(_e285, sum_2, n_2, top_2, _e286, clip_1);
            metal::float4 _e290 = c_2;
            metal::float4 t_2 = metal::smoothstep(metal::float4(softw), metal::float4(clip_1), _e290);
            metal::float4 _e292 = c_2;
            metal::float4 _e298 = c_2;
            c_2 = metal::mix(_e292, metal::max(metal::float4(_e287.y, _e287.z, _e287.y, _e287.x), _e298), t_2);
        }
        float _e302 = c_2.w;
        put(o_1, _e302, dst);
        float _e308 = c_2.z;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), _e308, dst);
        float _e314 = c_2.x;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), _e314, dst);
        float _e320 = c_2.y;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), _e320, dst);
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
