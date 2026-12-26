// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Transfer functions: encoded values to linear light and back.

import Foundation

/// The sRGB transfer function (IEC 61966-2-1), as written: a linear segment near black, then a 2.4 power.
///
/// The server spells it two ways, and so does this. `encode` and `decode` take any value, mirrored for a negative
/// one: the server's `crates/color/src/dcp.rs` `srgb_encode` (a profile's table built in double precision, nothing
/// clamped). `encodeClamped` and `decodeClamped` hold the value to 0…1 first: the server's `srgb_encode1` and
/// `srgb_decode1` in `shaders/common/transfer.wgsl`, and `crates/color/src/lut.rs`'s `srgb_encode`/`srgb_decode`,
/// which every shader and export of a finished picture reads through. A caller mirrors one of the two: the clamped
/// pair where its server twin is the WGSL's, the plain pair where it is `dcp.rs`.
public enum SRGB {
    /// Encoded value to linear light.
    public static func decode(_ v: Double) -> Double {
        let a = abs(v)
        let linear = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)
        return v < 0 ? -linear : linear
    }

    /// Linear light to encoded value.
    public static func encode(_ v: Double) -> Double {
        let a = abs(v)
        let encoded = a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055
        return v < 0 ? -encoded : encoded
    }

    public static func decode(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(decode(v.x), decode(v.y), decode(v.z)) }

    /// `srgb_decode1` (shaders/common/transfer.wgsl): the value held to 0…1, then decoded.
    public static func decodeClamped(_ x: Double) -> Double {
        let v = min(max(x, 0.0), 1.0)
        if v <= 0.04045 { return v / 12.92 }
        return pow((v + 0.055) / 1.055, 2.4)
    }

    /// `srgb_encode1` (shaders/common/transfer.wgsl): the value held to 0…1, then encoded.
    public static func encodeClamped(_ x: Double) -> Double {
        let v = min(max(x, 0.0), 1.0)
        if v <= 0.0031308 { return 12.92 * v }
        return 1.055 * pow(v, 1.0 / 2.4) - 0.055
    }

    /// `srgb_encode` (shaders/common/transfer.wgsl): each channel through `encodeClamped`.
    public static func encodeClamped(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(encodeClamped(c.x), encodeClamped(c.y), encodeClamped(c.z))
    }

    /// An encoded value in [0, 1] as it is stored in 8 bits, back as a value in [0, 1].
    public static func quantize8(_ v: Double) -> Double { (min(max(v, 0), 1) * 255).rounded() / 255 }

    public static func quantize8(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(quantize8(v.x), quantize8(v.y), quantize8(v.z))
    }
}
