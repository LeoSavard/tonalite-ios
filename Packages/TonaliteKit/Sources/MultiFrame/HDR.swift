// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merging bracketed photos into one linear radiance image (tonality-editor, crates/merge/src/hdr.rs, the owner's
// Apache-2.0 work, translated; docs/MERGES.md).
//
// A sensor's response is linear, so there is no camera response curve to estimate. Each frame is a measurement of
// the same radiance, scaled by its exposure and corrupted by Poisson–Gaussian noise; the best estimate of the
// radiance at a pixel is the inverse-variance weighted mean of the frames that measured it there (Granados, Ajdin,
// Wand, Theobalt, Seidel and Lensch, "Optimal HDR reconstruction with linear digital cameras", CVPR 2010). A
// sample at or near saturation measured nothing and weighs zero.
//
// Ghosts (something that moved between frames) are samples that disagree by more than their noise allows (after
// Granados et al. 2013, "Automatic noise modeling for ghost-free HDR reconstruction"). The server holds every sample
// against a first pass's mean; here each frame is held against the reference frame, over a window and in its three
// colours together, so that a place is one frame's moment, whole (`Anchor`, `agreement`).
//
// This is the arithmetic, and it streams: one frame at a time into running sums, so a merge of nine frames never
// holds nine frames. What differs from the server's, for the phone (docs/MERGES.md): a frame is the editor's decode
// (linear Rec. 2020, half floats) with its white stated, not camera-native RGB with the sensor's white at 1; its
// clip flags are the server's where the decode was the server's (a RAW the phone unpacks), and where it has none
// (Core Image's decode, a rendered photo) saturation is read off its values alone, tap by tap; the sums are floats,
// what the frames are held against half floats, and what a pixel no frame measured falls back to is kept in the sums'
// own memory: 30 bytes a pixel where the server's doubles take 72. And each frame is placed beside its homography
// (`moves`), and measured only as far up as it is linear (`linearTo`). Plain Swift, tested on Linux.

import Foundation
import Still

public enum HDR {
    /// A sample at or above this share of white is treated as saturated: the top of the range is where a sensor
    /// stops being linear. The server's; a photo decoded by Core Image states a lower one (`Photo.nearWhite`).
    public static let nearWhite: Float = 0.95
    /// A channel's noise where a frame's could not be measured (the server's): σ² = gain·v + read.
    public static let standInNoise: (gain: Double, read: Double) = (3e-4, 3e-6)

    /// One frame of a bracket.
    public struct Frame {
        public var picture: Decoded
        /// What multiplies a decoded value into the frame's own units, its white at 1.
        public var unit: Float
        /// The share of white at or above which a sample is saturated.
        public var nearWhite: Float
        /// Decoded RGB → the RGB the frame clipped in (row-major 3 × 3), nil where the decoded one.
        public var clipSpace: [Float]?
        /// What multiplies this frame's values (its white at 1) into the reference frame's radiance.
        public var scale: Double
        /// Per-channel noise in this frame's own units: σ² = gain·v + read.
        public var gain: Double
        public var read: Double
        /// Reference pixel → this frame's pixel, between pixel centres counted from the corner (the first
        /// pixel's centre at 0.5). The identity for a tripod bracket.
        public var fromRef: Homography

        public init(picture: Decoded, unit: Float = 1, nearWhite: Float = HDR.nearWhite, clipSpace: [Float]? = nil,
                    scale: Double, gain: Double, read: Double, fromRef: Homography = .identity) {
            (self.picture, self.unit, self.nearWhite, self.clipSpace) = (picture, unit, nearWhite, clipSpace)
            (self.scale, self.gain, self.read, self.fromRef) = (scale, gain, read, fromRef)
        }

        /// The top of what counts as well exposed when two frames are compared (the server's 85 % of white, under
        /// its near-white of 95 %; as far under this frame's).
        var wellExposed: Float { 0.85 * nearWhite / HDR.nearWhite }
    }

    /// A frame's samples: bilinear, its white at 1, with whether a tap was saturated.
    struct Sampler {
        let w: Int
        let h: Int
        let rgb: UnsafeBufferPointer<UInt16>
        let values: UnsafeBufferPointer<Float>
        let unit: Float
        /// A half's bits at or above this (and not negative) are at or over near-white.
        let clipBits: UInt16
        let near: Float
        let clip: (Float, Float, Float, Float, Float, Float, Float, Float, Float)?
        /// The decode's clip flags (`Decoded.clipped`), empty where it has none.
        let flags: [UInt8]
        let flagStride: Int

