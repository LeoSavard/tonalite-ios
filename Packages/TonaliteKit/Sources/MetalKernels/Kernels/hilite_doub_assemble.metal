// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/hilite_doub_assemble.wgsl` and the files it requires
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
// ---- ingest/hilite_expand.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/assemble.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/hilite_writeback.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/hilite/doub.comp @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
//
// ---- ingest/hilite_doub_assemble.wgsl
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
struct type_10 {
    float inner[5];
};
struct type_14 {
    float inner[9];
};
struct type_15 {
    uint inner[9];
};
constant type_10 W = type_10 {{0.0625, 0.25, 0.375, 0.25, 0.0625}};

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
    metal::int2 ipos_1 = opos / metal::int2(2);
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
                        metal::float4 _e49 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos_1) + as_type<metal::uint2>(metal::int2(_e45, _e46))), coarse_size_1, coarse);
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
                            metal::float4 _e88 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos_1) + as_type<metal::uint2>(metal::int2(_e84, _e85))), coarse_size_1, coarse);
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
                                metal::float4 _e127 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos_1) + as_type<metal::uint2>(metal::int2(_e123, _e124))), coarse_size_1, coarse);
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
                                metal::float4 _e164 = load_coarse(as_type<metal::int2>(as_type<metal::uint2>(ipos_1) + as_type<metal::uint2>(metal::int2(_e160, _e161))), coarse_size_1, coarse);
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

