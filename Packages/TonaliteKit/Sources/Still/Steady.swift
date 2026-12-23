// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sines, arctangents, exponentials and logarithms that are the same on every machine, for the panorama's merge
// (docs/PANORAMA.md, "The same merge on the server"). Plain Swift, tested on Linux.
//
// A machine's maths library is not the next one's. glibc answers with one routine on a processor that has fused
// multiply-add and with another on one that hasn't, Apple's library is a third, and a few of their results differ in
// the last bit. The merge's solve turns such a bit into a focal length that differs in the sixth figure and into
// other seams (seen on 2026-12-23: the server's merge of `contract/phone/panorama-merge.json` came out otherwise on
// a processor without AVX2). So nothing in the merge asks the library. These use + − × ÷ and √ alone, which every
// IEEE machine rounds alike, always in the same order: a reduction after Cody and Waite (*Software Manual for the
// Elementary Functions*, 1980) and each function's own power series. They are within a few units in the last place
// of the true value, which is all the merge asks of them. The server's `crates/merge/src/stitch/steady.rs` is this
// file written again, step for step; `contract/phone/steady.json` holds values of each, to the bit.

public enum Steady {
    public static let pi: Double = 3.141592653589793
    public static let halfPi: Double = 1.5707963267948966
    public static let ln2: Double = 0.6931471805599453

    static let twoOverPi: Double = 0.6366197723675814
    /// π/2 in three pieces, the first two of 33 bits each, so a whole number of them is exact.
    static let halfPi1: Double = 1.5707963267341256
    static let halfPi2: Double = 6.077100506303966e-11
    static let halfPi3: Double = 2.0222662487959506e-21
    /// ln 2 in two pieces, the first of 32 bits.
    static let ln2a: Double = 0.6931471803691238
    static let ln2b: Double = 1.9082149292705877e-10
    static let invLn2: Double = 1.4426950408889634
    static let sqrt2: Double = 1.4142135623730951

    /// `x` less the nearest whole number of quarter turns, and which quarter (0 to 3) that number is.
    @inline(__always)
    private static func quarter(_ x: Double) -> (Double, Double) {
        let k = (x * twoOverPi).rounded()
        let r = ((x - k * halfPi1) - k * halfPi2) - k * halfPi3
        return (r, k - 4.0 * (k / 4.0).rounded(.down))
    }

    /// sin r, |r| ≤ π/4: its series to r¹⁷.
    @inline(__always)
    private static func sine(_ r: Double) -> Double {
        let z = r * r
        var p: Double = 1.0 / 355687428096000.0
        p = -1.0 / 1307674368000.0 + z * p
        p = 1.0 / 6227020800.0 + z * p
        p = -1.0 / 39916800.0 + z * p
        p = 1.0 / 362880.0 + z * p
        p = -1.0 / 5040.0 + z * p
        p = 1.0 / 120.0 + z * p
        p = -1.0 / 6.0 + z * p
        return r + r * z * p
    }

    /// cos r, |r| ≤ π/4: its series to r¹⁸.
    @inline(__always)
    private static func cosine(_ r: Double) -> Double {
        let z = r * r
        var p: Double = -1.0 / 6402373705728000.0
        p = 1.0 / 20922789888000.0 + z * p
        p = -1.0 / 87178291200.0 + z * p
        p = 1.0 / 479001600.0 + z * p
        p = -1.0 / 3628800.0 + z * p
        p = 1.0 / 40320.0 + z * p
        p = -1.0 / 720.0 + z * p
        p = 1.0 / 24.0 + z * p
        return 1.0 - 0.5 * z + z * z * p
    }

    @inline(__always)
    public static func sin(_ x: Double) -> Double {
        let (r, q) = quarter(x)
        if q == 0.0 { return sine(r) }
        if q == 1.0 { return cosine(r) }
        if q == 2.0 { return -sine(r) }
        return -cosine(r)
    }

    @inline(__always)
    public static func cos(_ x: Double) -> Double {
        let (r, q) = quarter(x)
        if q == 0.0 { return cosine(r) }
        if q == 1.0 { return -sine(r) }
        if q == 2.0 { return -cosine(r) }
        return sine(r)
    }

    public static func tan(_ x: Double) -> Double { sin(x) / cos(x) }

    /// atan t, 0 ≤ t ≤ 1: the angle halved twice (tan(a/2) = t / (1 + √(1 + t²))), then its series to t²³.
    @inline(__always)
    private static func arc(_ t0: Double) -> Double {
        let t1 = t0 / (1.0 + (1.0 + t0 * t0).squareRoot())
        let t = t1 / (1.0 + (1.0 + t1 * t1).squareRoot())
        let z = t * t
        var p: Double = -1.0 / 23.0
        p = 1.0 / 21.0 + z * p
        p = -1.0 / 19.0 + z * p
        p = 1.0 / 17.0 + z * p
        p = -1.0 / 15.0 + z * p
        p = 1.0 / 13.0 + z * p
        p = -1.0 / 11.0 + z * p
        p = 1.0 / 9.0 + z * p
        p = -1.0 / 7.0 + z * p
        p = 1.0 / 5.0 + z * p
        p = -1.0 / 3.0 + z * p
        p = 1.0 + z * p
        return 4.0 * (t * p)
    }

    public static func atan(_ x: Double) -> Double {
        let a = abs(x)
        let r = a > 1.0 ? halfPi - arc(1.0 / a) : arc(a)
        return x < 0.0 ? -r : r
    }

