// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/hilite_half.wgsl` and the files it requires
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
// ---- ingest/hilite_half_px.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/half.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/hilite_half.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/half.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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

metal::float4 hilite_half_weighted(
    metal::float4 rgba_in,
    float white
) {
    metal::float4 rgba_1 = {};
    rgba_1 = rgba_in;
    float _e4 = rgba_1.x;
    float _e6 = rgba_1.y;
    float _e8 = rgba_1.z;
    float top_1 = metal::max(_e4, metal::max(_e6, _e8));
    float _e13 = hilite_weight(top_1 / white);
    rgba_1.w = (top_1 < white) ? _e13 : 0.0;
    metal::float4 _e17 = rgba_1;
    return _e17;
}

metal::float4 hilite_half_bayer(
    float w,
    float z_in,
    float x_in,
    float y,
    float white_1
) {
    float z = {};
    float x = {};
    z = z_in;
    x = x_in;
    float _e7 = x;
    if (_e7 >= white_1) {
        float _e9 = z;
        x = _e9;
    }
    float _e10 = z;
    if (_e10 >= white_1) {
        float _e12 = x;
        z = _e12;
    }
    float _e13 = x;
    float _e14 = z;
    metal::float4 _e20 = hilite_half_weighted(metal::float4(w, (_e13 + _e14) / 2.0, y, 1.0), white_1);
    return _e20;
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

struct hilite_halfInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_half(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> cfa [[texture(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(1)]]
) {
    bool local = {};
    metal::float4 rgba = metal::float4(0.0, 0.0, 0.0, 1.0);
    float c0_ = {};
    float c1_ = {};
    float c2_ = {};
    float c3_ = {};
    float c4_ = {};
    float c5_ = {};
    float c6_ = {};
    float c7_ = {};
    float c8_ = {};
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
    float white_2 = P.clip;
    uint _e31 = P.sensor;
    if (_e31 == 1u) {
        metal::int2 o = as_type<metal::int2>(as_type<uint>(3) * as_type<metal::uint2>(ipos));
        float _e36 = at(o, P, cfa);
        c0_ = _e36;
        float _e42 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), P, cfa);
        c1_ = _e42;
        float _e48 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 2))), P, cfa);
        c2_ = _e48;
        float _e54 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), P, cfa);
        c3_ = _e54;
        float _e60 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), P, cfa);
        c4_ = _e60;
        float _e66 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 2))), P, cfa);
        c5_ = _e66;
        float _e72 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 0))), P, cfa);
        c6_ = _e72;
        float _e78 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 1))), P, cfa);
        c7_ = _e78;
        float _e84 = at(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(2, 2))), P, cfa);
        c8_ = _e84;
        float _e86 = c1_;
        if (_e86 >= white_2) {
            float _e88 = c7_;
            c1_ = _e88;
        }
        float _e89 = c7_;
        if (_e89 >= white_2) {
            float _e91 = c1_;
            c7_ = _e91;
        }
        float _e92 = c3_;
        if (_e92 >= white_2) {
            float _e94 = c5_;
            c3_ = _e94;
        }
        float _e95 = c5_;
        if (_e95 >= white_2) {
            float _e97 = c3_;
            c5_ = _e97;
        }
        float _e98 = c0_;
        float _e99 = c2_;
        float _e101 = c4_;
        float _e103 = c6_;
        float _e104 = c8_;
        float maxg = metal::max(metal::max(metal::max(_e98, _e99), _e101), metal::max(_e103, _e104));
        if (maxg >= white_2) {
            c0_ = 1.0;
            c2_ = 1.0;
            c4_ = 1.0;
            c6_ = 1.0;
            c8_ = 1.0;
        }
        float _e113 = c1_;
        float _e114 = c7_;
        float _e118 = c3_;
        float _e119 = c5_;
        metal::float2 col = metal::float2((_e113 + _e114) * 0.5, (_e118 + _e119) * 0.5);
        if ((as_type<int>(as_type<uint>(ipos.x) + as_type<uint>(ipos.y)) & 1) > 0) {
            rgba.x = col.x;
            rgba.z = col.y;
        } else {
            rgba.z = col.x;
            rgba.x = col.y;
        }
        float _e140 = c0_;
        float _e141 = c2_;
        float _e143 = c4_;
        float _e145 = c6_;
        float _e147 = c8_;
        rgba.y = ((((_e140 + _e141) + _e143) + _e145) + _e147) / 5.0;
        metal::float4 _e151 = rgba;
        metal::float4 _e152 = hilite_half_weighted(_e151, white_2);
        rgba = _e152;
    } else {
        metal::int2 o_1 = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(ipos));
        float _e155 = at(o_1, P, cfa);
        float _e160 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), P, cfa);
        float _e165 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), P, cfa);
        float _e170 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), P, cfa);
        metal::float4 _e171 = hilite_half_bayer(_e155, _e160, _e165, _e170, white_2);
        rgba = _e171;
    }
    metal::float4 _e173 = rgba;
    dst.write(_e173, metal::uint2(ipos));
    return;
}
