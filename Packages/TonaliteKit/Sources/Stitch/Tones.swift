// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The least squares of the tone smoothing (`Photometric.smoothed`): every frame a grid of corrections, found from the
// places two frames share. The unknowns are many (36 a frame) and each sample touches eight: the normal equations are
// kept as blocks, one a frame and one for every two frames that overlap, and solved by conjugate gradients. Plain
// Swift, tested on Linux.

import Foundation

struct Tones {
    private static let g = Photometric.toneGrid
    private static let n = Photometric.toneGrid * Photometric.toneGrid

    /// Where a sample is on a frame's grid: the first of the four points around it, and the four's weights.
    private struct Place {
        var first: Int
        var w: (Double, Double, Double, Double)

        @inline(__always)
        func of(_ x: UnsafeBufferPointer<Double>, _ base: Int) -> Double {
            let i = base + first
            return w.0 * x[i] + w.1 * x[i + 1] + w.2 * x[i + g] + w.3 * x[i + g + 1]
        }

        @inline(__always)
        func each(_ body: (Int, Double) -> Void) { body(first, w.0); body(first + 1, w.1); body(first + g, w.2); body(first + g + 1, w.3) }
    }

    /// The samples of one pair of frames, one after the other in the list.
    private struct Pair { var a: Int, b: Int, range: Range<Int> }

    private let count: Int
    private let places: [(Place, Place)]
    private let pairs: [Pair]

    init(_ frames: [Frame], sights: [Sight]) {
        func place(_ v: Frame, _ p: (Double, Double)) -> Place {
            let u = min(max((p.0 + 0.5) / Double(v.picture.width), 0), 1) * Double(Self.g - 1)
            let t = min(max((p.1 + 0.5) / Double(v.picture.height), 0), 1) * Double(Self.g - 1)
            let u0 = min(Int(u), Self.g - 2), t0 = min(Int(t), Self.g - 2)
            let fu = u - Double(u0), ft = t - Double(t0)
            return Place(first: t0 * Self.g + u0, w: ((1 - fu) * (1 - ft), fu * (1 - ft), (1 - fu) * ft, fu * ft))
        }
        count = frames.count
        places = sights.map { (place(frames[$0.a], $0.pa), place(frames[$0.b], $0.pb)) }
        var pairs: [Pair] = []
        var from = 0
        for k in 1..<max(sights.count + 1, 1) where k == sights.count || sights[k].a != sights[from].a || sights[k].b != sights[from].b {
            pairs.append(Pair(a: sights[from].a, b: sights[from].b, range: from..<k))
            from = k
        }
        self.pairs = pairs
    }

    /// Every frame's grid, one after the other, for samples of `values`, each believed by its weight and by how near
    /// the fit before it is (Cauchy's weight): what moved between two frames pulls a tone little.
    func settle(_ values: [Double], weights: [Double]) -> [Double] {
        let n = Self.n, g = Self.g
        var x = [Double](repeating: 0, count: count * n)
        for _ in 0..<8 {
            let errors: [Double] = x.withUnsafeBufferPointer { x in
                var out = values
                for p in pairs { for k in p.range { out[k] -= places[k].0.of(x, p.a * n) - places[k].1.of(x, p.b * n) } }
                return out
            }
            let scale = Photometric.scale(errors)
            // The normal equations: a block a frame, a block a pair (what `a`'s points have to do with `b`'s).
            var own = [Double](repeating: 0, count: count * n * n), shared = [Double](repeating: 0, count: pairs.count * n * n)
            var right = [Double](repeating: 0, count: count * n), light = [Double](repeating: 0, count: count)
            for (q, p) in pairs.enumerated() {
                for k in p.range {
                    let e = errors[k] / scale
                    let w = weights[k] / (1 + e * e)
                    let (pa, pb) = places[k]
                    light[p.a] += w; light[p.b] += w
                    pa.each { i, wi in
                        right[p.a * n + i] += w * wi * values[k]
                        pa.each { j, wj in own[(p.a * n + i) * n + j] += w * wi * wj }
                        pb.each { j, wj in shared[(q * n + i) * n + j] -= w * wi * wj }
                    }
                    pb.each { i, wi in
                        right[p.b * n + i] -= w * wi * values[k]
                        pb.each { j, wj in own[(p.b * n + i) * n + j] += w * wi * wj }
                    }
                }
            }
            // Each point held to its neighbours (smoothness) as strongly as a fiftieth of the samples one of its
            // frame's points has, and towards none by a five hundredth: of its own frame's, so that a dark frame,
            // whose samples weigh little, is held no harder than a bright one.
            for f in 0..<count {
                let each = 4 * light[f] / Double(n)
                let smooth = max(1, each * 0.02), ridge = max(0.1, each * 0.002)
                func tie(_ i: Int, _ j: Int) {
                    let b = f * n
                    own[(b + i) * n + i] += smooth; own[(b + j) * n + j] += smooth
                    own[(b + i) * n + j] -= smooth; own[(b + j) * n + i] -= smooth
                }
                for i in 0..<n {
                    own[(f * n + i) * n + i] += ridge
                    if i % g + 1 < g { tie(i, i + 1) }
                    if i + g < n { tie(i, i + g) }
                }
            }
            x = solve(own, shared, right, from: x)
        }
        return x
    }

    /// Conjugate gradients on the blocks, from `start`.
    private func solve(_ own: [Double], _ shared: [Double], _ right: [Double], from start: [Double]) -> [Double] {
        let n = Self.n
        func times(_ x: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: x.count)
            for f in 0..<count {
                for i in 0..<n {
                    var sum = 0.0
                    for j in 0..<n { sum += own[(f * n + i) * n + j] * x[f * n + j] }
                    out[f * n + i] += sum
                }
            }
            for (q, p) in pairs.enumerated() {
                for i in 0..<n {
                    var sum = 0.0
                    let xi = x[p.a * n + i]
                    for j in 0..<n {
                        let v = shared[(q * n + i) * n + j]
                        sum += v * x[p.b * n + j]
                        out[p.b * n + j] += v * xi
                    }
                    out[p.a * n + i] += sum
                }
            }
            return out
        }
        var x = start
        var r = zip(right, times(x)).map { $0 - $1 }
        var p = r
        var rr = r.reduce(0) { $0 + $1 * $1 }
        let stop = right.reduce(0) { $0 + $1 * $1 } * 1e-10
        for _ in 0..<300 where rr > stop {
            let ap = times(p)
            let pap = zip(p, ap).reduce(0) { $0 + $1.0 * $1.1 }
            guard pap > 0 else { break }
            let alpha = rr / pap
            for k in x.indices { x[k] += alpha * p[k]; r[k] -= alpha * ap[k] }
            let next = r.reduce(0) { $0 + $1 * $1 }
            let beta = next / rr
            for k in x.indices { p[k] = r[k] + beta * p[k] }
            rr = next
        }
        return x
    }
}