    /// The angle of (x, y) from the x axis, −π to π; 0 at the origin. Finite numbers only.
    @inline(__always)
    public static func atan2(_ y: Double, _ x: Double) -> Double {
        let ax = abs(x), ay = abs(y)
        if ax == 0.0 && ay == 0.0 { return 0.0 }
        var q = arc(ax >= ay ? ay / ax : ax / ay)
        if ay > ax { q = halfPi - q }
        if x < 0.0 { q = pi - q }
        return y < 0.0 ? -q : q
    }

    @inline(__always)
    public static func asin(_ x: Double) -> Double { atan2(x, ((1.0 - x) * (1.0 + x)).squareRoot()) }

    public static func acos(_ x: Double) -> Double { atan2(((1.0 - x) * (1.0 + x)).squareRoot(), x) }

    /// e^r, |r| ≤ ln 2 / 2: its series to r¹³.
    @inline(__always)
    private static func series(_ r: Double) -> Double {
        var p: Double = 1.0 / 6227020800.0
        p = 1.0 / 479001600.0 + r * p
        p = 1.0 / 39916800.0 + r * p
        p = 1.0 / 3628800.0 + r * p
        p = 1.0 / 362880.0 + r * p
        p = 1.0 / 40320.0 + r * p
        p = 1.0 / 5040.0 + r * p
        p = 1.0 / 720.0 + r * p
        p = 1.0 / 120.0 + r * p
        p = 1.0 / 24.0 + r * p
        p = 1.0 / 6.0 + r * p
        p = 1.0 / 2.0 + r * p
        p = 1.0 + r * p
        return 1.0 + r * p
    }

    /// 2^k, −1022 ≤ k ≤ 1023.
    @inline(__always)
    private static func twoTo(_ k: Int) -> Double { Double(bitPattern: UInt64(1023 + k) << 52) }

    /// p × 2^k, k a whole number from −1075 to 1024.
    @inline(__always)
    private static func scaled(_ p: Double, _ whole: Double) -> Double {
        let k = Int(whole)
        if k > 1023 { return p * twoTo(1023) * twoTo(k - 1023) }
        if k < -1022 { return p * twoTo(-1022) * twoTo(k + 1022) }
        return p * twoTo(k)
    }

    @inline(__always)
    public static func exp(_ x: Double) -> Double {
        if x.isNaN { return x }
        if x > 709.782712893384 { return .infinity }
        if x < -745.1332191019412 { return 0.0 }
        let k = (x * invLn2).rounded()
        return scaled(series((x - k * ln2a) - k * ln2b), k)
    }

    /// 2^x; a whole x gives the power itself.
    public static func exp2(_ x: Double) -> Double {
        if x.isNaN { return x }
        if x > 1024.0 { return .infinity }
        if x < -1075.0 { return 0.0 }
        let k = x.rounded()
        return scaled(series((x - k) * ln2), k)
    }

    /// `x` (positive, finite) as m × 2^e, 1/√2 < m ≤ √2.
    @inline(__always)
    private static func split(_ x: Double) -> (Double, Double) {
        var bits = x.bitPattern
        var e: Double = -1023.0
        if bits >> 52 == 0 {
            // Below the smallest normal number: times 2⁵⁴ first.
            bits = (x * 18014398509481984.0).bitPattern
            e -= 54.0
        }
        e += Double(bits >> 52)
        var m = Double(bitPattern: (bits & 0x000f_ffff_ffff_ffff) | 0x3ff0_0000_0000_0000)
        if m > sqrt2 {
            m *= 0.5
            e += 1.0
        }
        return (m, e)
    }

    /// ln m, 1/√2 < m ≤ √2: twice atanh((m − 1) / (m + 1)), its series to the 21st power.
    @inline(__always)
    private static func nearOne(_ m: Double) -> Double {
        let s = (m - 1.0) / (m + 1.0)
        let z = s * s
        var p: Double = 1.0 / 21.0
        p = 1.0 / 19.0 + z * p
        p = 1.0 / 17.0 + z * p
        p = 1.0 / 15.0 + z * p
        p = 1.0 / 13.0 + z * p
        p = 1.0 / 11.0 + z * p
        p = 1.0 / 9.0 + z * p
        p = 1.0 / 7.0 + z * p
        p = 1.0 / 5.0 + z * p
        p = 1.0 / 3.0 + z * p
        p = 1.0 + z * p
        return 2.0 * s * p
    }

    /// The natural logarithm.
    @inline(__always)
    public static func log(_ x: Double) -> Double {
        if x.isNaN || x < 0.0 { return .nan }
        if x == 0.0 { return -.infinity }
        if x == .infinity { return x }
        let (m, e) = split(x)
        return e * ln2a + (nearOne(m) + e * ln2b)
    }

    /// The logarithm to base 2; a power of two gives its exponent itself.
    public static func log2(_ x: Double) -> Double {
        if x.isNaN || x < 0.0 { return .nan }
        if x == 0.0 { return -.infinity }
        if x == .infinity { return x }
        let (m, e) = split(x)
        return e + nearOne(m) * invLn2
    }

    // The same of a single-precision number: worked in double precision, rounded once.

    @inline(__always)
    public static func log(_ x: Float) -> Float { Float(log(Double(x))) }

    public static func exp2(_ x: Float) -> Float { Float(exp2(Double(x))) }

    public static func log2(_ x: Float) -> Float { Float(log2(Double(x))) }
}
