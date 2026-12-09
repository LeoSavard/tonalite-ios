// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/hilite_assemble.wgsl` and the files it requires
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
// ---- ingest/hilite_assemble.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/assemble.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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

metal::float4 load_coarse(
    metal::int2 p_2,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> coarse
) {
    metal::uint2 _e4 = P.in_size;
    metal::int2 _e5 = clamp_px(p_2, _e4);
    uint clamped_lod_e7 = metal::min(uint(0), coarse.get_num_mip_levels() - 1);
    metal::float4 c_2 = coarse.read(metal::min(metal::uint2(_e5), metal::uint2(coarse.get_width(clamped_lod_e7), coarse.get_height(clamped_lod_e7)) - 1), clamped_lod_e7);
    return metal::float4(c_2.xyz * c_2.w, c_2.w);
}

metal::int2 naga_div(metal::int2 lhs, metal::int2 rhs) {
    return lhs / metal::select(rhs, 1, (lhs == (-2147483647 - 1) & rhs == -1) | (rhs == 0));
}

metal::float3 gauss_expand(
    metal::int2 opos,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> coarse
) {
    metal::float4 c_1 = metal::float4(0.0);
    int ii = -1;
    int jj = {};
    int ii_1 = 0;
    int jj_1 = {};
    int ii_2 = -1;
    int jj_2 = {};
    int ii_3 = 0;
    int jj_3 = {};
    metal::int2 ipos = naga_div(opos, metal::int2(2));
    int d = as_type<int>(as_type<uint>(opos.x & 1) + as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(opos.y & 1))));
    if (d == 0) {
        uint2 loop_bound = uint2(4294967295u);
        bool loop_init = true;
        while(true) {
            if (metal::all(loop_bound == uint2(0u))) { break; }
            loop_bound -= uint2(loop_bound.y == 0u, 1u);
            if (!loop_init) {
                int _e54 = ii;
                ii = as_type<int>(as_type<uint>(_e54) + as_type<uint>(1));
            }
            loop_init = false;
            int _e21 = ii;
            if (_e21 <= 1) {
            } else {
                break;
            }
            {
                jj = -1;
                uint2 loop_bound_1 = uint2(4294967295u);
                bool loop_init_1 = true;
                while(true) {
                    if (metal::all(loop_bound_1 == uint2(0u))) { break; }
                    loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
                    if (!loop_init_1) {
                        int _e51 = jj;
                        jj = as_type<int>(as_type<uint>(_e51) + as_type<uint>(1));
                    }
                    loop_init_1 = false;
                    int _e26 = jj;
                    if (_e26 <= 1) {
                    } else {
                        break;
                    }
                    {
                        int _e29 = jj;
                        int _e35 = ii;
                        float k_2 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e29))) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e35))) + as_type<uint>(2))), 4u)];
                        metal::float4 _e42 = c_1;
                        int _e43 = ii;
                        int _e44 = jj;
                        metal::float4 _e47 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e43, _e44))), P, coarse);
                        c_1 = _e42 + (_e47 * k_2);
                    }
                }
            }
        }
    } else {
        if (d == 1) {
            uint2 loop_bound_2 = uint2(4294967295u);
            bool loop_init_2 = true;
            while(true) {
                if (metal::all(loop_bound_2 == uint2(0u))) { break; }
                loop_bound_2 -= uint2(loop_bound_2.y == 0u, 1u);
                if (!loop_init_2) {
                    int _e93 = ii_1;
                    ii_1 = as_type<int>(as_type<uint>(_e93) + as_type<uint>(1));
                }
                loop_init_2 = false;
                int _e60 = ii_1;
                if (_e60 <= 1) {
                } else {
                    break;
                }
                {
                    jj_1 = -1;
                    uint2 loop_bound_3 = uint2(4294967295u);
                    bool loop_init_3 = true;
                    while(true) {
                        if (metal::all(loop_bound_3 == uint2(0u))) { break; }
                        loop_bound_3 -= uint2(loop_bound_3.y == 0u, 1u);
                        if (!loop_init_3) {
                            int _e90 = jj_1;
                            jj_1 = as_type<int>(as_type<uint>(_e90) + as_type<uint>(1));
                        }
                        loop_init_3 = false;
                        int _e65 = jj_1;
                        if (_e65 <= 1) {
                        } else {
                            break;
                        }
                        {
                            int _e68 = jj_1;
                            int _e74 = ii_1;
                            float k_3 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e68))) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e74))) + as_type<uint>(1))), 4u)];
                            metal::float4 _e81 = c_1;
                            int _e82 = ii_1;
                            int _e83 = jj_1;
                            metal::float4 _e86 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e82, _e83))), P, coarse);
                            c_1 = _e81 + (_e86 * k_3);
                        }
                    }
                }
            }
        } else {
            if (d == 2) {
                uint2 loop_bound_4 = uint2(4294967295u);
                bool loop_init_4 = true;
                while(true) {
                    if (metal::all(loop_bound_4 == uint2(0u))) { break; }
                    loop_bound_4 -= uint2(loop_bound_4.y == 0u, 1u);
                    if (!loop_init_4) {
                        int _e132 = ii_2;
                        ii_2 = as_type<int>(as_type<uint>(_e132) + as_type<uint>(1));
                    }
                    loop_init_4 = false;
                    int _e99 = ii_2;
                    if (_e99 <= 1) {
                    } else {
                        break;
                    }
                    {
                        jj_2 = 0;
                        uint2 loop_bound_5 = uint2(4294967295u);
                        bool loop_init_5 = true;
                        while(true) {
                            if (metal::all(loop_bound_5 == uint2(0u))) { break; }
                            loop_bound_5 -= uint2(loop_bound_5.y == 0u, 1u);
                            if (!loop_init_5) {
                                int _e129 = jj_2;
                                jj_2 = as_type<int>(as_type<uint>(_e129) + as_type<uint>(1));
                            }
                            loop_init_5 = false;
                            int _e104 = jj_2;
                            if (_e104 <= 1) {
                            } else {
                                break;
                            }
                            {
                                int _e107 = jj_2;
                                int _e113 = ii_2;
                                float k_4 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e107))) + as_type<uint>(1))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e113))) + as_type<uint>(2))), 4u)];
                                metal::float4 _e120 = c_1;
                                int _e121 = ii_2;
                                int _e122 = jj_2;
                                metal::float4 _e125 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e121, _e122))), P, coarse);
                                c_1 = _e120 + (_e125 * k_4);
                            }
                        }
                    }
                }
            } else {
                uint2 loop_bound_6 = uint2(4294967295u);
                bool loop_init_6 = true;
                while(true) {
                    if (metal::all(loop_bound_6 == uint2(0u))) { break; }
                    loop_bound_6 -= uint2(loop_bound_6.y == 0u, 1u);
                    if (!loop_init_6) {
                        int _e169 = ii_3;
                        ii_3 = as_type<int>(as_type<uint>(_e169) + as_type<uint>(1));
                    }
                    loop_init_6 = false;
                    int _e136 = ii_3;
                    if (_e136 <= 1) {
                    } else {
                        break;
                    }
                    {
                        jj_3 = 0;
                        uint2 loop_bound_7 = uint2(4294967295u);
                        bool loop_init_7 = true;
                        while(true) {
                            if (metal::all(loop_bound_7 == uint2(0u))) { break; }
                            loop_bound_7 -= uint2(loop_bound_7.y == 0u, 1u);
                            if (!loop_init_7) {
                                int _e166 = jj_3;
                                jj_3 = as_type<int>(as_type<uint>(_e166) + as_type<uint>(1));
                            }
                            loop_init_7 = false;
                            int _e141 = jj_3;
                            if (_e141 <= 1) {
                            } else {
                                break;
                            }
                            {
                                int _e144 = jj_3;
                                int _e150 = ii_3;
                                float k_5 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e144))) + as_type<uint>(1))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e150))) + as_type<uint>(1))), 4u)];
                                metal::float4 _e157 = c_1;
                                int _e158 = ii_3;
                                int _e159 = jj_3;
                                metal::float4 _e162 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e158, _e159))), P, coarse);
                                c_1 = _e157 + (_e162 * k_5);
                            }
                        }
                    }
                }
            }
        }
    }
    float _e172 = c_1.w;
    if (!((_e172 > 0.0))) {
        metal::float4 _e180 = P.wb;
        metal::float3 _e182 = hilite_wb(_e180.xyz);
        metal::float3 source = metal::float3(1.0) / _e182;
        return source / metal::float3(metal::max(source.x, metal::max(source.y, source.z)));
    }
    metal::float4 _e191 = c_1;
    float _e194 = c_1.w;
    return _e191.xyz / metal::float3(_e194);
}

