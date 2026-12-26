// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The colour models of the develop step, in double precision: the reference Shaders/Develop.metal mirrors. Ported
// from Tonalité (tonality-editor, the owner's Apache-2.0 work: shaders/common/color.wgsl, common/jmh.wgsl,
// develop/gamut.wgsl, develop/mixer.wgsl, develop/look.wgsl, develop/grading.wgsl, develop/output.wgsl), which
// implement published methods: OKLab (Björn Ottosson, 2020), CAM16 (Li et al., Color Research & Application 42(6),
// 2017), and the ACES Reference Gamut Compression's formulas (Academy Software Foundation).

import ColorScience
import Foundation

public typealias RGB = SIMD3<Double>

/// Rec. 2020's luminance weights, as Tonalité has them.
public let luma2020 = RGB(0.2627002120, 0.6779980715, 0.0593017165)

@inline(__always) func dot(_ a: RGB, _ b: RGB) -> Double { (a * b).sum() }
@inline(__always) func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
@inline(__always) func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }
@inline(__always) func sign(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : 0 }
/// The signed cube root as the server's `cbrt_signed` (common/color.wgsl) and Develop.metal spell it: not Foundation's
/// `cbrt`, so the three say the same thing (docs/PARITY.md, "Numerics").
@inline(__always) func cbrtSigned(_ x: Double) -> Double { sign(x) * pow(abs(x), 1.0 / 3.0) }

/// Metal's smoothstep: 0 below `e0`, 1 above `e1`, a cubic between (`e0 < e1`).
@inline(__always) public func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

// MARK: OKLab on linear Rec. 2020

public enum OKLab {
    /// Linear Rec. 2020 to OKLab's cone responses, before the cube root.
    public static var toLMSMatrix: Matrix3 { toLMS }
    static let toLMS = Matrix3(rows:
        RGB(0.6166884418, 0.3601590705, 0.0230432935),
        RGB(0.2651401962, 0.6358564847, 0.0990302336),
        RGB(0.1001506451, 0.2040043234, 0.6963246774))
    static let fromLMS = Matrix3(rows:
        RGB(2.1401404110, -1.2463559505, 0.1064317259),
        RGB(-0.8848324528, 2.1631727207, -0.2783615921),
        RGB(-0.0485790580, -0.4544909080, 1.5023562946))
    /// The cube roots of the cone responses to L, a, b, and back (Ottosson's M₂ and its inverse, as the server's
    /// `mat.rs` `LMS_TO_OKLAB` and `OKLAB_TO_LMS` hold them; `common/color.wgsl` writes the same digits).
    static let lmsToLab = Matrix3(rows:
        RGB(0.2104542553, 0.7936177850, -0.0040720468),
        RGB(1.9779984951, -2.4285922050, 0.4505937099),
        RGB(0.0259040371, 0.7827717662, -0.8086757660))
    static let labToLms = Matrix3(rows:
        RGB(1.0, 0.3963377774, 0.2158037573),
        RGB(1.0, -0.1055613458, -0.0638541728),
        RGB(1.0, -0.0894841775, -1.2914855480))

    public static func from(_ c: RGB) -> RGB {
        let lms = toLMS * c
        let l = cbrtSigned(lms.x), m = cbrtSigned(lms.y), s = cbrtSigned(lms.z)
        return lmsToLab * RGB(l, m, s)
    }

    public static func to(_ lab: RGB) -> RGB {
        let lms = labToLms * lab
        return fromLMS * (lms * lms * lms)
    }
}

// MARK: J, M, h (CAM16 under a display's viewing conditions, white at 1)

public enum JMh {
    // Tonalité's constants (`tonality_color::jmh`, which computes them and keeps the shader's current).
    static let inRows = Matrix3(rows:
        RGB(43.709755436, 50.987830805, 5.302413761),
        RGB(15.444390512, 76.900909283, 7.654700208),
        RGB(1.063189878, 5.497354400, 93.439455725))
    static let outRows = Matrix3(rows:
        RGB(0.029877755, -0.019804712, -0.000073043),
        RGB(-0.006001806, 0.017058695, -0.001056889),
        RGB(0.000013146, -0.000778274, 0.010765129))
    static let fl = 0.464159067
    static let fl4 = 0.825404267
    static let aw = 31.739314277
    static let nbb = 1.000304005
    static let cz = 1.137056021
    static let nc = 0.900000000
    static let tk = 0.895217885
    public static let mixCentres = [0.401029, 0.913919, 1.745626, 2.468817, 3.425141, 4.601849, 5.237861, 5.839686]
    static let mixGuard = (3.0, 12.0)
    static let vibranceReach = 40.0
    static let vibranceGain = 0.6
    static let toWhiteFrom = 0.62
    static let toWhiteTo = 0.98

