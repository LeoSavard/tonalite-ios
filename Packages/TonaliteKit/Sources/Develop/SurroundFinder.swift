// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How a panorama lies around the camera, worked out from the picture alone (docs/PANORAMA.md, "A panorama that does not
// say"): for one merged before its file said so, whose folder is gone, or one another app made.
//
// A cylinder or a sphere bends the scene's straight lines, and only the right one, at the right scale and the right
// height, bends them back. So the picture's long smooth edges are traced, curved as they are, and each guess is judged
// by how near each edge comes to a straight line of the scene seen that way: a plane through the camera, whose
// distance from the edge is measured in the picture's own pixels, so that no guess gains by drawing things small. An edge
// that is curved in the scene stays far from any plane whatever the guess, and counts the same against each. A flat
// picture's lines are straight whatever its width, so that is not found in one: the lens says it, or nobody. The idea that
// straight lines calibrate a camera is Brown's ("Close-Range Camera Calibration", 1971; Devernay and Faugeras,
// "Straight lines have to be straight", 2001); the code is written from that. Plain Swift, tested on Linux.

import Foundation

public enum SurroundFinder {
    /// An edge followed through the picture: points along it, in its pixels, evenly apart.
    struct Trace {
        var points: [SIMD2<Double>]
        var length: Double
    }

    /// What was found, and whether the picture said enough for it to be believed without a look.
    public struct Found: Sendable, Equatable {
        public var around: Surround
        public var isSure: Bool
    }

    /// What a flat picture is taken to cover where nothing says: a merge that chose for itself made it flat to some
    /// 130° at most.
    static let flatAcross = 100.0
    static let mostFlat = 135.0

    /// Points kept of each edge, the shortest edge as a share of the picture's longer side, and the most edges.
    static let kept = 16
    static let shortest = 0.025
    static let most = 300
    /// Of which this many, the longest, say where to look closely.
    static let first = 100
    /// The share a lens's pixels to a unit stray by between merges (Still's `PanoramaNotes.focal`).
    static let focalStrays = 0.03
    /// Where level is, as a share of the way down: 0.473 to 0.523 in those.
    static let levelStrays = 0.03

