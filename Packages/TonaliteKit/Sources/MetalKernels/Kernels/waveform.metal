// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub: translated by naga from `ios/waveform.wgsl` and the files it requires
// (crates/nle-shaders, `nle-msl`); do not edit. Their notices follow, and hold for this translation.
//
// ---- uniforms/waveform_params.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// ---- video/waveform.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// Waveforms: for each column of a picture, how many of its pixels sit at each signal level, in four channels (R′,
// G′, B′, then Y′). ios/preview.wgsl counts them into an array of `WAVE_BINS` counters, ios/waveform.wgsl draws
// them; the array is laid out channel by channel, then level by level (0 at the bottom), then column by column.
//
// ---- ios/waveform.wgsl
// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
// language: metal3.0
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct WaveformParams {
    uint mode;
    float gain;
    uint _pad0_;
    uint _pad1_;
};
struct type_2 {
    uint inner[524288];
};
constant uint WAVE_COLUMNS = 512u;
constant uint WAVE_LEVELS = 256u;
constant uint WAVE_BINS = 524288u;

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

float trace(
    uint n_1,
    float gain
) {
    return 1.0 - metal::exp(-(gain) * static_cast<float>(n_1));
}

struct waveformInput {
};
[[max_total_threads_per_threadgroup(256)]] kernel void waveform(
  metal::uint3 id [[thread_position_in_grid]]
, constant WaveformParams& P [[buffer(0)]]
, device type_2 const& bins [[buffer(1)]]
, metal::texture2d<float, metal::access::write> image [[texture(0)]]
) {
    bool local = {};
    metal::float3 rgb = metal::float3(0.0);
    uint n = 0u;
    uint k = 0u;
    bool local_1 = {};
    float line = 0.0;
    bool local_2 = {};
    bool local_3 = {};
    bool local_4 = {};
    if (!((id.x >= WAVE_COLUMNS))) {
        local = id.y >= WAVE_LEVELS;
    } else {
        local = true;
    }
    bool _e11 = local;
    if (_e11) {
        return;
    }
    uint level_1 = 255u - id.y;
    uint _e20 = P.mode;
    if (_e20 == 0u) {
        uint _e26 = wave_bin(3u, level_1, id.x);
        uint _e28 = bins.inner[metal::min(unsigned(_e26), 524287u)];
        float _e31 = P.gain;
        float _e32 = trace(_e28, _e31);
        rgb = metal::float3(_e32);
    } else {
        uint _e36 = P.mode;
        if (_e36 == 1u) {
            uint _e42 = wave_bin(0u, level_1, id.x);
            uint _e44 = bins.inner[metal::min(unsigned(_e42), 524287u)];
            float _e47 = P.gain;
            float _e48 = trace(_e44, _e47);
            uint _e52 = wave_bin(1u, level_1, id.x);
            uint _e54 = bins.inner[metal::min(unsigned(_e52), 524287u)];
            float _e57 = P.gain;
            float _e58 = trace(_e54, _e57);
            uint _e62 = wave_bin(2u, level_1, id.x);
            uint _e64 = bins.inner[metal::min(unsigned(_e62), 524287u)];
            float _e67 = P.gain;
            float _e68 = trace(_e64, _e67);
            rgb = metal::float3(_e48, _e58, _e68);
        } else {
            uint channel_1 = metal::min(id.x / 171u, 2u);
            uint x = id.x - (channel_1 * 171u);
            bool loop_init = true;
            while(true) {
                if (!loop_init) {
                    uint _e98 = k;
                    k = _e98 + 1u;
                }
                loop_init = false;
                uint _e82 = k;
                if (_e82 < 3u) {
                } else {
                    break;
                }
                {
                    uint _e85 = n;
                    uint _e89 = k;
                    uint _e93 = wave_bin(channel_1, level_1, metal::min((3u * x) + _e89, 511u));
                    uint _e95 = bins.inner[metal::min(unsigned(_e93), 524287u)];
                    n = _e85 + _e95;
                }
            }
            metal::float3 colour = metal::float3(static_cast<float>(channel_1 == 0u), static_cast<float>(channel_1 == 1u), static_cast<float>(channel_1 == 2u));
            uint _e110 = n;
            float _e113 = P.gain;
            float _e116 = trace(_e110, _e113 / 3.0);
            rgb = colour * _e116;
            if (x == 0u) {
                local_1 = channel_1 > 0u;
            } else {
                local_1 = false;
            }
            bool _e125 = local_1;
            if (_e125) {
                metal::float3 _e126 = rgb;
                rgb = metal::max(_e126, metal::float3(0.08));
            }
        }
    }
    uint _e133 = wave_level(0.0);
    if (!((level_1 == _e133))) {
        uint _e139 = wave_level(0.25);
        local_2 = level_1 == _e139;
    } else {
        local_2 = true;
    }
    bool _e142 = local_2;
    if (!(_e142)) {
        uint _e147 = wave_level(0.5);
        local_3 = level_1 == _e147;
    } else {
        local_3 = true;
    }
    bool _e150 = local_3;
    if (!(_e150)) {
        uint _e155 = wave_level(1.0);
        local_4 = level_1 == _e155;
    } else {
        local_4 = true;
    }
    bool _e158 = local_4;
    if (_e158) {
        line = 0.05;
    }
    uint _e161 = wave_level(0.75);
    if (level_1 == _e161) {
        line = 0.12;
    }
    metal::float3 _e166 = rgb;
    float _e167 = line;
    image.write(metal::float4(metal::max(_e166, metal::float3(_e167)), 1.0), metal::uint2(id.xy));
    return;
}
