// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A plane of numbers and what DepthFusion.swift does to one: blurred, halved, its least and most around. Plain Swift,
// tested on Linux.

import Foundation
import Still

struct Field: Sendable {
    let w: Int
    let h: Int
    var v: [Float]

    init(_ w: Int, _ h: Int, _ v: [Float]) { (self.w, self.h, self.v) = (w, h, v) }
    init(_ w: Int, _ h: Int, of value: Float = 0) { self.init(w, h, [Float](repeating: value, count: w * h)) }

    /// Each row made by `body` (y, its row), on every core.
    init(_ w: Int, _ h: Int, rows body: (Int, UnsafeMutableBufferPointer<Float>) -> Void) {
        var out = [Float](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.each(h) { y in body(y, UnsafeMutableBufferPointer(rebasing: o[(y * w)..<((y + 1) * w)])) }
        }
        self.init(w, h, out)
    }

    /// By a Gaussian of `s` pixels, the edges repeated.
    func blurred(_ s: Float) -> Field {
        let r = max(1, Int((3 * s).rounded(.up)))
        var k = (0...r).map { exp(-Float($0 * $0) / (2 * s * s)) }
        let sum = k[0] + 2 * k[1...].reduce(0, +)
        for i in k.indices { k[i] /= sum }
        let (w, h) = (w, h)
        return v.withUnsafeBufferPointer { p in
            k.withUnsafeBufferPointer { k in
                let across = Field(w, h) { y, out in
                    let row = p.baseAddress! + y * w
                    for x in 0..<w {
                        var a = k[0] * row[x]
                        if x >= r, x + r < w {
                            for i in 1...r { a += k[i] * (row[x - i] + row[x + i]) }
                        } else {
                            for i in 1...r { a += k[i] * (row[max(x - i, 0)] + row[min(x + i, w - 1)]) }
                        }
                        out[x] = a
                    }
                }
                return across.v.withUnsafeBufferPointer { q in
                    Field(w, h) { y, out in
                        let row = q.baseAddress! + y * w
                        for x in 0..<w { out[x] = k[0] * row[x] }
                        for i in 1...r {
                            let a = q.baseAddress! + max(y - i, 0) * w, b = q.baseAddress! + min(y + i, h - 1) * w, f = k[i]
                            for x in 0..<w { out[x] += f * (a[x] + b[x]) }
                        }
                    }
                }
            }
        }
    }

    /// Half the size, each the mean of four; an odd edge repeated.
    func halved() -> Field {
        let (w, h) = (w, h)
        return v.withUnsafeBufferPointer { p in
            Field((w + 1) / 2, (h + 1) / 2) { y, out in
                let a = 2 * y * w, b = min(2 * y + 1, h - 1) * w
                for x in out.indices {
                    let l = 2 * x, r = min(2 * x + 1, w - 1)
                    out[x] = 0.25 * (p[a + l] + p[a + r] + p[b + l] + p[b + r])
                }
            }
        }
    }

    /// Read between its samples as a picture of `w` × `h` of the same view.
    func resized(_ tw: Int, _ th: Int) -> Field {
        let (sx, sy) = (Float(w) / Float(tw), Float(h) / Float(th))
        return Field(tw, th) { y, out in for x in 0..<tw { out[x] = at((Float(x) + 0.5) * sx - 0.5, (Float(y) + 0.5) * sy - 0.5) } }
    }

    /// Between its samples, the edges repeated.
    @inline(__always)
    func at(_ x: Float, _ y: Float) -> Float {
        let x = min(max(x, 0), Float(w - 1)), y = min(max(y, 0), Float(h - 1))
        let x0 = min(Int(x), max(w - 2, 0)), y0 = min(Int(y), max(h - 2, 0)), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let (tx, ty) = (x - Float(x0), y - Float(y0))
        return (v[y0 * w + x0] * (1 - tx) + v[y0 * w + x1] * tx) * (1 - ty) + (v[y1 * w + x0] * (1 - tx) + v[y1 * w + x1] * tx) * ty
    }

    /// The least, or with `most` the most, within `r` along rows and columns.
    func extreme(_ r: Int, most: Bool) -> Field {
        func pick(_ a: Float, _ b: Float) -> Float { most ? max(a, b) : min(a, b) }
        let (w, h) = (w, h)
        guard r > 0 else { return self }
        let across = Field(w, h) { y, out in
            for x in 0..<w {
                var a = v[y * w + x]
                for i in max(0, x - r)...min(w - 1, x + r) { a = pick(a, v[y * w + i]) }
                out[x] = a
            }
        }
        return Field(w, h) { y, out in
            for x in 0..<w { out[x] = across.v[y * w + x] }
            for j in max(0, y - r)...min(h - 1, y + r) { for x in 0..<w { out[x] = pick(out[x], across.v[j * w + x]) } }
        }
    }

    /// Its value at a share of the way from its least to its most, from one in `step`.
    func quantile(_ q: Double, step: Int = 37) -> Float {
        var a = stride(from: 0, to: v.count, by: max(1, min(step, v.count / 64))).map { v[$0] }
        a.sort()
        return a[min(a.count - 1, Int(q * Double(a.count)))]
    }
}
