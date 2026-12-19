// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: translated by naga from `ios/preview.wgsl` and the files it requires
// (crates/capture-shaders, `tonality-capture-msl`), with CHROMA = 1; do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/preview_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
//
// ---- video/hlg_decode.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// The way back from video/hlg.wgsl's codes, to look at what was recorded: 10-bit narrow-range BT.2020 Y′CbCr →
// HLG R′G′B′, the signal a screen that shows HLG takes.
//
// ---- video/waveform.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// Waveforms: for each column of a picture, how many of its pixels sit at each signal level, in four channels (R′,
// G′, B′, then Y′). ios/preview.wgsl counts them into an array of `WAVE_BINS` counters, ios/waveform.wgsl draws
// them; the array is laid out channel by channel, then level by level (0 at the bottom), then column by column.
//
// ---- ios/preview.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité, by LeoSavard on GitHub: https://github.com/LeoSavard/tonality-editor
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct PreviewParams {
    metal::uint2 out_size;
    metal::uint2 preview_size;
    uint scale;
    uint waves;
    uint _pad0_;
    uint _pad1_;
};
struct type_7 {
    metal::atomic_uint inner[524288];
};
constant uint WAVE_COLUMNS = 512u;
constant uint WAVE_LEVELS = 256u;
constant uint WAVE_BINS = 524288u;
constant float WAVE_STOPS = 12.0;
constant uint CHROMA = 1u;

float luma_of_10_(
    float code
) {
    return (code - 64.0) / 876.0;
}

float chroma_of_10_(
    float code_1
) {
    return (code_1 - 512.0) / 896.0;
}

