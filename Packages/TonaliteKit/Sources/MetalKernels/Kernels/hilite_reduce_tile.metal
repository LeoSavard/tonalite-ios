// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/hilite_reduce_tile.wgsl` and the files it requires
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
// ---- ingest/hilite_reduce_tap.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/reduce.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/hilite_reduce_tile.wgsl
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
struct type_13 {
    float inner[5];
};
struct type_14 {
    metal::float4 inner[665];
};
constant type_13 W = type_13 {{0.0625, 0.25, 0.375, 0.25, 0.0625}};

metal::uint2 pattern_slot(
    metal::uint2 p
) {
    uint i_1 = ((p.y % 6u) * 6u) + (p.x % 6u);
    return metal::uint2(i_1 / 4u, i_1 % 4u);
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

metal::float4 hilite_reduce_tap(
    metal::float4 tap,
    float white_1,
    metal::float3 wb_2,
    float desat
) {
    metal::float3 rgb = {};
    float t_2 = {};
    rgb = tap.xyz;
    metal::float3 _e6 = rgb;
    metal::float3 rgbw = _e6 * wb_2;
    float cmax = metal::max(rgbw.x, metal::max(rgbw.y, rgbw.z));
    float cmin = metal::min(rgbw.x, metal::min(rgbw.y, rgbw.z));
    float sat = (cmax - cmin) / metal::max(0.001, cmax);
    float _e23 = rgb.x;
    float _e25 = rgb.y;
    float _e27 = rgb.z;
    float s = metal::smoothstep(0.2, 1.0, metal::max(_e23, metal::max(_e25, _e27)) / white_1);
    t_2 = metal::smoothstep(0.15, 0.9, sat);
    float ds = desat * desat;
    float _e43 = t_2;
    t_2 = metal::clamp((((5.0 * ds) * ds) * s) * _e43, 0.0, 1.0);
    metal::float3 _e48 = rgb;
    float _e54 = t_2;
    rgb = metal::mix(_e48, (metal::float3(cmax + cmin) / wb_2) * 0.5, _e54);
    metal::float3 _e56 = rgb;
    return metal::float4(_e56, metal::all(tap.xyz < metal::float3(white_1)) ? tap.w : 0.0);
}

struct hilite_reduce_tileInput {
};
[[max_total_threads_per_threadgroup(128)]] kernel void hilite_reduce_tile(
  metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::uint3 lid [[thread_position_in_threadgroup]]
, uint index [[thread_index_in_threadgroup]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(1)]]
, threadgroup type_14& reduce_taps
) {
    float white = {};
    int i = {};
    bool local = {};
    metal::float3 col = metal::float3(0.0);
    float wgt = 0.0;
    int jj = -2;
    int ii = {};
    float _e5 = P.clip;
    white = _e5;
    float _e7 = white;
    if (!((_e7 > 0.0))) {
        white = 1.0;
    }
    metal::float4 _e14 = P.wb;
    metal::float3 _e16 = hilite_wb(_e14.xyz);
    metal::int2 o = as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(tile.xy)) * as_type<metal::uint2>(metal::int2(16, 8)));
    metal::int2 corner = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(o))) - as_type<metal::uint2>(metal::int2(2)));
    i = static_cast<int>(index);
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            int _e56 = i;
            i = as_type<int>(as_type<uint>(_e56) + as_type<uint>(128));
        }
        loop_init = false;
        int _e30 = i;
        if (_e30 < 665) {
        } else {
            break;
        }
        {
            int _e33 = i;
            int _e36 = i;
            metal::int2 q = as_type<metal::int2>(as_type<metal::uint2>(corner) + as_type<metal::uint2>(metal::int2(_e33 % 35, _e36 / 35)));
            int _e42 = i;
            metal::uint2 _e47 = P.in_size;
            metal::int2 _e48 = clamp_px(q, _e47);
            uint clamped_lod_e50 = metal::min(uint(0), src.get_num_mip_levels() - 1);
            metal::float4 _e50 = src.read(metal::min(metal::uint2(_e48), metal::uint2(src.get_width(clamped_lod_e50), src.get_height(clamped_lod_e50)) - 1), clamped_lod_e50);
            float _e51 = white;
            float _e54 = P.desat;
            metal::float4 _e55 = hilite_reduce_tap(_e50, _e51, _e16, _e54);
            reduce_taps.inner[metal::min(unsigned(_e42), 664u)] = _e55;
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    metal::int2 opos = as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(static_cast<metal::int2>(lid.xy)));
    uint _e66 = P.out_size.x;
    if (!((opos.x >= static_cast<int>(_e66)))) {
        uint _e76 = P.out_size.y;
        local = opos.y >= static_cast<int>(_e76);
    } else {
        local = true;
    }
    bool _e80 = local;
    if (_e80) {
        return;
    }
    metal::int2 l = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(static_cast<metal::int2>(lid.xy)));
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            int _e140 = jj;
            jj = as_type<int>(as_type<uint>(_e140) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e93 = jj;
        if (_e93 <= 2) {
        } else {
            break;
        }
        {
            ii = -2;
            bool loop_init_2 = true;
            while(true) {
                if (!loop_init_2) {
                    int _e137 = ii;
                    ii = as_type<int>(as_type<uint>(_e137) + as_type<uint>(1));
                }
                loop_init_2 = false;
                int _e98 = ii;
                if (_e98 <= 2) {
                } else {
                    break;
                }
                {
                    int _e103 = jj;
                    int _e111 = ii;
                    metal::float4 tap_1 = reduce_taps.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l.y) + as_type<uint>(_e103))) + as_type<uint>(2))) * as_type<uint>(35))) + as_type<uint>(l.x))) + as_type<uint>(_e111))) + as_type<uint>(2))), 664u)];
                    int _e117 = ii;
                    int _e121 = jj;
                    float u_2 = (W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e117) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(_e121) + as_type<uint>(2))), 4u)]) * tap_1.w;
                    if (u_2 > 0.0) {
                        metal::float3 _e130 = col;
                        col = _e130 + (tap_1.xyz * u_2);
                        float _e134 = wgt;
                        wgt = _e134 + u_2;
                    }
                }
            }
        }
    }
    float _e142 = wgt;
    if (_e142 > 0.0) {
        metal::float3 _e145 = col;
        float _e146 = wgt;
        col = _e145 / metal::float3(_e146);
    } else {
        col = metal::float3(1.0);
    }
    metal::float3 _e152 = col;
    float _e153 = wgt;
    dst.write(metal::float4(_e152, _e153), metal::uint2(opos));
    return;
}
