// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A frame developed for merging (docs/PANORAMA.md, "The merge"): linear Rec. 2020 (D65), 1 the sensor's white at the
// reference frame's exposure, kept as 16-bit codes of its square root (up to 8, four stops over white; finer than the
// sensor near black, half a float's memory); and its luminance at a few smaller sizes, for the alignment and the
// exposure fit. The develop is bilinear: each sensel's two missing colours the mean of its neighbours of those colours,
// then the frame's own matrix to XYZ and Rec. 2020. Plain Swift, tested on Linux.

import Foundation
import Still

public struct Picture: Sendable {
    public let width: Int
    public let height: Int
    /// Red, green and blue a pixel, row-major, each `code(_:)` of its value.
    public var rgb: [UInt16]

    public init(width: Int, height: Int, rgb: [UInt16]) {
        precondition(rgb.count == width * height * 3, "three values a pixel")
        (self.width, self.height, self.rgb) = (width, height, rgb)
    }

    /// The largest value kept.
    static let top: Float = 8

    @inline(__always)
    public static func code(_ v: Float) -> UInt16 { UInt16(min(1, max(0, v / top).squareRoot()) * 65535 + 0.5) }

    @inline(__always)
    public static func value(_ c: UInt16) -> Float {
        let t = Float(c) * (1 / 65535)
        return t * t * top
    }

    /// The picture as TIFF's `orientation` (1–8, TIFF 6.0 and EXIF) says to show a picture stored like this one: 6 a
    /// quarter turn clockwise, 8 anticlockwise, 3 a half turn, 2 and 4 mirrored, 5 and 7 across a diagonal.
    public func oriented(_ orientation: UInt16) -> Picture {
        guard (2...8).contains(orientation) else { return self }
        let w = width, h = height
        let across = orientation >= 5
        let ow = across ? h : w, oh = across ? w : h
        // The stored pixel shown at (x, y).
        let from: (Int, Int) -> (Int, Int) = switch orientation {
        case 2: { x, y in (w - 1 - x, y) }
        case 3: { x, y in (w - 1 - x, h - 1 - y) }
        case 4: { x, y in (x, h - 1 - y) }
        case 5: { x, y in (y, x) }
        case 6: { x, y in (y, h - 1 - x) }
        case 7: { x, y in (w - 1 - y, h - 1 - x) }
        default: { x, y in (w - 1 - y, x) }
        }
        var out = [UInt16](repeating: 0, count: rgb.count)
        rgb.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                DispatchQueue.concurrentPerform(iterations: oh) { y in
                    for x in 0..<ow {
                        let (sx, sy) = from(x, y)
                        let i = (sy * w + sx) * 3, j = (y * ow + x) * 3
                        o[j] = s[i]; o[j + 1] = s[i + 1]; o[j + 2] = s[i + 2]
                    }
                }
            }
        }
        return Picture(width: ow, height: oh, rgb: out)
    }

    /// The orientation that undoes `orientation`: a quarter turn the other way, the others their own.
    public static func inverse(_ orientation: UInt16) -> UInt16 {
        orientation == 6 ? 8 : orientation == 8 ? 6 : orientation
    }

    /// Rec. 2020's luminance.
    static let luma: (Float, Float, Float) = (0.2627, 0.6780, 0.0593)

    /// Bilinear, at (x, y) in pixels (0 the first pixel's centre); nil outside.
    @inline(__always)
    public func sample(_ x: Double, _ y: Double) -> (Float, Float, Float)? {
        guard x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        return rgb.withUnsafeBufferPointer { p in
            let i = (y0 * width + x0) * 3, j = i + width * 3
            func c(_ k: Int) -> Float {
                let a = Picture.value(p[i + k]), b = Picture.value(p[i + 3 + k])
                let c = Picture.value(p[j + k]), d = Picture.value(p[j + 3 + k])
                let upper: Float = a + (b - a) * fx
                let lower: Float = c + (d - c) * fx
                return upper + (lower - upper) * fy
            }
            return (c(0), c(1), c(2))
        }
    }

    /// A picture made from rows of another decode: RGBA half floats in linear Rec. 2020 (Core Image's `RGBAh`), a
    /// band at a time, so that a large photo is never held twice.
    public struct Builder {
        public let width: Int
        public let height: Int
        /// Multiplies every value (to keep a bright photo under `top`).
        public var scale: Float = 1
        private var rgb: [UInt16]

        public init(width: Int, height: Int) {
            (self.width, self.height) = (width, height)
            rgb = [UInt16](repeating: 0, count: width * height * 3)
        }

        /// `count` rows from row `y`: `bytes` holds them, `bytesPerRow` apart, four halves a pixel.
        public mutating func add(rows y: Int, count: Int, rgbaHalf bytes: UnsafeRawBufferPointer, bytesPerRow: Int) {
            let w = width, k = scale
            rgb.withUnsafeMutableBufferPointer { o in
                DispatchQueue.concurrentPerform(iterations: count) { r in
                    let row = bytes.baseAddress!.advanced(by: r * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                    let out = (y + r) * w * 3
                    for x in 0..<w {
                        o[out + x * 3] = Picture.code(Picture.half(row[x * 4]) * k)
                        o[out + x * 3 + 1] = Picture.code(Picture.half(row[x * 4 + 1]) * k)
                        o[out + x * 3 + 2] = Picture.code(Picture.half(row[x * 4 + 2]) * k)
                    }
                }
            }
        }

        public func build() -> Picture { Picture(width: width, height: height, rgb: rgb) }
    }

    /// An IEEE half float's value from its bits (Float16 itself is not on every platform this builds for).
    @inline(__always)
    static func half(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F), mantissa = Float(h & 0x3FF)
        if exponent == 0 { return sign * mantissa * (1.0 / 16_777_216) }        // subnormal: m × 2⁻²⁴
        if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
        return sign * (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
    }

    /// The bilinear develop of a mosaic: `scale` multiplies it (the frame's exposure against the reference's).
    public static func develop(_ dng: MosaicDNG, scale: Float = 1) -> Picture {
        let w = dng.width, h = dng.height
        let toXYZ = dng.cameraToXYZ
        let xyzTo2020 = MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ)
        let m = MosaicDNG.multiply(xyzTo2020, toXYZ)
        let neutral = dng.asShotNeutral
        let k = scale / max(dng.white - dng.black, 1)
        let black = dng.black
        let pattern = dng.pattern.map(Int.init)
        var out = [UInt16](repeating: 0, count: w * h * 3)
        // For each of the four phases and each colour: the neighbours (dx, dy) of that colour in the 3 × 3 around.
        var near: [[[(Int, Int)]]] = Array(repeating: Array(repeating: [], count: 3), count: 4)
        for phase in 0..<4 {
            let px = phase % 2, py = phase / 2
            for dy in -1...1 {
                for dx in -1...1 {
                    let colour = pattern[((py + dy + 2) % 2) * 2 + (px + dx + 2) % 2]
                    near[phase][colour].append((dx, dy))
                }
            }
            for c in 0..<3 where near[phase][c].contains(where: { $0 == (0, 0) }) { near[phase][c] = [(0, 0)] }
        }
        dng.sensels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        let phase = (y % 2) * 2 + x % 2
                        var cam: (Float, Float, Float) = (0, 0, 0)
                        for c in 0..<3 {
                            var sum: Float = 0, n: Float = 0
                            for (dx, dy) in near[phase][c] {
                                let xx = x + dx, yy = y + dy
                                guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                                sum += Float(s[yy * w + xx]) - black
                                n += 1
                            }
                            let v = n > 0 ? sum / n * k / max(neutral[c], 1e-6) : 0
                            if c == 0 { cam.0 = v } else if c == 1 { cam.1 = v } else { cam.2 = v }
                        }
                        let i = (y * w + x) * 3
                        let r: Float = m[0] * cam.0 + m[1] * cam.1 + m[2] * cam.2
                        let g: Float = m[3] * cam.0 + m[4] * cam.1 + m[5] * cam.2
                        let b: Float = m[6] * cam.0 + m[7] * cam.1 + m[8] * cam.2
                        o[i] = Picture.code(r)
                        o[i + 1] = Picture.code(g)
                        o[i + 2] = Picture.code(b)
                    }
                }
            }
        }
        return Picture(width: w, height: h, rgb: out)
    }
}