metal::float3 hilite_assemble(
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

float at(
    metal::int2 p_5,
    metal::texture2d<float, metal::access::sample> cfa,
    constant IngestParams& P
) {
    metal::uint2 _e4 = P.in_size;
    metal::int2 _e5 = clamp_px(p_5, _e4);
    uint clamped_lod_e7 = metal::min(uint(0), cfa.get_num_mip_levels() - 1);
    metal::float4 _e7 = cfa.read(metal::min(metal::uint2(_e5), metal::uint2(cfa.get_width(clamped_lod_e7), cfa.get_height(clamped_lod_e7)) - 1), clamped_lod_e7);
    return _e7.x;
}

void put(
    metal::int2 p_6,
    float v,
    metal::texture2d<float, metal::access::write> dst
) {
    dst.write(metal::float4(v, 0.0, 0.0, 0.0), metal::uint2(p_6));
    return;
}

void hilite_writeback(
    metal::int2 ipos,
    metal::float3 estimate,
    uint sensor,
    float clip_2,
    metal::float3 wb_in,
    metal::texture2d<float, metal::access::sample> cfa,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::write> dst
) {
    metal::float3 upsm = {};
    metal::float3 wb_4 = {};
    type_14 c_2 = {};
    type_15 ch = type_15 {{1u, 0u, 1u, 2u, 1u, 2u, 1u, 0u, 1u}};
    metal::float3 sum_1 = metal::float3(0.0);
    metal::float3 n_1 = metal::float3(0.0);
    metal::float3 top_1 = metal::float3(0.0);
    int i = 0;
    int i_1 = 0;
    metal::float4 c_3 = {};
    upsm = estimate;
    float softw = 0.97 * clip_2;
    metal::float3 _e8 = hilite_wb(wb_in);
    wb_4 = _e8;
    if (sensor == 1u) {
        if ((as_type<int>(as_type<uint>(ipos.x) + as_type<uint>(ipos.y)) & 1) == 0) {
            metal::float3 _e19 = upsm;
            upsm = _e19.zyx;
            metal::float3 _e21 = wb_4;
            wb_4 = _e21.zyx;
        }
        metal::int2 o_1 = as_type<metal::int2>(as_type<uint>(3) * as_type<metal::uint2>(ipos));
        float _e25 = at(o_1, cfa, P);
        float _e30 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), cfa, P);
        float _e35 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 2))), cfa, P);
        float _e40 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), cfa, P);
        float _e45 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), cfa, P);
        float _e50 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 2))), cfa, P);
        float _e55 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 0))), cfa, P);
        float _e60 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 1))), cfa, P);
        float _e65 = at(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 2))), cfa, P);
        c_2 = type_14 {{_e25, _e30, _e35, _e40, _e45, _e50, _e55, _e60, _e65}};
        bool loop_init_8 = true;
        while(true) {
            if (!loop_init_8) {
                int _e118 = i;
                i = as_type<int>(as_type<uint>(_e118) + as_type<uint>(1));
            }
            loop_init_8 = false;
            int _e90 = i;
            if (_e90 < 9) {
            } else {
                break;
            }
            {
                int _e93 = i;
                uint k_6 = ch.inner[metal::min(unsigned(_e93), 8u)];
                float _e98 = top_1[metal::min(unsigned(k_6), 2u)];
                int _e99 = i;
                float _e101 = c_2.inner[metal::min(unsigned(_e99), 8u)];
                top_1[metal::min(unsigned(k_6), 2u)] = metal::max(_e98, _e101);
                int _e103 = i;
                float _e105 = c_2.inner[metal::min(unsigned(_e103), 8u)];
                if (_e105 < softw) {
                    float _e108 = sum_1[metal::min(unsigned(k_6), 2u)];
                    int _e109 = i;
                    float _e111 = c_2.inner[metal::min(unsigned(_e109), 8u)];
                    sum_1[metal::min(unsigned(k_6), 2u)] = _e108 + _e111;
                    float _e114 = n_1[metal::min(unsigned(k_6), 2u)];
                    n_1[metal::min(unsigned(k_6), 2u)] = _e114 + 1.0;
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
            metal::float3 _e133 = wb_4;
            metal::float3 _e134 = hilite_fill(_e129, _e130, _e131, _e132, _e133, clip_2);
            bool loop_init_9 = true;
            while(true) {
                if (!loop_init_9) {
                    int _e159 = i_1;
                    i_1 = as_type<int>(as_type<uint>(_e159) + as_type<uint>(1));
                }
                loop_init_9 = false;
                int _e137 = i_1;
                if (_e137 < 9) {
                } else {
                    break;
                }
                {
                    int _e140 = i_1;
                    int _e142 = i_1;
                    float _e144 = c_2.inner[metal::min(unsigned(_e142), 8u)];
                    int _e145 = i_1;
                    uint _e147 = ch.inner[metal::min(unsigned(_e145), 8u)];
                    int _e149 = i_1;
                    float _e151 = c_2.inner[metal::min(unsigned(_e149), 8u)];
                    int _e153 = i_1;
                    float _e155 = c_2.inner[metal::min(unsigned(_e153), 8u)];
                    c_2.inner[metal::min(unsigned(_e140), 8u)] = metal::mix(_e144, metal::max(_e134[metal::min(unsigned(_e147), 2u)], _e151), metal::smoothstep(softw, clip_2, _e155));
                }
            }
        }
        float _e162 = c_2.inner[0];
        put(o_1, _e162, dst);
        float _e168 = c_2.inner[1];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 1))), _e168, dst);
        float _e174 = c_2.inner[2];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(0, 2))), _e174, dst);
        float _e180 = c_2.inner[3];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 0))), _e180, dst);
        float _e186 = c_2.inner[4];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 1))), _e186, dst);
        float _e192 = c_2.inner[5];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(1, 2))), _e192, dst);
        float _e198 = c_2.inner[6];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 0))), _e198, dst);
        float _e204 = c_2.inner[7];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 1))), _e204, dst);
        float _e210 = c_2.inner[8];
        put(as_type<metal::int2>(as_type<metal::uint2>(o_1) + as_type<metal::uint2>(metal::int2(2, 2))), _e210, dst);
        return;
    } else {
        metal::int2 o_2 = as_type<metal::int2>(as_type<uint>(2) * as_type<metal::uint2>(ipos));
        float _e217 = at(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(0, 1))), cfa, P);
        float _e222 = at(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(1, 1))), cfa, P);
        float _e227 = at(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(1, 0))), cfa, P);
        float _e228 = at(o_2, cfa, P);
        c_3 = metal::float4(_e217, _e222, _e227, _e228);
        float _e232 = c_3.x;
        float _e234 = c_3.y;
        float _e237 = c_3.z;
        float _e239 = c_3.w;
        float maxrgb = metal::max(metal::max(_e232, _e234), metal::max(_e237, _e239));
        if (maxrgb > softw) {
            metal::float4 _e247 = c_3;
            metal::float4 m_2 = metal::select(metal::float4(0.0), metal::float4(1.0), _e247 < metal::float4(softw));
            float _e252 = c_3.w;
            float _e256 = c_3.x;
            float _e260 = c_3.z;
            float _e265 = c_3.y;
            metal::float3 sum_2 = metal::float3(_e252 * m_2.w, (_e256 * m_2.x) + (_e260 * m_2.z), _e265 * m_2.y);
            metal::float3 n_2 = metal::float3(m_2.w, m_2.x + m_2.z, m_2.y);
            float _e276 = c_3.w;
            float _e278 = c_3.x;
            float _e280 = c_3.z;
            float _e283 = c_3.y;
            metal::float3 top_2 = metal::float3(_e276, metal::max(_e278, _e280), _e283);
            metal::float3 _e285 = upsm;
            metal::float3 _e286 = wb_4;
            metal::float3 _e287 = hilite_fill(_e285, sum_2, n_2, top_2, _e286, clip_2);
            metal::float4 _e290 = c_3;
            metal::float4 t_2 = metal::smoothstep(metal::float4(softw), metal::float4(clip_2), _e290);
            metal::float4 _e292 = c_3;
            metal::float4 _e298 = c_3;
            c_3 = metal::mix(_e292, metal::max(metal::float4(_e287.y, _e287.z, _e287.y, _e287.x), _e298), t_2);
        }
        float _e302 = c_3.w;
        put(o_2, _e302, dst);
        float _e308 = c_3.z;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(1, 0))), _e308, dst);
        float _e314 = c_3.x;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(0, 1))), _e314, dst);
        float _e320 = c_3.y;
        put(as_type<metal::int2>(as_type<metal::uint2>(o_2) + as_type<metal::uint2>(metal::int2(1, 1))), _e320, dst);
        return;
    }
}

struct hilite_doub_assembleInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void hilite_doub_assemble(
  metal::uint3 id [[thread_position_in_grid]]
, metal::texture2d<float, metal::access::sample> coarse [[texture(2)]]
, metal::texture2d<float, metal::access::sample> fine_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> cfa [[texture(0)]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::write> dst [[texture(3)]]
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
    metal::int2 ipos_2 = static_cast<metal::int2>(id.xy);
    float _e24 = P.clip;
    metal::float4 _e27 = P.wb;
    metal::float3 _e29 = hilite_assemble(ipos_2, metal::uint2(coarse.get_width(), coarse.get_height()), _e24, _e27.xyz, coarse, fine_tex);
    uint _e32 = P.sensor;
    float _e35 = P.clip;
    metal::float4 _e38 = P.wb;
    hilite_writeback(ipos_2, _e29, _e32, _e35, _e38.xyz, cfa, P, dst);
    return;
}
