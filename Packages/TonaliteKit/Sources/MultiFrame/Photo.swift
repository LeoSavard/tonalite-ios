// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo as the merges read it (docs/MERGES.md): decoded when it is needed, a band of rows at a time, into three
// half floats a pixel, and let go again, so that a merge never holds every photo at full size. Where the server
// (tonality-editor, crates/devtools/src/merge.rs: `merge_bracket`'s and `stack`'s `full` and `proxy`) demosaics a
// RAW's own mosaic into camera-native RGB, the phone has the editor's decode (Decode's `ImageDecoder.decodeRows`:
// scene-referred, linear Rec. 2020, upright) and what that decode does to a photo's values, described here by the
// photo's `white`, `nearWhite` and `clipSpace`. Plain Swift, tested on Linux: a test hands made-up photos.

import Develop
import Foundation
import Still

/// IEEE half floats as their bits: `Float16` itself is not on every platform this builds for (an Intel Mac).
public enum Half {
    /// Every half's value.
    static let values: [Float] = (0...UInt16.max).map { h in
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F), mantissa = Float(h & 0x3FF)
        if exponent == 0 { return sign * mantissa * (1.0 / 16_777_216) }        // subnormal: m × 2⁻²⁴
        if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
        return sign * (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
    }

    @inline(__always)
    public static func float(_ h: UInt16) -> Float { values[Int(h)] }

    /// The nearest half's bits (ties to even); beyond the largest half, infinity.
    public static func bits(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF), mant = bits & 0x7F_FFFF
        if exp == 0xFF { return sign | 0x7C00 | (mant != 0 ? 0x200 : 0) }   // infinity, NaN
        let e = exp - 127 + 15
        if e >= 31 { return sign | 0x7C00 }
        if e <= 0 {
            // A subnormal half, or zero.
            guard e >= -10 else { return sign }
            let m = mant | 0x80_0000
            let shift = UInt32(14 - e)
            var h = m >> shift
            let rest = m & ((1 << shift) - 1), halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && h & 1 == 1) { h += 1 }
            return sign | UInt16(h)
        }
        var h = UInt32(e) << 10 | mant >> 13
        let rest = mant & 0x1FFF
        if rest > 0x1000 || (rest == 0x1000 && h & 1 == 1) { h += 1 }       // may carry into the exponent: right
        return sign | UInt16(h)
    }
}

/// A photo decoded for a merge: red, green and blue a pixel as half floats' bits, row-major, as the decode gave
/// them (six bytes a pixel, half of what floats take); and where the decode said it clipped.
public struct Decoded: Sendable {
    public let w: Int
    public let h: Int
    public var rgb: [UInt16]
    /// The decode's clip flags (the server's ingest's, its alpha: crates/merge's `Frame::clipped`), a bit a pixel,
    /// each row starting on a byte (`clipStride` bytes a row); nil where the decode flagged none or has no flags
    /// (Core Image's): saturation is then read off the values alone.
    public var clipped: [UInt8]?

    public init(w: Int, h: Int, rgb: [UInt16], clipped: [UInt8]? = nil) {
        precondition(rgb.count == w * h * 3, "three values a pixel")
        precondition(clipped == nil || clipped!.count == h * Self.clipStride(w), "a bit a pixel")
        (self.w, self.h, self.rgb, self.clipped) = (w, h, rgb, clipped)
    }

    /// From floats, for tests and pictures made in memory; `clipped` a flag a pixel.
    public init(w: Int, h: Int, rgb: [Float], clipped: [Bool]? = nil) {
        var bits: [UInt8]?
        if let clipped, clipped.contains(true) {
            precondition(clipped.count == w * h, "a flag a pixel")
            var b = [UInt8](repeating: 0, count: h * Self.clipStride(w))
            for y in 0..<h { for x in 0..<w where clipped[y * w + x] { b[y * Self.clipStride(w) + (x >> 3)] |= 1 << UInt8(x & 7) } }
            bits = b
        }
        self.init(w: w, h: h, rgb: rgb.map(Half.bits), clipped: bits)
    }

