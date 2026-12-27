// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// White points from a colour temperature and tint, and back: Tonalité's own (tonality-editor, crates/color/src/cct.rs,
// translated), so a temperature and tint mean the same white on the phone and on the server.
//
// The Planckian locus is Krystek's rational approximation in the CIE 1960 UCS (u, v) (M. Krystek, "An algorithm to
// calculate correlated colour temperature", Color Research & Application 10(1), 1985). Tint is a perpendicular offset
// from the locus of tint / 3000 in (u, v). The slider names what happens to the picture, as every editor does:
// positive tint makes the photo more magenta, which means moving the white that is made neutral toward green.
//
// Process 1 recipes (before 2026-12-08) used Kang et al.'s locus and a tint of −Duv × 1000, which turned the photo
// green as the slider went toward magenta; `process1` reads their white so it is kept exactly.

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

/// A white described as a correlated colour temperature and a tint, in Tonalité's units.
public struct WhiteBalance: Sendable, Hashable, Codable {
    /// Kelvin.
    public var temperature: Double
    /// −150 to 150; positive makes the photo magenta (the white made neutral moves toward green by tint / 3000 in
    /// (u, v)).
    public var tint: Double

    /// The temperatures the locus is computed over (Tonalité's clamp); the sliders offer 2000 to 12000.
    public static let temperatureRange = 1000.0...50000.0
    public static let tintRange = -150.0...150.0
    public static let tintScale = 3000.0

    // The locus and its inverse, named as the server's `cct.rs` names them and held to it by PipelineContractTests
    // (`whiteBalance`).
    /// Krystek's coefficients: u = (a₀ + a₁T + a₂T²) / (1 + a₃T + a₄T²), written [a₀, a₁, a₂, 1, a₃, a₄]; the same for v.
    public static let planckianU = [0.860117757, 1.54118254e-4, 1.28641212e-7, 1.0, 8.42420235e-4, 7.08145163e-7]
    public static let planckianV = [0.317398726, 4.22806245e-5, 4.20481691e-8, 1.0, -2.89741816e-5, 1.61456053e-7]
    /// The locus's normal is taken between these factors of the temperature.
    public static let normalFactors = (0.999, 1.001)
    /// The inverse's coarse scan in mired: from, to, step.
    public static let inverseScan = (from: 20.0, to: 1000.0, step: 5.0)
    /// The golden-section refinement's iterations.
    public static let goldenIterations = 60

    public init(temperature: Double, tint: Double) {
        self.temperature = temperature
        self.tint = tint
    }

