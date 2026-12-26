// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A 3×3 colour matrix applied to linear RGB. Reference: ColorScience.Matrix3 (Evidence "color-matrix.*").

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

kernel void apply_color_matrix(
    device const float *src [[buffer(0)]],
    device float *dst [[buffer(1)]],
    constant float3x3 &matrix [[buffer(2)]],
    constant uint &count [[buffer(3)]],
    uint i [[thread_position_in_grid]])
{
    if (i >= count) {
        return;
    }
    const float3 rgb = float3(src[3 * i], src[3 * i + 1], src[3 * i + 2]);
    const float3 out = matrix * rgb;
    dst[3 * i] = out.x;
    dst[3 * i + 1] = out.y;
    dst[3 * i + 2] = out.z;
}
