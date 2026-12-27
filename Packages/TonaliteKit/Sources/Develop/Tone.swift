// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The tone stage, in double precision: Tonalité's (tonality-editor: crates/color/src/tone.rs and spline.rs,
// shaders/develop/light.wgsl and develop/tone.wgsl), ported. The light controls act on each pixel's luminance in
// stops from grey; the base curve log-encodes luminance between a black and a white point, with a logistic toe and a
// straight segment meeting a shoulder above grey; then the user's monotone curve. Each formula is written as the
// server's WGSL writes it (docs/PARITY.md, "Numerics").
//
// One extension for HDR screens, a placeholder until the owner chooses by eye: with headroom H above SDR white, the
// shoulder reaches H instead of 1 and the white point moves up by the extra stops, so the light past SDR white is
// shown instead of compressed; the user's curve continues past 1 at slope 1. At H = 1 everything is Tonalité's.

import ColorScience
import Foundation

public enum Tone {
    /// Middle grey (0.18), sRGB-encoded.
    public static let greyEncoded = 0.4613561295
    /// SDR white over grey, in stops: log2(1 / 0.18), the server's `HEADROOM_STOPS` digit for digit (`tone.rs`,
    /// `tone.wgsl`; the same Float, so Develop.metal reads it from the uniform rather than a literal of its own).
    public static let headroomStops = 2.47393118833241
    /// The shoulder's order.
    public static let shoulderOrder = 3.0
    /// Contrast slider → the logistic toe's steepness (fixed: Contrast is the light stage's).
    public static let contrastScale = 7.0
    /// A RAW's black and white at Blacks and Whites 0, in stops from grey (the cameras' median curve).
    public static let cameraBlackEV = -5.8
    public static let cameraWhiteEV = 4.65
    /// Highlights and Shadows at ±100: the slope past their ramps changes by this much.
    public static let lightSlopeRange = 0.75
    /// Contrast: the slope through grey is 1 + (stored − 1) × this, stored being 1 + slider / 100.
    public static let lightContrastGain = 0.5
    static let rampFrom = 0.5
    static let rampWidth = 1.0
    /// How far Blacks and Whites at ±100 move a developed file's black and white, in encoded units.
    static let blacksRange = 0.1
    static let whitesRange = 0.2
    public static let lutSize = 4096

    // MARK: Light

    /// The stops a slope change of 1 adds `t` stops past a ramp's start (an integrated smoothstep, then linear).
    static func ramp(_ t: Double) -> Double {
        let x = clamp(t / rampWidth, 0, 1)
        return rampWidth * x * x * x * (1 - 0.5 * x) + max(t - rampWidth, 0)
    }

    /// The light stage at `u` stops from grey: Highlights (`h`), Shadows (`s`) and Contrast (`k`, slope − 1).
    /// Highlights' ramp is read at `base` (Highlights by region: the pixel's surroundings), `u` when not given.
    public static func lightStops(_ u: Double, h: Double, s: Double, k: Double, base: Double? = nil) -> Double {
        (1 + k) * (u + h * ramp((base ?? u) - rampFrom) + s * ramp(-u - rampFrom))
    }

    /// How far Highlights reads a pixel's surroundings rather than the pixel, 0…1: none at 0 or above, wholly at
    /// −100 (`light_uniform`'s w).
    public static func regional(highlights: Double) -> Double { clamp(-highlights / 100, 0, 1) }

    // MARK: Base curve

    static func logistic(_ x: Double, _ k: Double, _ p: Double) -> Double { 1 / (1 + exp(-k * (x - p))) }

    public static func normalized(_ x: Double, _ k: Double, _ p: Double) -> Double {
        let s0 = logistic(0, k, p), s1 = logistic(1, k, p)
        return (logistic(x, k, p) - s0) / (s1 - s0)
    }

