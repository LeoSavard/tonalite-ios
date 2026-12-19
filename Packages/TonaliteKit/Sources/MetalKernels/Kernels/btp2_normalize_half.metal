// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/btp2_normalize_half.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- raw/btp2.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The iPhone's 'btp2' Bayer frames (`kCVPixelFormatType_96VersatileBayerPacked12`), as measured on the owner's
// iPhone and confirmed against Apple's ProRes RAW encoder (tonality-nle's docs/research/OPEN-GATE.md, "The frames:
// format"): 12-bit sensels, two in three bytes — the first's bits 11–4, the second's bits 11–4, then their bits
// 3–0, the first's in the low half — so a group of eight sensels in three little-endian 32-bit words.
//
// ---- uniforms/btp2_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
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
// ---- ingest/hilite_half_px.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/half.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/normalize_half_tile.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- ios/btp2_normalize_half.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct Btp2Params {
    metal::uint2 out_size;
    metal::uint2 origin;
};
struct type_6 {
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
    type_6 pattern;
};
struct type_11 {
    float inner[1296];
};
struct NormalizeHalf {
    metal::float4 norm;
    metal::float4 half_;
};
struct type_13 {
    float inner[6];
};

uint btp2_byte(
    metal::uint3 w,
    uint i
) {
    return (w[metal::min(unsigned(i / 4u), 2u)] >> (8u * (i % 4u))) & 255u;
}

uint btp2_sensel(
    metal::uint3 w_1,
    uint k_1
) {
    uint pair = 3u * (k_1 / 2u);
    uint _e8 = btp2_byte(w_1, pair + 2u);
    if ((k_1 & 1u) == 0u) {
        uint _e13 = btp2_byte(w_1, pair);
        return (_e13 << 4u) | (_e8 & 15u);
    }
    uint _e21 = btp2_byte(w_1, pair + 1u);
    return (_e21 << 4u) | (_e8 >> 4u);
}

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
    float x_1 = metal::clamp(m, 0.0, 1.0);
    float x2_ = x_1 * x_1;
    return x2_ * x2_;
}

metal::float2 hilite_solve(
    metal::float3 u,
    metal::float3 t,
    metal::float3 k_2
) {
    metal::float3 kn = k_2 / metal::float3((k_2.x + k_2.y) + k_2.z);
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
    metal::float3 k_3 = {};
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
    metal::float3 v_1 = sum / metal::max(n, metal::float3(1.0));
    k_3 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top, v_1, got) * wb;
    est = uw;
    if (metal::any(got)) {
        metal::float3 _e35 = t_1;
        metal::float3 _e36 = k_3;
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
        metal::float3 _e76 = k_3;
        uint _e83 = c;
        k_3 = metal::select(_e76, metal::float3(1.0), metal::uint3(0u, 1u, 2u) == metal::uint3(_e83));
        metal::float3 _e87 = t_1;
        metal::float3 _e88 = k_3;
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
    thread metal::int2& nh_corner,
    threadgroup type_11& nh_norm
) {
    metal::int2 _e2 = nh_corner;
    metal::int2 l = as_type<metal::int2>(as_type<metal::uint2>(p_2) - as_type<metal::uint2>(_e2));
    float _e11 = nh_norm.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(l.y) * as_type<uint>(36))) + as_type<uint>(l.x))), 1295u)];
    return _e11;
}

float normalized(
    metal::int2 p_3,
    uint sensor,
    float clip_1,
    thread metal::int2& nh_corner,
    threadgroup type_11& nh_norm
) {
    float v = {};
    bool local_1 = {};
    bool local_2 = {};
    float _e3 = norm(p_3, nh_corner, nh_norm);
    v = _e3;
    if (sensor == 0u) {
        float _e11 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) + as_type<metal::uint2>(metal::int2(2, 0))), nh_corner, nh_norm);
        float _e16 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) - as_type<metal::uint2>(metal::int2(2, 0))), nh_corner, nh_norm);
        float _e21 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) + as_type<metal::uint2>(metal::int2(0, 2))), nh_corner, nh_norm);
        float _e26 = norm(as_type<metal::int2>(as_type<metal::uint2>(p_3) - as_type<metal::uint2>(metal::int2(0, 2))), nh_corner, nh_norm);
        float m_1 = metal::max(metal::max(_e11, _e16), metal::max(_e21, _e26));
        float _e30 = v;
        if (_e30 > (4.0 * m_1)) {
            float _e36 = v;
            local_1 = _e36 > 0.05;
        } else {
            local_1 = false;
        }
        bool _e40 = local_1;
        if (_e40) {
            float _e43 = v;
            local_2 = _e43 < clip_1;
        } else {
            local_2 = false;
        }
        bool _e46 = local_2;
        if (_e46) {
            v = 0.25 * (((_e11 + _e16) + _e21) + _e26);
        }
    }
    float _e52 = v;
    return _e52;
}

