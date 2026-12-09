// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ingest/rcd_rb_green.wgsl` and the files it requires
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
// ---- ingest/rcd_rb_green.wgsl
// SPDX-License-Identifier: BSD-2-Clause
// Copyright 2019 Johannes Hanika (vkdt). WGSL port copyright Tonalité contributors.
// Ported to WGSL for Tonalité by LeoSavard, from vkdt by hanatos on GitHub: https://github.com/hanatos/vkdt
// The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub).
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that
// the conditions of the BSD 2-Clause licence are met; see NOTICE and THIRD_PARTY_NOTICES.md for the full text.
// Ported from vkdt src/pipe/modules/demosaic/rcd_fill.comp ("rb@g") and its output step @ 13756b3e18143f0f468b4a0cf34d6e787fcf2819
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
    uint i_1 = (naga_mod(p.y, 6u) * 6u) + naga_mod(p.x, 6u);
    return pattern.inner[metal::min(unsigned(naga_div(i_1, 4u)), 8u)][metal::min(unsigned(naga_mod(i_1, 4u)), 3u)];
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
    float x_4 = metal::clamp(m, 0.0, 1.0);
    float x2_ = x_4 * x_4;
    return x2_ * x2_;
}

metal::float2 hilite_solve(
    metal::float3 u,
    metal::float3 t,
    metal::float3 k_1
) {
    metal::float3 kn = k_1 / metal::float3((k_1.x + k_1.y) + k_1.z);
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
    float clip_1
) {
    metal::float3 k_2 = {};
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
    k_2 = metal::select(metal::float3(0.0), metal::float3(1.0), got);
    t_1 = metal::select(top, v, got) * wb;
    est = uw;
    if (metal::any(got)) {
        metal::float3 _e35 = t_1;
        metal::float3 _e36 = k_2;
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
        k_2[metal::min(unsigned(_e76), 2u)] = 1.0;
        metal::float3 _e79 = t_1;
        metal::float3 _e80 = k_2;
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
    return metal::min(_e107 / wb, metal::float3(16.0 * clip_1));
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

metal::int2 px(
    int x,
    int y,
    constant IngestParams& P,
    thread metal::int2& ipos
) {
    metal::int2 _e3 = ipos;
    metal::uint2 _e8 = P.in_size;
    metal::int2 _e9 = clamp_px(as_type<metal::int2>(as_type<metal::uint2>(_e3) + as_type<metal::uint2>(metal::int2(x, y))), _e8);
    return _e9;
}

float sg(
    int x_1,
    int y_1,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> g_tex,
    thread metal::int2& ipos
) {
    metal::int2 _e3 = px(x_1, y_1, P, ipos);
    uint clamped_lod_e5 = metal::min(uint(0), g_tex.get_num_mip_levels() - 1);
    metal::float4 _e5 = g_tex.read(metal::min(metal::uint2(_e3), metal::uint2(g_tex.get_width(clamped_lod_e5), g_tex.get_height(clamped_lod_e5)) - 1), clamped_lod_e5);
    return _e5.x;
}

float vh(
    int x_2,
    int y_2,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> vh_tex,
    thread metal::int2& ipos
) {
    metal::int2 _e3 = px(x_2, y_2, P, ipos);
    uint clamped_lod_e5 = metal::min(uint(0), vh_tex.get_num_mip_levels() - 1);
    metal::float4 _e5 = vh_tex.read(metal::min(metal::uint2(_e3), metal::uint2(vh_tex.get_width(clamped_lod_e5), vh_tex.get_height(clamped_lod_e5)) - 1), clamped_lod_e5);
    return _e5.x;
}

float sc(
    int c_2,
    int x_3,
    int y_3,
    constant IngestParams& P,
    metal::texture2d<float, metal::access::sample> rb_tex,
    thread metal::int2& ipos
) {
    metal::int2 _e4 = px(x_3, y_3, P, ipos);
    uint clamped_lod_e6 = metal::min(uint(0), rb_tex.get_num_mip_levels() - 1);
    metal::float4 v_1 = rb_tex.read(metal::min(metal::uint2(_e4), metal::uint2(rb_tex.get_width(clamped_lod_e6), rb_tex.get_height(clamped_lod_e6)) - 1), clamped_lod_e6);
    return (c_2 == 0) ? v_1.x : v_1.z;
}

struct rcd_rb_greenInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void rcd_rb_green(
  metal::uint3 id [[thread_position_in_grid]]
, constant IngestParams& P [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> vh_tex [[texture(0)]]
, metal::texture2d<float, metal::access::sample> g_tex [[texture(1)]]
, metal::texture2d<float, metal::access::sample> rb_tex [[texture(2)]]
, metal::texture2d<float, metal::access::sample> norm_tex [[texture(3)]]
, metal::texture2d<float, metal::access::write> rgb_out [[texture(4)]]
) {
    metal::int2 ipos = {};
    bool local = {};
    metal::float3 rgb = metal::float3(0.0);
    metal::float2 out = metal::float2(0.0);
    int k = 0;
    float clip = 0.0;
    int j = 0;
    int i = {};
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
    metal::int2 _e25 = ipos;
    int _e26 = rgGB(_e25);
    if (_e26 != 1) {
        metal::int2 _e31 = ipos;
        uint clamped_lod_e33 = metal::min(uint(0), rb_tex.get_num_mip_levels() - 1);
        metal::float4 v_2 = rb_tex.read(metal::min(metal::uint2(_e31), metal::uint2(rb_tex.get_width(clamped_lod_e33), rb_tex.get_height(clamped_lod_e33)) - 1), clamped_lod_e33);
        float _e37 = sg(0, 0, P, g_tex, ipos);
        rgb = metal::float3(v_2.x, _e37, v_2.z);
    } else {
        float _e43 = vh(0, 0, P, vh_tex, ipos);
        float _e46 = vh(-1, -1, P, vh_tex, ipos);
        float _e49 = vh(1, -1, P, vh_tex, ipos);
        float _e53 = vh(-1, 1, P, vh_tex, ipos);
        float _e57 = vh(1, 1, P, vh_tex, ipos);
        float vhn = 0.25 * (((_e46 + _e49) + _e53) + _e57);
        float _e61 = discriminator(_e43, vhn);
        float _e64 = sg(0, 0, P, g_tex, ipos);
        float _e67 = sg(0, -2, P, g_tex, ipos);
        float N1_ = 0.00001 + metal::abs(_e64 - _e67);
        float _e73 = sg(0, 0, P, g_tex, ipos);
        float _e76 = sg(0, 2, P, g_tex, ipos);
        float S1_ = 0.00001 + metal::abs(_e73 - _e76);
        float _e82 = sg(0, 0, P, g_tex, ipos);
        float _e85 = sg(-2, 0, P, g_tex, ipos);
        float W1_ = 0.00001 + metal::abs(_e82 - _e85);
        float _e91 = sg(0, 0, P, g_tex, ipos);
        float _e94 = sg(2, 0, P, g_tex, ipos);
        float E1_ = 0.00001 + metal::abs(_e91 - _e94);
        uint2 loop_bound = uint2(4294967295u);
        bool loop_init = true;
        while(true) {
            if (metal::all(loop_bound == uint2(0u))) { break; }
            loop_bound -= uint2(loop_bound.y == 0u, 1u);
            if (!loop_init) {
                int _e217 = k;
                k = as_type<int>(as_type<uint>(_e217) + as_type<uint>(1));
            }
            loop_init = false;
            int _e103 = k;
            if (_e103 < 2) {
            } else {
                break;
            }
            {
                int _e106 = k;
                int c_3 = (_e106 == 0) ? 0 : 2;
                float _e114 = sc(c_3, 0, -1, P, rb_tex, ipos);
                float _e117 = sc(c_3, 0, 1, P, rb_tex, ipos);
                float SNabs = metal::abs(_e114 - _e117);
                float _e122 = sc(c_3, -1, 0, P, rb_tex, ipos);
                float _e125 = sc(c_3, 1, 0, P, rb_tex, ipos);
                float EWabs = metal::abs(_e122 - _e125);
                float _e131 = sc(c_3, 0, -1, P, rb_tex, ipos);
                float _e134 = sc(c_3, 0, -3, P, rb_tex, ipos);
                float N_grad = (N1_ + SNabs) + metal::abs(_e131 - _e134);
                float _e141 = sc(c_3, 0, 1, P, rb_tex, ipos);
                float _e144 = sc(c_3, 0, 3, P, rb_tex, ipos);
                float S_grad = (S1_ + SNabs) + metal::abs(_e141 - _e144);
                float _e151 = sc(c_3, -1, 0, P, rb_tex, ipos);
                float _e154 = sc(c_3, -3, 0, P, rb_tex, ipos);
                float W_grad = (W1_ + EWabs) + metal::abs(_e151 - _e154);
                float _e161 = sc(c_3, 1, 0, P, rb_tex, ipos);
                float _e164 = sc(c_3, 3, 0, P, rb_tex, ipos);
                float E_grad = (E1_ + EWabs) + metal::abs(_e161 - _e164);
                float _e170 = sc(c_3, 0, -1, P, rb_tex, ipos);
                float _e173 = sg(0, -1, P, g_tex, ipos);
                float N_est = _e170 - _e173;
                float _e177 = sc(c_3, 0, 1, P, rb_tex, ipos);
                float _e180 = sg(0, 1, P, g_tex, ipos);
                float S_est = _e177 - _e180;
                float _e184 = sc(c_3, -1, 0, P, rb_tex, ipos);
                float _e187 = sg(-1, 0, P, g_tex, ipos);
                float W_est = _e184 - _e187;
                float _e191 = sc(c_3, 1, 0, P, rb_tex, ipos);
                float _e194 = sg(1, 0, P, g_tex, ipos);
                float E_est = _e191 - _e194;
                float v_est = ((N_grad * S_est) + (S_grad * N_est)) / (N_grad + S_grad);
                float h_est = ((E_grad * W_est) + (W_grad * E_est)) / (E_grad + W_grad);
                int _e206 = k;
                float _e210 = sg(0, 0, P, g_tex, ipos);
                out[metal::min(unsigned(_e206), 1u)] = metal::clamp(_e210 + metal::mix(v_est, h_est, _e61), 0.0, 65535.0);
            }
        }
        float _e220 = out.x;
        float _e223 = sg(0, 0, P, g_tex, ipos);
        float _e225 = out.y;
        rgb = metal::float3(_e220, _e223, _e225);
    }
    uint2 loop_bound_1 = uint2(4294967295u);
    bool loop_init_1 = true;
    while(true) {
        if (metal::all(loop_bound_1 == uint2(0u))) { break; }
        loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
        if (!loop_init_1) {
            int _e255 = j;
            j = as_type<int>(as_type<uint>(_e255) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e231 = j;
        if (_e231 <= 1) {
        } else {
            break;
        }
        {
            i = 0;
            uint2 loop_bound_2 = uint2(4294967295u);
            bool loop_init_2 = true;
            while(true) {
                if (metal::all(loop_bound_2 == uint2(0u))) { break; }
                loop_bound_2 -= uint2(loop_bound_2.y == 0u, 1u);
                if (!loop_init_2) {
                    int _e252 = i;
                    i = as_type<int>(as_type<uint>(_e252) + as_type<uint>(1));
                }
                loop_init_2 = false;
                int _e236 = i;
                if (_e236 <= 1) {
                } else {
                    break;
                }
                {
                    int _e240 = i;
                    int _e241 = j;
                    metal::int2 _e242 = px(_e240, _e241, P, ipos);
                    uint clamped_lod_e244 = metal::min(uint(0), norm_tex.get_num_mip_levels() - 1);
                    metal::float4 _e244 = norm_tex.read(metal::min(metal::uint2(_e242), metal::uint2(norm_tex.get_width(clamped_lod_e244), norm_tex.get_height(clamped_lod_e244)) - 1), clamped_lod_e244);
                    float _e248 = P.clip;
                    if (_e244.x >= _e248) {
                        clip = 1.0;
                    }
                }
            }
        }
    }
    metal::int2 _e259 = ipos;
    metal::float3 _e260 = rgb;
    metal::float4 _e263 = P.wb;
    float _e266 = clip;
    rgb_out.write(metal::float4(_e260 / _e263.xyz, _e266), metal::uint2(_e259));
    return;
}
