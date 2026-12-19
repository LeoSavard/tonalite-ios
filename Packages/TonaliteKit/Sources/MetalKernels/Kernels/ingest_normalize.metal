// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/normalize.wgsl` and the files it requires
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
// ---- ingest/normalize_at.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ingest/normalize.wgsl
// SPDX-License-Identifier: Apache-2.0
// Copyright Tonalité contributors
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

float norm(
    metal::int2 p_2,
    constant IngestParams& P,
    metal::texture2d<uint, metal::access::sample> raw
) {
    metal::uint2 _e3 = P.in_size;
    metal::int2 _e4 = clamp_px(p_2, _e3);
    metal::uint2 _e6 = pattern_slot(static_cast<metal::uint2>(_e4));
    uint c_1 = P.pattern.inner[metal::min(unsigned(_e6.x), 8u)][metal::min(unsigned(_e6.y), 3u)];
    uint clamped_lod_e16 = metal::min(uint(0), raw.get_num_mip_levels() - 1);
    metal::uint4 _e16 = raw.read(metal::min(metal::uint2(_e4), metal::uint2(raw.get_width(clamped_lod_e16), raw.get_height(clamped_lod_e16)) - 1), clamped_lod_e16);
    float _e22 = P.black[metal::min(unsigned(c_1), 3u)];
    float _e26 = P.white;
    float _e30 = P.black[metal::min(unsigned(c_1), 3u)];
    return metal::max((static_cast<float>(_e16.x) - _e22) / (_e26 - _e30), 0.0);
}

float normalized(
    metal::int2 p_3,
    uint sensor,
    float clip_1,
    constant IngestParams& P,
    metal::texture2d<uint, metal::access::sample> raw
) {
    float v = {};
    bool local_2 = {};
    bool local_3 = {};
    float _e3 = norm(p_3, P, raw);
    v = _e3;
    if (sensor == 0u) {
        float _e11 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) + as_type<metal::uint2>(metal::int2(2, 0))), P, raw);
        float _e16 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) - as_type<metal::uint2>(metal::int2(2, 0))), P, raw);
        float _e21 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) + as_type<metal::uint2>(metal::int2(0, 2))), P, raw);
        float _e26 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) - as_type<metal::uint2>(metal::int2(0, 2))), P, raw);
        float m_1 = metal::max(metal::max(_e11, _e16), metal::max(_e21, _e26));
        float _e30 = v;
        if (_e30 > (4.0 * m_1)) {
            float _e36 = v;
            local_2 = _e36 > 0.05;
        } else {
            local_2 = false;
        }
        bool _e40 = local_2;
        if (_e40) {
            float _e43 = v;
            local_3 = _e43 < clip_1;
        } else {
            local_3 = false;
        }
        bool _e46 = local_3;
        if (_e46) {
            v = 0.25 * (((_e11 + _e16) + _e21) + _e26);
        }
    }
    float _e52 = v;
    return _e52;
}

struct ingest_normalizeInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void ingest_normalize(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> raw [[texture(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(1)]]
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
    metal::int2 p_4 = static_cast<metal::int2>(id.xy);
    uint _e23 = P.sensor;
    float _e26 = P.clip;
    float _e27 = normalized(p_4, _e23, _e26, P, raw);
    dst.write(metal::float4(_e27, 0.0, 0.0, 0.0), metal::uint2(p_4));
    return;
}