    /// Bytes a row of `clipped` for pictures `w` wide.
    @inline(__always)
    static func clipStride(_ w: Int) -> Int { (w + 7) >> 3 }
}

/// A photo a merge may read, as often as it needs, and what its decoded values mean.
public struct Photo {
    /// What the person knows it by.
    public var name: String
    /// What it recorded of the light, by what its file states: shutter × ISO / f² (the server's `light`), over the
    /// gain its values still want (`Photo.light`); nil where the file doesn't say.
    public var light: Double?
    /// The decoded value of the photo's white: what the decode multiplies the sensor's white by (2 to the baseline
    /// exposure it applied, for a RAW), 1 for a photo already rendered.
    public var white: Float = 1
    /// The share of `white` at or above which a sample measured nothing. The server's is `HDR.nearWhite`; Core
    /// Image's RAW decode stops measuring lower (docs/MERGES.md, "Clipped samples").
    public var nearWhite: Float = HDR.nearWhite
    /// Decoded RGB → the RGB the photo clipped in (row-major 3 × 3), where that is not the decoded one: a JPEG's
    /// or HEIC's own primaries. Nil for a RAW.
    public var clipSpace: [Float]?
    /// Whether its values are proportional to the light (a RAW). A rendered photo's (HEIC, JPEG) went through its
    /// camera's tone curve: its exposure step against another is what is measured, further from EXIF's.
    public var linear = true
    /// Its sensels, where it is one of the phone's own frames, in the camera's own colours.
    var mosaic: (() throws -> Mosaic)?
    /// Its size when read with `longEdge` on its long side at most.
    public var size: (_ longEdge: Int) throws -> (width: Int, height: Int)
    /// Reads it with `longEdge` on its long side at most (never enlarged): `begin` is told the size, then `band`
    /// gets each band's first row, its rows, and its RGBA half floats (`width` × 8 bytes a row), top to bottom; an
    /// alpha under 1 says the pixel clipped (the server's ingest's flag). `ImageDecoder.decodeRows`, as a value.
    public var read: (_ longEdge: Int, _ begin: (_ width: Int, _ height: Int) -> Void,
                      _ band: (_ y: Int, _ rows: Int, _ rgbaHalf: UnsafeRawBufferPointer) -> Void) throws -> Void

    public init(name: String, light: Double? = nil, white: Float = 1, nearWhite: Float = HDR.nearWhite, clipSpace: [Float]? = nil,
                linear: Bool = true, size: @escaping (_ longEdge: Int) throws -> (width: Int, height: Int),
                read: @escaping (_ longEdge: Int, _ begin: (_ width: Int, _ height: Int) -> Void,
                                 _ band: (_ y: Int, _ rows: Int, _ rgbaHalf: UnsafeRawBufferPointer) -> Void) throws -> Void) {
        (self.name, self.light, self.white, self.nearWhite) = (name, light, white, nearWhite)
        (self.clipSpace, self.linear, self.size, self.read) = (clipSpace, linear, size, read)
    }

