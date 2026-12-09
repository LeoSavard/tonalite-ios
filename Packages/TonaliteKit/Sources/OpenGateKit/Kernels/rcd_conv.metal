// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/rcd_conv.wgsl` and the files it requires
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
// passes (conv → green → red/blue at blue/red → red/blue at green) so no workgroup memory is needed.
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
struct type_14 {
    float inner[3];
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
    uint i_3 = (naga_mod(p.y, 6u) * 6u) + naga_mod(p.x, 6u);
    return pattern.inner[metal::min(unsigned(naga_div(i_3, 4u)), 8u)][metal::min(unsigned(naga_mod(i_3, 4u)), 3u)];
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

float discriminator(
    float c_1,
    float n_1
) {
    return (metal::abs(0.5 - c_1) < metal::abs(0.5 - n_1)) ? n_1 : c_1;
}

float cfa(
    int x,
    int y,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> cfa_tex,
    thread metal::int2& ipos
) {
    metal::int2 _e4 = ipos;
    metal::uint2 _e9 = P.in_size;
    metal::int2 _e10 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e4) + as_type<metal::uint2>(metal::int2(x, y))), _e9);
    uint clamped_lod_e12 = metal::min(uint(0), cfa_tex.get_num_mip_levels() - 1);
    metal::float4 _e12 = cfa_tex.read(metal::min(metal::uint2(_e10), metal::uint2(cfa_tex.get_width(clamped_lod_e12), cfa_tex.get_height(clamped_lod_e12)) - 1), clamped_lod_e12);
    return _e12.x;
}
int naga_neg(int val) {
    return as_type<int>(-as_type<uint>(val));
}


