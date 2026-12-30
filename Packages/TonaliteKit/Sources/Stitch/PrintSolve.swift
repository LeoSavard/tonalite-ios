// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the camera stood over a paper print for each close-up of it (docs/PRINT.md, "Placing"). A print is flat, or
// nearly: every photo is then a camera somewhere over one plane, six numbers a photo, and the plane seen square is the
// print straightened, with no edge to mark. Nearly flat: a print curls, and from a hand's width a millimetre of curl
// is twenty pixels between two photos, so the plane has a height at each place, found with the cameras. From the
// details the photos share (Details.swift), by least squares (Levenberg and Marquardt's way). Plain Swift, tested on
// Linux.

import Foundation
import Still

enum PrintSolve {
    /// A camera over the print: a point of the print's plane (x, y, height) is `r` times it plus `t` in the camera's
    /// axes, and lands on the frame at the focal length times x / z, y / z from its middle.
    struct Pose: Sendable, Equatable {
        /// Row-major 3 × 3.
        var r: [Double]
        var t: (Double, Double, Double)

        static let over = Pose(r: [1, 0, 0, 0, 1, 0, 0, 0, 1], t: (0, 0, 1))

        /// Turned by the small rotation `w` (about the camera's axes) and moved by `d`.
        func moved(_ w: (Double, Double, Double), _ d: (Double, Double, Double)) -> Pose {
            let a = (w.0 * w.0 + w.1 * w.1 + w.2 * w.2).squareRoot()
            var m: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
            if a > 1e-12 {
                let (x, y, z) = (w.0 / a, w.1 / a, w.2 / a), (s, c) = (sin(a), cos(a)), k = 1 - c
                m = [c + x * x * k, x * y * k - z * s, x * z * k + y * s,
                     y * x * k + z * s, c + y * y * k, y * z * k - x * s,
                     z * x * k - y * s, z * y * k + x * s, c + z * z * k]
            }
            var out = [Double](repeating: 0, count: 9)
            for i in 0..<3 { for j in 0..<3 { out[i * 3 + j] = m[i * 3] * r[j] + m[i * 3 + 1] * r[3 + j] + m[i * 3 + 2] * r[6 + j] } }
            return Pose(r: out, t: (t.0 + d.0, t.1 + d.1, t.2 + d.2))
        }

        /// Where the print's point lands, as x / z and y / z; nil behind the camera.
        func sees(_ x: Double, _ y: Double, _ h: Double) -> (Double, Double)? {
            let z = r[6] * x + r[7] * y + r[8] * h + t.2
            guard z > 1e-6 else { return nil }
            return ((r[0] * x + r[1] * y + r[2] * h + t.0) / z, (r[3] * x + r[4] * y + r[5] * h + t.1) / z)
        }

        static func == (a: Pose, b: Pose) -> Bool { a.r == b.r && a.t == b.t }
    }

    /// The print's height over its plane: a grid over `lo` ... `hi`, bilinear between its points.
    struct Surface: Sendable {
        var across: Int
        var down: Int
        var lo: (Double, Double)
        var hi: (Double, Double)
        var heights: [Double]

        static func flat(_ lo: (Double, Double), _ hi: (Double, Double), across: Int = 9, down: Int = 7) -> Surface {
            Surface(across: across, down: down, lo: lo, hi: hi, heights: [Double](repeating: 0, count: across * down))
        }

        /// The four grid points around a place and what each counts.
        func around(_ x: Double, _ y: Double) -> (at: (Int, Int, Int, Int), share: (Double, Double, Double, Double)) {
            let u = min(max((x - lo.0) / max(hi.0 - lo.0, 1e-12) * Double(across - 1), 0), Double(across - 1) - 1e-9)
            let v = min(max((y - lo.1) / max(hi.1 - lo.1, 1e-12) * Double(down - 1), 0), Double(down - 1) - 1e-9)
            let (i, j) = (Int(u), Int(v)), (a, b) = (u - Double(Int(u)), v - Double(Int(v)))
            let k = j * across + i
            return ((k, k + 1, k + across, k + across + 1), ((1 - a) * (1 - b), a * (1 - b), (1 - a) * b, a * b))
        }

