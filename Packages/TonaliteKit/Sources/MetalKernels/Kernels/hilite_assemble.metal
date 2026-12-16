// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ingest/hilite_assemble.wgsl` and the files it requires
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
// ---- ingest/hilite_expand.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/assemble.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
struct type_11 {
    float inner[5];
};
constant type_11 W = type_11 {{0.0625, 0.25, 0.375, 0.25, 0.0625}};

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

metal::float4 hilite_coarse(
    metal::int2 p_2,
    metal::texture2d<float, metal::access::sample> coarse
) {
    uint clamped_lod_e3 = metal::min(uint(0), coarse.get_num_mip_levels() - 1);
    metal::float4 _e3 = coarse.read(metal::min(metal::uint2(p_2), metal::uint2(coarse.get_width(clamped_lod_e3), coarse.get_height(clamped_lod_e3)) - 1), clamped_lod_e3);
    return _e3;
}

metal::float4 load_coarse(
    metal::int2 p_3,
    metal::uint2 coarse_size,
    metal::texture2d<float, metal::access::sample> coarse
) {
    metal::int2 _e2 = clamp_px(p_3, coarse_size);
    metal::float4 _e3 = hilite_coarse(_e2, coarse);
    return metal::float4(_e3.xyz * _e3.w, _e3.w);
}

metal::float3 gauss_expand(
    metal::int2 opos,
    metal::uint2 coarse_size_1,
    metal::float3 wb_2,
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
    metal::int2 ipos = opos / metal::int2(2);
    int d = as_type<int>(as_type<uint>(opos.x & 1) + as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(opos.y & 1))));
    if (d == 0) {
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                int _e56 = ii;
                ii = as_type<int>(as_type<uint>(_e56) + as_type<uint>(1));
            }
            loop_init = false;
            int _e23 = ii;
            if (_e23 <= 1) {
            } else {
                break;
            }
            {
                jj = -1;
                bool loop_init_1 = true;
                while(true) {
                    if (!loop_init_1) {
                        int _e53 = jj;
                        jj = as_type<int>(as_type<uint>(_e53) + as_type<uint>(1));
                    }
                    loop_init_1 = false;
                    int _e28 = jj;
                    if (_e28 <= 1) {
                    } else {
                        break;
                    }
                    {
                        int _e31 = jj;
                        int _e37 = ii;
                        float k_2 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e31))) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e37))) + as_type<uint>(2))), 4u)];
                        metal::float4 _e44 = c_1;
                        int _e45 = ii;
                        int _e46 = jj;
                        metal::float4 _e49 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e45, _e46))), coarse_size_1, coarse);
                        c_1 = _e44 + (_e49 * k_2);
                    }
                }
            }
        }
    } else {
        if (d == 1) {
            bool loop_init_2 = true;
            while(true) {
                if (!loop_init_2) {
                    int _e95 = ii_1;
                    ii_1 = as_type<int>(as_type<uint>(_e95) + as_type<uint>(1));
                }
                loop_init_2 = false;
                int _e62 = ii_1;
                if (_e62 <= 1) {
                } else {
                    break;
                }
                {
                    jj_1 = -1;
                    bool loop_init_3 = true;
                    while(true) {
                        if (!loop_init_3) {
                            int _e92 = jj_1;
                            jj_1 = as_type<int>(as_type<uint>(_e92) + as_type<uint>(1));
                        }
                        loop_init_3 = false;
                        int _e67 = jj_1;
                        if (_e67 <= 1) {
                        } else {
                            break;
                        }
                        {
                            int _e70 = jj_1;
                            int _e76 = ii_1;
                            float k_3 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e70))) + as_type<uint>(2))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e76))) + as_type<uint>(1))), 4u)];
                            metal::float4 _e83 = c_1;
                            int _e84 = ii_1;
                            int _e85 = jj_1;
                            metal::float4 _e88 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e84, _e85))), coarse_size_1, coarse);
                            c_1 = _e83 + (_e88 * k_3);
                        }
                    }
                }
            }
        } else {
            if (d == 2) {
                bool loop_init_4 = true;
                while(true) {
                    if (!loop_init_4) {
                        int _e134 = ii_2;
                        ii_2 = as_type<int>(as_type<uint>(_e134) + as_type<uint>(1));
                    }
                    loop_init_4 = false;
                    int _e101 = ii_2;
                    if (_e101 <= 1) {
                    } else {
                        break;
                    }
                    {
                        jj_2 = 0;
                        bool loop_init_5 = true;
                        while(true) {
                            if (!loop_init_5) {
                                int _e131 = jj_2;
                                jj_2 = as_type<int>(as_type<uint>(_e131) + as_type<uint>(1));
                            }
                            loop_init_5 = false;
                            int _e106 = jj_2;
                            if (_e106 <= 1) {
                            } else {
                                break;
                            }
                            {
                                int _e109 = jj_2;
                                int _e115 = ii_2;
                                float k_4 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e109))) + as_type<uint>(1))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e115))) + as_type<uint>(2))), 4u)];
                                metal::float4 _e122 = c_1;
                                int _e123 = ii_2;
                                int _e124 = jj_2;
                                metal::float4 _e127 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e123, _e124))), coarse_size_1, coarse);
                                c_1 = _e122 + (_e127 * k_4);
                            }
                        }
                    }
                }
            } else {
                bool loop_init_6 = true;
                while(true) {
                    if (!loop_init_6) {
                        int _e171 = ii_3;
                        ii_3 = as_type<int>(as_type<uint>(_e171) + as_type<uint>(1));
                    }
                    loop_init_6 = false;
                    int _e138 = ii_3;
                    if (_e138 <= 1) {
                    } else {
                        break;
                    }
                    {
                        jj_3 = 0;
                        bool loop_init_7 = true;
                        while(true) {
                            if (!loop_init_7) {
                                int _e168 = jj_3;
                                jj_3 = as_type<int>(as_type<uint>(_e168) + as_type<uint>(1));
                            }
                            loop_init_7 = false;
                            int _e143 = jj_3;
                            if (_e143 <= 1) {
                            } else {
                                break;
                            }
                            {
                                int _e146 = jj_3;
                                int _e152 = ii_3;
                                float k_5 = W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e146))) + as_type<uint>(1))), 4u)] * W.inner[metal::min(unsigned(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(2) * as_type<uint>(_e152))) + as_type<uint>(1))), 4u)];
                                metal::float4 _e159 = c_1;
                                int _e160 = ii_3;
                                int _e161 = jj_3;
                                metal::float4 _e164 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos) + as_type<metal::uint2>(metal::int2(_e160, _e161))), coarse_size_1, coarse);
                                c_1 = _e159 + (_e164 * k_5);
                            }
                        }
                    }
                }
            }
        }
    }
    float _e174 = c_1.w;
    if (!((_e174 > 0.0))) {
        metal::float3 _e180 = hilite_wb(wb_2);
        metal::float3 source = metal::float3(1.0) / _e180;
        return source / metal::float3(metal::max(source.x, metal::max(source.y, source.z)));
    }
    metal::float4 _e189 = c_1;
    float _e192 = c_1.w;
    return _e189.xyz / metal::float3(_e192);
}

