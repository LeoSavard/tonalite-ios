// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// CIE 1976 L*a*b* (CIE 15:2004), with the exact rational constants rather than the rounded 0.008856 / 903.3.

import Foundation
import simd

public struct Lab: Sendable, Hashable {
    public var l: Double
    public var a: Double
    public var b: Double

    public init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    private static let epsilon = 216.0 / 24389.0
    private static let kappa = 24389.0 / 27.0

    /// L*a*b* of XYZ relative to `white` (whose Y is 1).
    public init(xyz: SIMD3<Double>, white: Chromaticity = WhitePoint.d65) {
        let r = xyz / white.xyz()
        func f(_ t: Double) -> Double {
            t > Self.epsilon ? cbrt(t) : (Self.kappa * t + 16) / 116
        }
        let (fx, fy, fz) = (f(r.x), f(r.y), f(r.z))
        self.init(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// Back to XYZ relative to `white`.
    public func xyz(white: Chromaticity = WhitePoint.d65) -> SIMD3<Double> {
        let fy = (l + 16) / 116
        let fx = fy + a / 500
        let fz = fy - b / 200
        func inv(_ f: Double) -> Double {
            let f3 = f * f * f
            return f3 > Self.epsilon ? f3 : (116 * f - 16) / Self.kappa
        }
        let y = l > Self.kappa * Self.epsilon ? fy * fy * fy : l / Self.kappa
        return SIMD3(inv(fx), y, inv(fz)) * white.xyz()
    }
}