metal::float3 rgb_2020_(
    metal::float3 ycc
) {
    float r = ycc.x + (1.4746 * ycc.z);
    float b = ycc.x + (1.8814 * ycc.y);
    float g = ((ycc.x - (0.2627 * r)) - (0.0593 * b)) / 0.678;
    return metal::float3(r, g, b);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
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

struct preview_p210_Input {
};
[[max_total_threads_per_threadgroup(256)]] kernel void preview_p210_(
  metal::uint3 id [[thread_position_in_grid]]
, constant PreviewParams& P [[buffer(0)]]
, metal::texture2d<uint, metal::access::sample> luma [[texture(0)]]
, metal::texture2d<uint, metal::access::sample> chroma [[texture(1)]]
, metal::texture2d<float, metal::access::write> preview [[texture(2)]]
, device type_7& bins [[buffer(1)]]
) {
    bool local = {};
    float y = 0.0;
    uint j = 0u;
    uint i = {};
    metal::float2 c = metal::float2(0.0);
    uint j_1 = 0u;
    uint i_1 = {};
    uint _e5 = P.preview_size.x;
    if (!((id.x >= _e5))) {
        uint _e14 = P.preview_size.y;
        local = id.y >= _e14;
    } else {
        local = true;
    }
    bool _e17 = local;
    if (_e17) {
        return;
    }
    uint s = P.scale;
    metal::uint2 p0_ = id.xy * s;
    metal::uint2 _e25 = P.out_size;
    metal::uint2 last = _e25 - metal::uint2(1u);
    bool loop_init = true;
    while(true) {
        if (!loop_init) {
            uint _e57 = j;
            j = _e57 + 1u;
        }
        loop_init = false;
        uint _e33 = j;
        if (_e33 < s) {
        } else {
            break;
        }
        {
            i = 0u;
            bool loop_init_1 = true;
            while(true) {
                if (!loop_init_1) {
                    uint _e54 = i;
                    i = _e54 + 1u;
                }
                loop_init_1 = false;
                uint _e37 = i;
                if (_e37 < s) {
                } else {
                    break;
                }
                {
                    float _e39 = y;
                    uint _e41 = i;
                    uint _e42 = j;
                    uint clamped_lod_e47 = metal::min(uint(0), luma.get_num_mip_levels() - 1);
                    metal::uint4 _e47 = luma.read(metal::min(metal::uint2(metal::min(p0_ + metal::uint2(_e41, _e42), last)), metal::uint2(luma.get_width(clamped_lod_e47), luma.get_height(clamped_lod_e47)) - 1), clamped_lod_e47);
                    y = _e39 + static_cast<float>(_e47.x >> 6u);
                }
            }
        }
    }
    metal::uint2 step = metal::uint2(2u, 1u);
    metal::uint2 c0_ = p0_ / step;
    metal::uint2 cn = metal::max(metal::uint2(s, s) / step, metal::uint2(1u, 1u));
    metal::uint2 _e71 = P.out_size;
    metal::uint2 clast = (_e71 / step) - metal::uint2(1u);
    bool loop_init_2 = true;
    while(true) {
        if (!loop_init_2) {
            uint _e108 = j_1;
            j_1 = _e108 + 1u;
        }
        loop_init_2 = false;
        uint _e81 = j_1;
        if (_e81 < cn.y) {
        } else {
            break;
        }
        {
            i_1 = 0u;
            bool loop_init_3 = true;
            while(true) {
                if (!loop_init_3) {
                    uint _e105 = i_1;
                    i_1 = _e105 + 1u;
                }
                loop_init_3 = false;
                uint _e86 = i_1;
                if (_e86 < cn.x) {
                } else {
                    break;
                }
                {
                    metal::float2 _e89 = c;
                    uint _e91 = i_1;
                    uint _e92 = j_1;
                    uint clamped_lod_e97 = metal::min(uint(0), chroma.get_num_mip_levels() - 1);
                    metal::uint4 _e97 = chroma.read(metal::min(metal::uint2(metal::min(c0_ + metal::uint2(_e91, _e92), clast)), metal::uint2(chroma.get_width(clamped_lod_e97), chroma.get_height(clamped_lod_e97)) - 1), clamped_lod_e97);
                    c = _e89 + static_cast<metal::float2>(_e97.xy >> metal::uint2(6u));
                }
            }
        }
    }
    float n = static_cast<float>(cn.x * cn.y);
    float _e114 = y;
    float _e118 = luma_of_10_(_e114 / static_cast<float>(s * s));
    float _e120 = c.x;
    float _e122 = chroma_of_10_(_e120 / n);
    float _e124 = c.y;
    float _e126 = chroma_of_10_(_e124 / n);
    metal::float3 ycc_1 = metal::float3(_e118, _e122, _e126);
    metal::float3 _e128 = rgb_2020_(ycc_1);
    preview.write(metal::float4(metal::clamp(_e128, metal::float3(0.0), metal::float3(1.0)), 1.0), metal::uint2(id.xy));
    uint _e140 = P.waves;
    if (_e140 == 0u) {
        return;
    }
    uint _e149 = P.preview_size.x;
    uint column_1 = (id.x * WAVE_COLUMNS) / _e149;
    uint _e154 = wave_level(_e128.x);
    uint _e155 = wave_bin(0u, _e154, column_1);
    uint _e158 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e155), 524287u)], 1u, metal::memory_order_relaxed);
    uint _e162 = wave_level(_e128.y);
    uint _e163 = wave_bin(1u, _e162, column_1);
    uint _e166 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e163), 524287u)], 1u, metal::memory_order_relaxed);
    uint _e170 = wave_level(_e128.z);
    uint _e171 = wave_bin(2u, _e170, column_1);
    uint _e174 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e171), 524287u)], 1u, metal::memory_order_relaxed);
    uint _e178 = wave_level(ycc_1.x);
    uint _e179 = wave_bin(3u, _e178, column_1);
    uint _e182 = metal::atomic_fetch_add_explicit(&bins.inner[metal::min(unsigned(_e179), 524287u)], 1u, metal::memory_order_relaxed);
    return;
}
