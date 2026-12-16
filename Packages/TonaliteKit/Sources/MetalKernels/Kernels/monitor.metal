// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/monitor.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/monitor_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- raw/btp2.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The iPhone's 'btp2' Bayer frames (`kCVPixelFormatType_96VersatileBayerPacked12`), as measured on the owner's
// iPhone and confirmed against Apple's ProRes RAW encoder (tonality-nle's docs/research/OPEN-GATE.md, "The frames:
// format"): 12-bit sensels, two in three bytes — the first's bits 11–4, the second's bits 11–4, then their bits
// 3–0, the first's in the low half — so a group of eight sensels in three little-endian 32-bit words.
//
// ---- video/hlg.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// HLG (ITU-R BT.2100) and BT.2020 Y′CbCr in 10 bits, narrow range: the signal an iPhone records and plays.
//
// ---- video/waveform.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Waveforms: for each column of a picture, how many of its pixels sit at each signal level, in four channels (R′,
// G′, B′, then Y′). ios/preview.wgsl counts them into an array of `WAVE_BINS` counters, ios/waveform.wgsl draws
// them; the array is laid out channel by channel, then level by level (0 at the bottom), then column by column.
//
// ---- ios/monitor.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct MonitorParams {
    metal::uint2 blocks;
    metal::uint2 size;
    uint scale;
    uint look;
    uint overlay;
    uint waves;
    uint phase;
    uint slot;
    float black;
    float white;
    float clip;
    float exposure_scale;
    float clip_white;
    uint _pad;
    metal::float3x3 to_output;
};
struct type_9 {
    metal::atomic_uint inner[524288];
};
struct type_10 {
    metal::atomic_uint inner[16];
};
struct type_11 {
    metal::atomic_uint inner[3];
};
constant uint WAVE_COLUMNS = 512u;
constant uint WAVE_LEVELS = 256u;
constant uint WAVE_BINS = 524288u;
constant float WAVE_STOPS = 12.0;
constant float NEAR = 0.70710677;
constant float DARK = 0.001953125;
constant float GREY = 0.047646;
constant float SHOULDER = 0.5;
constant float FINAL_GREY = 0.45;
constant float FINAL_UNDER = 1.5;
constant float FINAL_OVER = 1.2;
constant float FINAL_TOE = 0.02;
constant float FINAL_SATURATION = 1.25;

uint btp2_byte(
    metal::uint3 w_1,
    uint i_1
) {
    return (w_1[metal::min(unsigned(i_1 / 4u), 2u)] >> (8u * (i_1 % 4u))) & 255u;
}

uint btp2_sensel(
    metal::uint3 w_2,
    uint k
) {
    uint pair = 3u * (k / 2u);
    uint _e8 = btp2_byte(w_2, pair + 2u);
    if ((k & 1u) == 0u) {
        uint _e13 = btp2_byte(w_2, pair);
        return (_e13 << 4u) | (_e8 & 15u);
    }
    uint _e21 = btp2_byte(w_2, pair + 1u);
    return (_e21 << 4u) | (_e8 >> 4u);
}

float hlg_oetf(
    float e
) {
    float x_1 = metal::clamp(e, 0.0, 1.0);
    if (x_1 <= 0.083333336) {
        return metal::sqrt(3.0 * x_1);
    }
    return (0.17883277 * metal::log((12.0 * x_1) - 0.28466892)) + 0.5599107;
}

metal::float3 hlg_oetf3_(
    metal::float3 e_1
) {
    float _e2 = hlg_oetf(e_1.x);
    float _e4 = hlg_oetf(e_1.y);
    float _e6 = hlg_oetf(e_1.z);
    return metal::float3(_e2, _e4, _e6);
}

metal::float3 ycbcr_2020_(
    metal::float3 rgb_1
) {
    float y_2 = ((0.2627 * rgb_1.x) + (0.678 * rgb_1.y)) + (0.0593 * rgb_1.z);
    return metal::float3(y_2, (rgb_1.z - y_2) / 1.8814, (rgb_1.x - y_2) / 1.4746);
}