        init(_ f: Frame, rgb: UnsafeBufferPointer<UInt16>, values: UnsafeBufferPointer<Float>) {
            (w, h, self.rgb, self.values, unit) = (f.picture.w, f.picture.h, rgb, values, f.unit)
            (flags, flagStride) = (f.picture.clipped ?? [], Decoded.clipStride(f.picture.w))
            near = f.nearWhite
            clipBits = min(Half.bits(f.nearWhite / max(f.unit, 1e-12)), 0x7C00)
            if let m = f.clipSpace, m.count == 9 {
                clip = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
            } else {
                clip = nil
            }
        }

        /// Whether the pixel at (`x`, `y`) measured nothing: flagged clipped by the decode (the server's test:
        /// crates/merge's `clipped || v ≥ NEAR_WHITE`), a value at or over near-white, in the RGB it clipped in, or
        /// not a number at all.
        @inline(__always)
        func saturated(_ x: Int, _ y: Int) -> Bool {
            if !flags.isEmpty, flags[y * flagStride + (x >> 3)] & (1 << UInt8(x & 7)) != 0 { return true }
            let i = (y * w + x) * 3
            let (r, g, b) = (rgb[i], rgb[i + 1], rgb[i + 2])
            // Not finite: nothing to measure with.
            if (r & 0x7C00) == 0x7C00 || (g & 0x7C00) == 0x7C00 || (b & 0x7C00) == 0x7C00 { return true }
            guard let m = clip else {
                // Halves that are not negative order as their bits do.
                return (r < 0x8000 && r >= clipBits) || (g < 0x8000 && g >= clipBits) || (b < 0x8000 && b >= clipBits)
            }
            let (x, y, z) = (values[Int(r)] * unit, values[Int(g)] * unit, values[Int(b)] * unit)
            return m.0 * x + m.1 * y + m.2 * z >= near || m.3 * x + m.4 * y + m.5 * z >= near || m.6 * x + m.7 * y + m.8 * z >= near
        }

        /// Bilinear at `(x, y)` (0 the first pixel's centre), and whether any of the four taps was saturated; nil
        /// outside the frame.
        @inline(__always)
        func sample(_ x: Double, _ y: Double) -> (r: Float, g: Float, b: Float, clipped: Bool)? {
            let e = Homography.edge
            guard x >= -e, y >= -e, x <= Double(w - 1) + e, y <= Double(h - 1) + e else { return nil }
            let (x, y) = (min(max(x, 0), Double(w - 1)), min(max(y, 0), Double(h - 1)))
            let (x0, y0) = (Int(x), Int(y))
            let (x1, y1) = (min(x0 + 1, w - 1), min(y0 + 1, h - 1))
            let (fx, fy) = (Float(x - Double(x0)), Float(y - Double(y0)))
            let (a, b, c, d) = ((y0 * w + x0) * 3, (y0 * w + x1) * 3, (y1 * w + x0) * 3, (y1 * w + x1) * 3)
            @inline(__always) func mix(_ k: Int) -> Float {
                let top: Float = values[Int(rgb[a + k])] * (1 - fx) + values[Int(rgb[b + k])] * fx
                let bottom: Float = values[Int(rgb[c + k])] * (1 - fx) + values[Int(rgb[d + k])] * fx
                return (top * (1 - fy) + bottom * fy) * unit
            }
            return (mix(0), mix(1), mix(2), saturated(x0, y0) || saturated(x1, y0) || saturated(x0, y1) || saturated(x1, y1))
        }
    }

    /// Running sums for the estimate, per reference pixel and channel: Σ w·x and Σ w. Where no frame has measured
    /// a channel yet (Σ w is 0), Σ w·x holds instead what it falls back to: the scaled value of the darkest frame
    /// so far that sees the pixel (the one with the largest scale to reference radiance, which saturates last).
    public struct Accum {
        public let w: Int
        public let h: Int
        var sumWX: [Float]
        var sumW: [Float]
        var fallbackScale = 0.0
        /// Samples (a pixel of a frame) that measured the light, over every `add`; and those of them that counted for
        /// less than half, as ghosts.
        public private(set) var measured = 0
        public private(set) var dropped = 0

        public init(w: Int, h: Int) {
            (self.w, self.h) = (w, h)
            sumWX = [Float](repeating: 0, count: w * h * 3)
            sumW = [Float](repeating: 0, count: w * h * 3)
        }

