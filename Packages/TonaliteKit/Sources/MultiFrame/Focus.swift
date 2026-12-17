// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus stacking: frames focused at different distances, joined so everything is sharp (tonality-editor,
// crates/merge/src/focus.rs, and `largest_rectangle` of crates/merge/src/pano.rs, the owner's Apache-2.0 work,
// translated; docs/MERGES.md).
//
// Defocus is a low-pass filter, so at each point the frame focused there has the most high-frequency energy.
// Rather than picking the sharpest sample pixel by pixel (which follows noise wherever there is no detail and leaves
// halos where it switches) this builds a depth map: the index of the sharpest frame (the sum-modified Laplacian,
// Nayar and Nakagawa, "Shape from focus", PAMI 1994, on log luminance so the frames' exposures don't matter),
// trusted in proportion to how far that frame stands out from the mean, and spread by normalised push–pull from
// where it is trusted into the flat regions that carry no focus information. A point between two focus planes
// takes from both, linearly; the frames are then joined by multi-band blending (Blend.swift), so the joins vanish
// at every scale.
//
// Focusing changes the field of view (focus breathing): frames are aligned to the reference by homography, which
// includes the scale, and the result keeps only what every frame saw. Plain Swift, tested on Linux.

import Foundation

/// The sharpest frame so far at each pixel, and the mean measure, accumulated one frame at a time.
public struct Focus: Sendable {
    public let w: Int
    public let h: Int
    var best: [Float]
    var sum: [Float]
    var index: [UInt16]
    /// Every frame saw the pixel.
    public var covered: [Bool]
    var frames = 0

    public init(w: Int, h: Int) {
        (self.w, self.h) = (w, h)
        best = [Float](repeating: -.greatestFiniteMagnitude, count: w * h)
        sum = [Float](repeating: 0, count: w * h)
        index = [UInt16](repeating: 0, count: w * h)
        covered = [Bool](repeating: true, count: w * h)
    }

