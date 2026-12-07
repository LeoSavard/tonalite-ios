// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Transfer functions: encoded values to linear light and back.

import Foundation

/// The sRGB transfer function (IEC 61966-2-1), as written: a linear segment near black, then a 2.4 power.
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

    /// An encoded value in [0, 1] as it is stored in 8 bits, back as a value in [0, 1].
    public static func quantize8(_ v: Double) -> Double { (min(max(v, 0), 1) * 255).rounded() / 255 }

    public static func quantize8(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(quantize8(v.x), quantize8(v.y), quantize8(v.z))
    }
}