        /// Add `f`, every sample that measured the light: for the frame the others are held against, and for frames
        /// of a thing that did not move.
        public mutating func add(_ f: Frame) {
            var none = Anchor(w: w, h: h)
            add(f, anchor: &none, moves: nil, holding: false)
        }

        /// Add `f`, each sample weighed by how well it agrees with `anchor` around it (`HDR.agreement`): what moved
        /// since the reference was taken is left out, whole, and the reference's own stays. Where the anchor only
        /// says "at least this" (the reference is saturated) and `f` measured no less, `f` becomes the anchor.
        /// `moves`: how `f` is placed beside its homography (`HDR.moves`).
        public mutating func add(_ f: Frame, anchor: inout Anchor, moves: Moves? = nil) {
            add(f, anchor: &anchor, moves: moves, holding: true)
        }

        private mutating func add(_ f: Frame, anchor: inout Anchor, moves: Moves?, holding: Bool) {
            precondition(!holding || (anchor.w == w && anchor.h == h), "an anchor of this size")
            let (w, h) = (w, h)
            let darkest = f.scale > fallbackScale
            if darkest { fallbackScale = f.scale }
            let scale = Float(f.scale), gain = Float(f.gain), read = Float(f.read)
            let scale2 = scale * scale
            let fromRef = f.fromRef
            let noises = anchor.noises
            let r = HDR.window
            // Bands of rows, each with what its first and last rows' windows reach beyond it.
            let band = 32, bands = (h + band - 1) / band
            var counts = [(Int, Int)](repeating: (0, 0), count: bands)
            f.picture.rgb.withUnsafeBufferPointer { rgb in
                Half.values.withUnsafeBufferPointer { values in
                    let s = Sampler(f, rgb: rgb, values: values)
                    sumWX.withUnsafeMutableBufferPointer { swx in
                        sumW.withUnsafeMutableBufferPointer { sw in
                            anchor.rgb.withUnsafeMutableBufferPointer { held in
                                counts.withUnsafeMutableBufferPointer { counts in
                                    // What the windows read of the anchor is as it was before this frame: kept by the
                                    // band, since the bands beside it write theirs.
                                    let before = UnsafePointer(held.baseAddress!)
                                    var edges = [UInt16]()
                                    if holding {
                                        edges = [UInt16](repeating: 0, count: bands * 2 * r * w * 3)
                                        for b in 0..<bands {
                                            for k in 0..<(2 * r) {
                                                let y = k < r ? b * band - r + k : min((b + 1) * band, h) + k - r
                                                guard y >= 0, y < h else { continue }
                                                for i in 0..<(w * 3) { edges[(b * 2 * r + k) * w * 3 + i] = before[y * w * 3 + i] }
                                            }
                                        }
                                    }
                                    edges.withUnsafeBufferPointer { edges in
                                        Parallel.each(bands) { b in
                                            let (from, to) = (b * band, min((b + 1) * band, h))
                                            let (top, bottom) = holding ? (max(0, from - r), min(h, to + r)) : (from, to)
                                            let rows = bottom - top
                                            // Each pixel's sample, 0 not seen, 1 saturated, 2 measured; and how far it
                                            // is from the anchor, in the noise of both, squared.
                                            var sample = [Float](repeating: 0, count: rows * w * 3)
                                            var state = [UInt8](repeating: 0, count: rows * w)
                                            var off = [Float](repeating: 0, count: holding ? rows * w : 0)
                                            var known = [Float](repeating: 0, count: holding ? rows * w : 0)
                                            // Whether the reference is saturated there, and nothing darker has measured it.
                                            var blown = [Bool](repeating: false, count: holding ? rows * w : 0)
                                            for y in top..<bottom {
                                                let row = (y - top) * w
                                                for x in 0..<w {
                                                    var q = fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                                                    if let moves {
                                                        let m = moves.at(x, y)
                                                        q = (q.x + Double(m.x), q.y + Double(m.y))
                                                    }
                                                    guard let v = s.sample(q.x - 0.5, q.y - 0.5), v.r.isFinite, v.g.isFinite, v.b.isFinite else { continue }
                                                    let o = (row + x) * 3
                                                    (sample[o], sample[o + 1], sample[o + 2]) = (v.r, v.g, v.b)
                                                    state[row + x] = v.clipped ? 1 : 2
                                                    guard holding, !v.clipped else { continue }
                                                    var sum: Float = 0
                                                    for c in 0..<3 {
                                                        let bits: UInt16
                                                        if y < from {
                                                            bits = edges[(b * 2 * r + (y - (from - r))) * w * 3 + x * 3 + c]
                                                        } else if y >= to {
                                                            bits = edges[(b * 2 * r + r + (y - to)) * w * 3 + x * 3 + c]
                                                        } else {
                                                            bits = held[(y * w + x) * 3 + c]
                                                        }
                                                        let a = values[Int(bits)], e = abs(a)
                                                        let xc = max(sample[o + c], 0) * scale
                                                        // A saturated anchor holds the least it can have been.
                                                        let atLeast = bits & 0x8000 != 0
                                                        if atLeast { blown[row + x] = true }
                                                        let d = atLeast ? max(0, HDR.least * e - xc) : xc - e
                                                        let n = Anchor.noise(noises, e)
                                                        let variance = scale2 * (gain * e / scale + read) + n.gain * e + n.read
                                                            + HDR.tolerance * HDR.tolerance * e * e
                                                        sum += d * d / max(variance, 1e-12)
                                                    }
                                                    off[row + x] = min(sum / 3, HDR.most)
                                                    known[row + x] = 1
                                                }
                                            }
                                            var (seen, ghosts) = (0, 0)
                                            var column = [Float](repeating: 0, count: holding ? w : 0), columnN = column
                                            for y in from..<to {
                                                let row = (y - top) * w
                                                if holding {
                                                    for x in 0..<w {
                                                        var (a, n): (Float, Float) = (0, 0)
                                                        for yy in max(top, y - r)...min(bottom - 1, y + r) {
                                                            a += off[(yy - top) * w + x]
                                                            n += known[(yy - top) * w + x]
                                                        }
                                                        (column[x], columnN[x]) = (a, n)
                                                    }
                                                }
                                                for x in 0..<w where state[row + x] != 0 {
                                                    let o = (row + x) * 3, i = (y * w + x) * 3
                                                    if state[row + x] == 1 {
                                                        // What no frame measured falls back to the darkest frame's.
                                                        for c in 0..<3 where sw[i + c] == 0 && (darkest || swx[i + c] == 0) { swx[i + c] = sample[o + c] * scale }
                                                        continue
                                                    }
                                                    seen += 1
                                                    var share: Float = 1
                                                    if holding {
                                                        var (a, n): (Float, Float) = (0, 0)
                                                        let blownHere = blown[row + x]
                                                        if blownHere {
                                                            // By the saturated around it alone: an edge beside it, a part of a
                                                            // pixel off, says nothing of what is behind the white.
                                                            for yy in max(top, y - r)...min(bottom - 1, y + r) {
                                                                for xx in max(0, x - r)...min(w - 1, x + r) where blown[(yy - top) * w + xx] {
                                                                    a += off[(yy - top) * w + xx]
                                                                    n += 1
                                                                }
                                                            }
                                                        } else {
                                                            for xx in max(0, x - r)...min(w - 1, x + r) { a += column[xx]; n += columnN[xx] }
                                                        }
                                                        share = HDR.agreement(around: a / max(n, 1), here: off[row + x])
                                                        // Nothing else measured the place: this frame's, or none.
                                                        if blownHere { share = share < 0.5 ? 0 : 1 }
                                                        if share < 0.5 { ghosts += 1 }
                                                        if share == 0 { continue }
                                                        if blownHere { for c in 0..<3 { held[i + c] = Half.bits(max(sample[o + c], 0) * scale) } }
                                                    }
                                                    for c in 0..<3 {
                                                        let vc = max(sample[o + c], 0)
                                                        let weight = share / (scale2 * max(gain * vc + read, 1e-12))
                                                        if sw[i + c] == 0 { swx[i + c] = 0 }
                                                        swx[i + c] += vc * scale * weight
                                                        sw[i + c] += weight
                                                    }
                                                }
                                            }
                                            counts[b] = (seen, ghosts)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            for c in counts {
                measured += c.0
                dropped += c.1
            }
        }

        /// The estimate of one value: the weighted mean where any frame measured it, the darkest frame's scaled
        /// value (saturated there too) where none did.
        @inline(__always)
        static func value(_ swx: Float, _ sw: Float) -> Float { sw > 0 ? swx / sw : swx }

        /// The estimate, and how many pixels fell back (a third for each channel no frame measured).
        public func finish() -> (rgb: [Float], fell: Int) {
            var out = [Float](repeating: 0, count: sumW.count)
            for i in out.indices { out[i] = Accum.value(sumWX[i], sumW[i]) }
            return (out, fell)
        }

        /// The estimate as half floats' bits, three a pixel.
        func halves() -> [UInt16] {
            var out = [UInt16](repeating: 0, count: sumW.count)
            let row = w * 3
            sumWX.withUnsafeBufferPointer { swx in sumW.withUnsafeBufferPointer { sw in out.withUnsafeMutableBufferPointer { out in
                Parallel.each(h) { y in for i in (y * row)..<((y + 1) * row) { out[i] = Half.bits(Accum.value(swx[i], sw[i])) } }
            } } }
            return out
        }

        /// The pixels no frame measured: a third for each channel.
        public var fell: Int {
            var n = 0
            sumW.withUnsafeBufferPointer { sw in
                for v in sw where !(v > 0) { n += 1 }
            }
            return n / 3
        }

        /// The largest value of the estimate.
        public var peak: Float {
            var peak: Float = 0
            sumWX.withUnsafeBufferPointer { swx in
                sumW.withUnsafeBufferPointer { sw in
                    for i in 0..<swx.count {
                        let v = Accum.value(swx[i], sw[i])
                        if v.isFinite, v > peak { peak = v }
                    }
                }
            }
            return peak
        }

        /// `count` rows of the estimate from row `y`, each value times `k`, into `out` (three values a pixel).
        public func rows(_ y: Int, count: Int, times k: Float, into out: UnsafeMutableBufferPointer<Float>) {
            let from = y * w * 3
            sumWX.withUnsafeBufferPointer { swx in
                sumW.withUnsafeBufferPointer { sw in
                    for i in 0..<(count * w * 3) { out[i] = Accum.value(swx[from + i], sw[from + i]) * k }
                }
            }
        }
    }

    // MARK: What the frames are held against

    /// The window a sample's agreement is judged over: this many pixels either side.
    static let window = 2
    /// The most one pixel's distance counts for in its window (squared, in the noise): one bad pixel does not cost its
    /// neighbours their samples.
    static let most: Float = 50
    /// How far two frames may be apart beside their noise, as a share of the light: the step between them, the lens's
    /// shading and a lamp's flicker are not known better.
    static let tolerance: Float = 0.02
    /// Under this share of what a saturated reference pixel reads, another frame saw something else there.
    static let least: Float = 0.85

    /// How much a sample counts, 1 to 0, for its mean squared distance from the anchor over the window around it and
    /// its own, in the noise of both (1 each where nothing moved).
    @inline(__always)
    static func agreement(around: Float, here: Float) -> Float {
        min(min(max((4 - around) / 2, 0), 1), min(max((16 - here) / 7, 0), 1))
    }

    /// What every other frame is held against: the reference frame's own values, in its radiance, and where it is
    /// saturated the least they can have been, until a darker frame has measured the place.
    ///
    /// Until 2026-12-24 a bracket's frames were held against their mean, a first pass's, colour by colour (the
    /// server's rule). Where a thing moved the mean lies between what the frames saw and is none of them: samples
    /// were dropped of the thing and of what it hid alike, in one colour and not the next, and what moved came out
    /// speckled. Held against one frame, a place is that frame's moment, whole. (Hasinoff et al. 2016, "Burst
    /// photography for high dynamic range and low-light imaging on mobile cameras", merge to a reference frame for the
    /// same reason.)
    public struct Anchor {
        public let w: Int
        public let h: Int
        /// Half floats' bits; negative where the light was that much or more.
        var rgb: [UInt16]
        /// The frames it holds values of, from the one that measures the least light: the most each measures, and its
        /// noise, in the reference's radiance.
        var noises: [(most: Float, gain: Float, read: Float)] = []

        init(w: Int, h: Int) { (self.w, self.h, rgb) = (w, h, []) }

        /// The reference frame, which is not moved: its `fromRef` is the identity.
        public init(_ f: Frame) {
            (w, h) = (f.picture.w, f.picture.h)
            rgb = [UInt16](repeating: 0, count: w * h * 3)
            measures(f)
            let w = w, k = f.unit * Float(f.scale)
            f.picture.rgb.withUnsafeBufferPointer { from in
                Half.values.withUnsafeBufferPointer { values in
                    let s = Sampler(f, rgb: from, values: values)
                    rgb.withUnsafeMutableBufferPointer { o in
                        Parallel.each(h) { y in
                            for x in 0..<w {
                                let i = (y * w + x) * 3
                                let sign: UInt16 = s.saturated(x, y) ? 0x8000 : 0
                                for c in 0..<3 {
                                    let v = values[Int(from[i + c])] * k
                                    o[i + c] = Half.bits(v.isFinite ? max(v, 0) : 0) | sign
                                }
                            }
                        }
                    }
                }
            }
        }

        /// `f` may be the anchor where those before it are saturated.
        mutating func measures(_ f: Frame) {
            // One that measures no more than the reference has nothing the anchor can take.
            if let first = noises.first, f.nearWhite * Float(f.scale) <= first.most { return }
            noises.append((f.nearWhite * Float(f.scale), Float(f.gain * f.scale), Float(f.read * f.scale * f.scale)))
            noises.sort { $0.most < $1.most }
        }

        /// The noise of a value `v` held: of the frame that measures no more light than it takes to measure `v`.
        @inline(__always)
        static func noise(_ noises: [(most: Float, gain: Float, read: Float)], _ v: Float) -> (gain: Float, read: Float) {
            for n in noises where v <= n.most { return (n.gain, n.read) }
            return noises.last.map { ($0.gain, $0.read) } ?? (0, 0)
        }
    }

    /// How a frame's picture is moved beside its homography, on a grid over the reference, the places between read off
    /// the four around them: frame pixels. A homography found on small pictures leaves a full-size frame a pixel or
    /// two off, and says nothing of what is nearer than the rest when the hand moved.
    public struct Moves {
        static let step = 64
        let across: Int
        let down: Int
        var x: [Float]
        var y: [Float]

        @inline(__always)
        func at(_ px: Int, _ py: Int) -> (x: Float, y: Float) {
            let (gx, gy) = (Float(px) / Float(Moves.step), Float(py) / Float(Moves.step))
            let (i, j) = (min(Int(gx), across - 2), min(Int(gy), down - 2))
            let (fx, fy) = (gx - Float(i), gy - Float(j))
            let k = j * across + i
            @inline(__always) func mix(_ v: [Float]) -> Float {
                (v[k] * (1 - fx) + v[k + 1] * fx) * (1 - fy) + (v[k + across] * (1 - fx) + v[k + across + 1] * fx) * fy
            }
            return (mix(x), mix(y))
        }

        /// The middle move's length, and the longest: for the notes.
        var lengths: (middle: Float, most: Float) {
            let l = zip(x, y).map { ($0 * $0 + $1 * $1).squareRoot() }.sorted()
            return (l[l.count / 2], l[l.count - 1])
        }
    }

    /// `f`'s moves against `anchor`: at each place of the grid the whole-pixel move, of up to `reach`, that the pixels
    /// around it agree with best (their greens, in the noise of both), then all of them together: each place pulled to
    /// the bottom of the bowl its costs make, as hard as the bowl is steep in each direction, and to its neighbours.
    /// So a plain place follows those around it, and an edge says nothing of the way along it.
    static func moves(_ f: Frame, anchor: Anchor, reach: Int = 4) -> Moves {
        let (w, h) = (anchor.w, anchor.h), step = Moves.step
        let (across, down) = (max(2, (w + step - 1) / step + 1), max(2, (h + step - 1) / step + 1))
        // Of each place: the pull (a symmetric 2 × 2) and what it pulls to, times it.
        struct Pull { var xx: Float = 0, xy: Float = 0, yy: Float = 0, x: Float = 0, y: Float = 0 }
        var pulls = [Pull](repeating: Pull(), count: across * down)
        let half = 48, side = 2 * reach + 1
        let k = f.unit * Float(f.scale), near = f.nearWhite * Float(f.scale)
        let scale = Float(f.scale), gain = Float(f.gain), read = Float(f.read)
        let noises = anchor.noises, fromRef = f.fromRef
        let (fw, fh) = (f.picture.w, f.picture.h)
        f.picture.rgb.withUnsafeBufferPointer { rgb in
            anchor.rgb.withUnsafeBufferPointer { held in
                Half.values.withUnsafeBufferPointer { values in
                    pulls.withUnsafeMutableBufferPointer { pulls in
                        Parallel.each(across * down) { node in
                            let (cx, cy) = (min((node % across) * step, w - 1), min((node / across) * step, h - 1))
                            // The anchor's pixels around: their greens, one over their noise, where the frame has them.
                            var spots: [(a: Float, n: Float, at: Int)] = []
                            spots.reserveCapacity(half * half)
                            var (rx, ry) = (0.0, 0.0)
                            for y in stride(from: max(0, cy - half), to: min(h, cy + half), by: 2) {
                                for x in stride(from: max(0, cx - half), to: min(w, cx + half), by: 2) {
                                    let bits = held[(y * w + x) * 3 + 1]
                                    guard bits < 0x7C00 else { continue }
                                    let q = fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                                    let (ix, iy) = (Int((q.x - 0.5).rounded()), Int((q.y - 0.5).rounded()))
                                    guard ix >= reach, iy >= reach, ix < fw - reach, iy < fh - reach else { continue }
                                    let a = values[Int(bits)], n = Anchor.noise(noises, a)
                                    let variance = scale * gain * a + scale * scale * read + n.gain * a + n.read + tolerance * tolerance * a * a
                                    spots.append((a, 1 / max(variance, 1e-12), iy * fw + ix))
                                    (rx, ry) = (rx + Double(ix) - (q.x - 0.5), ry + Double(iy) - (q.y - 0.5))
                                }
                            }
                            guard spots.count >= half * half / 4 else { return }
                            func cost(_ dx: Int, _ dy: Int, by: Int) -> Float {
                                var (sum, n): (Float, Float) = (0, 0)
                                var i = 0
                                let move = dy * fw + dx
                                while i < spots.count {
                                    let p = spots[i]
                                    let v = values[Int(rgb[(p.at + move) * 3 + 1])] * k
                                    if v < near {
                                        let d = v - p.a
                                        sum += min(d * d * p.n, most)
                                        n += 1
                                    }
                                    i += by
                                }
                                return n > 0 ? sum / n : .infinity
                            }
                            var costs = [Float](repeating: 0, count: side * side)
                            for dy in -reach...reach { for dx in -reach...reach { costs[(dy + reach) * side + dx + reach] = cost(dx, dy, by: 3) } }
                            guard let best = costs.indices.min(by: { costs[$0] < costs[$1] }), costs[best].isFinite else { return }
                            let (bx, by) = (best % side - reach, best / side - reach)
                            // At the end of its reach, the bottom may be farther: it says nothing.
                            guard abs(bx) < reach, abs(by) < reach else { return }
                            var c = [Float](repeating: 0, count: 9)
                            for j in 0..<3 { for i in 0..<3 { c[j * 3 + i] = cost(bx + i - 1, by + j - 1, by: 1) } }
                            guard c.allSatisfy(\.isFinite) else { return }
                            var p = Pull()
                            p.xx = max(0, c[3] + c[5] - 2 * c[4])
                            p.yy = max(0, c[1] + c[7] - 2 * c[4])
                            p.xy = (c[0] + c[8] - c[2] - c[6]) / 4
                            let bound = 0.95 * (p.xx * p.yy).squareRoot()
                            p.xy = min(max(p.xy, -bound), bound)
                            let (gx, gy) = ((c[5] - c[3]) / 2, (c[7] - c[1]) / 2)
                            // From where the frame's pixels were read to where the homography has them.
                            let ux = Float(bx) + Float(rx / Double(spots.count)), uy = Float(by) + Float(ry / Double(spots.count))
                            p.x = p.xx * ux + p.xy * uy - gx
                            p.y = p.xy * ux + p.yy * uy - gy
                            // A place says at most so much, however high its contrast.
                            let steepest = max(p.xx, p.yy), cap: Float = 10
                            if steepest > cap { let s = cap / steepest; p = Pull(xx: p.xx * s, xy: p.xy * s, yy: p.yy * s, x: p.x * s, y: p.y * s) }
                            pulls[node] = p
                        }
                    }
                }
            }
        }
        var out = Moves(across: across, down: down, x: [Float](repeating: 0, count: across * down), y: [Float](repeating: 0, count: across * down))
        let neighbours: Float = 0.5, still: Float = 1e-3
        for _ in 0..<200 {
            for j in 0..<down {
                for i in 0..<across {
                    let n = j * across + i
                    var (sx, sy, count): (Float, Float, Float) = (0, 0, 0)
                    if i > 0 { sx += out.x[n - 1]; sy += out.y[n - 1]; count += 1 }
                    if i < across - 1 { sx += out.x[n + 1]; sy += out.y[n + 1]; count += 1 }
                    if j > 0 { sx += out.x[n - across]; sy += out.y[n - across]; count += 1 }
                    if j < down - 1 { sx += out.x[n + across]; sy += out.y[n + across]; count += 1 }
                    let p = pulls[n], d = neighbours * count + still
                    let (a, b, c) = (p.xx + d, p.xy, p.yy + d)
                    let (u, v) = (p.x + neighbours * sx, p.y + neighbours * sy)
                    let det = a * c - b * b
                    (out.x[n], out.y[n]) = ((c * u - b * v) / det, (a * v - b * u) / det)
                }
            }
        }
        return out
    }

    /// The share of its white up to which `a` is linear, as `b`, which let in less, sees it: the level from which the
    /// step between them is no longer what it is lower down, three hundredths off or more. Nil where it is to the end
    /// of what counts as measured, or the pictures don't say.
    ///
    /// A sensor may bend well under its white. The main camera of an iPhone does from about two thirds of it: 12 %
    /// low at 0.80 and 25 % at 0.86 (measured on two brackets, 2026-12-24), where a merge that took them for
    /// measurements put its brightest frame's sky out by as much.
    public static func linearTo(_ a: Frame, _ b: Frame, w: Int, h: Int) -> Float? {
        var pairs: [(level: Float, ratio: Float)] = []
        let step = max(max(w, h) / 800, 1)
        a.picture.rgb.withUnsafeBufferPointer { ap in
            b.picture.rgb.withUnsafeBufferPointer { bp in
                Half.values.withUnsafeBufferPointer { values in
                    let (sa, sb) = (Sampler(a, rgb: ap, values: values), Sampler(b, rgb: bp, values: values))
                    for y in stride(from: 0, to: h, by: step) {
                        for x in stride(from: 0, to: w, by: step) {
                            let qa = a.fromRef.apply(Double(x) + 0.5, Double(y) + 0.5), qb = b.fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                            guard let va = sa.sample(qa.x - 0.5, qa.y - 0.5), let vb = sb.sample(qb.x - 0.5, qb.y - 0.5),
                                  !va.clipped, !vb.clipped, va.g >= 0.05, vb.g >= 0.005 else { continue }
                            pairs.append((max(va.r, va.g, va.b), va.g / vb.g))
                        }
                    }
                }
            }
        }
        func middle(_ from: Float, _ to: Float, least: Int) -> Float? {
            let r = pairs.lazy.filter { $0.level >= from && $0.level < to }.map(\.ratio).sorted()
            return r.count < least ? nil : r[r.count / 2]
        }
        guard let low = middle(0.05, 0.5, least: 200) else { return nil }
        let bin: Float = 0.05
        for k in 10..<20 {
            let from = Float(k) * bin
            guard let r = middle(from, from + bin, least: 60) else { continue }
            if abs(r / low - 1) > 0.03 { return from }
        }
        return nil
    }

    /// How many times more light frame `a` recorded than frame `b`, measured: the median of `a / b` over pixels
    /// both exposed well (3 % of white to `wellExposed`, unsaturated), on a sparse grid of reference positions,
    /// each frame sampled through its own `fromRef`. EXIF says what the camera was asked for; this is what it
    /// delivered: shutter speeds are nominal, and a bracket's real steps can be off by a tenth of a stop. Meant for
    /// neighbouring frames of a bracket: far apart, too few pixels are well exposed in both. `w × h` is the
    /// reference frame's size.
    public static func measuredRatio(_ a: Frame, _ b: Frame, w: Int, h: Int) -> Double? { measuredStep(a, b, w: w, h: h)?.ratio }

    /// The same, and the share of those pixels within a tenth of a stop of it: most of them where the frames see one
    /// scene, few where they were not aligned or something else is before them.
    public static func measuredStep(_ a: Frame, _ b: Frame, w: Int, h: Int) -> (ratio: Double, share: Double)? {
        var r: [Double] = []
        let step = max(max(w, h) / 400, 1)
        a.picture.rgb.withUnsafeBufferPointer { ap in
            b.picture.rgb.withUnsafeBufferPointer { bp in
                Half.values.withUnsafeBufferPointer { values in
                    let (sa, sb) = (Sampler(a, rgb: ap, values: values), Sampler(b, rgb: bp, values: values))
                    for y in stride(from: 0, to: h, by: step) {
                        for x in stride(from: 0, to: w, by: step) {
                            let qa = a.fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                            let qb = b.fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                            guard let va = sa.sample(qa.x - 0.5, qa.y - 0.5), let vb = sb.sample(qb.x - 0.5, qb.y - 0.5),
                                  !va.clipped, va.g >= 0.03, va.g < a.wellExposed,
                                  !vb.clipped, vb.g >= 0.03, vb.g < b.wellExposed else { continue }
                            r.append(Double(va.g) / Double(vb.g))
                        }
                    }
                }
            }
        }
        if r.count < 200 { return nil }
        r.sort()
        let ratio = r[r.count / 2], within = pow(2, 0.1)
        return (ratio, Double(r.reduce(0) { $0 + ($1 > ratio / within && $1 < ratio * within ? 1 : 0) }) / Double(r.count))
    }
}