    /// The logistic's pivot that puts grey on its encoded value.
    public static func pivot(black: Double, white: Double, k: Double) -> Double {
        let g = -black / (white - black)
        var lo = -2.0, hi = 3.0
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if normalized(g, k, mid) > greyEncoded { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// Above grey: a straight segment in log-log meeting a shoulder `1 − (1 − t)ⁿ` that reaches `headroom` stops at
    /// `white` with no slope left.
    public static func straightStops(_ u: Double, white: Double, order: Double, headroom: Double) -> Double {
        let w = max(white, 1e-6)
        if w <= headroom { return u }
        let n = max(order, 1.000001)
        let k = clamp((n * headroom - w) / (n - 1), 0, headroom)
        if u <= k { return u }
        if u >= w { return headroom }
        let t = (u - k) / (w - k)
        return k + (headroom - k) * (1 - pow(1 - t, n))
    }

    // MARK: Transfer (the server's common/transfer.wgsl and develop/tone.wgsl)

    /// `srgb_encode1`: linear light to its sRGB-encoded value, clamped to white.
    public static func encode(_ x: Double) -> Double {
        let v = clamp(x, 0, 1)
        if v <= SRGB.linearLimit { return SRGB.slope * v }
        return SRGB.scale * pow(v, 1 / SRGB.gamma) - SRGB.offset
    }

    /// `srgb_decode1`: an sRGB-encoded value to linear light, clamped to white.
    public static func decode(_ x: Double) -> Double {
        let v = clamp(x, 0, 1)
        if v <= SRGB.encodedLimit { return v / SRGB.slope }
        return pow((v + SRGB.offset) / SRGB.scale, SRGB.gamma)
    }

    /// `tone_encode`: `encode` up to the screen's `headroom` over SDR white rather than white (an HDR screen's values).
    public static func encode(_ x: Double, headroom h: Double) -> Double {
        let v = clamp(x, 0, max(h, 1))
        if v <= SRGB.linearLimit { return SRGB.slope * v }
        return SRGB.scale * pow(v, 1 / SRGB.gamma) - SRGB.offset
    }

    /// `tone_decode`: `decode`, past white when there is headroom (`h` > 1).
    public static func decode(_ e: Double, headroom h: Double) -> Double {
        if h <= 1 { return decode(e) }
        let v = max(e, 0)
        if v <= SRGB.encodedLimit { return v / SRGB.slope }
        return pow((v + SRGB.offset) / SRGB.scale, SRGB.gamma)
    }

    // MARK: The user's curve

    /// The monotone cubic through the points, sampled `size` times over 0…1 (Fritsch and Carlson 1980).
    public static func curveLUT(_ points: [CurvePoint], size: Int = lutSize) -> [Double] {
        let clamped = points.map { CurvePoint(clamp($0.x, 0, 1), clamp($0.y, 0, 1)) }
        let spline = MonotoneCubic(clamped)
        return (0..<size).map { i in
            let x = Double(i) / Double(size - 1)
            return spline.map { clamp($0.value(x), 0, 1) } ?? x
        }
    }

    /// `lut_sample`: a LUT at `v`, clamped to 0…1, linearly between entries.
    static func lutSample(_ lut: [Double], _ v: Double) -> Double {
        let last = lut.count - 1
        let f = clamp(v, 0, 1) * Double(last)
        let i0 = min(Int(f.rounded(.down)), last)
        let i1 = min(i0 + 1, last)
        return lut[i0] + (lut[i1] - lut[i0]) * (f - f.rounded(.down))
    }

    /// A layer's curve at `v` (`layer_curve_at`): past 1, which only an HDR screen's develop reaches, it continues at
    /// slope 1 from its end, whatever the screen.
    public static func sample(_ lut: [Double], _ v: Double) -> Double {
        if v > 1 { return lut[lut.count - 1] + (v - 1) }
        return lutSample(lut, v)
    }

    /// The user's curve at `v` with the screen's `headroom` (`user_curve`): past 1, on an HDR screen alone, it continues
    /// from its last value at slope 1.
    public static func sample(_ lut: [Double], _ v: Double, headroom h: Double) -> Double {
        if v > 1 && h > 1 { return lut[lut.count - 1] + (v - 1) }
        return lutSample(lut, v)
    }
}

/// A monotone cubic through points (Fritsch and Carlson, "Monotone Piecewise Cubic Interpolation", SIAM J. Numer.
/// Anal. 17(2), 1980): it never overshoots, so a curve through rising points can't invert tones.
public struct MonotoneCubic: Sendable {
    let points: [CurvePoint]
    let tangents: [Double]

    public init?(_ input: [CurvePoint]) {
        var pts = input.sorted { $0.x < $1.x }
        pts = pts.reduce(into: [CurvePoint]()) { out, p in
            if let last = out.last, abs(last.x - p.x) < 1e-9 { return }
            out.append(p)
        }
        let n = pts.count
        guard n >= 2 else { return nil }
        let d = (0..<n - 1).map { (pts[$0 + 1].y - pts[$0].y) / (pts[$0 + 1].x - pts[$0].x) }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        for k in 1..<max(n - 1, 1) where k < n - 1 {
            m[k] = d[k - 1] * d[k] <= 0 ? 0 : (d[k - 1] + d[k]) / 2
        }
        for k in 0..<n - 1 {
            if d[k] == 0 {
                m[k] = 0
                m[k + 1] = 0
                continue
            }
            let a = m[k] / d[k], b = m[k + 1] / d[k]
            let s = a * a + b * b
            if s > 9 {
                let tau = 3 / s.squareRoot()
                m[k] = tau * a * d[k]
                m[k + 1] = tau * b * d[k]
            }
        }
        points = pts
        tangents = m
    }

    public func value(_ x: Double) -> Double {
        let n = points.count
        if x <= points[0].x { return points[0].y }
        if x >= points[n - 1].x { return points[n - 1].y }
        var k = 0
        while x >= points[k + 1].x { k += 1 }
        let h = points[k + 1].x - points[k].x
        let t = (x - points[k].x) / h
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * points[k].y + (t3 - 2 * t2 + t) * h * tangents[k]
            + (-2 * t3 + 3 * t2) * points[k + 1].y + (t3 - t2) * h * tangents[k + 1]
    }
}
