// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the low light merge and its noise reduction do to a plane of values (docs/MERGES.md, "Low light"): blurs,
// small windows, medians. One value a place, row-major, each pass over the rows on every core. Plain Swift, tested
// on Linux.

import Foundation
import Still

enum Planes {
    /// A place past an edge, folded back: the edge's own value twice (`reflect`), or once.
    @inline(__always)
    static func fold(_ i: Int, _ n: Int, reflect: Bool) -> Int {
        if i >= 0 && i < n { return i }
        if n == 1 { return 0 }
        var i = i
        while i < 0 || i >= n {
            if i < 0 { i = reflect ? -i - 1 : -i } else { i = reflect ? 2 * n - i - 1 : 2 * (n - 1) - i }
        }
        return i
    }

    /// A Gaussian's weights out to four of its sigma, their sum 1.
    static func gaussian(_ sigma: Float) -> [Float] {
        let r = max(Int(4 * sigma + 0.5), 0)
        let k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }, s = k.reduce(0, +)
        return k.map { $0 / s }
    }

    /// B3's weights, the à trous transform's (Starck, Murtagh and Bijaoui).
    static let b3: [Float] = [1.0 / 16, 4.0 / 16, 6.0 / 16, 4.0 / 16, 1.0 / 16]

    /// `n` values of `a`, `k` times each, added to `out`'s: eight at a time (the compiler does not make these wide
    /// by itself, and they are most of the noise reduction's time).
    @inline(__always)
    static func addScaled(_ out: UnsafeMutablePointer<Float>, _ a: UnsafePointer<Float>, _ k: Float, _ n: Int) {
        var x = 0
        let wide = SIMD8<Float>(repeating: k)
        while x + 8 <= n {
            let o = UnsafeMutableRawPointer(out + x)
            o.storeBytes(of: o.loadUnaligned(as: SIMD8<Float>.self) + wide * UnsafeRawPointer(a + x).loadUnaligned(as: SIMD8<Float>.self), as: SIMD8<Float>.self)
            x += 8
        }
        while x < n { out[x] += k * a[x]; x += 1 }
    }

    /// `a` with `kernel` along its rows, then down its columns, its taps `spacing` apart: in `a` itself.
    static func filter(_ a: inout [Float], _ w: Int, _ h: Int, kernel k: [Float], spacing: Int = 1, reflect: Bool = true) {
        let r = k.count / 2
        var mid = [Float](repeating: 0, count: w * h)
        let reach = r * spacing
        a.withUnsafeBufferPointer { a in mid.withUnsafeMutableBufferPointer { mid in k.withUnsafeBufferPointer { k in
            Parallel.each(h) { y in
                let row = y * w, (first, last) = (min(reach, w), max(w - reach, min(reach, w)))
                // The middle of the row one tap at a time, eight values at once; the ends by folding.
                for t in 0..<k.count {
                    let kt = k[t], from = row + (t - r) * spacing
                    if last > first { addScaled(mid.baseAddress! + row + first, a.baseAddress! + from + first, kt, last - first) }
                }
                for x in (0..<first).map({ $0 }) + (last..<w).map({ $0 }) {
                    var s: Float = 0
                    for t in 0..<k.count { s += k[t] * a[row + fold(x + (t - r) * spacing, w, reflect: reflect)] }
                    mid[row + x] = s
                }
            }
        } } }
        mid.withUnsafeBufferPointer { mid in a.withUnsafeMutableBufferPointer { out in k.withUnsafeBufferPointer { k in
            Parallel.each(h) { y in
                let row = y * w
                for x in 0..<w { out[row + x] = 0 }
                for t in 0..<k.count {
                    let from = fold(y + (t - r) * spacing, h, reflect: reflect) * w, kt = k[t]
                    addScaled(out.baseAddress! + row, mid.baseAddress! + from, kt, w)
                }
            }
        } } }
    }

    static func filtered(_ a: [Float], _ w: Int, _ h: Int, kernel k: [Float], spacing: Int = 1, reflect: Bool = true) -> [Float] {
        var out = a
        filter(&out, w, h, kernel: k, spacing: spacing, reflect: reflect)
        return out
    }

    static func blurred(_ a: [Float], _ w: Int, _ h: Int, sigma: Float) -> [Float] {
        filtered(a, w, h, kernel: gaussian(sigma))
    }

    /// Each place's 3 × 3: its mean, or its least (the edge's values repeated).
    static func around(_ a: [Float], _ w: Int, _ h: Int, least: Bool) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        a.withUnsafeBufferPointer { a in out.withUnsafeMutableBufferPointer { out in
            Parallel.each(h) { y in
                for x in 0..<w {
                    var (s, m): (Float, Float) = (0, .infinity)
                    for v in -1...1 {
                        let row = min(max(y + v, 0), h - 1) * w
                        for u in -1...1 {
                            let p = a[row + min(max(x + u, 0), w - 1)]
                            s += p; m = min(m, p)
                        }
                    }
                    out[y * w + x] = least ? m : s / 9
                }
            }
        } }
        return out
    }

    /// Puts at `k` the value that would be there were `v` sorted, the smaller ones before it (Hoare's selection).
    static func select(_ v: UnsafeMutableBufferPointer<Float>, _ k: Int) {
        var (lo, hi) = (0, v.count - 1)
        while lo < hi {
            let (a, b, c) = (v[lo], v[(lo + hi) / 2], v[hi]), p = max(min(a, b), min(max(a, b), c))
            var (i, j) = (lo, hi)
            while i <= j {
                while v[i] < p { i += 1 }
                while v[j] > p { j -= 1 }
                if i <= j { v.swapAt(i, j); i += 1; j -= 1 }
            }
            if k <= j { hi = j } else if k >= i { lo = i } else { return }
        }
    }

    /// The value a share `q` of `v` lies under (between two, on the line through them). `v` comes back in another
    /// order.
    static func centile(_ v: inout [Float], _ q: Float) -> Float {
        guard !v.isEmpty else { return 0 }
        let at = q * Float(v.count - 1), i = min(Int(at), v.count - 1), f = at - Float(i)
        return v.withUnsafeMutableBufferPointer { v in
            select(v, i)
            guard i + 1 < v.count, f > 0 else { return v[i] }
            var next = Float.infinity
            for j in (i + 1)..<v.count { next = min(next, v[j]) }
            return v[i] * (1 - f) + next * f
        }
    }

    /// `n` values, each made from its place, on every core.
    static func made(_ n: Int, _ value: (Int) -> Float) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        let part = 65536
        out.withUnsafeMutableBufferPointer { out in
            Parallel.each((n + part - 1) / part) { k in for i in (k * part)..<min((k + 1) * part, n) { out[i] = value(i) } }
        }
        return out
    }

    static func median(_ v: inout [Float]) -> Float { centile(&v, 0.5) }

    /// What a normal spread's variance is, by the middle of its distances from its middle: far values (what moved,
    /// an edge) do not count.
    static func spread(_ v: inout [Float]) -> Float {
        let m = median(&v)
        for i in v.indices { v[i] = abs(v[i] - m) }
        let d = 1.4826 * median(&v)
        return d * d
    }

    /// `a` (`w` × `h`) on a grid `s` times finer, by lines between its values, each at the middle of its `s` × `s`
    /// places: the value at (`x`, `y`) of the finer grid.
    @inline(__always)
    static func between(_ a: UnsafeBufferPointer<Float>, _ w: Int, _ h: Int, _ x: Int, _ y: Int, by s: Int) -> Float {
        if s == 1 { return a[min(y, h - 1) * w + min(x, w - 1)] }
        let fx = min(max((Float(x) + 0.5) / Float(s) - 0.5, 0), Float(w - 1)), fy = min(max((Float(y) + 0.5) / Float(s) - 0.5, 0), Float(h - 1))
        let x0 = min(Int(fx), max(w - 2, 0)), y0 = min(Int(fy), max(h - 2, 0)), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let (u, v) = (fx - Float(x0), fy - Float(y0))
        return (a[y0 * w + x0] * (1 - u) + a[y0 * w + x1] * u) * (1 - v) + (a[y1 * w + x0] * (1 - u) + a[y1 * w + x1] * u) * v
    }

    /// The means over `s` × `s` blocks of a `w` × `h` plane whose value at each place is made here.
    static func blocks(_ w: Int, _ h: Int, by s: Int, _ value: (Int) -> Float) -> (v: [Float], w: Int, h: Int) {
        let (bw, bh) = ((w + s - 1) / s, (h + s - 1) / s)
        var out = [Float](repeating: 0, count: bw * bh)
        out.withUnsafeMutableBufferPointer { out in
            Parallel.each(bh) { j in
                for i in 0..<bw {
                    var (sum, n): (Float, Float) = (0, 0)
                    for y in (j * s)..<min((j + 1) * s, h) { for x in (i * s)..<min((i + 1) * s, w) { sum += value(y * w + x); n += 1 } }
                    out[j * bw + i] = sum / n
                }
            }
        }
        return (out, bw, bh)
    }

    /// The means of `a`'s `s` × `s` blocks (the last ones of what is left).
    static func blocks(_ a: [Float], _ w: Int, _ h: Int, by s: Int) -> (v: [Float], w: Int, h: Int) {
        if s == 1 { return (a, w, h) }
        let (bw, bh) = ((w + s - 1) / s, (h + s - 1) / s)
        var out = [Float](repeating: 0, count: bw * bh)
        a.withUnsafeBufferPointer { a in out.withUnsafeMutableBufferPointer { out in
            Parallel.each(bh) { j in
                for i in 0..<bw {
                    var (sum, n): (Float, Float) = (0, 0)
                    for y in (j * s)..<min((j + 1) * s, h) { for x in (i * s)..<min((i + 1) * s, w) { sum += a[y * w + x]; n += 1 } }
                    out[j * bw + i] = sum / n
                }
            }
        } }
        return (out, bw, bh)
    }
}
