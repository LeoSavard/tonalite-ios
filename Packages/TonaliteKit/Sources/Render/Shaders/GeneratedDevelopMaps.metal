// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's whole-frame maps packed into the layers the generated develop reads (`maps`, a texture array, as
// tonality-editor's `shaders/client/develop.wgsl` has them): 0 the local-contrast bands' models (the texture band's
// a, b, the clarity band's a, b), 1 the haze's transmission model (a, b), 2 the airlight at (0, 0), 3 Clarity's wide
// band's model (a, b). A source smaller than the array (a 1 × 1 stand-in where the develop reads no such map) is
// read as zero. For docs/SHADER-COMPARISON.md step 3 alone: no pixel operation of the develop is here.

// Relaxed maths (docs/PARITY.md, "Numerics"): NaN and infinity kept, as the server's Vulkan render keeps them; not
// safe, which cost 1.8–2.8× on the develop for no measured gain. SwiftPM compiles these shaders with the compiler's
// default (fast), and the app project's MTL_MATH_MODE does not reach a package: the pragma takes precedence over both.
#pragma METAL fp math_mode(relaxed)

#include <metal_stdlib>
using namespace metal;

static float4 readOrZero(texture2d<float, access::read> t, uint2 gid) {
    return (gid.x < t.get_width() && gid.y < t.get_height()) ? t.read(gid) : float4(0.0f);
}

kernel void generated_develop_maps(
    texture2d<float, access::read> bands [[texture(0)]],
    texture2d<float, access::read> haze [[texture(1)]],
    texture2d<float, access::read> air [[texture(2)]],
    texture2d<float, access::read> wide [[texture(3)]],
    texture2d_array<float, access::write> maps [[texture(4)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= maps.get_width() || gid.y >= maps.get_height()) return;
    maps.write(readOrZero(bands, gid), gid, 0);
    maps.write(readOrZero(haze, gid), gid, 1);
    maps.write(all(gid == uint2(0)) ? readOrZero(air, gid) : float4(0.0f), gid, 2);
    maps.write(float4(readOrZero(wide, gid).xy, 0.0f, 0.0f), gid, 3);
}