metal::float3 hlg_ycc(
    metal::float3 cam,
    metal::float3x3 to_output
) {
    metal::float3 _e6 = hlg_oetf3_(metal::max(to_output * cam, metal::float3(0.0)));
    metal::float3 _e7 = ycbcr_2020_(_e6);
    return _e7;
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint narrow_10_luma(
    float y
) {
    return naga_f2u32(metal::clamp(metal::rint(64.0 + (876.0 * y)), 64.0, 940.0));
}

uint narrow_10_chroma(
    float c
) {
    return naga_f2u32(metal::clamp(metal::rint(512.0 + (896.0 * c)), 64.0, 960.0));
}

uint wave_level(
    float v
) {
    return naga_f2u32(metal::clamp(metal::rint(v * 255.0), 0.0, 255.0));
}

uint wave_bin(
    uint channel,
    uint level,
    uint column
) {
    return (((channel * WAVE_LEVELS) + level) * WAVE_COLUMNS) + column;
}

float level_1(
    uint raw,
    constant MonitorParams& P
) {
    float _e4 = P.black;
    float _e8 = P.white;
    float _e11 = P.black;
    return metal::max((static_cast<float>(raw) - _e4) / (_e8 - _e11), 0.0);
}

uint stops_level(
    float v_1
) {
    uint _e8 = wave_level((metal::log2(metal::max(v_1, 0.00024414063)) + WAVE_STOPS) / WAVE_STOPS);
    return _e8;
}

float luma_2020_(
    metal::float3 c_1
) {
    return metal::dot(c_1, metal::float3(0.2627, 0.678, 0.0593));
}

metal::float3 bt709_of_2020_(
    metal::float3 c_2
) {
    return metal::float3(((1.6605 * c_2.x) - (0.5876 * c_2.y)) - (0.0728 * c_2.z), ((-0.1246 * c_2.x) + (1.1329 * c_2.y)) - (0.0083 * c_2.z), ((-0.0182 * c_2.x) - (0.1006 * c_2.y)) + (1.1187 * c_2.z));
}

metal::float3 bt2020_of_709_(
    metal::float3 c_3
) {
    return metal::float3(((0.6274 * c_3.x) + (0.3293 * c_3.y)) + (0.0433 * c_3.z), ((0.0691 * c_3.x) + (0.9195 * c_3.y)) + (0.0114 * c_3.z), ((0.0164 * c_3.x) + (0.088 * c_3.y)) + (0.8956 * c_3.z));
}

float shoulder(
    float x,
    float w_3
) {
    if (x <= SHOULDER) {
        return x;
    }
    float u = (x - SHOULDER) / 0.5;
    float top = metal::max(w_3 - SHOULDER, 0.5) / 0.5;
    return SHOULDER + (0.5 * metal::min((u * (1.0 + (u / (top * top)))) / (1.0 + u), 1.0));
}

float final_curve(
    float v_2
) {
    float y_1 = {};
    float t = metal::log2(metal::max(v_2, 0.000001) / 0.18);
    y_1 = FINAL_GREY * metal::exp2(((t < 0.0) ? FINAL_UNDER : FINAL_OVER) * t);
    float _e16 = y_1;
    float _e17 = y_1;
    float _e19 = y_1;
    y_1 = (_e16 * _e17) / (_e19 + FINAL_TOE);
    float _e24 = y_1;
    if (_e24 > 1.0) {
        float _e29 = y_1;
        y_1 = 1.0 + ((3.7778618 - 1.0) * (1.0 - metal::exp(-((_e29 - 1.0)) / (3.7778618 - 1.0))));
    }
    float _e42 = y_1;
    return _e42;
}

metal::float3 look(
    metal::float3 lin,
    constant MonitorParams& P
) {
    uint _e3 = P.look;
    if (_e3 == 2u) {
        metal::float3 d = metal::max(lin / metal::float3(0.2647), metal::float3(0.0));
        float _e12 = luma_2020_(d);
        metal::float3 s = metal::max(metal::float3(_e12) + ((d - metal::float3(_e12)) * FINAL_SATURATION), metal::float3(0.0));
        float _e23 = final_curve(s.x);
        float _e25 = final_curve(s.y);
        float _e27 = final_curve(s.z);
        metal::float3 y_3 = metal::float3(_e23, _e25, _e27);
        metal::float3 _e36 = hlg_oetf3_(metal::clamp(y_3 * 0.2647, metal::float3(0.0), metal::float3(1.0)));
        return _e36;
    }
    uint _e39 = P.look;
    if (_e39 == 1u) {
        metal::float3 _e45 = bt709_of_2020_(lin / metal::float3(0.2647));
        metal::float3 d_1 = metal::max(_e45, metal::float3(0.0));
        float w_4 = P.clip_white;
        float _e53 = shoulder(d_1.x, w_4);
        float _e55 = shoulder(d_1.y, w_4);
        float _e57 = shoulder(d_1.z, w_4);
        metal::float3 s_1 = metal::float3(_e53, _e55, _e57);
        metal::float3 _e59 = bt2020_of_709_(s_1);
        metal::float3 _e65 = hlg_oetf3_(metal::max(_e59, metal::float3(0.0)) * 0.2647);
        return _e65;
    }
    metal::float3 _e71 = hlg_oetf3_(metal::clamp(lin, metal::float3(0.0), metal::float3(1.0)));
    return _e71;
}

metal::float3 false_colour(
    float peak_1,
    float stops,
    float grey,
    constant MonitorParams& P
) {
    float _e5 = P.clip;
    if (peak_1 >= _e5) {
        return metal::float3(0.9, 0.1, 0.1);
    }
    float _e13 = P.clip;
    if (peak_1 >= (_e13 * NEAR)) {
        return metal::float3(0.9, 0.85, 0.15);
    }
    if (metal::abs(stops - 1.0) <= 0.33333334) {
        return metal::float3(0.9, 0.5, 0.7);
    }
    if (metal::abs(stops) <= 0.33333334) {
        return metal::float3(0.25, 0.8, 0.3);
    }
    if (stops < -5.0) {
        return metal::float3(0.5, 0.2, 0.7);
    }
    if (stops <= -3.0) {
        return metal::float3(0.2, 0.4, 0.9);
    }
    return metal::float3(0.8 * grey);
}

struct monitorInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void monitor(
  metal::uint3 id [[thread_position_in_grid]]
, uint li [[thread_index_in_threadgroup]]
, constant MonitorParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> words [[texture(0)]]
, metal::texture2d<float, metal::access::write> picture [[texture(1)]]
, device type_9& bins [[buffer(1)]]
, device type_10& counts [[buffer(2)]]
, threadgroup type_11& sums
) {
    bool local = {};
    metal::float3 sum = metal::float3(0.0);
    float peak = 0.0;
    uint clipped = 0u;
    uint near = 0u;
    uint j = 0u;
    uint group = {};
    metal::uint3 w = {};
    uint i = {};
    bool local_1 = {};
    bool local_2 = {};
    metal::float3 rgb = {};
    if (li == 0u) {
        metal::atomic_store_explicit(&sums.inner[0], 0u, metal::memory_order_relaxed);
        metal::atomic_store_explicit(&sums.inner[1], 0u, metal::memory_order_relaxed);
        metal::atomic_store_explicit(&sums.inner[2], 0u, metal::memory_order_relaxed);
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    uint _e17 = P.size.x;
    if (id.x < _e17) {
        uint _e25 = P.size.y;
        local = id.y < _e25;
    } else {
        local = false;
    }
    bool _e28 = local;
    if (_e28) {
        uint _e32 = P.scale;
        uint side = 2u * _e32;
        metal::uint2 p0_ = side * id.xy;
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                uint _e160 = j;
                j = _e160 + 1u;
            }
            loop_init = false;
            uint _e47 = j;
            if (_e47 < side) {
            } else {
                break;
            }
            {
                uint _e50 = j;
                uint y_4 = p0_.y + _e50;
                group = 4294967295u;
                w = metal::uint3(0u);
                i = 0u;
                bool loop_init_1 = true;
                while(true) {
                    if (!loop_init_1) {
                        uint _e157 = i;
                        i = _e157 + 1u;
                    }
                    loop_init_1 = false;
                    uint _e59 = i;
                    if (_e59 < side) {
                    } else {
                        break;
                    }
                    {
                        uint _e62 = i;
                        uint x_2 = p0_.x + _e62;
                        uint _e66 = group;
                        if ((x_2 / 8u) != _e66) {
                            group = x_2 / 8u;
                            uint _e72 = group;
                            uint clamped_lod_e76 = metal::min(uint(0), words.get_num_mip_levels() - 1);
                            metal::uint4 _e76 = words.read(metal::min(metal::uint2(metal::uint2(3u * _e72, y_4)), metal::uint2(words.get_width(clamped_lod_e76), words.get_height(clamped_lod_e76)) - 1), clamped_lod_e76);
                            uint _e80 = group;
                            uint clamped_lod_e86 = metal::min(uint(0), words.get_num_mip_levels() - 1);
                            metal::uint4 _e86 = words.read(metal::min(metal::uint2(metal::uint2((3u * _e80) + 1u, y_4)), metal::uint2(words.get_width(clamped_lod_e86), words.get_height(clamped_lod_e86)) - 1), clamped_lod_e86);
                            uint _e90 = group;
                            uint clamped_lod_e96 = metal::min(uint(0), words.get_num_mip_levels() - 1);
                            metal::uint4 _e96 = words.read(metal::min(metal::uint2(metal::uint2((3u * _e90) + 2u, y_4)), metal::uint2(words.get_width(clamped_lod_e96), words.get_height(clamped_lod_e96)) - 1), clamped_lod_e96);
                            w = metal::uint3(_e76.x, _e86.x, _e96.x);
                        }
                        metal::uint3 _e99 = w;
                        uint _e102 = btp2_sensel(_e99, x_2 % 8u);
                        float _e103 = level_1(_e102, P);
                        metal::uint2 odd = metal::uint2(x_2 & 1u, y_4 & 1u);
                        if (odd.x == 0u) {
                            local_1 = odd.y == 0u;
                        } else {
                            local_1 = false;
                        }
                        bool _e118 = local_1;
                        if (_e118) {
                            float _e120 = sum.z;
                            sum.z = _e120 + _e103;
                        } else {
                            if (odd.x == 1u) {
                                local_2 = odd.y == 1u;
                            } else {
                                local_2 = false;
                            }
                            bool _e131 = local_2;
                            if (_e131) {
                                float _e133 = sum.x;
                                sum.x = _e133 + _e103;
                            } else {
                                float _e136 = sum.y;
                                sum.y = _e136 + _e103;
                            }
                        }
                        float _e138 = peak;
                        peak = metal::max(_e138, _e103);
                        float _e142 = P.clip;
                        if (_e103 >= _e142) {
                            uint _e144 = clipped;
                            clipped = _e144 + 1u;
                        } else {
                            float _e149 = P.clip;
                            if (_e103 >= (_e149 * NEAR)) {
                                uint _e153 = near;
                                near = _e153 + 1u;
                            }
                        }
                    }
                }
            }
        }
        uint _e164 = P.scale;
        uint _e167 = P.scale;
        float n = static_cast<float>(_e164 * _e167);
        float _e171 = sum.x;
        float _e174 = sum.y;
        float _e179 = sum.z;
        metal::float3 cam_1 = metal::float3(_e171 / n, _e174 / (2.0 * n), _e179 / n);
        metal::float3x3 _e184 = P.to_output;
        metal::float3 lin_1 = _e184 * cam_1;
        float _e189 = luma_2020_(metal::max(lin_1, metal::float3(0.0)));
        float _e192 = P.exposure_scale;
        float y_sensel = _e189 / _e192;
        float stops_1 = metal::log2(metal::max(_e189, 0.0000001) / GREY);
        metal::float3 _e199 = look(lin_1, P);
        rgb = _e199;
        uint _e203 = P.overlay;
        if (_e203 == 1u) {
            float _e206 = peak;
            float _e209 = P.clip;
            if (_e206 >= _e209) {
                uint _e216 = P.phase;
                if (((((id.x + id.y) + (_e216 / 2u)) / 4u) % 2u) == 0u) {
                    rgb = metal::float3(0.0);
                }
            } else {
                float _e228 = peak;
                float _e231 = P.clip;
                if (_e228 >= (_e231 * NEAR)) {
                    uint _e239 = P.size.y;
                    uint _e245 = P.phase;
                    if (((((id.x + _e239) - id.y) + (_e245 / 2u)) % 8u) < 2u) {
                        rgb = metal::float3(0.45);
                    }
                }
            }
        } else {
            uint _e257 = P.overlay;
            if (_e257 == 2u) {
                float _e260 = peak;
                metal::float3 _e261 = rgb;
                float _e262 = luma_2020_(_e261);
                metal::float3 _e263 = false_colour(_e260, stops_1, _e262, P);
                rgb = _e263;
            }
        }
        metal::float3 _e266 = rgb;
        picture.write(metal::float4(_e266, 1.0), metal::uint2(id.xy));
        uint _e271 = P.waves;
        if (_e271 != 0u) {
            uint _e280 = P.size.x;
            uint column_1 = (id.x * WAVE_COLUMNS) / _e280;
            uint _e285 = stops_level(cam_1.x);
            uint _e286 = wave_bin(0u, _e285, column_1);
            uint _e289 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e286), 524287u)], 1u, metal::memory_order_relaxed);
            uint _e293 = stops_level(cam_1.y);
            uint _e294 = wave_bin(1u, _e293, column_1);
            uint _e297 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e294), 524287u)], 1u, metal::memory_order_relaxed);
            uint _e301 = stops_level(cam_1.z);
            uint _e302 = wave_bin(2u, _e301, column_1);
            uint _e305 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e302), 524287u)], 1u, metal::memory_order_relaxed);
            uint _e308 = stops_level(y_sensel);
            uint _e309 = wave_bin(3u, _e308, column_1);
            uint _e312 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e309), 524287u)], 1u, metal::memory_order_relaxed);
        }
        uint _e313 = clipped;
        if (_e313 > 0u) {
            uint _e318 = clipped;
            uint _e319 = metal::atomic_fetch_add_explicit(&sums.inner[0], _e318, metal::memory_order_relaxed);
        }
        uint _e320 = near;
        if (_e320 > 0u) {
            uint _e325 = near;
            uint _e326 = metal::atomic_fetch_add_explicit(&sums.inner[1], _e325, metal::memory_order_relaxed);
        }
        if (y_sensel < DARK) {
            uint _e332 = metal::atomic_fetch_add_explicit(&sums.inner[2], side * side, metal::memory_order_relaxed);
        }
    }
    metal::threadgroup_barrier(metal::mem_flags::mem_threadgroup);
    if (li == 0u) {
        uint _e338 = P.slot;
        uint base = 4u * _e338;
        uint c_4 = metal::atomic_load_explicit(&sums.inner[0], metal::memory_order_relaxed);
        uint m = metal::atomic_load_explicit(&sums.inner[1], metal::memory_order_relaxed);
        uint d_2 = metal::atomic_load_explicit(&sums.inner[2], metal::memory_order_relaxed);
        if (c_4 > 0u) {
            uint _e353 = metal::atomic_fetch_add_explicit(&counts.inner[metal::min(unsigned(base), 15u)], c_4, metal::memory_order_relaxed);
        }
        if (m > 0u) {
            uint _e360 = metal::atomic_fetch_add_explicit(&counts.inner[metal::min(unsigned(base + 1u), 15u)], m, metal::memory_order_relaxed);
        }
        if (d_2 > 0u) {
            uint _e367 = metal::atomic_fetch_add_explicit(&counts.inner[metal::min(unsigned(base + 2u), 15u)], d_2, metal::memory_order_relaxed);
            return;
        } else {
            return;
        }
    } else {
        return;
    }
}
