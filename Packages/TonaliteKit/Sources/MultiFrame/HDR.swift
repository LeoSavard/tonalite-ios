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
// Ghosts (something that moved between frames) are samples that disagree with the estimate by more than their
// noise allows; a second pass drops them (after Granados et al. 2013, "Automatic noise modeling for ghost-free HDR
// reconstruction"), so a moving thing is taken from fewer frames rather than smeared.
//
// This is the arithmetic, and it streams: one frame at a time into running sums, so a merge of nine frames never
// holds nine frames. What differs from the server's, for the phone (docs/MERGES.md): a frame is the editor's decode
// (linear Rec. 2020, half floats) with its white stated, not camera-native RGB with the sensor's white at 1; its
// clip flags are the server's where the decode was the server's (a RAW the phone unpacks), and where it has none
// (Core Image's decode, a rendered photo) saturation is read off its values alone, tap by tap; the sums are floats, the first pass's estimate
// half floats, and what a pixel no frame measured falls back to is kept in the sums' own memory: 30 bytes a pixel
// where the server's doubles take 72. And a burst (frames of one exposure) is tested against its reference frame
// rather than against a first pass's mean (`anchor`): one pass, and where a thing moved the picture is the
// reference's. Plain Swift, tested on Linux.

import Foundation
import Still

public enum HDR {
    /// A sample at or above this share of white is treated as saturated: the top of the range is where a sensor
    /// stops being linear. The server's; a photo decoded by Core Image states a lower one (`Photo.nearWhite`).
    public static let nearWhite: Float = 0.95
    /// How many standard deviations a sample may stray from the estimate before the second pass drops it.
    public static let ghostSigma = 4.0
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
        /// Samples (a pixel of a frame) that measured the light, over every `add` since the last `reset`; and
        /// those of them the second pass dropped a channel of, as ghosts.
        public private(set) var measured = 0
        public private(set) var dropped = 0

        public init(w: Int, h: Int) {
            (self.w, self.h) = (w, h)
            sumWX = [Float](repeating: 0, count: w * h * 3)
            sumW = [Float](repeating: 0, count: w * h * 3)
        }

        /// Empties the sums for another pass, keeping their memory.
        public mutating func reset() {
            sumWX.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            sumW.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            (fallbackScale, measured, dropped) = (0, 0, 0)
        }