        func height(_ x: Double, _ y: Double) -> Double {
            let (at, s) = around(x, y)
            return heights[at.0] * s.0 + heights[at.1] * s.1 + heights[at.2] * s.2 + heights[at.3] * s.3
        }

        /// Where the camera's ray through (u, v) meets the print.
        func met(_ p: Pose, _ u: Double, _ v: Double) -> (Double, Double, Double)? {
            let r = p.r
            // The ray and the camera's place, in the print's axes.
            let d = (r[0] * u + r[3] * v + r[6], r[1] * u + r[4] * v + r[7], r[2] * u + r[5] * v + r[8])
            let c = (-(r[0] * p.t.0 + r[3] * p.t.1 + r[6] * p.t.2), -(r[1] * p.t.0 + r[4] * p.t.1 + r[7] * p.t.2), -(r[2] * p.t.0 + r[5] * p.t.1 + r[8] * p.t.2))
            guard abs(d.2) > 1e-9 else { return nil }
            var h = 0.0, x = 0.0, y = 0.0
            for _ in 0..<4 {
                let s = (h - c.2) / d.2
                guard s > 0 else { return nil }
                (x, y) = (c.0 + s * d.0, c.1 + s * d.1)
                h = height(x, y)
            }
            return (x, y, h)
        }
    }

    /// A detail two photos share, where each saw it (x / z, y / z).
    typealias Match = (a: (Double, Double), b: (Double, Double))

    struct Pair: Sendable {
        var a: Int
        var b: Int
        var matches: [Match]
        /// The plane's own map from `a`'s photo to `b`'s, row-major, found with the matches.
        var map: [Double]
    }

    struct Solved: Sendable {
        /// nil for a photo that shares nothing with the others.
        var poses: [Pose?]
        var surface: Surface
        /// What is left between where a detail is and where the others say, in `unit`s: the median.
        var left: Double
        var pairs: Int
        /// The lens's distortion, where it was looked for.
        var lens = Distortion.none
    }

    // MARK: Two photos

    /// The 3 × 3 map taking four places to four others (up to scale); nil where they lie in a line.
    static func map(_ from: [(Double, Double)], _ to: [(Double, Double)]) -> [Double]? {
        var a = [Double](repeating: 0, count: 64), b = [Double](repeating: 0, count: 8)
        for k in 0..<4 {
            let (x, y) = from[k], (u, v) = to[k]
            let rows: [[Double]] = [[x, y, 1, 0, 0, 0, -u * x, -u * y], [0, 0, 0, x, y, 1, -v * x, -v * y]]
            for (n, row) in rows.enumerated() { for j in 0..<8 { a[(2 * k + n) * 8 + j] = row[j] } }
            (b[2 * k], b[2 * k + 1]) = (u, v)
        }
        guard let h = gauss(a, b, 8) else { return nil }
        return h + [1]
    }

    static func apply(_ h: [Double], _ p: (Double, Double)) -> (Double, Double) {
        let w = h[6] * p.0 + h[7] * p.1 + h[8]
        return ((h[0] * p.0 + h[1] * p.1 + h[2]) / w, (h[3] * p.0 + h[4] * p.1 + h[5]) / w)
    }