metal::float4 hilite_fine(
    metal::int2 p_4,
    metal::texture2d<float, metal::access::sample> fine_tex
) {
    uint clamped_lod_e3 = metal::min(uint(0), fine_tex.get_num_mip_levels() - 1);
    metal::float4 _e3 = fine_tex.read(metal::min(metal::uint2(p_4), metal::uint2(fine_tex.get_width(clamped_lod_e3), fine_tex.get_height(clamped_lod_e3)) - 1), clamped_lod_e3);
    return _e3;
}

metal::float3 hilite_assemble_1(
    metal::int2 opos_1,
    metal::uint2 coarse_size_2,
    float clip_1,
    metal::float3 wb_3,
    metal::texture2d<float, metal::access::sample> coarse,
    metal::texture2d<float, metal::access::sample> fine_tex
) {
    metal::float3 o = {};
    metal::float3 _e4 = gauss_expand(opos_1, coarse_size_2, wb_3, coarse);
    metal::float4 _e5 = hilite_fine(opos_1, fine_tex);
    metal::float3 fine = _e5.xyz;
    metal::bool3 clipped = fine >= metal::float3(clip_1);
    if (metal::all(clipped)) {
        o = _e4;
    } else {
        if (metal::any(clipped)) {
            metal::float3 m_1 = metal::select(metal::float3(1.0), metal::float3(0.0), clipped);
            metal::float3 _e18 = hilite_wb(wb_3);
            metal::float3 _e19 = hilite_fill(_e4, fine * m_1, m_1, fine, _e18, clip_1);
            o = metal::select(fine, metal::max(_e19, fine), clipped);
        } else {
            o = metal::mix(_e4, fine, metal::clamp(4.0 * _e5.w, 0.0, 1.0));
        }
    }
    metal::float3 _e29 = o;
    return _e29;
}

struct hilite_assembleInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_assemble(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> coarse [[texture(1)]]
, metal::texture2d<float, metal::access::sample> fine_tex [[texture(0)]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(2)]]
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
    metal::int2 opos_2 = static_cast<metal::int2>(id.xy);
    metal::uint2 _e22 = P.in_size;
    float _e25 = P.clip;
    metal::float4 _e28 = P.wb;
    metal::float3 _e30 = hilite_assemble_1(opos_2, _e22, _e25, _e28.xyz, coarse, fine_tex);
    dst.write(metal::float4(_e30, 1.0), metal::uint2(opos_2));
    return;
}
