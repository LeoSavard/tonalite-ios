// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Shows a linear Rec. 2020 image on the screen: scaled to fit, multiplied by a gain, converted to the display's
// linear space. Values above 1 stay above 1: on an HDR screen (extended dynamic range) they are brighter than SDR
// white, up to the screen's headroom. Reference: Evidence "present.*".

#include <metal_stdlib>
using namespace metal;

struct PresentParams {
    float2 origin;     // where the image's top-left corner lands, in destination pixels
    float2 size;       // the image's size on the destination, in pixels
    float gain;        // linear multiplier (2^stops)
    float pad0;
    float4 background; // linear display RGB outside the image
};

kernel void present_linear(
    texture2d<float, access::sample> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant float3x3 &toDisplay [[buffer(0)]],
    constant PresentParams &p [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) {
        return;
    }
    const float2 uv = (float2(gid) + 0.5f - p.origin) / p.size;
    float3 colour = p.background.rgb;
    if (all(uv >= 0.0f) && all(uv <= 1.0f)) {
        constexpr sampler bilinear(filter::linear, address::clamp_to_edge, coord::normalized);
        colour = toDisplay * (src.sample(bilinear, uv).rgb * p.gain);
    }
    dst.write(float4(colour, 1.0f), gid);
}