    /// `lum`: the picture's luminance, rows from the top, 0 where nothing was seen. `focal`: the pixels to a unit it
    /// likely has, in this picture's own pixels, where the photo says its lens.
    public static func find(_ lum: [Float], width w: Int, height h: Int, focal likely: Double? = nil) -> Found? {
        guard w >= 64, h >= 32, lum.count >= w * h else { return nil }
        let traces = trace(lum, w, h)
        let (dw, dh) = (Double(w), Double(h))
        let round = joins(lum, w, h)
        /// Few edges say little: what is likely then says more.
        let weight = min(1, Double(traces.count) / 40)

        func score(_ p: Surround.Projection, _ f: Double, _ level: Double, _ traces: ArraySlice<Trace>) -> Double {
            var s = cost(traces, p, f, SIMD2(dw / 2, level * dh)) * weight
            let off = (level - 0.5) / levelStrays
            s += 0.01 * off * off
            if let likely, !round {
                let o = log(f / likely) / focalStrays
                s += 0.01 * o * o
            }
            return s
        }
        func allowed(_ p: Surround.Projection, _ f: Double) -> Bool {
            switch p {
            case .flat: !round && dw / 2 / f < tan(Self.mostFlat / 2 * .pi / 180)
            case .cylinder: dw / f <= 2 * .pi * 1.01 && dh / 2 / f < tan(80 * .pi / 180)
            case .sphere: dw / f <= 2 * .pi * 1.01 && dh / f <= .pi * 1.03
            }
        }
        var scales: [Double]
        if round {
            scales = [dw / (2 * .pi)]
        } else if let likely {
            scales = [0, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5, 6, -6].map { likely * (1 + 0.02 * $0) }
        } else {
            // From a whole turn to some 40° across, 5 % apart.
            scales = (0..<44).map { dw / (2 * .pi) * pow(1.05, Double($0)) }
        }
        var best: [(p: Surround.Projection, f: Double, level: Double, score: Double)] = []
        // Flat first, then a sphere, then a cylinder: where nothing tells them apart, what a merge makes by itself.
        for p in [Surround.Projection.flat, .sphere, .cylinder] {
            var b: (p: Surround.Projection, f: Double, level: Double, score: Double)?
            func consider(_ f: Double, _ level: Double, _ traces: ArraySlice<Trace>) {
                guard allowed(p, f), abs(level - 0.5) < 0.2 else { return }
                let s = score(p, f, level, traces)
                if s < (b?.score ?? .infinity) - 1e-9 { b = (p, f, level, s) }
            }
            let few = traces.prefix(first), all = traces[...]
            // From the middle outward: of equals, the likeliest.
            let out = [0, 1, -1, 2, -2, 3, -3, 4, -4].map(Double.init)
            let known = p == .flat && likely == nil ? [dw / 2 / tan(Self.flatAcross / 2 * .pi / 180)] : scales
            for f in known { for k in out { consider(f, 0.5 + 0.02 * k, few) } }
            guard let coarse = b else { continue }
            b = nil
            for i in round || known.count == 1 ? [0] : out { for k in out { consider(coarse.f * (1 + 0.006 * i), coarse.level + 0.005 * k, all) } }
            if let b { best.append(b) }
        }
        best = best.enumerated().sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }.map(\.element)
        guard let first = best.first else { return nil }
        let clear = best.count < 2 || first.score < best[1].score * 0.92
        let isMeasured = round || likely != nil || first.p != .flat
        guard let around = Surround(projection: first.p, focal: first.f, origin: SIMD2(dw / 2, first.level * dh), width: w, height: h) else { return nil }
        return Found(around: around, isSure: traces.count >= 40 && clear && isMeasured)
    }

    // MARK: How straight a guess makes them

    /// The edges' distances from planes through the camera, each at most 1 (a pixel's or more), weighed by length.
    static func cost(_ traces: ArraySlice<Trace>, _ p: Surround.Projection, _ f: Double, _ origin: SIMD2<Double>) -> Double {
        var (sum, all) = (0.0, 0.0)
        var d = [SIMD3<Double>](repeating: .zero, count: kept), dx = d, dy = d
        for t in traces {
            for (i, q) in t.points.enumerated() {
                let (x, y) = ((q.x - origin.x) / f, (q.y - origin.y) / f)
                switch p {
                case .flat: (d[i], dx[i], dy[i]) = (SIMD3(x, y, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0))
                case .cylinder:
                    let (s, c) = (sin(x), cos(x))
                    (d[i], dx[i], dy[i]) = (SIMD3(s, y, c), SIMD3(c, 0, -s), SIMD3(0, 1, 0))
                case .sphere:
                    let (s, c, sy, cy) = (sin(x), cos(x), sin(y), cos(y))
                    (d[i], dx[i], dy[i]) = (SIMD3(s * cy, sy, c * cy), SIMD3(c * cy, 0, -s * cy), SIMD3(-s * sy, cy, -c * sy))
                }
            }
            // The plane nearest the edge's points, each weighed by how fast its distance grows in the picture there.
            var weights = [Double](repeating: 1, count: kept)
            var n = SIMD3<Double>.zero
            for _ in 0..<3 {
                n = plane(d, weights)
                for i in 0..<kept {
                    let (a, b) = (dot(dx[i], n), dot(dy[i], n))
                    weights[i] = 1 / max(a * a + b * b, 1e-12)
                }
            }
            var r = 0.0
            for i in 0..<kept {
                let v = dot(d[i], n) * f
                r += v * v * weights[i]
            }
            sum += t.length * min(1, r / Double(kept))
            all += t.length
        }
        return all > 0 ? sum / all : 0
    }

    private static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }

    /// The unit normal of the plane through the origin nearest `d`: the scatter's least axis, by Jacobi's rotations.
    static func plane(_ d: [SIMD3<Double>], _ w: [Double]) -> SIMD3<Double> {
        var a = [[0.0, 0, 0], [0, 0, 0], [0, 0, 0]], v = [[1.0, 0, 0], [0, 1, 0], [0, 0, 1]]
        for (p, k) in zip(d, w) { for i in 0..<3 { for j in 0..<3 { a[i][j] += k * p[i] * p[j] } } }
        for _ in 0..<8 {
            if abs(a[0][1]) + abs(a[0][2]) + abs(a[1][2]) < 1e-14 * (a[0][0] + a[1][1] + a[2][2]) { break }
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where a[p][q] != 0 {
                let t0 = (a[q][q] - a[p][p]) / (2 * a[p][q])
                let t = (t0 < 0 ? -1.0 : 1) / (abs(t0) + (t0 * t0 + 1).squareRoot()), c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<3 { (a[k][p], a[k][q]) = (c * a[k][p] - s * a[k][q], s * a[k][p] + c * a[k][q]) }
                for k in 0..<3 { (a[p][k], a[q][k]) = (c * a[p][k] - s * a[q][k], s * a[p][k] + c * a[q][k]) }
                for k in 0..<3 { (v[k][p], v[k][q]) = (c * v[k][p] - s * v[k][q], s * v[k][p] + c * v[k][q]) }
            }
        }
        let i = (0..<3).min { a[$0][$0] < a[$1][$1] }!
        return SIMD3(v[0][i], v[1][i], v[2][i])
    }

    /// Whether the picture's last column goes on into its first, as a whole turn's does: the step across the join is
    /// like the steps beside it, where both sides were seen, and small for how much the picture varies along it.
    static func joins(_ lum: [Float], _ w: Int, _ h: Int) -> Bool {
        let (step, beside, vary) = join(lum, w, h)
        return vary > 0 && step < 3 * beside + 0.02 && step < 0.25 * vary
    }

    /// The mean step, in stops, across the join, beside it, and between places apart along it.
    static func join(_ lum: [Float], _ w: Int, _ h: Int) -> (step: Double, beside: Double, vary: Double) {
        guard w > 16 else { return (0, 0, 0) }
        func at(_ x: Int, _ y: Int) -> Double { log2(Double(max(lum[y * w + (x + w) % w], 0)) + 1e-4) }
        let rows = (0..<h).filter { y in (-3...2).allSatisfy { lum[y * w + ($0 + w) % w] > 0 } }
        guard rows.count > h / 5 else { return (0, 0, 0) }
        var (step, beside, vary) = (0.0, 0.0, 0.0)
        for (i, y) in rows.enumerated() {
            step += abs(at(0, y) - at(-1, y))
            beside += (abs(at(2, y) - at(1, y)) + abs(at(1, y) - at(0, y)) + abs(at(-1, y) - at(-2, y)) + abs(at(-2, y) - at(-3, y))) / 4
            vary += abs(at(0, y) - at(-1, rows[(i + rows.count / 3) % rows.count]))
        }
        let n = Double(rows.count)
        return (step / n, beside / n, vary / n)
    }

    // MARK: Its edges

    /// The picture's long smooth edges, longest first: ridges of the luminance's gradient (in stops), followed from the
    /// strongest while they turn gently.
    static func trace(_ lum: [Float], _ w: Int, _ h: Int) -> [Trace] {
        var seen = [Bool](repeating: false, count: w * h)
        let lit = lum.prefix(w * h).filter { $0 > 0 }.sorted()
        guard lit.count > 1000 else { return [] }
        let middle = lit[lit.count / 2]
        for i in 0..<w * h { seen[i] = lum[i] > 0 }
        var img = (0..<w * h).map { log2(max(lum[$0], 0) / middle + 0.03) }
        // A little blur, across then down: the edge's place to a fraction of a pixel.
        var soft = img
        for y in 0..<h { for x in 1..<w - 1 { let i = y * w + x; soft[i] = (img[i - 1] + 2 * img[i] + img[i + 1]) / 4 } }
        img = soft
        for y in 1..<h - 1 { for x in 0..<w { let i = y * w + x; img[i] = (soft[i - w] + 2 * soft[i] + soft[i + w]) / 4 } }
        var mag = [Float](repeating: 0, count: w * h), ux = mag, uy = mag
        for y in 4..<h - 4 {
            for x in 4..<w - 4 {
                let i = y * w + x
                // Not beside what nobody saw: the picture's ragged border is no line of the scene.
                guard seen[i], seen[i - 4], seen[i + 4], seen[i - 4 * w], seen[i + 4 * w] else { continue }
                let (gx, gy) = ((img[i + 1] - img[i - 1]) / 2, (img[i + w] - img[i - w]) / 2)
                let m = (gx * gx + gy * gy).squareRoot()
                guard m > 0.06 else { continue }
                (mag[i], ux[i], uy[i]) = (m, gx / m, gy / m)
            }
        }
        var ridge = [Bool](repeating: false, count: w * h), off = [Float](repeating: 0, count: w * h)
        var seeds: [Int] = []
        for y in 4..<h - 4 {
            for x in 4..<w - 4 where mag[y * w + x] > 0 {
                let i = y * w + x, step = Int(uy[i].rounded()) * w + Int(ux[i].rounded())
                let (a, b) = (mag[i + step], mag[i - step])
                guard mag[i] >= a, mag[i] > b else { continue }
                ridge[i] = true
                off[i] = min(max((a - b) / (2 * (2 * mag[i] - a - b) + 1e-9), -0.5), 0.5)
                seeds.append(i)
            }
        }
        seeds.sort { mag[$0] > mag[$1] }
        var used = [Bool](repeating: false, count: w * h)
        func place(_ i: Int) -> SIMD2<Double> {
            SIMD2(Double(i % w) + Double(off[i] * ux[i]) + 0.5, Double(i / w) + Double(off[i] * uy[i]) + 0.5)
        }
        let long = shortest * Double(max(w, h))
        var out: [Trace] = []
        for seed in seeds where !used[seed] {
            used[seed] = true
            var halves: [[SIMD2<Double>]] = []
            for way: Float in [1, -1] {
                var i = seed, points: [SIMD2<Double>] = []
                var (dx, dy) = (-uy[i] * way, ux[i] * way)
                following: while true {
                    let (x, y) = (i % w, i / w)
                    for r: Float in [1, 2] {
                        let (cx, cy) = (x + Int((r * dx).rounded()), y + Int((r * dy).rounded()))
                        var next: (score: Float, at: Int, sign: Float)?
                        for oy in -1...1 { for ox in -1...1 {
                            let (qx, qy) = (cx + ox, cy + oy)
                            guard qx >= 4, qy >= 4, qx < w - 4, qy < h - 4 else { continue }
                            let q = qy * w + qx
                            guard ridge[q], !used[q] else { continue }
                            let (vx, vy) = (Float(qx - x), Float(qy - y)), n = (vx * vx + vy * vy).squareRoot()
                            let along = -uy[q] * dx + ux[q] * dy
                            guard n > 0, (vx * dx + vy * dy) / n > 0.7, abs(along) > 0.95 else { continue }
                            let s = abs(along) * 2 - n * 0.3 + min(mag[q], 0.5)
                            if s > next?.score ?? -.infinity { next = (s, q, along < 0 ? -1 : 1) }
                        } }
                        guard let next else { continue }
                        i = next.at
                        used[i] = true
                        points.append(place(i))
                        (dx, dy) = (0.7 * dx - 0.3 * uy[i] * next.sign, 0.7 * dy + 0.3 * ux[i] * next.sign)
                        let n = (dx * dx + dy * dy).squareRoot()
                        (dx, dy) = (dx / n, dy / n)
                        continue following
                    }
                    break
                }
                halves.append(points)
            }
            let points = halves[1].reversed() + [place(seed)] + halves[0]
            guard points.count >= kept, let a = points.first, let b = points.last else { continue }
            let e = b - a, length = (e.x * e.x + e.y * e.y).squareRoot()
            guard length >= long else { continue }
            out.append(Trace(points: (0..<kept).map { points[$0 * (points.count - 1) / (kept - 1)] }, length: length))
        }
        return Array(out.sorted { $0.length > $1.length }.prefix(most))
    }
}