    /// A photo held in memory (`rgb`: three floats a pixel, as a decode would give them; `clipped`, a flag a pixel,
    /// where the decode would say it clipped): for tests, and for pictures made rather than read. Read smaller, it
    /// is averaged over whole blocks of pixels, a block clipped where any of its pixels is (the server's reduction
    /// averages the clip coverage, and a share above 0 is clipped).
    public init(name: String, width: Int, height: Int, rgb: [Float], clipped: [Bool]? = nil, light: Double? = nil, white: Float = 1,
                nearWhite: Float = HDR.nearWhite, linear: Bool = true) {
        precondition(rgb.count == width * height * 3, "three values a pixel")
        precondition(clipped == nil || clipped!.count == width * height, "a flag a pixel")
        func step(_ longEdge: Int) -> Int { max(1, Int((Double(max(width, height)) / Double(max(longEdge, 1))).rounded(.up))) }
        self.init(name: name, light: light, white: white, nearWhite: nearWhite, linear: linear, size: { longEdge in
            (max(1, width / step(longEdge)), max(1, height / step(longEdge)))
        }, read: { longEdge, begin, band in
            let f = step(longEdge)
            let (w, h) = (max(1, width / f), max(1, height / f))
            begin(w, h)
            var rows = [UInt16](repeating: 0x3C00, count: w * 4 * min(h, 64))
            var y = 0
            while y < h {
                let n = min(64, h - y)
                for r in 0..<n {
                    for x in 0..<w {
                        var sum: (Float, Float, Float) = (0, 0, 0)
                        var clip = false
                        for yy in ((y + r) * f)..<min(height, (y + r + 1) * f) {
                            for xx in (x * f)..<min(width, (x + 1) * f) {
                                let i = (yy * width + xx) * 3
                                sum = (sum.0 + rgb[i], sum.1 + rgb[i + 1], sum.2 + rgb[i + 2])
                                if clipped?[yy * width + xx] == true { clip = true }
                            }
                        }
                        let k = 1 / Float((min(height, (y + r + 1) * f) - (y + r) * f) * (min(width, (x + 1) * f) - x * f))
                        let o = (r * w + x) * 4
                        (rows[o], rows[o + 1], rows[o + 2]) = (Half.bits(sum.0 * k), Half.bits(sum.1 * k), Half.bits(sum.2 * k))
                        rows[o + 3] = clip ? 0 : 0x3C00
                    }
                }
                rows.withUnsafeBytes { band(y, n, UnsafeRawBufferPointer(rebasing: $0[0..<(w * 8 * n)])) }
                y += n
            }
        })
    }

    /// What a frame recorded of the light: shutter × ISO / f² (its aperture no wider than f/0.7; nil, one lens that
    /// states none), over 2 to the BaselineExposure its DNG states. An iPhone's sensor gives a frame a part of its ISO
    /// and leaves the rest to that tag, another part each time: three frames at 0, −2 and +2 EV had recorded 0, −0.6
    /// and +2.6 (2026-12-24, 1.94, 0.59 and 1.41 stops stated). A camera that states one number for all is as it was.
    public static func light(seconds: Double, iso: Double, fNumber: Double? = nil, baselineExposure: Double? = nil) -> Double {
        seconds * iso / (fNumber.map { pow(max($0, 0.7), 2) } ?? 1) / pow(2, baselineExposure ?? 0)
    }

    /// What multiplies a decoded value into the photo's own units, its white at 1.
    var unit: Float { 1 / max(white, 1e-6) }

    /// The photo decoded, `longEdge` on its long side at most.
    /// Its clip flags are the alpha's: a bit a pixel (an eighth of a byte beside its six), kept only where one is set.
    func decoded(longEdge: Int) throws -> Decoded {
        var rgb: [UInt16] = []
        var clipped: [UInt8] = []
        var (w, h) = (0, 0)
        try read(longEdge, { width, height in
            (w, h) = (width, height)
            rgb = [UInt16](repeating: 0, count: width * height * 3)
            clipped = [UInt8](repeating: 0, count: height * Decoded.clipStride(width))
        }) { y, rows, bytes in
            guard y >= 0, y + rows <= h, bytes.count >= rows * w * 8 else { return }
            let from = bytes.bindMemory(to: UInt16.self)
            let stride = Decoded.clipStride(w)
            rgb.withUnsafeMutableBufferPointer { o in
                clipped.withUnsafeMutableBufferPointer { flags in
                    Parallel.each(rows) { r in
                        var i = r * w * 4, j = (y + r) * w * 3
                        let row = (y + r) * stride
                        for x in 0..<w {
                            o[j] = from[i]; o[j + 1] = from[i + 1]; o[j + 2] = from[i + 2]
                            // An alpha from 0 to under 1 (a half's bits that are not negative order as its values).
                            if from[i + 3] < 0x3C00 { flags[row + (x >> 3)] |= 1 << UInt8(x & 7) }
                            i += 4; j += 3
                        }
                    }
                }
            }
        }
        guard w > 0, h > 0 else { throw MergeFailure.unreadable(name) }
        return Decoded(w: w, h: h, rgb: rgb, clipped: clipped.contains { $0 != 0 } ? clipped : nil)
    }