    static func adapt(_ x: Double) -> Double {
        let t = pow(fl * abs(x) / 100, 0.42)
        return sign(x) * 400 * t / (t + 27.13) + 0.1
    }

    static func unadapt(_ y: Double) -> Double {
        let v = y - 0.1
        let a = min(abs(v), 399.999)
        return sign(v) * (100 / fl) * pow(27.13 * a / (400 - a), 1 / 0.42)
    }

    /// Linear Rec. 2020 (white at 1) → J (0…100 for white), M, h (radians).
    public static func from(_ c: RGB) -> RGB {
        let i = inRows * c
        let ra = RGB(adapt(i.x), adapt(i.y), adapt(i.z))
        let a = ra.x - 12 * ra.y / 11 + ra.z / 11
        let b = (ra.x + ra.y - 2 * ra.z) / 9
        let h = atan2(b, a)
        let bigA = (2 * ra.x + ra.y + ra.z / 20 - 0.305) * nbb
        let j = 100 * pow(max(bigA / aw, 0), cz)
        let et = 0.25 * (cos(h + 2) + 3.8)
        let t = (50000.0 / 13 * nc * nbb * et * (a * a + b * b).squareRoot()) / (ra.x + ra.y + 21.0 / 20 * ra.z)
        let chroma = pow(max(t, 0), 0.9) * (j / 100).squareRoot() * tk
        return RGB(j, chroma * fl4, h)
    }

    public static func to(_ jmh: RGB) -> RGB {
        let j = jmh.x
        if j <= 0 { return .zero }
        let chroma = max(jmh.y, 0) / fl4
        let t = pow(chroma / ((j / 100).squareRoot() * tk), 1 / 0.9)
        let bigA = aw * pow(j / 100, 1 / cz)
        let p2 = bigA / nbb + 0.305
        let p3 = 21.0 / 20
        var a = 0.0, b = 0.0
        if t > 0 {
            let et = 0.25 * (cos(jmh.z + 2) + 3.8)
            let p1 = 50000.0 / 13 * nc * nbb * et / t
            let s = sin(jmh.z), co = cos(jmh.z)
            if abs(s) >= abs(co) {
                b = p2 * (2 + p3) * (460.0 / 1403)
                    / (p1 / s + (2 + p3) * (220.0 / 1403) * (co / s) - 27.0 / 1403 + p3 * (6300.0 / 1403))
                a = b * co / s
            } else {
                a = p2 * (2 + p3) * (460.0 / 1403)
                    / (p1 / co + (2 + p3) * (220.0 / 1403) - (27.0 / 1403 - p3 * (6300.0 / 1403)) * (s / co))
                b = a * s / co
            }
        }
        let ra = RGB(
            (460 * p2 + 451 * a + 288 * b) / 1403,
            (460 * p2 - 891 * a - 261 * b) / 1403,
            (460 * p2 - 220 * a - 6300 * b) / 1403)
        return outRows * RGB(unadapt(ra.x), unadapt(ra.y), unadapt(ra.z))
    }
}

// MARK: Steps

enum ColourSteps {
    // Linear Rec. 2020 ↔ ACEScg (Bradford D65 → ACES white), as rows.
    static let rec2020ToAP1 = Matrix3(rows:
        RGB(0.9748949779, 0.0195991086, 0.0055059135),
        RGB(0.0021795628, 0.9955354689, 0.0022849683),
        RGB(0.0047972397, 0.0245320167, 0.9706707437))
    static let ap1ToRec2020 = Matrix3(rows:
        RGB(1.0258247477, -0.0200531909, -0.0057715569),
        RGB(-0.0022343695, 1.0045865019, -0.0023521324),
        RGB(-0.0050133515, -0.0252900718, 1.0303034232))
    static let gcThreshold = RGB(0.815, 0.803, 0.880)
    static let gcLimit = RGB(1.147, 1.264, 1.312)
    static let gcPower = 1.2
    /// `gamutMapJMh`'s search for the display's edge in M: the doublings that find a colourfulness outside it, then
    /// the halvings between (`jmh.rs` `GAMUT_GROW`, `GAMUT_STEPS`).
    static let gamutGrow = 6
    static let gamutSteps = 14
    /// A colour whose channels are closer than this has no hue for `hueHold` to keep (`tone.rs` `HUE_HOLD_EPSILON`).
    static let hueHoldEpsilon = 1e-7

