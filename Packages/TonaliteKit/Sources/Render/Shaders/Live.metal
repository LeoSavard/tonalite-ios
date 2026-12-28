// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A sensor's frame as it comes, small, in the light the develop takes (LiveDevelop.swift): each pixel the mean of
// `scale` × `scale` of the frame's 2 × 2 blocks, by colour, through the camera's matrix to linear Rec. 2020 at the
// photo's baseline exposure: the working image the editor makes of the same frame's DNG, without its demosaic.
//
// The frame is 'btp2' (Still's Btp2): 12-bit sensels, two in three bytes, the first's bits 11-4, the second's, then
// their bits 3-0, the first's in the low half; its rows read as 32-bit words. Blue at the first sensel (BGGR): a frame
// of another order is described so (RawIngest's `Btp2Frame.readAsBGGR`).

#include <metal_stdlib>
using namespace metal;

struct LiveUniforms {
    float4 m0;  // the matrix, by columns
    float4 m1;
    float4 m2;
    uint scale;
    float black;
    float range;  // white less black
    float dark;   // a pixel under this share of the sensor's range is counted as dark
};

kernel void live_frame(
    texture2d<uint, access::read> words [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant LiveUniforms &u [[buffer(0)]],
    device atomic_uint *darks [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const uint side = 2 * u.scale;
    const uint2 at = gid * side;
    float3 sum = 0.0f;
    for (uint y = 0; y < side; y++) {
        for (uint x = 0; x < side; x += 2) {
            // The pair of sensels at (at.x + x): three bytes.
            const uint first = (at.x + x) / 2 * 3;
            uint b[3];
            for (uint i = 0; i < 3; i++) {
                const uint k = first + i;
                b[i] = (words.read(uint2(k / 4, at.y + y)).x >> (8 * (k % 4))) & 255u;
            }
            const float a = max(float((b[0] << 4) | (b[2] & 15u)) - u.black, 0.0f);
            const float c = max(float((b[1] << 4) | (b[2] >> 4)) - u.black, 0.0f);
            // B G over G R.
            if (y & 1) sum += float3(c, a, 0.0f); else sum += float3(0.0f, c, a);
        }
    }
    const float n = float(u.scale * u.scale);
    const float3 rgb = sum / (u.range * float3(n, 2.0f * n, n));
    if (dot(rgb, float3(0.25f, 0.5f, 0.25f)) < u.dark) atomic_fetch_add_explicit(darks, 1u, memory_order_relaxed);
    dst.write(float4(u.m0.xyz * rgb.x + u.m1.xyz * rgb.y + u.m2.xyz * rgb.z, 1.0f), gid);
}