    /// The photo's proxy: decoded at `Proxy.edge`, with its log luminance, which the features are found on.
    func proxy() throws -> Proxy {
        let picture = try decoded(longEdge: Proxy.edge)
        return Proxy(picture: picture, grey: picture.logLuminance(unit: unit))
    }
}

/// A photo small enough to align on and to measure against another: the server's proxies are 1600 pixels too.
struct Proxy {
    static let edge = 1600
    var picture: Decoded
    var grey: Grey
}

extension Decoded {
    /// Log₂ of the mean of red, green and blue (the server's proxies'), `unit` bringing white to 1.
    func logLuminance(unit: Float) -> Grey {
        var out = [Float](repeating: 0, count: w * h)
        let w = w
        rgb.withUnsafeBufferPointer { s in
            Half.values.withUnsafeBufferPointer { t in
                out.withUnsafeMutableBufferPointer { o in
                    Parallel.each(h) { y in
                        for x in 0..<w {
                            let i = (y * w + x) * 3
                            let v = (t[Int(s[i])] + t[Int(s[i + 1])] + t[Int(s[i + 2])]) * (unit / 3)
                            o[y * w + x] = log2(v > Grey.floor ? v : Grey.floor)
                        }
                    }
                }
            }
        }
        return Grey(w: w, h: h, data: out)
    }

    /// The noise of one channel, in the picture's own units (`unit` bringing white to 1): σ² = gain·v + read. As
    /// the server measures a frame (`Detail::noise`, crates/color/src/noise.rs, here Develop's `NoiseEstimate`): on
    /// the luminance of its centre, three times that for a channel; the server's stand-in where no line fits.
    func noise(unit: Float) -> (gain: Double, read: Double) {
        let side = DetailFilter.measureSide
        let (tw, th) = (min(w, side), min(h, side))
        let (x0, y0) = ((w - tw) / 2, (h - th) / 2)
        var lum = [Float](repeating: 0, count: tw * th)
        for y in 0..<th {
            for x in 0..<tw {
                let i = ((y0 + y) * w + x0 + x) * 3
                let v = (Half.float(rgb[i]) + Half.float(rgb[i + 1]) + Half.float(rgb[i + 2])) * (unit / 3)
                lum[y * tw + x] = v.isFinite ? v : 0
            }
        }
        guard let (model, _) = NoiseEstimate.estimate(lum: lum, width: tw, height: th) else { return HDR.standInNoise }
        return (3 * model.gain, 3 * model.read)
    }
}

/// Why a merge could not be made. Its description is a sentence for the person, and what `localizedDescription`
/// gives.
public enum MergeFailure: Error, Equatable, CustomStringConvertible, LocalizedError {
    /// Fewer photos than a merge needs.
    case tooFew(String)
    /// A photo gave no picture.
    case unreadable(String)
    /// Two neighbours of a stack that don't look like one focus stack, and why (the server's refusal, which its
    /// `--force` overrides).
    case notOneStack(first: String, second: String, reason: String)

    public var description: String {
        switch self {
        case .tooFew(let what): what
        case .unreadable(let name): "\(name) gave no picture"
        case .notOneStack(let first, let second, let reason): "\(first) and \(second) don't look like one focus stack (\(reason))"
        }
    }

    public var errorDescription: String? { description }
}