    static func gcCurve(_ d: Double, _ lim: Double, _ thr: Double) -> Double {
        if d < thr { return d }
        let scl = (lim - thr) / pow(pow((1 - thr) / (lim - thr), -gcPower) - 1, 1 / gcPower)
        let nd = (d - thr) / scl
        return thr + scl * nd / pow(1 + pow(nd, gcPower), 1 / gcPower)
    }

    /// Saturated lights pulled toward the neutral axis so they make no negative channels (ACES RGC, in ACEScg).
    static func gamutCompress(_ c: RGB) -> RGB {
        let ap = rec2020ToAP1 * c
        let ach = max(ap.x, ap.y, ap.z)
        if ach <= 0 { return .zero }
        let d = (RGB(repeating: ach) - ap) / ach
        let cd = RGB(
            gcCurve(d.x, gcLimit.x, gcThreshold.x), gcCurve(d.y, gcLimit.y, gcThreshold.y),
            gcCurve(d.z, gcLimit.z, gcThreshold.z))
        return ap1ToRec2020 * (RGB(repeating: ach) - cd * ach)
    }

    /// The raised-cosine blend of the two bands around hue `h` (radians, 0…2π) on `centres`.
    static func bandBlend(_ h: Double, _ centres: [Double], _ bands: [RGB]) -> RGB {
        let tau = 2 * Double.pi
        for i in 0..<8 {
            let j = (i + 1) % 8
            let c0 = centres[i]
            var c1 = centres[j], hh = h
            if j == 0 {
                c1 += tau
                if hh < c0 { hh += tau }
            }
            if hh >= c0, hh < c1 {
                let t = (hh - c0) / (c1 - c0)
                let w0 = 0.5 + 0.5 * cos(Double.pi * t)
                return w0 * bands[i] + (1 - w0) * bands[j]
            }
        }
        return .zero
    }

    static let oklabCentres = [0.436, 0.960, 1.745, 2.443, 3.403, 4.538, 5.149, 5.760]

    /// The mixer in OKLCh, after the tones (a developed file's).
    static func mixerOKLab(_ c: RGB, _ bands: [RGB]) -> RGB {
        let lab = OKLab.from(c)
        let chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot()
        if chroma < 1e-5 { return c }
        var h = atan2(lab.z, lab.y)
        if h < 0 { h += 2 * Double.pi }
        let adj = bandBlend(h, oklabCentres, bands)
        let guardWeight = smoothstep(0.02, 0.08, chroma)
        let hue = h + adj.x * guardWeight
        let newChroma = chroma * max(1 + adj.y * guardWeight, 0)
        let lightness = lab.x + adj.z * guardWeight
        return OKLab.to(RGB(lightness, newChroma * cos(hue), newChroma * sin(hue)))
    }

    /// The look stage on the scene's light, in J, M, h: the mixer's bands (a RAW's), then Vibrance.
    static func sceneLook(_ c: RGB, _ bands: [RGB], bandsOn: Bool, vibrance: Double) -> RGB {
        let jmh = JMh.from(c)
        if jmh.y < 1e-4 { return c }
        var h = jmh.z
        if h < 0 { h += 2 * Double.pi }
        var j2 = jmh.x, m2 = jmh.y, h2 = h
        if bandsOn {
            let adj = bandBlend(h, JMh.mixCentres, bands)
            let g = smoothstep(JMh.mixGuard.0, JMh.mixGuard.1, jmh.y)
            h2 = h + adj.x * g
            m2 = jmh.y * max(1 + adj.y * g, 0)
            j2 = max(jmh.x + adj.z * 100 * g, 0)
        }
        if vibrance != 0 {
            let weak = 1 - smoothstep(0, JMh.vibranceReach, m2)
            m2 *= max(1 + JMh.vibranceGain * vibrance * weak, 0)
        }
        return JMh.to(RGB(j2, m2, h2))
    }

    /// Bright colours toward white at their own lightness and hue.
    static func toWhite(_ c: RGB, _ amount: Double) -> RGB {
        if amount <= 0 { return c }
        let jmh = JMh.from(c)
        let up = smoothstep(JMh.toWhiteFrom, JMh.toWhiteTo, jmh.x / 100)
        if up <= 0 { return c }
        return JMh.to(RGB(jmh.x, jmh.y * (1 - amount * up), jmh.z))
    }