struct hilite_assembleInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_assemble(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> fine_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> coarse [[texture(1)]]
, metal::texture2d<float, metal::access::write> dst [[texture(2)]]
) {
    bool local = {};
    metal::float3 o = {};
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
    metal::int2 opos_1 = static_cast<metal::int2>(id.xy);
    metal::float3 _e20 = gauss_expand(opos_1, P, coarse);
    uint clamped_lod_e23 = metal::min(uint(0), fine_tex.get_num_mip_levels() - 1);
    metal::float4 fine4_ = fine_tex.read(metal::min(metal::uint2(opos_1), metal::uint2(fine_tex.get_width(clamped_lod_e23), fine_tex.get_height(clamped_lod_e23)) - 1), clamped_lod_e23);
    metal::float3 fine = fine4_.xyz;
    float _e27 = P.clip;
    metal::bool3 clipped = fine >= metal::float3(_e27);
    if (metal::all(clipped)) {
        o = _e20;
    } else {
        if (metal::any(clipped)) {
            metal::float3 m_1 = metal::select(metal::float3(1.0), metal::float3(0.0), clipped);
            metal::float4 _e41 = P.wb;
            metal::float3 _e43 = hilite_wb(_e41.xyz);
            float _e46 = P.clip;
            metal::float3 _e47 = hilite_fill(_e20, fine * m_1, m_1, fine, _e43, _e46);
            o = metal::select(fine, metal::max(_e47, fine), clipped);
        } else {
            o = metal::mix(_e20, fine, metal::clamp(4.0 * fine4_.w, 0.0, 1.0));
        }
    }
    metal::float3 _e58 = o;
    dst.write(metal::float4(_e58, 1.0), metal::uint2(opos_1));
    return;
}