// MARK: Set by hand

extension Surround {
    /// A picture `aspect` wide for its height that goes `degrees` across, with level `level` of the way down it.
    /// nil for one that would go past straight up or down.
    public init?(projection: Projection, degrees: Double, level: Double, aspect: Double) {
        guard degrees > 0, aspect > 0, projection == .flat ? degrees < 170 : degrees <= 360 else { return nil }
        let across = projection == .flat ? 2 * tan(degrees / 2 * .pi / 180) : degrees * .pi / 180
        let high = across / aspect
        // A merge up to a hair past the poles is one whose scale is a hair off.
        guard projection != .sphere || high <= .pi * 1.03 else { return nil }
        self.init(projection: projection, left: -across / 2, top: -level * high, right: across / 2, bottom: (1 - level) * high)
    }

    /// Where level is, as a share of the way down.
    public var level: Double { -top / height }

    /// This one read another way, of the same picture: another projection, width or level; its nearest, where that much is
    /// more than there is.
    public func changed(projection p: Projection? = nil, degrees: Double? = nil, level l: Double? = nil) -> Surround {
        let kind = p ?? projection, aspect = width / height
        var most = kind == .flat ? 150.0 : 360.0
        if kind == .sphere { most = min(most, 180 * 1.02 * aspect) }
        let wanted = min(max(degrees ?? degreesAcross, 20), most)
        return Surround(projection: kind, degrees: wanted, level: min(max(l ?? level, 0.05), 0.95), aspect: aspect) ?? self
    }
}

extension Pane {
    /// This pane before a picture found to lie another way; smaller where it would not fit. nil where it has no room.
    public func before(_ other: Surround, ratio: Double = 0) -> Pane? {
        var out = self
        out.around = other
        return out.shrunk(ratio: ratio, within: Crop())
    }
}