    /// Saturation: OKLab chroma scaled.
    static func saturate(_ c: RGB, _ amount: Double) -> RGB {
        if amount == 0 { return c }
        let lab = OKLab.from(c)
        let k = max(1 + amount, 0)
        return OKLab.to(RGB(lab.x, lab.y * k, lab.z * k))
    }

    /// Colour grading in OKLab: each wheel's (a, b, lightness) shift, weighted by tonal range.
    static func grade(_ c: RGB, _ wheels: [RGB], mid: Double, exponent: Double) -> RGB {
        var lab = OKLab.from(c)
        let l = clamp(lab.x, 0, 1)
        let m = clamp(mid, 0.05, 0.95)
        let s = pow(clamp(1 - l / m, 0, 1), exponent)
        let h = pow(clamp((l - m) / (1 - m), 0, 1), exponent)
        let shift = s * wheels[0] + (1 - s - h) * wheels[1] + h * wheels[2] + wheels[3]
        lab.x = max(lab.x + shift.z, 0)
        lab = RGB(lab.x, lab.y + shift.x, lab.z + shift.y)
        return OKLab.to(lab)
    }

    /// The hue held through a per-channel curve: the method the DNG specification gives for its RGB tone curve.
    static func hueHold(_ c: RGB, _ o: RGB) -> RGB {
        let hi = c.max(), lo = c.min()
        if hi - lo < hueHoldEpsilon { return o }
        let ohi = o.max(), olo = o.min()
        return RGB(repeating: olo) + (ohi - olo) * (c - RGB(repeating: lo)) / (hi - lo)
    }

    /// Colour beyond the display met at constant lightness and hue: M compressed toward the display's edge with a
    /// tanh knee from `1 − 0.25 × amount` of the way. `ceiling` is the display's white (its headroom).
    static func gamutMapJMh(_ c: RGB, toDisplay: Matrix3, amount: Double, ceiling: Double) -> RGB {
        func fits(_ d: RGB) -> Bool { d.min() >= -1e-4 && d.max() <= ceiling + 1e-4 }
        func at(_ jmh: RGB) -> RGB { toDisplay * JMh.to(jmh) }
        let jmh = JMh.from(c)
        if jmh.y <= 1e-4 { return toDisplay * c }
        let grey = at(RGB(jmh.x, 0, jmh.z))
        if !fits(grey) { return grey }
        var hi = max(jmh.y * 2, 1)
        for _ in 0..<gamutGrow {
            if !fits(at(RGB(jmh.x, hi, jmh.z))) { break }
            hi *= 2
        }
        var lo = 0.0
        for _ in 0..<gamutSteps {
            let mid = 0.5 * (lo + hi)
            if fits(at(RGB(jmh.x, mid, jmh.z))) { lo = mid } else { hi = mid }
        }
        let edge = max(lo, 1e-6)
        let r = jmh.y / edge
        let k = 1 - 0.25 * min(amount, 1)
        var r2 = r
        if r > k { r2 = k + (1 - k) * tanh(min((r - k) / (1 - k), 10)) }
        return at(RGB(jmh.x, r2 * edge, jmh.z))
    }
}

// MARK: Primaries

extension Primaries {
    /// A white-keeping 3×3 on linear Rec. 2020 (`tonality_color::jmh::primaries_matrix`): each of the working space's
    /// primaries turned in h and scaled in M, the columns then scaled so white maps to white.
    public var matrix: Matrix3 {
        func turn(_ i: Int, _ hue: Double, _ strength: Double) -> RGB {
            var e = RGB(0, 0, 0)
            e[i] = 1
            let jmh = JMh.from(e)
            let dh = clamp(hue, -100, 100) / 100 * Primaries.hueDegrees * .pi / 180
            let gain = max(1 + clamp(strength, -100, 100) / 100 * Primaries.strength, 0)
            return JMh.to(RGB(jmh.x, jmh.y * gain, jmh.z + dh))
        }
        let a = Matrix3(
            columns: turn(0, redHue, redSaturation), turn(1, greenHue, greenSaturation), turn(2, blueHue, blueSaturation))
        let k = a.inverse * RGB(1, 1, 1)
        return a * Matrix3(diagonal: k)
    }
}
