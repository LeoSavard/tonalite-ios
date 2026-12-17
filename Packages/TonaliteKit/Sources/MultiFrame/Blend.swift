// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Multi-band blending (Burt and Adelson, "A multiresolution spline with application to image mosaics", ACM ToG
// 1983), translated from tonality-editor's crates/merge/src/blend.rs (the owner's Apache-2.0 work): each frame's
// Laplacian bands are blended with the Gaussian bands of its weight mask, so every frequency changes over a width
// proportional to its wavelength, and seams vanish without blurring detail. Linear light, on the CPU.
//
// What differs from the server's, for the phone's memory (docs/MERGES.md): REDUCE and EXPAND work a row at a time
// with a row of scratch instead of a second plane, a frame's Laplacian bands and the filled picture are made in
// place, and the collapse ends in the finest band's own memory. The numbers are the server's, to a float's rounding.
// Plain Swift, tested on Linux.

import Foundation

/// An interleaved multi-channel image.
public struct Plane: Sendable {
    public let w: Int
    public let h: Int
    public let c: Int
    public var data: [Float]

    public init(w: Int, h: Int, c: Int) {
        (self.w, self.h, self.c) = (w, h, c)
        data = [Float](repeating: 0, count: w * h * c)
    }

    public init(w: Int, h: Int, c: Int, data: [Float]) {
        precondition(data.count == w * h * c, "\(c) values a pixel")
        (self.w, self.h, self.c, self.data) = (w, h, c, data)
    }
}

public enum Blend {
    /// Burt and Adelson's generating kernel, a = 0.375.
    static let k5: (Float, Float, Float, Float, Float) = (0.0625, 0.25, 0.375, 0.25, 0.0625)

    @inline(__always)
    static func index(_ i: Int, _ n: Int, _ wrap: Bool) -> Int {
        if wrap {
            let r = i % n
            return r < 0 ? r + n : r
        }
        return min(max(i, 0), n - 1)
    }

    /// `body` for every run of rows of `n`, the runs at once on every core: each run its own scratch.
    @inline(__always)
    static func runs(_ n: Int, of size: Int = 16, _ body: (Range<Int>) -> Void) {
        guard n > 0 else { return }
        DispatchQueue.concurrentPerform(iterations: (n + size - 1) / size) { k in body((k * size)..<min(n, (k + 1) * size)) }
    }

