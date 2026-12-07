// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step, process 1. Reference: Develop.apply (Sources/Develop/Develop.swift); keep the two identical.

#include <metal_stdlib>
using namespace metal;

struct DevelopUniforms {
    float4 wb0, wb1, wb2;   // the white balance matrix's columns (w unused)
    float gain;
    float contrastSlope;
    float highlights;
    float shadows;
    float saturation;
    float headroom;
    float mapA;
    float mapB;
};

constant float3 kLuma = float3(0.2627f, 0.6780f, 0.0593f);
constant float kMidGrey = 0.18f;

static float3 develop(float3 rgb, constant DevelopUniforms &u) {
    rgb = float3x3(u.wb0.xyz, u.wb1.xyz, u.wb2.xyz) * rgb * u.gain;

    const float y = dot(kLuma, rgb);
    if (y > 1e-6f) {
        const float t = log2(y / kMidGrey);
        const float shaped = t + 2.0f * u.highlights * smoothstep(0.0f, 4.0f, t)
            + 2.0f * u.shadows * (1.0f - smoothstep(-6.0f, 0.0f, t));
        rgb *= kMidGrey * exp2(u.contrastSlope * shaped) / y;
    }

    const float y2 = dot(kLuma, rgb);
    rgb = y2 + u.saturation * (rgb - y2);

    const float y3 = dot(kLuma, rgb);
    if (y3 > 1e-6f) {
        rgb *= (u.mapA * y3 / (1.0f + u.mapB * y3)) / y3;
    }
    return clamp(rgb, 0.0f, u.headroom);
}

kernel void develop_image(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant DevelopUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) {
        return;
    }
    dst.write(float4(develop(src.read(gid).rgb, u), 1.0f), gid);
}