metal::float4 hilite_half_weighted(
    metal::float4 rgba_in,
    float white
) {
    metal::float4 rgba = {};
    rgba = rgba_in;
    float _e4 = rgba.x;
    float _e6 = rgba.y;
    float _e8 = rgba.z;
    float top_1 = metal::max(_e4, metal::max(_e6, _e8));
    float _e13 = hilite_weight(top_1 / white);
    rgba.w = (top_1 < white) ? _e13 : 0.0;
    metal::float4 _e17 = rgba;
    return _e17;
}

metal::float4 hilite_half_bayer(
    float w_2,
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
    metal::float4 _e20 = hilite_half_weighted(metal::float4(w_2, (_e13 + _e14) / 2.0, y, 1.0), white_1);
    return _e20;
}

float norm_sample(
    metal::int2 p_4,
    constant IngestParams& P,
    constant Btp2Params& B,
    metal::texture2d<uint, metal::access::sample> words
) {
    metal::uint2 _e3 = P.in_size;
    metal::int2 _e4 = clamp_px(p_4, _e3);
    uint _e10 = B.origin.x;
    uint x_2 = static_cast<uint>(_e4.x) + _e10;
    uint _e17 = B.origin.y;
    uint y_1 = static_cast<uint>(_e4.y) + _e17;
    uint g = 3u * (x_2 / 8u);
    uint clamped_lod_e26 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e26 = words.read(metal::min(metal::uint2(metal::uint2(g, y_1)), metal::uint2(words.get_width(clamped_lod_e26), words.get_height(clamped_lod_e26)) - 1), clamped_lod_e26);
    uint clamped_lod_e33 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e33 = words.read(metal::min(metal::uint2(metal::uint2(g + 1u, y_1)), metal::uint2(words.get_width(clamped_lod_e33), words.get_height(clamped_lod_e33)) - 1), clamped_lod_e33);
    uint clamped_lod_e40 = metal::min(uint(0), words.get_num_mip_levels() - 1);
    metal::uint4 _e40 = words.read(metal::min(metal::uint2(metal::uint2(g + 2u, y_1)), metal::uint2(words.get_width(clamped_lod_e40), words.get_height(clamped_lod_e40)) - 1), clamped_lod_e40);
    metal::uint3 w_3 = metal::uint3(_e26.x, _e33.x, _e40.x);
    metal::uint2 _e44 = pattern_slot(static_cast<metal::uint2>(_e4));
    uint c_1 = P.pattern.inner[metal::min(unsigned(_e44.x), 8u)][metal::min(unsigned(_e44.y), 3u)];
    uint _e54 = btp2_sensel(w_3, x_2 % 8u);
    float _e59 = P.black[metal::min(unsigned(c_1), 3u)];
    float _e63 = P.white;
    float _e67 = P.black[metal::min(unsigned(c_1), 3u)];
    return metal::max((static_cast<float>(_e54) - _e59) / (_e63 - _e67), 0.0);
}

