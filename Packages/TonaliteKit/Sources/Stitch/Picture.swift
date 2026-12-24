// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A frame developed for merging (docs/PANORAMA.md, "The merge"): linear Rec. 2020 (D65), 1 the sensor's white at the
// reference frame's exposure, kept as 16-bit codes of its square root (up to 8, four stops over white; finer than the
// sensor near black, half a float's memory); and its luminance at a few smaller sizes, for the alignment and the
// exposure fit. The develop is the editor's own ingest (RawDecode's Ingest: highlights rebuilt, then the RCD demosaic),
// so a merged panorama is as sharp as a single photo opened in the editor, then the frame's own matrix to XYZ and
// Rec. 2020. A panorama's pictures are many and large (38 MB a frame of the main camera, a sphere has forty or more):
// past a budget each is kept in a file mapped into memory, which the system pages in where the merge reads and lets go
// of where it does not, rather than in the app's own memory. Plain Swift, tested on Linux.

import Foundation
import RawDecode
import Still
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct Picture: Sendable {
    public let width: Int
    public let height: Int
    private let store: Store

    /// The picture's values: in memory, or in a file of its own mapped into memory (removed with the picture).
    final class Store: @unchecked Sendable {
        let base: UnsafeMutablePointer<UInt16>
        let count: Int
        private let mapped: Bool

        init(count: Int, mapped: Bool) {
            self.count = count
            let bytes = max(count, 1) * MemoryLayout<UInt16>.stride
            if mapped, let p = Store.map(bytes) {
                (base, self.mapped) = (p.bindMemory(to: UInt16.self, capacity: max(count, 1)), true)
            } else {
                base = .allocate(capacity: max(count, 1))
                base.initialize(repeating: 0, count: max(count, 1))
                self.mapped = false
            }
        }

        deinit {
            if mapped { munmap(base, max(count, 1) * MemoryLayout<UInt16>.stride) } else { base.deallocate() }
        }

        /// A new file of `bytes` zeros in the temporary directory, mapped; its name removed at once, so that it is
        /// gone when it is unmapped or the app ends. Nil when the file cannot be made (no room): memory instead.
        static func map(_ bytes: Int) -> UnsafeMutableRawPointer? {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("picture-\(UUID().uuidString)").path
            let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            unlink(path)
            guard ftruncate(fd, off_t(bytes)) == 0 else { return nil }
            let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
            guard let p, p != MAP_FAILED else { return nil }
            return p
        }
    }

    /// Red, green and blue a pixel, row-major, each `code(_:)` of its value: for as long as the picture is held.
    public var pixels: UnsafeBufferPointer<UInt16> { UnsafeBufferPointer(start: store.base, count: store.count) }

    /// The same, copied out.
    public var rgb: [UInt16] { Array(pixels) }

    public init(width: Int, height: Int, rgb: [UInt16]) {
        precondition(rgb.count == width * height * 3, "three values a pixel")
        self.init(width: width, height: height, mapped: false) { out in
            rgb.withUnsafeBufferPointer { _ = out.initialize(from: $0) }
        }
    }

    /// A picture whose values `fill` writes; `mapped`, in a file mapped into memory.
    public init(width: Int, height: Int, mapped: Bool, fill: (UnsafeMutableBufferPointer<UInt16>) -> Void) {
        (self.width, self.height) = (width, height)
        store = Store(count: width * height * 3, mapped: mapped)
        fill(UnsafeMutableBufferPointer(start: store.base, count: store.count))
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
        let s = pixels
        return Picture(width: ow, height: oh, mapped: false) { o in
            Parallel.each(oh) { y in
                for x in 0..<ow {
                    let (sx, sy) = from(x, y)
                    let i = (sy * w + sx) * 3, j = (y * ow + x) * 3
                    o[j] = s[i]; o[j + 1] = s[i + 1]; o[j + 2] = s[i + 2]
                }
            }
        }
    }

    /// The levels, of the sensor's white, between which a pixel's light is taken as lost: not at all, and whole.
    static let white: (from: Float, whole: Float) = (0.8, 0.95)

    /// How far a pixel's light is lost whose channel is `v`, 0 to 1.
    @inline(__always)
    static func lost(_ v: Float) -> Float { min(1, max(0, (v - white.from) / (white.whole - white.from))) }

    /// The light lost in all three channels made `by` times brighter, in place: for a frame that was given `by` times
    /// the reference's light, so that its white, once it is brought to the reference's brightness, is the reference's
    /// white and not a grey (a lamp in a dark corner that was given two stops more). What was there is not known, but
    /// that it was at least this bright.
    func whiten(by k: Float) {
        guard k > 1 else { return }
        let p = Values(base: store.base)
        let w = width
        Parallel.each(height) { y in
            for i in stride(from: y * w * 3, to: (y + 1) * w * 3, by: 3) {
                let c = (Picture.value(p.base[i]), Picture.value(p.base[i + 1]), Picture.value(p.base[i + 2]))
                let t = Picture.lost(min(c.0, c.1, c.2))
                guard t > 0 else { continue }
                let f = 1 + t * t * (3 - 2 * t) * (k - 1)
                p.base[i] = Picture.code(c.0 * f); p.base[i + 1] = Picture.code(c.1 * f); p.base[i + 2] = Picture.code(c.2 * f)
            }
        }
    }

    private struct Values: @unchecked Sendable { let base: UnsafeMutablePointer<UInt16> }

    /// The orientation that undoes `orientation`: a quarter turn the other way, the others their own.
    public static func inverse(_ orientation: UInt16) -> UInt16 {
        orientation == 6 ? 8 : orientation == 8 ? 6 : orientation
    }

    /// Rec. 2020's luminance.
    static let luma: (Float, Float, Float) = (0.2627, 0.6780, 0.0593)

    /// The picture as a loop over a merge's pixels reads it: where its values are and its size, and nothing that is
    /// counted (a `Picture` holds its values through a reference, and a loop that reads one from every thread at once
    /// spends its time keeping count of who holds it). Good for as long as the picture it came from is held.
    public struct Pixels: @unchecked Sendable {
        let base: UnsafePointer<UInt16>
        public let width: Int
        public let height: Int

        /// Bilinear, at (x, y) in pixels (0 the first pixel's centre); nil outside.
        @inline(__always)
        public func sample(_ x: Double, _ y: Double) -> (Float, Float, Float)? {
            guard x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
            let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
            let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
            let p = base
            let i = (y0 * width + x0) * 3, j = i + width * 3
            @inline(__always) func c(_ k: Int) -> Float {
                let a = Picture.value(p[i + k]), b = Picture.value(p[i + 3 + k])
                let c = Picture.value(p[j + k]), d = Picture.value(p[j + 3 + k])
                let upper: Float = a + (b - a) * fx
                let lower: Float = c + (d - c) * fx
                return upper + (lower - upper) * fy
            }
            return (c(0), c(1), c(2))
        }

        /// Bicubic (Catmull-Rom's, through the pixels' own values), at (x, y) in pixels; nil outside. Bilinear
        /// softens a picture by how far a place is from a pixel's middle, and its noise with it: fine texture comes
        /// and goes across a merge. A cubic rings beside a hard edge (a lamp against the dark): each value is held
        /// between the least and the most of the four pixels around the place, where a ring would pass them. Along
        /// the picture's own edge, where the cubic has no neighbours, bilinear.
        @inline(__always)
        public func sampleCubic(_ x: Double, _ y: Double) -> (Float, Float, Float)? {
            guard x >= 1, y >= 1, x < Double(width - 2), y < Double(height - 2) else { return sample(x, y) }
            let x0 = Int(x), y0 = Int(y)
            let wx = Picture.cubic(Float(x - Double(x0))), wy = Picture.cubic(Float(y - Double(y0)))
            let p = base
            let row = width * 3
            let at = ((y0 - 1) * width + x0 - 1) * 3
            @inline(__always) func c(_ k: Int) -> Float {
                var sum: Float = 0
                var lo = Float.infinity, hi = -Float.infinity
                for v in 0..<4 {
                    let i = at + v * row + k
                    let a = Picture.value(p[i]), b = Picture.value(p[i + 3]), c = Picture.value(p[i + 6]), d = Picture.value(p[i + 9])
                    let across: Float = a * wx.0 + b * wx.1 + c * wx.2 + d * wx.3
                    sum += across * (v == 0 ? wy.0 : v == 1 ? wy.1 : v == 2 ? wy.2 : wy.3)
                    if v == 1 || v == 2 { lo = min(lo, min(b, c)); hi = max(hi, max(b, c)) }
                }
                return min(hi, max(lo, sum))
            }
            return (c(0), c(1), c(2))
        }
    }

    public var view: Pixels { Pixels(base: UnsafePointer(store.base), width: width, height: height) }

    /// Bilinear, at (x, y) in pixels (0 the first pixel's centre); nil outside.
    @inline(__always)
    public func sample(_ x: Double, _ y: Double) -> (Float, Float, Float)? { view.sample(x, y) }

    /// Catmull-Rom's weights for the four values around a place `t` of the way from the second to the third.
    @inline(__always)
    static func cubic(_ t: Float) -> (Float, Float, Float, Float) {
        let t2 = t * t, t3 = t2 * t
        return (-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)
    }

    /// Bicubic, at (x, y) in pixels; nil outside (`Pixels.sampleCubic`).
    @inline(__always)
    public func sampleCubic(_ x: Double, _ y: Double) -> (Float, Float, Float)? { view.sampleCubic(x, y) }

    /// The picture `factor` times smaller each way: each pixel the mean of `factor` × `factor` of this one's. For a
    /// merge written smaller than its frames (a long lens's panorama past the size a merge may be), where reading one
    /// place in `factor` would make fine texture flicker.
    public func reduced(by factor: Int, mapped: Bool = false) -> Picture {
        guard factor > 1, width / factor >= 2, height / factor >= 2 else { return self }
        let w = width / factor, h = height / factor
        let s = pixels, sw = width
        let k = 1 / Float(factor * factor)
        return Picture(width: w, height: h, mapped: mapped) { o in
            Parallel.each(h) { y in
                for x in 0..<w {
                    var sum: (Float, Float, Float) = (0, 0, 0)
                    for dy in 0..<factor {
                        var i = ((y * factor + dy) * sw + x * factor) * 3
                        for _ in 0..<factor {
                            sum.0 += Picture.value(s[i]); sum.1 += Picture.value(s[i + 1]); sum.2 += Picture.value(s[i + 2])
                            i += 3
                        }
                    }
                    let j = (y * w + x) * 3
                    o[j] = Picture.code(sum.0 * k); o[j + 1] = Picture.code(sum.1 * k); o[j + 2] = Picture.code(sum.2 * k)
                }
            }
        }
    }

    /// The brightest value in the picture.
    public var peak: Float {
        var most: UInt16 = 0
        for v in pixels where v > most { most = v }
        return Picture.value(most)
    }

    /// A picture made from rows of another decode: RGBA half floats in linear Rec. 2020 (Core Image's `RGBAh`), a
    /// band at a time, so that a large photo is never held twice.
    public struct Builder {
        public let width: Int
        public let height: Int
        /// Multiplies every value (to keep a bright photo under `top`).
        public var scale: Float = 1
        private let store: Store

        public init(width: Int, height: Int, mapped: Bool = false) {
            (self.width, self.height) = (width, height)
            store = Store(count: width * height * 3, mapped: mapped)
        }

        /// `count` rows from row `y`: `bytes` holds them, `bytesPerRow` apart, four halves a pixel.
        public mutating func add(rows y: Int, count: Int, rgbaHalf bytes: UnsafeRawBufferPointer, bytesPerRow: Int) {
            let w = width, k = scale
            let o = store.base
            Parallel.each(count) { r in
                let row = bytes.baseAddress!.advanced(by: r * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                let out = (y + r) * w * 3
                for x in 0..<w {
                    o[out + x * 3] = Picture.code(Picture.half(row[x * 4]) * k)
                    o[out + x * 3 + 1] = Picture.code(Picture.half(row[x * 4 + 1]) * k)
                    o[out + x * 3 + 2] = Picture.code(Picture.half(row[x * 4 + 2]) * k)
                }
            }
        }

        public func build() -> Picture { Picture(width: width, height: height, store: store) }
    }

    /// A size with no pixels behind it (`Frame.init(outline:)`).
    init(outline width: Int, _ height: Int) { self.init(width: width, height: height, store: Store(count: 0, mapped: false)) }

    private init(width: Int, height: Int, store: Store) { (self.width, self.height, self.store) = (width, height, store) }

    /// An IEEE half float's value from its bits (Float16 itself is not on every platform this builds for).
    @inline(__always)
    static func half(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F), mantissa = Float(h & 0x3FF)
        if exponent == 0 { return sign * mantissa * (1.0 / 16_777_216) }        // subnormal: m × 2⁻²⁴
        if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
        return sign * (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
    }

    /// A mosaic's ingest: camera-native linear RGB, 1 at the sensor's white, for the mosaic on its phase
    /// (`Ingest.demosaic`, or the same on the GPU: RawIngest's MosaicIngest).
    public typealias Ingester = @Sendable (RawMosaic, _ wb: [Float], _ clip: Float) throws -> LinearPicture

    /// The level (of the sensor's range above black) a mosaic's sensels count as clipped from, for frames merged
    /// together: the ingest rebuilds what is above it from around, and frames that each measured their own (98 % of
    /// their brightest sensel, `Levels.clipLevel`) would rebuild different things: a frame with nothing clipped would
    /// have its brightest things redrawn, and no longer match the next frame's. The highest any frame measures: where
    /// the sensor saturates, if any frame reached it.
    public static func clip(_ dngs: [MosaicDNG]) -> Float {
        dngs.map { Levels.clipLevel(mosaic($0)) }.max() ?? 0.985
    }

    static func mosaic(_ dng: MosaicDNG) -> RawMosaic {
        RawMosaic(width: dng.width, height: dng.height, data: dng.sensels, black: [dng.black, dng.black, dng.black, dng.black],
                  white: dng.white, pattern: RawMosaic.bayerPattern(dng.pattern), period: 2)
    }

    /// The develop of a mosaic: `scale` multiplies it (the frame's exposure against the reference's). `mapped`, kept
    /// in a file mapped into memory. `clip`: the level its sensels are clipped from (`clip(_:)` for frames merged
    /// together; nil, the sensor's declared white less the ingest's margin). `ingest`: the ingest to use (the app's,
    /// on the GPU); nil, `Ingest.demosaic`. A mosaic the ingest refuses is developed bilinearly.
    public static func develop(_ dng: MosaicDNG, scale: Float = 1, mapped: Bool = false, clip: Float? = nil,
                               ingest: Ingester? = nil) -> Picture {
        (try? developed(dng, scale: scale, mapped: mapped, clip: clip ?? 0.985, ingest: ingest)) ?? bilinear(dng, scale: scale, mapped: mapped)
    }

    static func developed(_ dng: MosaicDNG, scale: Float, mapped: Bool, clip: Float, ingest: Ingester?) throws -> Picture {
        let w = dng.width, h = dng.height
        guard dng.pattern.count == 4 else { throw Ingest.Failure("not a Bayer mosaic") }
        let mosaic = Picture.mosaic(dng)
        // The camera's neutral as the ingest's multipliers, green 1 (a frame of the phone's comes balanced: 1, 1, 1).
        let neutral = dng.asShotNeutral.map { max($0, 1e-6) }
        let wb = [neutral[1] / neutral[0], 1, neutral[1] / neutral[2]]
        let phase = try Ingest.phase(width: w, height: h, pattern: mosaic.pattern, period: 2)
        let linear = try (ingest ?? { try Ingest.demosaic($0, wb: $1, clip: $2) })(mosaic, wb, clip)
        guard linear.width == phase.width, linear.height == phase.height else { throw Ingest.Failure("the ingest's picture is not the mosaic's") }
        let m = MosaicDNG.multiply(MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ), dng.cameraToXYZ)
        let k = (scale / neutral[0], scale / neutral[1], scale / neutral[2])
        let (pw, ph, ox, oy) = (phase.width, phase.height, phase.x, phase.y)
        return linear.data.withUnsafeBufferPointer { s in
            Picture(width: w, height: h, mapped: mapped) { o in
                Parallel.each(h) { y in
                    // The ingest's picture begins at the mosaic's phase (a sensel in for the main camera's BGGR):
                    // the sensels outside it take the nearest pixel's colour.
                    let sy = min(max(y - oy, 0), ph - 1)
                    for x in 0..<w {
                        let i = (sy * pw + min(max(x - ox, 0), pw - 1)) * 4
                        let cam = (s[i] * k.0, s[i + 1] * k.1, s[i + 2] * k.2)
                        let j = (y * w + x) * 3
                        o[j] = Picture.code(m[0] * cam.0 + m[1] * cam.1 + m[2] * cam.2)
                        o[j + 1] = Picture.code(m[3] * cam.0 + m[4] * cam.1 + m[5] * cam.2)
                        o[j + 2] = Picture.code(m[6] * cam.0 + m[7] * cam.1 + m[8] * cam.2)
                    }
                }
            }
        }
    }

    /// The bilinear develop of a mosaic, what the merge had before 2026-12-22: each sensel's two missing colours the
    /// mean of its neighbours of those colours. Softer than the editor's develop; kept for a mosaic the ingest refuses.
    public static func bilinear(_ dng: MosaicDNG, scale: Float = 1, mapped: Bool = false) -> Picture {
        let w = dng.width, h = dng.height
        let toXYZ = dng.cameraToXYZ
        let xyzTo2020 = MosaicDNG.inverse(LinearDNGWriter.rec2020ToXYZ)
        let m = MosaicDNG.multiply(xyzTo2020, toXYZ)
        let neutral = dng.asShotNeutral
        let k = scale / max(dng.white - dng.black, 1)
        let black = dng.black
        let pattern = dng.pattern.map(Int.init)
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
        return dng.sensels.withUnsafeBufferPointer { s in
            Picture(width: w, height: h, mapped: mapped) { o in
                Parallel.each(h) { y in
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
        do {
            let s = p.pixels
            first.withUnsafeMutableBufferPointer { o in
                // A tent twice the step wide ([1, 3, 3, 1] / 8 each way for a half): a box of the step alone aliases
                // fine texture (pine needles), and a picture read large then matched no better than chance.
                // At full size, [1, 2, 1] / 4 each way: a develop as sharp as the editor's keeps what the mosaic
                // aliased (a line a sensel wide, drawn differently by a frame turned a degree), and frames matched on
                // it lean by half a pixel; the softer bilinear develop the merge had before did this by itself.
                let reach = f == 1 ? 1 : f / 2
                let weights: [Float] = f == 1 ? [0.25, 0.5, 0.25]
                    : (-reach..<(f + reach)).map { d in Float(max(0, 1 - abs(Double(d) + 0.5 - Double(f) / 2) / Double(f))) }
                Parallel.each(h) { y in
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