struct rcd_convInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_conv(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa_tex [[texture(0)]]
, metal::texture2d<float, metal::access::write> vh_out [[texture(1)]]
, metal::texture2d<float, metal::access::write> pq_out [[texture(2)]]
, metal::texture2d<float, metal::access::write> lp_out [[texture(3)]]
) {
    metal::int2 ipos = {};
    bool local = {};
    metal::float2 vhs = metal::float2(0.0);
    int i = -1;
    metal::float2 pqs = metal::float2(0.00001);
    int i_1 = -1;
    float lp = 0.0;
    int j = -1;
    int i_2 = {};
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
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e99 = i;
            i = as_type<int>(as_type<uint>(_e99) + as_type<uint>(1));
        }
        loop_init = false;
        int _e26 = i;
        if (_e26 <= 1) {
        } else {
            break;
        }
        {
            metal::float2 _e29 = vhs;
            int _e30 = i;
            float _e32 = cfa(_e30, -3, P, cfa_tex, ipos);
            int _e33 = i;
            float _e35 = cfa(_e33, -2, P, cfa_tex, ipos);
            int _e39 = i;
            float _e41 = cfa(_e39, -1, P, cfa_tex, ipos);
            int _e43 = i;
            float _e45 = cfa(_e43, 0, P, cfa_tex, ipos);
            int _e49 = i;
            float _e51 = cfa(_e49, 1, P, cfa_tex, ipos);
            int _e53 = i;
            float _e55 = cfa(_e53, 2, P, cfa_tex, ipos);
            int _e59 = i;
            float _e61 = cfa(_e59, 3, P, cfa_tex, ipos);
            int _e64 = i;
            float _e65 = cfa(-3, _e64, P, cfa_tex, ipos);
            int _e67 = i;
            float _e68 = cfa(-2, _e67, P, cfa_tex, ipos);
            int _e73 = i;
            float _e74 = cfa(-1, _e73, P, cfa_tex, ipos);
            int _e77 = i;
            float _e78 = cfa(0, _e77, P, cfa_tex, ipos);
            int _e83 = i;
            float _e84 = cfa(1, _e83, P, cfa_tex, ipos);
            int _e87 = i;
            float _e88 = cfa(2, _e87, P, cfa_tex, ipos);
            int _e93 = i;
            float _e94 = cfa(3, _e93, P, cfa_tex, ipos);
            vhs = _e29 + metal::float2((((((_e32 - (3.0 * _e35)) - _e41) + (6.0 * _e45)) - _e51) - (3.0 * _e55)) + _e61, (((((_e65 - (3.0 * _e68)) - _e74) + (6.0 * _e78)) - _e84) - (3.0 * _e88)) + _e94);
        }
    }
    metal::float2 _e101 = vhs;
    metal::float2 _e102 = vhs;
    vhs = _e101 * _e102;
    metal::int2 _e106 = ipos;
    float _e108 = vhs.x;
    float _e110 = vhs.x;
    float _e114 = vhs.y;
    vh_out.write(metal::float4(_e108 / ((0.00001 + _e110) + _e114), 0.0, 0.0, 0.0), metal::uint2(_e106));
    int _e123 = ipos.x;
    int _e126 = ipos.y;
    if ((as_type<int>(as_type<uint>(_e123) + as_type<uint>(_e126)) & 1) == 0) {
        uint2 loop_bound_1 = uint2(4294967295u);
        bool loop_init_1 = true;
        while(true) {
            if (metal::all(loop_bound_1 == uint2(0u))) { break; }
            loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
            if (!loop_init_1) {
                int _e255 = i_1;
                i_1 = as_type<int>(as_type<uint>(_e255) + as_type<uint>(1));
            }
            loop_init_1 = false;
            int _e137 = i_1;
            if (_e137 <= 1) {
            } else {
                break;
            }
            {
                metal::float2 _e140 = pqs;
                int _e141 = i_1;
                int _e144 = i_1;
                float _e147 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(_e141)), as_type<int>(as_type<uint>(-3) + as_type<uint>(_e144)), P, cfa_tex, ipos);
                int _e148 = i_1;
                int _e151 = i_1;
                float _e154 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(_e148)), as_type<int>(as_type<uint>(-1) + as_type<uint>(_e151)), P, cfa_tex, ipos);
                int _e156 = i_1;
                int _e159 = i_1;
                float _e162 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(_e156)), as_type<int>(as_type<uint>(1) + as_type<uint>(_e159)), P, cfa_tex, ipos);
                int _e164 = i_1;
                int _e167 = i_1;
                float _e170 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(_e164)), as_type<int>(as_type<uint>(3) + as_type<uint>(_e167)), P, cfa_tex, ipos);
                int _e172 = i_1;
                int _e175 = i_1;
                float _e178 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(_e172)), as_type<int>(as_type<uint>(-2) + as_type<uint>(_e175)), P, cfa_tex, ipos);
                int _e179 = i_1;
                int _e182 = i_1;
                float _e185 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(_e179)), as_type<int>(as_type<uint>(2) + as_type<uint>(_e182)), P, cfa_tex, ipos);
                int _e190 = i_1;
                int _e191 = i_1;
                float _e192 = cfa(_e190, _e191, P, cfa_tex, ipos);
                int _e196 = i_1;
                int _e199 = i_1;
                float _e202 = cfa(as_type<int>(as_type<uint>(3) + as_type<uint>(_e196)), as_type<int>(as_type<uint>(-3) - as_type<uint>(_e199)), P, cfa_tex, ipos);
                int _e203 = i_1;
                int _e206 = i_1;
                float _e209 = cfa(as_type<int>(as_type<uint>(1) + as_type<uint>(_e203)), as_type<int>(as_type<uint>(-1) - as_type<uint>(_e206)), P, cfa_tex, ipos);
                int _e211 = i_1;
                int _e214 = i_1;
                float _e217 = cfa(as_type<int>(as_type<uint>(-1) + as_type<uint>(_e211)), as_type<int>(as_type<uint>(1) - as_type<uint>(_e214)), P, cfa_tex, ipos);
                int _e219 = i_1;
                int _e222 = i_1;
                float _e225 = cfa(as_type<int>(as_type<uint>(-3) + as_type<uint>(_e219)), as_type<int>(as_type<uint>(3) - as_type<uint>(_e222)), P, cfa_tex, ipos);
                int _e227 = i_1;
                int _e230 = i_1;
                float _e233 = cfa(as_type<int>(as_type<uint>(2) + as_type<uint>(_e227)), as_type<int>(as_type<uint>(-2) - as_type<uint>(_e230)), P, cfa_tex, ipos);
                int _e234 = i_1;
                int _e237 = i_1;
                float _e240 = cfa(as_type<int>(as_type<uint>(-2) + as_type<uint>(_e234)), as_type<int>(as_type<uint>(2) - as_type<uint>(_e237)), P, cfa_tex, ipos);
                int _e245 = i_1;
                int _e246 = i_1;
                float _e248 = cfa(_e245, naga_neg(_e246), P, cfa_tex, ipos);
                pqs = _e140 + metal::float2(((((_e147 - _e154) - _e162) + _e170) - (3.0 * (_e178 + _e185))) + (6.0 * _e192), ((((_e202 - _e209) - _e217) + _e225) - (3.0 * (_e233 + _e240))) + (6.0 * _e248));
            }
        }
        metal::float2 _e257 = pqs;
        metal::float2 _e258 = pqs;
        pqs = _e257 * _e258;
        metal::int2 _e262 = ipos;
        float _e264 = pqs.x;
        float _e266 = pqs.x;
        float _e268 = pqs.y;
        pq_out.write(metal::float4(_e264 / (_e266 + _e268), 0.0, 0.0, 0.0), metal::uint2(_e262));
        type_14 w = type_14 {{0.5, 1.0, 0.5}};
        uint2 loop_bound_2 = uint2(4294967295u);
        bool loop_init_2 = true;
        while(true) {
            if (metal::all(loop_bound_2 == uint2(0u))) { break; }
            loop_bound_2 -= uint2(loop_bound_2.y == 0u, 1u);
            if (!loop_init_2) {
                int _e310 = j;
                j = as_type<int>(as_type<uint>(_e310) + as_type<uint>(1));
            }
            loop_init_2 = false;
            int _e283 = j;
            if (_e283 <= 1) {
            } else {
                break;
            }
            {
                i_2 = -1;
                uint2 loop_bound_3 = uint2(4294967295u);
                bool loop_init_3 = true;
                while(true) {
                    if (metal::all(loop_bound_3 == uint2(0u))) { break; }
                    loop_bound_3 -= uint2(loop_bound_3.y == 0u, 1u);
                    if (!loop_init_3) {
                        int _e307 = i_2;
                        i_2 = as_type<int>(as_type<uint>(_e307) + as_type<uint>(1));
                    }
                    loop_init_3 = false;
                    int _e288 = i_2;
                    if (_e288 <= 1) {
                    } else {
                        break;
                    }
                    {
                        float _e291 = lp;
                        int _e292 = j;
                        int _e296 = i_2;
                        int _e301 = i_2;
                        int _e302 = j;
                        float _e303 = cfa(_e301, _e302, P, cfa_tex, ipos);
                        lp = _e291 + ((w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e292) + as_type<uint>(1))), 2u)] * w.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e296) + as_type<uint>(1))), 2u)]) * _e303);
                    }
                }
            }
        }
        metal::int2 _e314 = ipos;
        float _e315 = lp;
        lp_out.write(metal::float4(metal::max(0.000001, _e315), 0.0, 0.0, 0.0), metal::uint2(_e314));
        return;
    } else {
        metal::int2 _e324 = ipos;
        pq_out.write(metal::float4(0.0), metal::uint2(_e324));
        metal::int2 _e329 = ipos;
        lp_out.write(metal::float4(0.0), metal::uint2(_e329));
        return;
    }
}
