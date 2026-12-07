// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// White points from a colour temperature and tint, and back.
//
// The Planckian locus is the cubic approximation of Kang et al. ("Design of advanced color temperature control
// system for HDTV applications", J. Korean Physical Society 41(6), 2002; often cited as Kim et al.), valid from
// 1667 K to 25000 K. Tint moves the white across the locus in the CIE 1960 UCS (u, v) plane, where
// distance from the locus is Duv: tint +1 is Duv −0.001 (towards magenta), tint −1 is Duv +0.001 (towards green).

import Foundation

/// A CIE 1960 UCS chromaticity.
public struct UV: Sendable, Hashable {
    public var u: Double
    public var v: Double

    public init(u: Double, v: Double) {
        self.u = u
        self.v = v
    }
}

extension Chromaticity {
    /// In the CIE 1960 UCS.
    public var uv: UV {
        let d = -2 * x + 12 * y + 3
        return UV(u: 4 * x / d, v: 6 * y / d)
    }

    public init(_ uv: UV) {
        let d = 2 * uv.u - 8 * uv.v + 4
        self.init(x: 3 * uv.u / d, y: 2 * uv.v / d)
    }
}

/// A white described as a correlated colour temperature and a tint.
public struct WhiteBalance: Sendable, Hashable, Codable {
    /// Kelvin, 1667 to 25000.
    public var temperature: Double
    /// −150 to 150; positive is magenta (Duv = −tint / 1000).
    public var tint: Double

    public static let temperatureRange = 1667.0...25000.0
    public static let tintRange = -150.0...150.0

    public init(temperature: Double, tint: Double) {
        self.temperature = temperature
        self.tint = tint
    }

    /// The white's chromaticity.
    public var chromaticity: Chromaticity {
        let t = min(max(temperature, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
        let base = Self.planckian(t).uv
        let n = Self.normal(t)
        let duv = -tint / 1000
        return Chromaticity(UV(u: base.u + duv * n.u, v: base.v + duv * n.v))
    }

    /// The temperature and tint of a chromaticity: the nearest point of the locus, found by search over mireds
    /// (where the locus is close to evenly spaced), and the signed distance from it.
    public init(_ white: Chromaticity) {
        let target = white.uv
        func distance(_ mired: Double) -> Double {
            let p = Self.planckian(1e6 / mired).uv
            return hypot(p.u - target.u, p.v - target.v)
        }
        // Golden-section search between 25000 K (40 mired) and 1667 K (600 mired).
        var lo = 1e6 / Self.temperatureRange.upperBound
        var hi = 1e6 / Self.temperatureRange.lowerBound
        let g = (5.0.squareRoot() - 1) / 2
        var a = hi - g * (hi - lo), b = lo + g * (hi - lo)
        var fa = distance(a), fb = distance(b)
        for _ in 0..<80 {
            if fa < fb {
                hi = b; b = a; fb = fa
                a = hi - g * (hi - lo); fa = distance(a)
            } else {
                lo = a; a = b; fa = fb
                b = lo + g * (hi - lo); fb = distance(b)
            }
        }
        let t = 1e6 / ((lo + hi) / 2)
        let p = Self.planckian(t).uv
        let n = Self.normal(t)
        let duv = (target.u - p.u) * n.u + (target.v - p.v) * n.v
        self.init(temperature: t, tint: -duv * 1000)
    }

    /// A point of the Planckian locus (Kang et al. 2002).
    public static func planckian(_ t: Double) -> Chromaticity {
        let t2 = t * t, t3 = t2 * t
        let x = t <= 4000
            ? -0.2661239e9 / t3 - 0.2343589e6 / t2 + 0.8776956e3 / t + 0.179910
            : -3.0258469e9 / t3 + 2.1070379e6 / t2 + 0.2226347e3 / t + 0.240390
        let x2 = x * x, x3 = x2 * x
        let y: Double
        if t <= 2222 {
            y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683
        } else if t <= 4000 {
            y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483
        }
        return Chromaticity(x: x, y: y)
    }

    /// The unit normal of the locus at `t` in (u, v), pointing to positive Duv (above the locus, towards green).
    static func normal(_ t: Double) -> UV {
        let step = max(1, t * 1e-3)
        let a = planckian(max(temperatureRange.lowerBound, t - step)).uv
        let b = planckian(min(temperatureRange.upperBound, t + step)).uv
        let du = b.u - a.u, dv = b.v - a.v
        let length = hypot(du, dv)
        var n = UV(u: -dv / length, v: du / length)
        if n.v < 0 { n = UV(u: -n.u, v: -n.v) }
        return n
    }
}

extension ChromaticAdaptation {
    /// White balance in linear RGB: an image whose white `asShot` was made neutral (as a RAW decoder does) is
    /// re-balanced so that `target` is neutral instead. The identity when the two are equal.
    public static func rebalance(in space: RGBColorSpace, asShot: Chromaticity, target: Chromaticity) -> Matrix3 {
        let toScene = matrix(from: space.white, to: asShot)    // undo the decoder's neutralisation
        let toNeutral = matrix(from: target, to: space.white)  // neutralise the chosen white
        return space.fromXYZ * toNeutral * toScene * space.toXYZ
    }
}