NormalizeHalf normalize_half_block(
    metal::uint2 tile_1,
    metal::uint2 lid_1,
    uint index_1,
    float clip_2,
    thread metal::int2& nh_corner,
    threadgroup type_11& nh_norm,
    constant IngestParams& P,
    constant Btp2Params& B,
    metal::texture2d<uint, metal::access::sample> words
) {
    type_13 sample = {};
    int r = 0;
    int r_1 = 0;
    nh_corner = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(tile_1)) * as_type<uint>(32))) - as_type<metal::uint2>(metal::int2(2)));
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            int _e36 = r;
            r = as_type<int>(as_type<uint>(_e36) + as_type<uint>(1));
        }
        loop_init = false;
        int _e14 = r;
        if (_e14 < 6) {
        } else {
            break;
        }
        {
            int _e18 = r;
            int i_2 = metal::min(as_type<int>(as_type<uint>(static_cast<int>(index_1)) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e18)))), 1295);
            int _e24 = r;
            metal::int2 _e27 = nh_corner;
            float _e34 = norm_sample(as_type<metal::int2>(as_type<metal::uint2>(_e27) + as_type<metal::uint2>(metal::int2(i_2 % 36, i_2 / 36))), P, B, words);
            sample.inner[metal::min(unsigned(_e24), 5u)] = _e34;
        }
    }
    bool loop_init_1 = true;
    while(true) {
        if (!loop_init_1) {
            int _e56 = r_1;
            r_1 = as_type<int>(as_type<uint>(_e56) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e40 = r_1;
        if (_e40 < 6) {
        } else {
            break;
        }
        {
            int _e44 = r_1;
            int i_3 = as_type<int>(as_type<uint>(static_cast<int>(index_1)) + as_type<uint>(as_type<int>(as_type<uint>(256) * as_type<uint>(_e44))));
            if (i_3 < 1296) {
                int _e52 = r_1;
                float _e54 = sample.inner[metal::min(unsigned(_e52), 5u)];
                nh_norm.inner[metal::min(unsigned(i_3), 1295u)] = _e54;
            }
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    metal::int2 o = as_type<metal::int2>(as_type<metal::uint2>(as_type<metal::int2>(as_type<metal::uint2>(static_cast<metal::int2>(tile_1)) * as_type<uint>(32))) + as_type<metal::uint2>(as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(static_cast<metal::int2>(lid_1)))));
    float _e66 = normalized(o, 0u, clip_2, nh_corner, nh_norm);
    float _e72 = normalized(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 0))), 0u, clip_2, nh_corner, nh_norm);
    float _e78 = normalized(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(0, 1))), 0u, clip_2, nh_corner, nh_norm);
    float _e84 = normalized(as_type<metal::int2>(as_type<metal::uint2>(o) + as_type<metal::uint2>(metal::int2(1, 1))), 0u, clip_2, nh_corner, nh_norm);
    metal::float4 n_1 = metal::float4(_e66, _e72, _e78, _e84);
    metal::float4 _e90 = hilite_half_bayer(n_1.x, n_1.y, n_1.z, n_1.w, clip_2);
    return NormalizeHalf {n_1, _e90};
}

struct btp2_normalize_halfInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void btp2_normalize_half(
  metal::uint3 tile [[threadgroup_position_in_grid]]
, metal::uint3 lid [[thread_position_in_threadgroup]]
, uint index [[thread_index_in_threadgroup]]
, threadgroup type_11& nh_norm
, constant IngestParams& P [[buffer(0)]]
, constant Btp2Params& B [[buffer(1)]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, metal::texture2d<float, metal::access::write> norm_out [[texture(1)]]
, metal::texture2d<float, metal::access::write> half_out [[texture(2)]]
) {
    metal::int2 nh_corner = {};
    uint k = 0u;
    float _e7 = P.clip;
    NormalizeHalf _e8 = normalize_half_block(tile.xy, lid.xy, index, _e7, nh_corner, nh_norm, P, B, words);
    metal::uint2 ipos = (tile.xy * 16u) + lid.xy;
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            uint _e43 = k;
            k = _e43 + 1u;
        }
        loop_init_2 = false;
        uint _e16 = k;
        if (_e16 < 4u) {
        } else {
            break;
        }
        {
            uint _e21 = k;
            uint _e24 = k;
            metal::uint2 p_5 = (2u * ipos) + metal::uint2(_e21 % 2u, _e24 / 2u);
            metal::uint2 _e31 = P.in_size;
            if (metal::all(p_5 < _e31)) {
                uint _e36 = k;
                norm_out.write(metal::float4(_e8.norm[metal::min(unsigned(_e36), 3u)], 0.0, 0.0, 0.0), metal::uint2(p_5));
            }
        }
    }
    metal::uint2 _e47 = P.out_size;
    if (metal::all(ipos < _e47)) {
        half_out.write(_e8.half_, metal::uint2(ipos));
        return;
    } else {
        return;
    }
}
