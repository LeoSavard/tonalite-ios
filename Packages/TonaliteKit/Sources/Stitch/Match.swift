// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The same things found in two frames (docs/PANORAMA.md, "Matches"): corners of one frame, each looked for in the
// other near where the frames' rotations say it is, by the correlation of a small patch drawn as the other frame
// would see it, on small pictures first and the full one last, to a fraction of a pixel. What `Adjust` fits the
// frames' rotations, their lens and what is left to. Plain Swift, tested on Linux.

import Foundation
import Still

/// One thing seen by two frames: where, in each one's full picture (pixels).
struct Match: Sendable {
    var a: Int
    var b: Int
    var pa: (x: Double, y: Double)
    var pb: (x: Double, y: Double)
    /// The patches' correlation there.
    var score: Float
}

enum Matches {
    /// A frame's luminance to compare on: its picture's own, or one of its smaller levels.
    struct Layer {
        /// Its pixels' size in the full picture's.
        let scale: Double
        let level: Luminance?
        let picture: Picture

        /// At (x, y) of the full picture; nil outside.
        @inline(__always)
        func sample(_ x: Double, _ y: Double) -> Float? {
            if let level { return level.sample((x + 0.5) / scale - 0.5, (y + 0.5) / scale - 0.5) }
            guard let c = picture.sample(x, y) else { return nil }
            return Picture.luma.0 * c.0 + Picture.luma.1 * c.1 + Picture.luma.2 * c.2
        }
    }

    /// The layer of `f` whose pixels span nearest `angle` radians.
    static func layer(_ f: Frame, angle: Double) -> Layer {
        var best = Layer(scale: f.levels[0].scale, level: f.levels[0], picture: f.picture)
        var apart = abs(log(best.scale * f.pixelAngle / angle))
        if f.levels[0].scale > 1, abs(log(f.pixelAngle / angle)) < apart {
            (best, apart) = (Layer(scale: 1, level: nil, picture: f.picture), abs(log(f.pixelAngle / angle)))
        }
        for l in f.levels.dropFirst() where abs(log(l.scale * f.pixelAngle / angle)) < apart {
            (best, apart) = (Layer(scale: l.scale, level: l, picture: f.picture), abs(log(l.scale * f.pixelAngle / angle)))
        }
        return best
    }

    /// Corners of a frame, in its full picture's pixels: in each cell of a grid `across` cells along the long side, the
    /// point whose surroundings change most in the direction they change least (Shi and Tomasi's measure, "Good
    /// features to track", CVPR 1994), on the frame's first level; none where nothing changes.
    static func corners(_ f: Frame, across: Int = 16) -> [(Double, Double)] {
        guard let l = f.levels.first, l.width >= 48, l.height >= 48 else { return [] }
        let w = l.width, h = l.height
        let cell = max(8, max(w, h) / across), border = 10
        let cols = max(1, (w - 2 * border) / cell), rows = max(1, (h - 2 * border) / cell)
        var gx = [Float](repeating: 0, count: w * h), gy = gx
        var found = [(Double, Double)?](repeating: nil, count: cols * rows)
        l.values.withUnsafeBufferPointer { v in
            gx.withUnsafeMutableBufferPointer { gx in
                gy.withUnsafeMutableBufferPointer { gy in
                    Parallel.each(h - 2) { r in
                        let y = r + 1
                        for x in 1..<(w - 1) {
                            let i = y * w + x
                            gx[i] = (v[i + 1] - v[i - 1]) / 2
                            gy[i] = (v[i + w] - v[i - w]) / 2
                        }
                    }
                    found.withUnsafeMutableBufferPointer { out in
                        Parallel.each(rows) { r in
                            let step = cell > 40 ? 2 : 1
                            for c in 0..<cols {
                                // A change of four parts in a thousand at least, in the direction of least change.
                                var best: Float = 1.6e-5
                                var at: (Int, Int)?
                                for y in stride(from: border + r * cell, to: min(h - border, border + (r + 1) * cell), by: step) {
                                    for x in stride(from: border + c * cell, to: min(w - border, border + (c + 1) * cell), by: step) {
                                        var a: Float = 0, b: Float = 0, d: Float = 0, mean: Float = 0
                                        for dy in -3...3 {
                                            let row = (y + dy) * w + x
                                            for dx in -3...3 {
                                                let i = row + dx
                                                a += gx[i] * gx[i]; b += gx[i] * gy[i]; d += gy[i] * gy[i]; mean += v[i]
                                            }
                                        }
                                        mean /= 49
                                        let least = ((a + d) - ((a - d) * (a - d) + 4 * b * b).squareRoot()) / 2
                                        let value = least / (49 * (mean * mean + 1e-8))
                                        if value > best { (best, at) = (value, (x, y)) }
                                    }
                                }
                                if let at {
                                    out[r * cols + c] = ((Double(at.0) + 0.5) * l.scale - 0.5, (Double(at.1) + 0.5) * l.scale - 0.5)
                                }
                            }
                        }
                    }
                }
            }
        }
        return found.compactMap { $0 }
    }