/// A picture's luminance, smaller: `scale` its pixels' size against the picture's (4, 8, 16 …).
public struct Luminance: Sendable {
    public let width: Int
    public let height: Int
    public let scale: Double
    public var values: [Float]

    /// Bilinear at (x, y) in this level's pixels; nil outside.
    @inline(__always)
    func sample(_ x: Double, _ y: Double) -> Float? {
        guard x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        let i = y0 * width + x0
        let upper: Float = values[i] + (values[i + 1] - values[i]) * fx
        let lower: Float = values[i + width] + (values[i + width + 1] - values[i + width]) * fx
        return upper + (lower - upper) * fy
    }

    /// The picture's luminance at full size, or a power of two smaller until at most `largest` on the long side
    /// (1/4 of a main camera frame), then each half of the one before, down to `smallest` on the long side.
    static func levels(_ p: Picture, largest: Int = 1600, smallest: Int = 64) -> [Luminance] {
        var f = 1
        while max(p.width, p.height) / f > largest { f *= 2 }
        let w = p.width / f, h = p.height / f
        var first = [Float](repeating: 0, count: max(1, w * h))
        p.rgb.withUnsafeBufferPointer { s in
            first.withUnsafeMutableBufferPointer { o in
                // A tent twice the step wide ([1, 3, 3, 1] / 8 each way for a half): a box of the step alone aliases
                // fine texture (pine needles), and a picture read large then matched no better than chance.
                let reach = f == 1 ? 0 : f / 2
                let weights = (-reach..<(f + reach)).map { d in Float(max(0, 1 - abs(Double(d) + 0.5 - Double(f) / 2) / Double(f))) }
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        var sum: Float = 0, total: Float = 0
                        for (a, wy) in weights.enumerated() {
                            let py = min(p.height - 1, max(0, y * f + a - reach))
                            for (b, wx) in weights.enumerated() {
                                let px = min(p.width - 1, max(0, x * f + b - reach))
                                let i = (py * p.width + px) * 3
                                let r = Picture.value(s[i]), g = Picture.value(s[i + 1]), b = Picture.value(s[i + 2])
                                let k = wy * wx
                                sum += k * (Picture.luma.0 * r + Picture.luma.1 * g + Picture.luma.2 * b)
                                total += k
                            }
                        }
                        o[y * w + x] = sum / total
                    }
                }
            }
        }
        var out = [Luminance(width: w, height: h, scale: Double(f), values: first)]
        while let last = out.last, max(last.width, last.height) / 2 >= smallest {
            let w2 = last.width / 2, h2 = last.height / 2
            var v = [Float](repeating: 0, count: w2 * h2)
            for y in 0..<h2 {
                for x in 0..<w2 {
                    let i = y * 2 * last.width + x * 2
                    let top: Float = last.values[i] + last.values[i + 1]
                    let bottom: Float = last.values[i + last.width] + last.values[i + last.width + 1]
                    v[y * w2 + x] = (top + bottom) / 4
                }
            }
            out.append(Luminance(width: w2, height: h2, scale: last.scale * 2, values: v))
        }
        return out
    }
}