    /// x with A x = b, by elimination with the largest pivot; nil where A has none.
    static func gauss(_ matrix: [Double], _ right: [Double], _ n: Int) -> [Double]? {
        var (a, b) = (matrix, right)
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<max(n, c + 1) where abs(a[r * n + c]) > abs(a[p * n + c]) { p = r }
            guard abs(a[p * n + c]) > 1e-13 else { return nil }
            if p != c {
                for k in 0..<n { a.swapAt(p * n + k, c * n + k) }
                b.swapAt(p, c)
            }
            for r in (c + 1)..<max(n, c + 1) {
                let f = a[r * n + c] / a[c * n + c]
                if f == 0 { continue }
                for k in c..<n { a[r * n + k] -= f * a[c * n + k] }
                b[r] -= f * b[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<max(n, r + 1) { s -= a[r * n + k] * x[k] }
            x[r] = s / a[r * n + r]
        }
        return x
    }

    /// The matches one plane explains, within `near`, and its map: the map most agree on of `tries` drawn from four
    /// matches each (Fischler and Bolles' way), the draws the same every time.
    static func agreeing(_ matches: [Match], near: Double, tries: Int = 500) -> (kept: [Match], map: [Double])? {
        guard matches.count >= 8 else { return nil }
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(n))
        }
        var best: (count: Int, map: [Double]) = (0, [])
        for _ in 0..<tries {
            let four = (0..<4).map { _ in matches[next(matches.count)] }
            guard let h = map(four.map(\.a), four.map(\.b)) else { continue }
            var n = 0
            for m in matches {
                let p = apply(h, m.a)
                if abs(p.0 - m.b.0) < near && abs(p.1 - m.b.1) < near { n += 1 }
            }
            if n > best.count { best = (n, h) }
        }
        guard best.count >= 8 else { return nil }
        let kept = matches.filter { m in
            let p = apply(best.map, m.a)
            return abs(p.0 - m.b.0) < near && abs(p.1 - m.b.1) < near
        }
        return (kept, best.map)
    }

    // MARK: All of them

    /// A camera from the plane's map to its photo, the plane's own axes being those of a camera straight over it at
    /// a distance of one.
    static func pose(of h: [Double]) -> Pose {
        let n = ((h[0] * h[0] + h[3] * h[3] + h[6] * h[6]).squareRoot() + (h[1] * h[1] + h[4] * h[4] + h[7] * h[7]).squareRoot()) / 2
        let s = (h[8] < 0 ? -1 : 1) / max(n, 1e-12)
        var a = (h[0] * s, h[3] * s, h[6] * s), b = (h[1] * s, h[4] * s, h[7] * s)
        // Two columns of a rotation: of length one, square to each other.
        func unit(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
            let l = max((v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot(), 1e-12)
            return (v.0 / l, v.1 / l, v.2 / l)
        }
        a = unit(a)
        let d = a.0 * b.0 + a.1 * b.1 + a.2 * b.2
        b = unit((b.0 - d * a.0, b.1 - d * a.1, b.2 - d * a.2))
        let c = (a.1 * b.2 - a.2 * b.1, a.2 * b.0 - a.0 * b.2, a.0 * b.1 - a.1 * b.0)
        return Pose(r: [a.0, b.0, c.0, a.1, b.1, c.1, a.2, b.2, c.2], t: (h[2] * s, h[5] * s, h[8] * s))
    }

    static func product(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { out[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j] } }
        return out
    }

    static func inverse(_ m: [Double]) -> [Double]? {
        let d = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
        guard abs(d) > 1e-15 else { return nil }
        return [(m[4] * m[8] - m[5] * m[7]) / d, (m[2] * m[7] - m[1] * m[8]) / d, (m[1] * m[5] - m[2] * m[4]) / d,
                (m[5] * m[6] - m[3] * m[8]) / d, (m[0] * m[8] - m[2] * m[6]) / d, (m[2] * m[3] - m[0] * m[5]) / d,
                (m[3] * m[7] - m[4] * m[6]) / d, (m[1] * m[6] - m[0] * m[7]) / d, (m[0] * m[4] - m[1] * m[3]) / d]
    }

    /// The cameras and the print's heights from `pairs` of `count` photos, each of whose photos reaches to `reach`
    /// (x / z, y / z at its corners) from its middle. `unit`: a pixel of the photos the details were found on, as
    /// x / z. `curl`: whether the print's heights are looked for. `lens`: whether the lens's distortion is, one for
    /// all the photos (Lens.swift), from `start`: the matches are then the pinhole's for `start`, and the maps too.
    static func solve(_ pairs: [Pair], count: Int, reach: [(Double, Double)], unit: Double, curl: Bool = true,
                      lens fit: Bool = false, from start: Distortion = .none, progress: (Double) -> Void = { _ in }) -> Solved {
        // From the photo that shares the most, outwards along the pairs, each by the plane's map to one placed.
        var shared = [Int](repeating: 0, count: count)
        for p in pairs { shared[p.a] += p.matches.count; shared[p.b] += p.matches.count }
        let root = shared.indices.max { shared[$0] < shared[$1] } ?? 0
        var maps = [[Double]?](repeating: nil, count: count)
        maps[root] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        var grew = true
        while grew {
            grew = false
            // The pair of most matches that reaches a photo not yet placed.
            var best: (n: Int, to: Int, map: [Double])?
            for p in pairs {
                if let m = maps[p.a], maps[p.b] == nil, p.matches.count > (best?.n ?? 0) { best = (p.matches.count, p.b, product(p.map, m)) }
                if let m = maps[p.b], maps[p.a] == nil, p.matches.count > (best?.n ?? 0), let back = inverse(p.map) { best = (p.matches.count, p.a, product(back, m)) }
            }
            if let b = best { maps[b.to] = b.map; grew = true }
        }
        var poses = maps.map { $0.map(pose(of:)) }
        // The print's plane reaches as far as the photos see of it.
        var lo = (Double.infinity, Double.infinity), hi = (-Double.infinity, -Double.infinity)
        let flat = Surface.flat((-1, -1), (1, 1))
        for (i, p) in poses.enumerated() {
            guard let p else { continue }
            for (sx, sy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
                guard let m = flat.met(p, sx * reach[i].0, sy * reach[i].1) else { continue }
                lo = (min(lo.0, m.0), min(lo.1, m.1)); hi = (max(hi.0, m.0), max(hi.1, m.1))
            }
        }
        guard lo.0 < hi.0, lo.1 < hi.1 else { return Solved(poses: poses, surface: flat, left: 0, pairs: pairs.count) }
        var surface = Surface.flat(lo, hi)
        // A pair whose own map puts a photo elsewhere than the others do is two photos of things that look alike
        // (a pattern printed twice), not of one place: left out.
        let agreed = pairs.filter { p in
            guard let a = maps[p.a], let b = maps[p.b], let back = inverse(a) else { return false }
            let chain = product(b, back)
            let far = 0.15 * max(reach[p.a].0, reach[p.a].1)
            for c in [(0.0, 0.0), (reach[p.a].0 / 2, reach[p.a].1 / 2), (-reach[p.a].0 / 2, reach[p.a].1 / 2)] {
                let (u, v) = (apply(chain, c), apply(p.map, c))
                if !(abs(u.0 - v.0) < far && abs(u.1 - v.1) < far) { return false }
            }
            return true
        }
        let used = agreed.map { p -> Pair in
            // At most 300 a pair, spread through them: more say the same again.
            let step = max(1, p.matches.count / 300)
            var kept = stride(from: 0, to: p.matches.count, by: step).map { p.matches[$0] }
            // As the lens drew them: what is left is measured there, in the photos' own pixels.
            if !start.isNone {
                kept = kept.compactMap { m in
                    guard let a = start.distort(m.a.0, m.a.1), let b = start.distort(m.b.0, m.b.1) else { return nil }
                    return (a, b)
                }
            }
            return Pair(a: p.a, b: p.b, matches: kept, map: p.map)
        }
        // The pinhole's matches for a lens.
        func straight(_ l: Distortion) -> [[Match]] {
            guard !l.isNone else { return used.map(\.matches) }
            return used.map { $0.matches.map { (l.undistort($0.a.0, $0.a.1), l.undistort($0.b.0, $0.b.1)) } }
        }
        var lens = start
        var pinhole = straight(lens)
        // The unknowns: the root's lean (2), each other photo's six, then the heights.
        var slot = [Int](repeating: -1, count: count)
        var n = 2
        for i in 0..<count where i != root && poses[i] != nil { slot[i] = n; n += 6 }
        let first = n
        let nodes = surface.heights.count
        if curl { n += nodes }
        // Then the lens's two.
        let glass = n
        if fit { n += 2 }
        // A detail seen from `a` at `m.a` (`u.a` for the pinhole), where `b` would see it, against where it did: both
        // ways, four numbers.
        func gap(_ m: Match, _ u: Match, _ pa: Pose, _ pb: Pose, _ s: Surface, _ l: Distortion) -> (Double, Double, Double, Double) {
            var out = (0.0, 0.0, 0.0, 0.0)
            if let x = s.met(pa, u.a.0, u.a.1), let q = pb.sees(x.0, x.1, x.2), let d = l.distort(q.0, q.1) {
                (out.0, out.1) = ((d.0 - m.b.0) / unit, (d.1 - m.b.1) / unit)
            }
            if let x = s.met(pb, u.b.0, u.b.1), let q = pa.sees(x.0, x.1, x.2), let d = l.distort(q.0, q.1) {
                (out.2, out.3) = ((d.0 - m.a.0) / unit, (d.1 - m.a.1) / unit)
            }
            return out
        }
        func changed(_ p: Pose, _ k: Int, _ e: Double, root: Bool) -> Pose {
            var w = (0.0, 0.0, 0.0), d = (0.0, 0.0, 0.0)
            switch k {
            case 0: w.0 = e
            case 1: w.1 = e
            case 2: if root { break }; w.2 = e
            case 3: d.0 = e
            case 4: d.1 = e
            default: d.2 = e
            }
            return p.moved(w, d)
        }
        // Heights held smooth, and a little towards none: the plane's own lean is the cameras' to take.
        let smooth = 0.5 / unit, none = 0.02 * smooth
        var damping = 1e-3
        var left = 0.0
        func cost(_ poses: [Pose?], _ s: Surface, _ l: Distortion, _ pinhole: [[Match]]) -> (Double, Double) {
            var sum = 0.0
            var all: [Double] = []
            for (k, p) in used.enumerated() {
                for (j, m) in p.matches.enumerated() {
                    let g = gap(m, pinhole[k][j], poses[p.a]!, poses[p.b]!, s, l)
                    for v in [g.0, g.1, g.2, g.3] { sum += 2 * ((1 + v * v / 4).squareRoot() - 1) * 4; all.append(abs(v)) }
                }
            }
            if curl { sum += bend(s, smooth, none).reduce(0) { $0 + $1.value * $1.value } }
            all.sort()
            return (sum, all.isEmpty ? 0 : all[all.count / 2])
        }
        // The lens held a little towards none: each of its numbers costs as if every detail were moved by a
        // thousandth of it. Photos that reach far say far more than that of a lens that bends; photos that see little of their
        // lens (a narrow one) say less, and theirs then stays none rather than follow what is left of the curl.
        let towardsNone = fit ? (Double(4 * used.reduce(0) { $0 + $1.matches.count })).squareRoot() * 0.001 / unit : 0
        func held(_ l: Distortion) -> Double { towardsNone * towardsNone * (l.k1 * l.k1 + l.k2 * l.k2) }
        var now = cost(poses, surface, lens, pinhole)
        now.0 += held(lens)
        left = now.1
        for round in 0..<30 {
            progress(Double(round) / 30)
            var jtj = [Double](repeating: 0, count: n * n), jtr = [Double](repeating: 0, count: n)
            // The lens a little other, each of its two numbers in turn.
            let nudge = 1e-6
            let others = fit ? [Distortion(k1: lens.k1 + nudge, k2: lens.k2), Distortion(k1: lens.k1, k2: lens.k2 + nudge)] : []
            let otherPinholes = others.map(straight)
            for (pk, p) in used.enumerated() {
                let (pa, pb) = (poses[p.a]!, poses[p.b]!)
                for (mk, m) in p.matches.enumerated() {
                    let u = pinhole[pk][mk]
                    let g = gap(m, u, pa, pb, surface, lens)
                    let base = [g.0, g.1, g.2, g.3]
                    // What moves it: the two cameras, and the heights about the two places it meets the print.
                    var columns: [(Int, [Double])] = []
                    for (photo, isA) in [(p.a, true), (p.b, false)] {
                        let isRoot = photo == root
                        for k in 0..<(isRoot ? 2 : 6) {
                            let e = 1e-6
                            let q = changed(isA ? pa : pb, k, e, root: isRoot)
                            let d = gap(m, u, isA ? q : pa, isA ? pb : q, surface, lens)
                            columns.append(((isRoot ? 0 : slot[photo]) + k, [(d.0 - g.0) / e, (d.1 - g.1) / e, (d.2 - g.2) / e, (d.3 - g.3) / e]))
                        }
                    }
                    if curl {
                        var touched: Set<Int> = []
                        for (pose, at) in [(pa, m.a), (pb, m.b)] {
                            guard let x = surface.met(pose, at.0, at.1) else { continue }
                            let a = surface.around(x.0, x.1).at
                            touched.formUnion([a.0, a.1, a.2, a.3])
                        }
                        for node in touched.sorted() {
                            let e = 1e-6
                            var s = surface
                            s.heights[node] += e
                            let d = gap(m, u, pa, pb, s, lens)
                            columns.append((first + node, [(d.0 - g.0) / e, (d.1 - g.1) / e, (d.2 - g.2) / e, (d.3 - g.3) / e]))
                        }
                    }
                    for (k, other) in others.enumerated() {
                        let d = gap(m, otherPinholes[k][pk][mk], pa, pb, surface, other)
                        columns.append((glass + k, [(d.0 - g.0) / nudge, (d.1 - g.1) / nudge, (d.2 - g.2) / nudge, (d.3 - g.3) / nudge]))
                    }
                    for r in 0..<4 {
                        // Far off counts less (the square root of 1 + (v / 2)², Charbonnier's).
                        let w = 1 / (1 + base[r] * base[r] / 4).squareRoot()
                        for (i, ci) in columns {
                            jtr[i] += w * ci[r] * base[r]
                            for (j, cj) in columns where j >= i { jtj[i * n + j] += w * ci[r] * cj[r] }
                        }
                    }
                }
            }
            if curl {
                for row in bend(surface, smooth, none) {
                    for (i, ci) in row.coef {
                        jtr[first + i] += ci * row.value
                        for (j, cj) in row.coef where j >= i { jtj[(first + i) * n + first + j] += ci * cj }
                    }
                }
            }
            if fit {
                for (k, v) in [lens.k1, lens.k2].enumerated() {
                    jtr[glass + k] += towardsNone * towardsNone * v
                    jtj[(glass + k) * n + glass + k] += towardsNone * towardsNone
                }
            }
            for i in 0..<n { for j in 0..<i { jtj[i * n + j] = jtj[j * n + i] } }
            var better = false
            for _ in 0..<6 {
                var a = jtj
                for i in 0..<n { a[i * n + i] += damping * max(jtj[i * n + i], 1e-9) }
                guard let step = gauss(a, jtr.map { -$0 }, n) else { damping *= 10; continue }
                var tried = poses
                for i in 0..<count {
                    guard let p = poses[i] else { continue }
                    if i == root {
                        tried[i] = p.moved((step[0], step[1], 0), (0, 0, 0))
                    } else {
                        let k = slot[i]
                        tried[i] = p.moved((step[k], step[k + 1], step[k + 2]), (step[k + 3], step[k + 4], step[k + 5]))
                    }
                }
                var s = surface
                if curl { for i in 0..<nodes { s.heights[i] += step[first + i] } }
                let l = fit ? Distortion(k1: lens.k1 + step[glass], k2: lens.k2 + step[glass + 1]) : lens
                let straightened = fit ? straight(l) : pinhole
                var then = cost(tried, s, l, straightened)
                then.0 += held(l)
                if then.0 < now.0 {
                    let gain = (now.0 - then.0) / max(now.0, 1e-12)
                    (poses, surface, now, damping, better) = (tried, s, then, max(damping / 3, 1e-9), true)
                    (lens, pinhole) = (l, straightened)
                    left = then.1
                    if gain < 1e-5 { better = false }
                    break
                }
                damping *= 10
            }
            if !better { break }
        }
        progress(1)
        var out = Solved(poses: poses, surface: surface, left: left, pairs: agreed.count)
        out.lens = lens
        return out
    }

    /// What holds the heights smooth: each one's second differences across and down, and itself.
    static func bend(_ s: Surface, _ smooth: Double, _ none: Double) -> [(coef: [(Int, Double)], value: Double)] {
        var out: [(coef: [(Int, Double)], value: Double)] = []
        let (w, h) = (s.across, s.down)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                out.append(([(i, none)], none * s.heights[i]))
                if x > 0, x < w - 1 {
                    out.append(([(i - 1, smooth), (i, -2 * smooth), (i + 1, smooth)], smooth * (s.heights[i - 1] - 2 * s.heights[i] + s.heights[i + 1])))
                }
                if y > 0, y < h - 1 {
                    out.append(([(i - w, smooth), (i, -2 * smooth), (i + w, smooth)], smooth * (s.heights[i - w] - 2 * s.heights[i] + s.heights[i + w])))
                }
            }
        }
        return out
    }
}