    /// One place looked around: the patch of `la` around `p`, `half` of its pixels each way, against `lb` around
    /// `q` + `shift`, drawn through `j` (b's pixels a pixel of a, the frames' rotations and lenses near there), tried
    /// `radius` of `lb`'s pixels each way. The best shift and its correlation; on the `last` look, to a fraction of a
    /// pixel, and nil unless it is a peak inside what was tried.
    static func look(_ la: Layer, _ lb: Layer, p: (Double, Double), q: (Double, Double), j: (Double, Double, Double, Double),
                     shift: (Double, Double), half: Int, radius: Int, last: Bool) -> (shift: (Double, Double), score: Float)? {
        let n = 2 * half + 1, count = n * n
        var t = [Float](repeating: 0, count: count)
        var at = [(Double, Double)](repeating: (0, 0), count: count)
        var sum: Float = 0, squares: Float = 0
        for v in -half...half {
            for u in -half...half {
                let (dx, dy) = (Double(u) * la.scale, Double(v) * la.scale)
                guard let s = la.sample(p.0 + dx, p.1 + dy) else { return nil }
                let k = (v + half) * n + u + half
                t[k] = s
                at[k] = (q.0 + shift.0 + j.0 * dx + j.1 * dy, q.1 + shift.1 + j.2 * dx + j.3 * dy)
                sum += s; squares += s * s
            }
        }
        let mean = sum / Float(count)
        let variance = squares / Float(count) - mean * mean
        guard variance > 1e-12 else { return nil }
        // The correlation with the patch moved by (ox, oy) of the full picture's pixels; nil off the picture.
        func correlation(_ ox: Double, _ oy: Double) -> Float? {
            var b: Float = 0, bb: Float = 0, tb: Float = 0
            for k in 0..<count {
                guard let s = lb.sample(at[k].0 + ox, at[k].1 + oy) else { return nil }
                b += s; bb += s * s; tb += t[k] * s
            }
            let mb = b / Float(count)
            let vb = bb / Float(count) - mb * mb
            guard vb > 1e-12 else { return nil }
            return (tb / Float(count) - mean * mb) / (variance * vb).squareRoot()
        }
        let side = 2 * radius + 1
        var grid = [Float](repeating: -2, count: side * side)
        var best = (0, 0), bestScore: Float = -2
        for oy in -radius...radius {
            for ox in -radius...radius {
                guard let c = correlation(Double(ox) * lb.scale, Double(oy) * lb.scale) else { continue }
                grid[(oy + radius) * side + ox + radius] = c
                if c > bestScore { (best, bestScore) = ((ox, oy), c) }
            }
        }
        guard bestScore > -1 else { return nil }
        var centre = (Double(best.0) * lb.scale, Double(best.1) * lb.scale)
        guard last else { return ((shift.0 + centre.0, shift.1 + centre.1), bestScore) }
        guard abs(best.0) < radius, abs(best.1) < radius else { return nil }
        // The top of the parabola through three correlations `h` apart, from the middle one; nil when it is no top.
        func top(_ minus: Float, _ middle: Float, _ plus: Float, _ h: Double) -> Double? {
            let curve = minus - 2 * middle + plus
            guard minus > -1.5, plus > -1.5, curve < -1e-6 else { return nil }
            return max(-h, min(h, h * Double(minus - plus) / Double(2 * curve)))
        }
        let i = (best.1 + radius) * side + best.0 + radius
        guard let dx = top(grid[i - 1], grid[i], grid[i + 1], lb.scale), let dy = top(grid[i - side], grid[i], grid[i + side], lb.scale) else { return nil }
        centre = (centre.0 + dx, centre.1 + dy)
        // Once more half as far apart: three points a whole pixel apart lean towards the pixel's middle.
        let h = lb.scale / 2
        if let middle = correlation(centre.0, centre.1), let left = correlation(centre.0 - h, centre.1), let right = correlation(centre.0 + h, centre.1),
           let up = correlation(centre.0, centre.1 - h), let down = correlation(centre.0, centre.1 + h),
           let ex = top(left, middle, right, h), let ey = top(up, middle, down, h) {
            centre = (centre.0 + ex, centre.1 + ey)
            bestScore = max(middle, bestScore)
        }
        return ((shift.0 + centre.0, shift.1 + centre.1), bestScore)
    }