    /// Frame `i`'s measure, where `alpha` says it has data.
    public mutating func add(_ i: Int, measure: [Float], alpha: Plane) {
        precondition(measure.count == w * h && alpha.data.count == w * h, "a measure and a coverage a pixel")
        let w = w
        measure.withUnsafeBufferPointer { m in
            alpha.data.withUnsafeBufferPointer { a in
                best.withUnsafeMutableBufferPointer { best in
                    sum.withUnsafeMutableBufferPointer { sum in
                        index.withUnsafeMutableBufferPointer { index in
                            covered.withUnsafeMutableBufferPointer { covered in
                                DispatchQueue.concurrentPerform(iterations: h) { y in
                                    for k in (y * w)..<((y + 1) * w) {
                                        if a[k] < 1 {
                                            covered[k] = false
                                            continue
                                        }
                                        sum[k] += m[k]
                                        if m[k] > best[k] {
                                            best[k] = m[k]
                                            index[k] = UInt16(i)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        frames += 1
    }

    /// The depth map, as a fractional frame index: each pixel's sharpest frame, weighted by how far it stands out
    /// from the mean measure, spread by push–pull into what carries no focus information.
    public func depth(levels: Int) -> [Float] {
        let n = Float(max(frames, 1))
        // Push–pull works on sizes divisible by 2^levels; pad by repeating the edge. One channel here, where the
        // server fills a plane of three for the one it reads.
        let step = 1 << levels
        let (pw, ph) = ((w + step - 1) / step * step, (h + step - 1) / step * step)
        var val = Plane(w: pw, h: ph, c: 1)
        var alpha = Plane(w: pw, h: ph, c: 1)
        for y in 0..<ph {
            for x in 0..<pw {
                let k = min(y, h - 1) * w + min(x, w - 1)
                let mean = sum[k] / n
                var c: Float = 0
                if covered[k], best[k] > 0 {
                    let t = min(max((best[k] - mean) / best[k], 0), 1)
                    c = t * t
                }
                let o = y * pw + x
                val.data[o] = c * Float(index[k])
                alpha.data[o] = c
            }
        }
        Blend.fill(&val, alpha: alpha, levels: levels, wrap: false)
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { out[y * w + x] = min(max(val.data[y * pw + x], 0), n - 1) }
        }
        return out
    }

    /// Above this coarse difference, in stops, neighbouring frames show a scene that moved.
    public static let moved: Float = 0.15

    /// A frame resampled into the reference's geometry: three channels, and where it has data. `fromRef` maps a
    /// pixel of the reference to the frame's (0 the first pixel's centre).
    public static func warp(_ rgb: [Float], w: Int, h: Int, fromRef: Homography, ow: Int, oh: Int) -> (Plane, Plane) {
        var val = Plane(w: ow, h: oh, c: 3)
        var alpha = Plane(w: ow, h: oh, c: 1)
        guard w >= 2, h >= 2 else { return (val, alpha) }
        rgb.withUnsafeBufferPointer { s in
            val.data.withUnsafeMutableBufferPointer { v in
                alpha.data.withUnsafeMutableBufferPointer { a in
                    DispatchQueue.concurrentPerform(iterations: oh) { y in
                        for x in 0..<ow {
                            let p = fromRef.apply(Double(x), Double(y))
                            guard p.x >= 0, p.y >= 0, p.x <= Double(w - 1), p.y <= Double(h - 1) else { continue }
                            let (x0, y0) = (min(Int(p.x), w - 2), min(Int(p.y), h - 2))
                            let (fx, fy) = (Float(p.x - Double(x0)), Float(p.y - Double(y0)))
                            let i = (y0 * w + x0) * 3, j = i + w * 3
                            for c in 0..<3 {
                                let top: Float = s[i + c] * (1 - fx) + s[i + 3 + c] * fx
                                let bottom: Float = s[j + c] * (1 - fx) + s[j + 3 + c] * fx
                                v[(y * ow + x) * 3 + c] = top * (1 - fy) + bottom * fy
                            }
                            a[y * ow + x] = 1
                        }
                    }
                }
            }
        }
        return (val, alpha)
    }

    /// A box mean of radius `r`, separable, edges clamped: `src` into `out`, through `tmp` (all `w × h`).
    static func boxMean(_ src: UnsafeBufferPointer<Float>, _ tmp: UnsafeMutableBufferPointer<Float>,
                        _ out: UnsafeMutableBufferPointer<Float>, w: Int, h: Int, r: Int) {
        let k = 1 / Double(2 * r + 1)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            let row = y * w
            var acc = 0.0
            for i in -r...r { acc += Double(src[row + min(max(i, 0), w - 1)]) }
            for x in 0..<w {
                tmp[row + x] = Float(acc * k)
                acc += Double(src[row + min(x + r + 1, w - 1)]) - Double(src[row + max(x - r, 0)])
            }
        }
        // Down the columns, a run of them at a time.
        Blend.runs(w, of: 64) { columns in
            var acc = [Double](repeating: 0, count: columns.count)
            acc.withUnsafeMutableBufferPointer { acc in
                for i in -r...r {
                    let row = min(max(i, 0), h - 1) * w
                    for (n, x) in columns.enumerated() { acc[n] += Double(tmp[row + x]) }
                }
                for y in 0..<h {
                    let add = min(y + r + 1, h - 1) * w, drop = max(y - r, 0) * w
                    for (n, x) in columns.enumerated() {
                        out[y * w + x] = Float(acc[n] * k)
                        acc[n] += Double(tmp[add + x]) - Double(tmp[drop + x])
                    }
                }
            }
        }
    }

    static func boxMean(_ src: [Float], w: Int, h: Int, r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                out.withUnsafeMutableBufferPointer { o in boxMean(s, t, o, w: w, h: h, r: r) }
            }
        }
        return out
    }

    /// The focus measure of a frame: the modified Laplacian of log luminance at step `step` (|2I − I₋ − I₊| across
    /// and down), squared and averaged over a window of radius `4·step`.
    public static func measure(_ val: Plane, step: Int) -> [Float] {
        precondition(val.c == 3, "three channels")
        var lum = [Float](repeating: 0, count: val.w * val.h)
        for k in lum.indices { lum[k] = log2(max((val.data[k * 3] + val.data[k * 3 + 1] + val.data[k * 3 + 2]) / 3, 1e-4)) }
        return measure(logLuminance: &lum, w: val.w, h: val.h, step: step)
    }

    /// The same from the frame's log₂ luminance (the mean of its three channels, floored at 1e-4), which is used
    /// up as scratch: a frame's measure without a second plane.
    static func measure(logLuminance lum: inout [Float], w: Int, h: Int, step s: Int) -> [Float] {
        var ml = [Float](repeating: 0, count: w * h)
        lum.withUnsafeMutableBufferPointer { lum in
            ml.withUnsafeMutableBufferPointer { ml in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let up = min(max(y - s, 0), h - 1) * w, down = min(max(y + s, 0), h - 1) * w, row = y * w
                    for x in 0..<w {
                        let c = 2 * lum[row + x]
                        let across: Float = abs(c - lum[row + max(x - s, 0)] - lum[row + min(x + s, w - 1)])
                        let along: Float = abs(c - lum[up + x] - lum[down + x])
                        let m = across + along
                        ml[row + x] = m * m
                    }
                }
                // The luminance has served: it is the box mean's scratch, and the mean lands back in `ml`.
                boxMean(UnsafeBufferPointer(ml), lum, ml, w: w, h: h, r: 4 * s)
            }
        }
        return ml
    }

    /// How different two aligned frames are once defocus can't matter: both log-luminance proxies box-blurred over
    /// a fiftieth of their width (coarser than any defocus a stack's neighbours differ by) and the median absolute
    /// difference, in stops, where `b` (seen through `h`, `a` → `b`) covers `a`. A focus stack's neighbours differ
    /// in fine detail only; a scene that moved differs here. `offset` is the stops `a` is brighter than `b` by
    /// exposure alone, taken out first (the server's frames share one exposure: 0).
    public static func coarseDifference(_ a: Grey, _ b: Grey, _ h: Homography, offset: Float = 0) -> Float {
        let r = max(a.w / 50, 2)
        let ba = boxMean(a.data, w: a.w, h: a.h, r: r), bb = boxMean(b.data, w: b.w, h: b.h, r: r)
        var d: [Float] = []
        for y in stride(from: 0, to: a.h, by: 2) {
            for x in stride(from: 0, to: a.w, by: 2) {
                let p = h.apply(Double(x), Double(y))
                guard p.x.isFinite, p.y.isFinite, abs(p.x) < 1e9, abs(p.y) < 1e9 else { continue }
                let (bx, by) = (Int(p.x.rounded()), Int(p.y.rounded()))
                if bx >= r, by >= r, bx < b.w - r, by < b.h - r, x >= r, y >= r, x + r < a.w, y + r < a.h {
                    d.append(abs(ba[y * a.w + x] - bb[by * b.w + bx] - offset))
                }
            }
        }
        if d.isEmpty { return .greatestFiniteMagnitude }
        d.sort()
        return d[d.count / 2]
    }

    /// Frame `i`'s share at each pixel of a depth map: 1 at its own index, falling linearly to 0 one frame away.
    public static func weights(_ depth: [Float], _ i: Int, alpha: Plane) -> Plane {
        var m = Plane(w: alpha.w, h: alpha.h, c: 1)
        for k in m.data.indices { m.data[k] = max(1 - abs(depth[k] - Float(i)), 0) * alpha.data[k] }
        return m
    }

    /// The largest rectangle of `seen` pixels, in whole blocks of `block` (the largest rectangle under a
    /// histogram, row by row): `(x0, y0, x1, y1)`, the far edges not included.
    public static func largestRectangle(_ seen: [Bool], w: Int, h: Int, block: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let (bw, bh) = (w / block, h / block)
        guard bw > 0, bh > 0 else { return (0, 0, 0, 0) }
        var full = [Bool](repeating: true, count: bw * bh)
        seen.withUnsafeBufferPointer { seen in
            full.withUnsafeMutableBufferPointer { full in
                DispatchQueue.concurrentPerform(iterations: bh) { by in
                    for bx in 0..<bw {
                        var all = true
                        scan: for y in 0..<block {
                            for x in 0..<block where !seen[(by * block + y) * w + bx * block + x] {
                                all = false
                                break scan
                            }
                        }
                        full[by * bw + bx] = all
                    }
                }
            }
        }
        var heights = [Int](repeating: 0, count: bw)
        var best = (0, (0, 0, 0, 0))
        var stack: [Int] = []
        for by in 0..<bh {
            for bx in 0..<bw { heights[bx] = full[by * bw + bx] ? heights[bx] + 1 : 0 }
            stack.removeAll(keepingCapacity: true)
            for x in 0...bw {
                let hx = x < bw ? heights[x] : 0
                while let top = stack.last {
                    if heights[top] <= hx { break }
                    stack.removeLast()
                    let left = stack.last.map { $0 + 1 } ?? 0
                    let area = heights[top] * (x - left)
                    if area > best.0 { best = (area, (left, by + 1 - heights[top], x, by + 1)) }
                }
                stack.append(x)
            }
        }
        let (x0, y0, x1, y1) = best.1
        return (x0 * block, y0 * block, x1 * block, y1 * block)
    }
}
