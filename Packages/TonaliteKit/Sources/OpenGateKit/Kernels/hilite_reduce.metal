// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/hilite_reduce.wgsl` and the files it requires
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
// ---- ingest/hilite_reduce.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/reduce.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
    float inner[5];
};
constant type_12 W = type_12 {{0.0625, 0.25, 0.375, 0.25, 0.0625}};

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
    uint i = (naga_mod(p.y, 6u) * 6u) + naga_mod(p.x, 6u);
    return pattern.inner[metal::min(unsigned(naga_div(i, 4u)), 8u)][metal::min(unsigned(naga_mod(i, 4u)), 3u)];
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
    metal::float3 t_1,
    metal::float3 k
) {
    metal::float3 kn = k / metal::float3((k.x + k.y) + k.z);
    float mu = metal::dot(kn, u);
    float mt = metal::dot(kn, t_1);
    metal::float3 du = u - metal::float3(mu);
    metal::float3 dt = t_1 - metal::float3(mt);
    float e = 0.05 * mu;
    float a0_ = metal::min(mt / metal::max(mu, 0.000000001), 1.0);
    float a = metal::clamp((metal::dot(kn * du, dt) + ((e * e) * a0_)) / (metal::dot(kn * du, du) + (e * e)), 0.0, 1.0);
    float b = mt - (a * mu);
    if (b < 0.0) {
        return metal::float2(metal::min(metal::dot(kn * u, t_1) / metal::max(metal::dot(kn * u, u), 0.000000001), 1.0), 0.0);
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
    metal::float3 t_2 = {};
    metal::float3 est = {};
    metal::float3 short_ = {};
    uint c = 0u;
    bool local_2 = {};
    metal::float3 uw = u_1 * wb;
    float umax = metal::max(uw.x, metal::max(uw.y, uw.z));
    if (!((umax > 0.000001))) {
        return metal::float3(0.0);
    }
    metal::bool3 got = n > metal::float3(0.0);
    metal::float3 v = sum / metal::max(n, metal::float3(1.0));
    k_1 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_2 = metal::select(top, v, got) * wb;
    est = uw;
    if (metal::any(got)) {
        metal::float3 _e35 = t_2;
        metal::float3 _e36 = k_1;
        metal::float2 _e37 = hilite_solve(uw, _e35, _e36);
        est = (_e37.x * uw) + metal::float3(_e37.y);
    }
    metal::float3 _e43 = t_2;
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
        local_2 = _e71 > 0.0;
    } else {
        local_2 = false;
    }
    bool _e75 = local_2;
    if (_e75) {
        uint _e76 = c;
        k_1[metal::min(unsigned(_e76), 2u)] = 1.0;
        metal::float3 _e79 = t_2;
        metal::float3 _e80 = k_1;
        metal::float2 _e81 = hilite_solve(uw, _e79, _e80);
        est = (_e81.x * uw) + metal::float3(_e81.y);
    }
    if (metal::any(got)) {
        metal::float3 _e88 = est;
        metal::float3 _e89 = t_2;
        est = metal::max(_e88, _e89);
    } else {
        metal::float3 _e91 = t_2;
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

struct hilite_reduceInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_reduce(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(1)]]
) {
    bool local = {};
    float white = {};
    metal::float3 col = metal::float3(0.0);
    float wgt = 0.0;
    int jj = -2;
    int ii = {};
    metal::float3 rgb = {};
    bool local_1 = {};
    float t = {};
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
    metal::int2 opos = static_cast<metal::int2>(id.xy);
    float _e22 = P.clip;
    white = _e22;
    float _e24 = white;
    if (!((_e24 > 0.0))) {
        white = 1.0;
    }
    metal::float4 _e35 = P.wb;
    metal::float3 _e37 = hilite_wb(_e35.xyz);
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e154 = jj;
            jj = as_type<int>(as_type<uint>(_e154) + as_type<uint>(1));
        }
        loop_init = false;
        int _e42 = jj;
        if (_e42 <= 2) {
        } else {
            break;
        }
        {
            ii = -2;
            uint2 loop_bound_1 = uint2(4294967295u);
            bool loop_init_1 = true;
            while(true) {
                if (metal::all(loop_bound_1 == uint2(0u))) { break; }
                loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
                if (!loop_init_1) {
                    int _e151 = ii;
                    ii = as_type<int>(as_type<uint>(_e151) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e47 = ii;
                if (_e47 <= 2) {
                } else {
                    break;
                }
                {
                    int _e53 = ii;
                    int _e54 = jj;
                    metal::uint2 _e59 = P.in_size;
                    metal::int2 _e60 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(opos))) + as_type<metal::uint2>(metal::int2(_e53, _e54))), _e59);
                    uint clamped_lod_e62 = metal::min(uint(0), src.get_num_mip_levels() - 1);
                    metal::float4 tap = src.read(metal::min(metal::uint2(_e60), metal::uint2(src.get_width(clamped_lod_e62), src.get_height(clamped_lod_e62)) - 1), clamped_lod_e62);
                    rgb = tap.xyz;
                    int _e65 = ii;
                    int _e69 = jj;
                    float u_2 = (W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e65) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e69) + as_type<uint>(2))), 4u)]) * tap.w;
                    metal::float3 _e76 = rgb;
                    metal::float3 rgbw = _e76 * _e37;
                    float cmax = metal::max(rgbw.x, metal::max(rgbw.y, rgbw.z));
                    float cmin = metal::min(rgbw.x, metal::min(rgbw.y, rgbw.z));
                    float sat = (cmax - cmin) / metal::max(0.001, cmax);
                    if (u_2 > 0.0) {
                        metal::float3 _e96 = rgb;
                        float _e97 = white;
                        local_1 = metal::all(_e96 < metal::float3(_e97));
                    } else {
                        local_1 = false;
                    }
                    bool _e102 = local_1;
                    if (_e102) {
                        float _e104 = rgb.x;
                        float _e106 = rgb.y;
                        float _e108 = rgb.z;
                        float _e111 = white;
                        float s = metal::smoothstep(0.2, 1.0, metal::max(_e104, metal::max(_e106, _e108)) / _e111);
                        t = metal::smoothstep(0.15, 0.9, sat);
                        float _e122 = P.desat;
                        float _e125 = P.desat;
                        float ds = _e122 * _e125;
                        float _e131 = t;
                        t = metal::clamp((((5.0 * ds) * ds) * s) * _e131, 0.0, 1.0);
                        metal::float3 _e136 = rgb;
                        float _e142 = t;
                        rgb = metal::mix(_e136, (metal::float3(cmax + cmin) / _e37) * 0.5, _e142);
                        metal::float3 _e144 = col;
                        metal::float3 _e145 = rgb;
                        col = _e144 + (_e145 * u_2);
                        float _e148 = wgt;
                        wgt = _e148 + u_2;
                    }
                }
            }
        }
    }
    float _e156 = wgt;
    if (_e156 > 0.0) {
        metal::float3 _e159 = col;
        float _e160 = wgt;
        col = _e159 / metal::float3(_e160);
    } else {
        col = metal::float3(1.0);
    }
    metal::float3 _e166 = col;
    float _e167 = wgt;
    dst.write(metal::float4(_e166, _e167), metal::uint2(opos));
    return;
}