    /// The white's chromaticity: the white made neutral.
    public var chromaticity: Chromaticity {
        let t = min(max(temperature, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
        let base = Self.locus(t)
        let n = Self.normal(t)
        let off = tint / Self.tintScale
        return Chromaticity(UV(u: base.u + n.u * off, v: base.v + n.v * off))
    }

    /// The temperature and tint of a chromaticity: the nearest point of the locus, by a coarse scan in mireds
    /// (20 to 1000, every 5) refined by golden-section search, and the signed distance from it along the normal.
    public init(_ white: Chromaticity) {
        let target = white.uv
        func distance(_ mired: Double) -> Double {
            let p = Self.locus(1e6 / mired)
            return hypot(target.u - p.u, target.v - p.v)
        }
        let scan = Self.inverseScan
        var best = scan.from, bestDistance = Double.greatestFiniteMagnitude
        var m = scan.from
        while m <= scan.to {
            let d = distance(m)
            if d < bestDistance { bestDistance = d; best = m }
            m += scan.step
        }
        var lo = max(best - scan.step, scan.from), hi = min(best + scan.step, scan.to)
        let g = (5.0.squareRoot() - 1) / 2
        for _ in 0..<Self.goldenIterations {
            let a = hi - g * (hi - lo), b = lo + g * (hi - lo)
            if distance(a) < distance(b) { hi = b } else { lo = a }
        }
        let t = 1e6 / ((lo + hi) / 2)
        let p = Self.locus(t)
        let n = Self.normal(t)
        self.init(temperature: t, tint: ((target.u - p.u) * n.u + (target.v - p.v) * n.v) * Self.tintScale)
    }

    /// A point of the Planckian locus (Krystek 1985).
    public static func planckian(_ t: Double) -> Chromaticity { Chromaticity(locus(t)) }

    static func locus(_ t: Double) -> UV {
        let t2 = t * t
        let a = planckianU, b = planckianV
        let u = (a[0] + a[1] * t + a[2] * t2) / (a[3] + a[4] * t + a[5] * t2)
        let v = (b[0] + b[1] * t + b[2] * t2) / (b[3] + b[4] * t + b[5] * t2)
        return UV(u: u, v: v)
    }

    /// The unit normal of the locus at `t` in (u, v), toward green (increasing v).
    static func normal(_ t: Double) -> UV {
        let a = locus(t * normalFactors.0), b = locus(t * normalFactors.1)
        let du = b.u - a.u, dv = b.v - a.v
        let length = hypot(du, dv)
        let n = UV(u: -dv / length, v: du / length)
        return n.v < 0 ? UV(u: -n.u, v: -n.v) : n
    }

    /// The white a process 1 recipe's temperature and tint named: Kang et al.'s locus (Kang, Moon, Hong, Lee, Cho,
    /// Kim, "Design of advanced color temperature control system for HDTV applications", J. Korean Physical Society
    /// 41(6), 2002), tint −Duv × 1000. Only for reading recipes saved before process 2.
    public static func process1(temperature: Double, tint: Double) -> Chromaticity {
        let t = min(max(temperature, 1667), 25000)
        func kang(_ t: Double) -> UV {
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
            return Chromaticity(x: x, y: y).uv
        }
        let step = max(1, t * 1e-3)
        let a = kang(max(1667, t - step)), b = kang(min(25000, t + step))
        let du = b.u - a.u, dv = b.v - a.v
        let length = hypot(du, dv)
        var n = UV(u: -dv / length, v: du / length)
        if n.v < 0 { n = UV(u: -n.u, v: -n.v) }
        let base = kang(t), duv = -tint / 1000
        return Chromaticity(UV(u: base.u + duv * n.u, v: base.v + duv * n.v))
    }
}

extension ChromaticAdaptation {
    /// The white that makes `c` neutral: `c` in linear RGB of `space`, balanced to `asShot` as a decoder balances
    /// (the white `rebalance` starts from). What an eyedropper on `c` sets (the web's `whiteFromNeutral`): with it as
    /// `rebalance`'s target, `c` comes out grey.
    public static func white(neutralising c: SIMD3<Double>, in space: RGBColorSpace, asShot: Chromaticity) -> Chromaticity {
        let xyz = matrix(from: space.white, to: asShot) * (space.toXYZ * c)
        let s = xyz.x + xyz.y + xyz.z
        guard s > 0 else { return asShot }
        return Chromaticity(x: xyz.x / s, y: xyz.y / s)
    }

    /// White balance in linear RGB: an image whose white `asShot` was made neutral (as a RAW decoder does) is
    /// re-balanced so that `target` is neutral instead. The identity when the two are equal.
    ///
    /// Tonalité's server balances in the camera's RGB with green held (multipliers on red and blue: `camera::resolve`),
    /// so a white's green is what stays put, not its luminance. Here the space's green stands in for the camera's:
    /// the result is scaled by the target white's green over the as-shot white's, both at unit luminance. For a
    /// camera whose RGB is the space's, that is exactly the server's balance.
    public static func rebalance(in space: RGBColorSpace, asShot: Chromaticity, target: Chromaticity) -> Matrix3 {
        let toScene = matrix(from: space.white, to: asShot)    // undo the decoder's neutralisation
        let toNeutral = matrix(from: target, to: space.white)  // neutralise the chosen white
        let green = (space.fromXYZ * target.xyz()).y / (space.fromXYZ * asShot.xyz()).y
        return space.fromXYZ * toNeutral * toScene * space.toXYZ * Matrix3(diagonal: SIMD3(repeating: green))
    }
}
