// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A 3×3 colour matrix applied to linear RGB. Reference: ColorScience.Matrix3 (Evidence "color-matrix.*").

// IEEE semantics, as the server's Vulkan render has them (docs/PARITY.md, "Numerics"): SwiftPM compiles these shaders
// with the Metal compiler's default, fast math, and the app project's MTL_FAST_MATH does not reach a package.
#pragma METAL fp math_mode(safe)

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