    /// Blur and halve (both sizes even). `wrap` joins the left and right edges, for a full turn.
    public static func reduce(_ p: Plane, wrap: Bool) -> Plane {
        let (w, h, c) = (p.w, p.h, p.c)
        let (w2, h2) = (w / 2, h / 2)
        var out = Plane(w: w2, h: h2, c: c)
        guard w2 > 0, h2 > 0 else { return out }
        p.data.withUnsafeBufferPointer { src in
            out.data.withUnsafeMutableBufferPointer { o in
                runs(h2) { rows in
                    // The five rows around, weighed, then every other pixel of that row's blur.
                    var v = [Float](repeating: 0, count: w * c)
                    v.withUnsafeMutableBufferPointer { v in
                        for y in rows {
                            let r0 = index(2 * y - 2, h, false) * w * c, r1 = index(2 * y - 1, h, false) * w * c
                            let r2 = index(2 * y, h, false) * w * c, r3 = index(2 * y + 1, h, false) * w * c
                            let r4 = index(2 * y + 2, h, false) * w * c
                            for i in 0..<(w * c) {
                                let outer: Float = k5.0 * (src[r0 + i] + src[r4 + i])
                                let inner: Float = k5.1 * (src[r1 + i] + src[r3 + i])
                                v[i] = outer + inner + k5.2 * src[r2 + i]
                            }
                            let to = y * w2 * c
                            for x in 0..<w2 {
                                let a = index(2 * x - 2, w, wrap) * c, b = index(2 * x - 1, w, wrap) * c
                                let m = 2 * x * c, d = index(2 * x + 1, w, wrap) * c, e = index(2 * x + 2, w, wrap) * c
                                for ch in 0..<c {
                                    let outer: Float = k5.0 * (v[a + ch] + v[e + ch])
                                    let inner: Float = k5.1 * (v[b + ch] + v[d + ch])
                                    o[to + x * c + ch] = outer + inner + k5.2 * v[m + ch]
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Burt and Adelson's EXPAND, a row at a time: `body` gets each row of `p` doubled and interpolated with the
    /// same kernel (its number, and its `2 · p.w · p.c` values), rows at once on every core.
    static func expanding(_ p: Plane, wrap: Bool, _ body: (Int, UnsafeMutableBufferPointer<Float>) -> Void) {
        let (pw, ph, c) = (p.w, p.h, p.c)
        guard pw > 0, ph > 0 else { return }
        p.data.withUnsafeBufferPointer { src in
            runs(ph * 2) { rows in
                var v = [Float](repeating: 0, count: pw * c)
                var row = [Float](repeating: 0, count: pw * 2 * c)
                v.withUnsafeMutableBufferPointer { v in
                    row.withUnsafeMutableBufferPointer { row in
                        for y in rows {
                            let m = y / 2
                            let b = index(m, ph, false) * pw * c, d = index(m + 1, ph, false) * pw * c
                            if y % 2 == 0 {
                                let a = index(m - 1, ph, false) * pw * c
                                for i in 0..<(pw * c) { v[i] = (src[a + i] + 6 * src[b + i] + src[d + i]) * 0.125 }
                            } else {
                                for i in 0..<(pw * c) { v[i] = (src[b + i] + src[d + i]) * 0.5 }
                            }
                            for x in 0..<pw {
                                let left = index(x - 1, pw, wrap) * c, here = x * c, right = index(x + 1, pw, wrap) * c
                                for ch in 0..<c {
                                    row[(2 * x) * c + ch] = (v[left + ch] + 6 * v[here + ch] + v[right + ch]) * 0.125
                                    row[(2 * x + 1) * c + ch] = (v[here + ch] + v[right + ch]) * 0.5
                                }
                            }
                            body(y, row)
                        }
                    }
                }
            }
        }
    }

    /// Double and interpolate with the same kernel: Burt and Adelson's EXPAND.
    public static func expand(_ p: Plane, wrap: Bool) -> Plane {
        var out = Plane(w: p.w * 2, h: p.h * 2, c: p.c)
        let n = p.w * 2 * p.c
        out.data.withUnsafeMutableBufferPointer { o in
            expanding(p, wrap: wrap) { y, row in
                for i in 0..<n { o[y * n + i] = row[i] }
            }
        }
        return out
    }

    /// `target += k · EXPAND(p)`, in place: `target` is twice `p` each way.
    static func addExpanded(_ p: Plane, times k: Float, into target: inout Plane, wrap: Bool) {
        precondition(target.w == p.w * 2 && target.h == p.h * 2 && target.c == p.c, "twice the size")
        let n = p.w * 2 * p.c
        target.data.withUnsafeMutableBufferPointer { o in
            expanding(p, wrap: wrap) { y, row in
                for i in 0..<n { o[y * n + i] += k * row[i] }
            }
        }
    }

    /// Fill what a frame doesn't see by push–pull (each level's unseen pixels from the level below, premultiplied
    /// by coverage), so its pyramid has no false edge at its border. `val` holds its channels where `alpha` is 1 and
    /// nothing elsewhere; filled in place (the server's takes it and gives it back). Both sizes multiples of
    /// 2^levels.
    public static func fill(_ val: inout Plane, alpha: Plane, levels: Int, wrap: Bool) {
        precondition(alpha.c == 1 && alpha.w == val.w && alpha.h == val.h, "one coverage a pixel")
        let c = val.c
        // Levels 1 … levels of the picture and of its coverage.
        var vals: [Plane] = [], alphas: [Plane] = []
        for k in 0..<levels {
            vals.append(reduce(k == 0 ? val : vals[k - 1], wrap: wrap))
            alphas.append(reduce(k == 0 ? alpha : alphas[k - 1], wrap: wrap))
        }
        // The coarsest: what is seen divided by its coverage, the mean of that elsewhere.
        func settle(_ p: inout Plane, _ a: Plane) {
            var sum = [Double](repeating: 0, count: c)
            var n = 0.0
            for i in 0..<(p.w * p.h) where a.data[i] > 1e-6 {
                for k in 0..<c { sum[k] += Double(p.data[i * c + k] / a.data[i]) }
                n += 1
            }
            let mean = sum.map { Float($0 / max(n, 1)) }
            for i in 0..<(p.w * p.h) {
                for k in 0..<c { p.data[i * c + k] = a.data[i] > 1e-6 ? p.data[i * c + k] / a.data[i] : mean[k] }
            }
        }
        if levels == 0 {
            settle(&val, alpha)
            return
        }
        settle(&vals[levels - 1], alphas[levels - 1])
        // Each level: itself where seen, the level below where not.
        func pull(_ lower: Plane, into target: inout Plane, _ a: Plane) {
            let n = target.w * c, w = target.w
            a.data.withUnsafeBufferPointer { a in
                target.data.withUnsafeMutableBufferPointer { o in
                    expanding(lower, wrap: wrap) { y, row in
                        for x in 0..<w {
                            let unseen = 1 - min(a[y * w + x], 1)
                            if unseen <= 0 { continue }
                            for k in 0..<c { o[y * n + x * c + k] += unseen * row[x * c + k] }
                        }
                    }
                }
            }
        }
        for k in stride(from: levels - 1, through: 0, by: -1) {
            let lower = vals.removeLast()
            if k == 0 { pull(lower, into: &val, alpha) } else { pull(lower, into: &vals[k - 1], alphas[k - 1]) }
        }
    }
}

/// The blend's running sums: per band, Σ weight · Laplacian and Σ weight, over the whole output.
public struct Bands: Sendable {
    public let levels: Int
    /// The output's left and right edges meet (a full turn).
    public let wrap: Bool
    var num: [Plane]
    var den: [Plane]

    /// Sums for a `w × h` output (multiples of 2^levels).
    public init(w: Int, h: Int, levels: Int, wrap: Bool) {
        (self.levels, self.wrap) = (levels, wrap)
        num = (0...levels).map { Plane(w: w >> $0, h: h >> $0, c: 3) }
        den = (0...levels).map { Plane(w: w >> $0, h: h >> $0, c: 1) }
    }

    /// Blend in one frame, `filled` (three channels, no holes) with its weight `mask`, placed at `(x0, y0)` in the
    /// output (multiples of 2^levels; `x0` may run past the edges of a wrapping output). `wrap` says the frame
    /// itself is a whole turn. `filled` is used up: its bands are made in its own memory.
    public mutating func add(x0: Int, y0: Int, filled: inout Plane, mask: Plane, wrap: Bool) {
        precondition(filled.c == 3 && mask.c == 1 && mask.w == filled.w && mask.h == filled.h, "three channels and a weight")
        var g = Plane(w: 0, h: 0, c: 3)
        swap(&g, &filled)
        var m = mask
        for k in 0...levels {
            var next: Plane?
            if k < levels {
                // This level's band: itself less the level below, expanded.
                let lower = Blend.reduce(g, wrap: wrap)
                Blend.addExpanded(lower, times: -1, into: &g, wrap: wrap)
                next = lower
            }
            let (cw, chh) = (num[k].w, num[k].h)
            let (ox, oy) = (x0 >> k, y0 >> k)
            let (bw, bh) = (g.w, g.h)
            g.data.withUnsafeBufferPointer { band in
                m.data.withUnsafeBufferPointer { mask in
                    num[k].data.withUnsafeMutableBufferPointer { nr in
                        den[k].data.withUnsafeMutableBufferPointer { dr in
                            let first = max(oy, 0), last = min(oy + bh, chh)
                            guard first < last, cw > 0 else { return }
                            Blend.runs(last - first) { rows in
                                for r in rows {
                                    let y = first + r, by = y - oy
                                    for bx in 0..<bw {
                                        let wgt = mask[by * bw + bx]
                                        if wgt <= 0 { continue }
                                        var xx = (ox + bx) % cw
                                        if xx < 0 { xx += cw }
                                        let to = (y * cw + xx) * 3, from = (by * bw + bx) * 3
                                        nr[to] += wgt * band[from]
                                        nr[to + 1] += wgt * band[from + 1]
                                        nr[to + 2] += wgt * band[from + 2]
                                        dr[y * cw + xx] += wgt
                                    }
                                }
                            }
                        }
                    }
                }
            }
            guard let next else { break }
            g = next
            m = Blend.reduce(m, wrap: wrap)
        }
    }

    /// Collapse the bands into the blended image, three channels. The sums are used up: the image is made in the
    /// finest band's memory.
    public mutating func finish() -> Plane {
        func settle(_ k: Int) {
            let n = num[k].w * num[k].h
            den[k].data.withUnsafeBufferPointer { d in
                num[k].data.withUnsafeMutableBufferPointer { o in
                    for i in 0..<n {
                        let s: Float = d[i] > 1e-12 ? 1 / d[i] : 0
                        o[i * 3] *= s
                        o[i * 3 + 1] *= s
                        o[i * 3 + 2] *= s
                    }
                }
            }
        }
        settle(levels)
        for k in stride(from: levels - 1, through: 0, by: -1) {
            settle(k)
            let lower = num.removeLast()
            Blend.addExpanded(lower, times: 1, into: &num[k], wrap: wrap)
        }
        let out = num.removeLast()
        den = []
        return out
    }
}