        /// Add `f`. With `estimate` (a first pass's result, `estimate()`), samples further than `ghostSigma` from
        /// it are dropped. With `anchorNoise`, the estimate is one frame's own values instead (a burst's reference,
        /// `HDR.anchor`), as noisy as that frame was (σ² = gain·v + read, in the estimate's units): its noise is
        /// allowed for beside the sample's, and where it measured nothing (not a finite value) the sample is kept.
        public mutating func add(_ f: Frame, estimate: [UInt16]? = nil, anchorNoise: (gain: Double, read: Double)? = nil) {
            precondition(estimate == nil || estimate!.count == w * h * 3, "an estimate of this size")
            let (w, h) = (w, h)
            let darkest = f.scale > fallbackScale
            if darkest { fallbackScale = f.scale }
            let scale = Float(f.scale), gain = Float(f.gain), read = Float(f.read)
            let scale2 = scale * scale
            let sigma = Float(HDR.ghostSigma)
            let anchored = anchorNoise != nil
            let anchorGain = Float(anchorNoise?.gain ?? 0), anchorRead = Float(anchorNoise?.read ?? 0)
            let fromRef = f.fromRef
            var counts = [(Int, Int)](repeating: (0, 0), count: h)
            f.picture.rgb.withUnsafeBufferPointer { rgb in
                Half.values.withUnsafeBufferPointer { values in
                    let s = Sampler(f, rgb: rgb, values: values)
                    sumWX.withUnsafeMutableBufferPointer { swx in
                        sumW.withUnsafeMutableBufferPointer { sw in
                            counts.withUnsafeMutableBufferPointer { counts in
                                Parallel.each(h) { y in
                                    var (seen, ghosts) = (0, 0)
                                    for x in 0..<w {
                                        let q = fromRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                                        guard let v = s.sample(q.x - 0.5, q.y - 0.5) else { continue }
                                        let i = (y * w + x) * 3
                                        if v.r.isFinite, v.g.isFinite, v.b.isFinite {
                                            // What an unmeasured channel falls back to: the darkest frame's.
                                            // (An unmeasured channel that holds nothing yet takes any frame's.)
                                            if sw[i] == 0 { if darkest { swx[i] = v.r * scale } else if swx[i] == 0 { swx[i] = v.r * scale } }
                                            if sw[i + 1] == 0 { if darkest { swx[i + 1] = v.g * scale } else if swx[i + 1] == 0 { swx[i + 1] = v.g * scale } }
                                            if sw[i + 2] == 0 { if darkest { swx[i + 2] = v.b * scale } else if swx[i + 2] == 0 { swx[i + 2] = v.b * scale } }
                                        }
                                        if v.clipped { continue }
                                        seen += 1
                                        var ghost = false
                                        for c in 0..<3 {
                                            let vc = max(c == 0 ? v.r : c == 1 ? v.g : v.b, 0)
                                            let xc = vc * scale
                                            let variance = scale2 * max(gain * vc + read, 1e-12)
                                            if let estimate {
                                                let e = values[Int(estimate[i + c])]
                                                // The estimate's own noise is small beside a single frame's; the
                                                // sample's decides. An anchor is a single frame: both count.
                                                var allowed2 = scale2 * (gain * max(e, 0) / scale + read)
                                                if anchored { allowed2 += anchorGain * max(e, 0) + anchorRead }
                                                if abs(xc - e) > sigma * max(allowed2, 1e-12).squareRoot(), !(anchored && !e.isFinite) {
                                                    ghost = true
                                                    continue
                                                }
                                            }
                                            if sw[i + c] == 0 { swx[i + c] = 0 }
                                            swx[i + c] += xc / variance
                                            sw[i + c] += 1 / variance
                                        }
                                        if ghost { ghosts += 1 }
                                    }
                                    counts[y] = (seen, ghosts)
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

        /// The pixels no frame measured: a third for each channel.
        public var fell: Int {
            var n = 0
            sumW.withUnsafeBufferPointer { sw in
                for v in sw where !(v > 0) { n += 1 }
            }
            return n / 3
        }

        /// The estimate as half floats' bits, for the second pass: a quarter of the first pass's sums.
        public func estimate() -> [UInt16] {
            var out = [UInt16](repeating: 0, count: sumW.count)
            let n = w * 3
            sumWX.withUnsafeBufferPointer { swx in
                sumW.withUnsafeBufferPointer { sw in
                    out.withUnsafeMutableBufferPointer { o in
                        Parallel.each(h) { y in
                            for i in (y * n)..<((y + 1) * n) { o[i] = Half.bits(Accum.value(swx[i], sw[i])) }
                        }
                    }
                }
            }
            return out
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

    /// A burst's reference frame as what the others are tested against (`Accum.add`'s `estimate`, with
    /// `anchorNoise`): its own values in its radiance, half floats' bits, and infinity where it measured nothing (a
    /// saturated pixel). The frame is not moved (its `fromRef` is the identity): it is the reference.
    ///
    /// Frames of one exposure are each as good a measurement as the others, and their mean, the first pass's
    /// estimate, lies between what they saw wherever a thing moved: a thing in one frame of eight shifts it by an
    /// eighth of the thing's contrast, which at a low ISO is already more than a frame's noise allows, and every
    /// sample is dropped. Tested against one frame, what moved in another is left out whatever its contrast, and
    /// where it is the reference's own, the reference keeps it: the picture is one moment's. (Hasinoff et al. 2016,
    /// "Burst photography for high dynamic range and low-light imaging on mobile cameras", merge to a reference
    /// frame for the same reason.)
    public static func anchor(_ f: Frame) -> [UInt16] {
        let (w, h) = (f.picture.w, f.picture.h)
        var out = [UInt16](repeating: 0, count: w * h * 3)
        let k = f.unit * Float(f.scale)
        f.picture.rgb.withUnsafeBufferPointer { rgb in
            Half.values.withUnsafeBufferPointer { values in
                let s = Sampler(f, rgb: rgb, values: values)
                out.withUnsafeMutableBufferPointer { o in
                    Parallel.each(h) { y in
                        for x in 0..<w {
                            let i = (y * w + x) * 3
                            if s.saturated(x, y) {
                                (o[i], o[i + 1], o[i + 2]) = (0x7C00, 0x7C00, 0x7C00)
                            } else {
                                for c in 0..<3 { o[i + c] = Half.bits(max(values[Int(rgb[i + c])], 0) * k) }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// How many times more light frame `a` recorded than frame `b`, measured: the median of `a / b` over pixels
    /// both exposed well (3 % of white to `wellExposed`, unsaturated), on a sparse grid of reference positions,
    /// each frame sampled through its own `fromRef`. EXIF says what the camera was asked for; this is what it
    /// delivered: shutter speeds are nominal, and a bracket's real steps can be off by a tenth of a stop. Meant for
    /// neighbouring frames of a bracket: far apart, too few pixels are well exposed in both. `w × h` is the
    /// reference frame's size.
    public static func measuredRatio(_ a: Frame, _ b: Frame, w: Int, h: Int) -> Double? {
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
        return r[r.count / 2]
    }
}