    /// `corners` of `a` found in `b`: those the frames' rotations put inside `b`, and whose patch correlates `least` at
    /// least. `reach`: how far from where the rotations say, in pixels of the smallest pictures compared (four of the
    /// frames' first levels').
    static func pair(_ a: Frame, _ b: Frame, ia: Int, ib: Int, corners: [(Double, Double)], reach: Int = 4, least: Float = 0.8) -> [Match] {
        guard !corners.isEmpty, !a.levels.isEmpty, !b.levels.isEmpty else { return [] }
        let fine = max(a.pixelAngle, b.pixelAngle)
        let middle = max(a.levels[0].scale * a.pixelAngle, b.levels[0].scale * b.pixelAngle)
        var stages: [(angle: Double, half: Int, radius: Int)] = [(middle * 4, 4, reach), (middle, 6, 3)]
        if fine < middle / 1.5 { stages.append((fine, 7, Int((middle / fine / 2).rounded(.up)) + 1)) }
        let layers = stages.map { (layer(a, angle: $0.angle), layer(b, angle: $0.angle)) }
        var out = [Match?](repeating: nil, count: corners.count)
        let bw = Double(b.picture.width), bh = Double(b.picture.height)
        let margin = 0.03 * min(bw, bh)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.each(corners.count) { k in
                let p = corners[k]
                guard let q = b.project(a.direction(p.0, p.1)), q.0 > margin, q.1 > margin, q.0 < bw - 1 - margin, q.1 < bh - 1 - margin else { return }
                let h = 8.0
                guard let qx = b.project(a.direction(p.0 + h, p.1)), let qy = b.project(a.direction(p.0, p.1 + h)) else { return }
                let j = ((qx.0 - q.0) / h, (qy.0 - q.0) / h, (qx.1 - q.1) / h, (qy.1 - q.1) / h)
                var shift = (0.0, 0.0)
                var score: Float = -2
                for (s, stage) in stages.enumerated() {
                    guard let found = look(layers[s].0, layers[s].1, p: p, q: q, j: j, shift: shift, half: stage.half,
                                           radius: stage.radius, last: s == stages.count - 1) else { return }
                    (shift, score) = (found.shift, found.score)
                }
                guard score >= least else { return }
                o[k] = Match(a: ia, b: ib, pa: p, pb: (q.0 + shift.0, q.1 + shift.1), score: score)
            }
        }
        return out.compactMap { $0 }
    }

    /// The pairs of frames that may see the same things: their views closer than their half diagonals together.
    static func pairs(_ frames: [Frame]) -> [(Int, Int)] {
        func halfDiagonal(_ f: Frame) -> Double {
            atan((Double(f.picture.width * f.picture.width + f.picture.height * f.picture.height)).squareRoot() / 2 / f.camera.focal)
        }
        var out: [(Int, Int)] = []
        for i in frames.indices {
            let fi = frames[i].rotation.forward
            for j in frames.indices where j > i {
                let fj = frames[j].rotation.forward
                let apart = acos(max(-1, min(1, fi.0 * fj.0 + fi.1 * fj.1 + fi.2 * fj.2)))
                guard apart < halfDiagonal(frames[i]) + halfDiagonal(frames[j]) else { continue }
                if Align.overlap(frames[i], frames[j]) > 0.03 || Align.overlap(frames[j], frames[i]) > 0.03 { out.append((i, j)) }
            }
        }
        return out
    }

    /// Every pair's matches.
    static func all(_ frames: [Frame], reach: Int = 4, least: Float = 0.8, progress: (Double) -> Void = { _ in }) -> (matches: [Match], pairs: Int) {
        var corners = [[(Double, Double)]](repeating: [], count: frames.count)
        for i in frames.indices { corners[i] = Matches.corners(frames[i]) }
        let pairs = Matches.pairs(frames)
        var out: [Match] = []
        for (k, (i, j)) in pairs.enumerated() {
            out += pair(frames[i], frames[j], ia: i, ib: j, corners: corners[i], reach: reach, least: least)
            progress(Double(k + 1) / Double(pairs.count))
        }
        return (out, pairs.count)
    }
}
