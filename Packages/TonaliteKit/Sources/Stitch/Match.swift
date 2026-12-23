// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The same things found in two frames (docs/PANORAMA.md, "Matches"): places of one frame, each looked for in the
// other near where the frames' rotations say it is, by the correlation of a small patch drawn as the other frame
// would see it, on small pictures first and the full one last, to a fraction of a pixel. A place is a corner where
// the frame has one and an edge where it has only that: each match says how surely it is known each way (an edge
// only across itself), and `Adjust` weighs it so. A room has more edges than corners (a shelf, a door, the rim of
// a wheel), and an edge that breaks at a seam is what the eye finds first. What `Adjust` fits the frames'
// rotations, their lens, where the camera stood and what is left to. Plain Swift, tested on Linux.

import Foundation
import Still

/// One thing seen by two frames: where, in each one's full picture (pixels), and how surely.
struct Match: Sendable {
    var a: Int
    var b: Int
    var pa: (x: Double, y: Double)
    var pb: (x: Double, y: Double)
    /// The patches' correlation there.
    var score: Float
    /// How surely `pb` is known: along `axis` (of length one, in b's picture) and across it, each one over the square
    /// of the pixels it may be off by. Nothing across: an edge, which says where it is along its normal and nothing
    /// of where along itself.
    var axis: (x: Double, y: Double) = (1, 0)
    var sure: (along: Double, across: Double) = (1, 1)
    /// The size of the pixels it was found on, in the full picture's: 1 on the picture itself.
    var scale: Double = 1

    /// Known both ways, on pixels fine enough to say where a frame's picture should be moved to.
    var fine: Bool { sure.across > 0 && scale <= 4 }

    /// How far `q` is from `pb`, each way weighed by how surely it is known: in pixels for a thing known to a pixel.
    @inline(__always)
    func weighed(_ q: (Double, Double)) -> (Double, Double) {
        let (rx, ry) = (q.0 - pb.x, q.1 - pb.y)
        return (sure.along.squareRoot() * (rx * axis.x + ry * axis.y), sure.across.squareRoot() * (ry * axis.x - rx * axis.y))
    }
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
        var apart = abs(Steady.log(best.scale * f.pixelAngle / angle))
        if f.levels[0].scale > 1, abs(Steady.log(f.pixelAngle / angle)) < apart {
            (best, apart) = (Layer(scale: 1, level: nil, picture: f.picture), abs(Steady.log(f.pixelAngle / angle)))
        }
        for l in f.levels.dropFirst() where abs(Steady.log(l.scale * f.pixelAngle / angle)) < apart {
            (best, apart) = (Layer(scale: l.scale, level: l, picture: f.picture), abs(Steady.log(l.scale * f.pixelAngle / angle)))
        }
        return best
    }

    /// Places of a frame to look for in another, in its full picture's pixels: in each cell of a grid `across` cells
    /// along the long side, the point whose surroundings change most in the direction they change least (a corner:
    /// Shi and Tomasi's measure, "Good features to track", CVPR 1994), on the frame's first level; where no point of
    /// the cell is a corner, the one whose surroundings change most in any direction (an edge); none where nothing
    /// changes at all.
    static func corners(_ f: Frame, across: Int = 24) -> [(Double, Double)] {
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
                                // A change of four parts in a thousand at least: in the direction of least change for
                                // a corner, of most for an edge.
                                var best: Float = 1.6e-5, edge: Float = 1.6e-5
                                var at: (Int, Int)?, atEdge: (Int, Int)?
                                let y0 = border + r * cell, x0 = border + c * cell
                                for y in stride(from: y0, to: min(h - border, y0 + cell), by: step) {
                                    for x in stride(from: x0, to: min(w - border, x0 + cell), by: step) {
                                        var a: Float = 0, b: Float = 0, d: Float = 0, mean: Float = 0
                                        for dy in -3...3 {
                                            let row = (y + dy) * w + x
                                            for dx in -3...3 {
                                                let i = row + dx
                                                a += gx[i] * gx[i]; b += gx[i] * gy[i]; d += gy[i] * gy[i]; mean += v[i]
                                            }
                                        }
                                        mean /= 49
                                        let root = ((a - d) * (a - d) + 4 * b * b).squareRoot()
                                        let size = 49 * (mean * mean + 1e-8)
                                        let least = ((a + d) - root) / 2 / size, most = ((a + d) + root) / 2 / size
                                        if least > best { (best, at) = (least, (x, y)) }
                                        if most > edge { (edge, atEdge) = (most, (x, y)) }
                                    }
                                }
                                guard let place = at ?? atEdge else { continue }
                                out[r * cols + c] = ((Double(place.0) + 0.5) * l.scale - 0.5, (Double(place.1) + 0.5) * l.scale - 0.5)
                            }
                        }
                    }
                }
            }
        }
        return found.compactMap { $0 }
    }

    /// What one look found: where (a shift of b's full picture's pixels from where the frames said), how well, and
    /// how surely each way: `axis` the way it is known best (of length one, in b's picture), `off` the pixels of the
    /// full picture it may be off by along it and across it (infinite across: an edge). No `off`: the best place of
    /// those tried and no more, for the next look to start from.
    struct Found {
        var shift: (Double, Double)
        var score: Float
        var axis: (Double, Double) = (1, 0)
        var off: (along: Double, across: Double)?
    }

    /// The most pixels of its layer a place may be off by, each way, and still count that way.
    static let loosest = 3.0
    /// How much more alike a far place's surroundings must be than a near one's for the far one to be taken
    /// (correlation, on the small pictures).
    static let clearly: Float = 0.05

    /// One place looked around: the patch of `la` around `p`, `half` of its pixels each way, against `lb` around
    /// `q` + `shift`, drawn through `j` (b's pixels a pixel of a, the frames' rotations and lenses near there), tried
    /// `radius` of `lb`'s pixels each way. The best shift and its correlation; when it `decides`, to a fraction of a
    /// pixel and with how surely it is known, or as it was tried when the patch says nothing surely there.
    ///
    /// How surely it is known comes from the patch itself: near its top, the correlation falls by half of δᵀ M δ for
    /// a shift δ, M the spread of the patch's gradients over the patch's own (the structure tensor of Lucas and
    /// Kanade's and Shi and Tomasi's trackers, for a correlation: about the gradients' mean). So a shift is known to
    /// about √((2 (1 − ρ) + 0.02) / m) pixels along each of M's own directions, ρ the correlation at the top and m
    /// M's size that way: a corner both ways, an edge across itself only, a soft shadow to a few pixels of a small
    /// picture, a plain ramp not at all.
    static func look(_ la: Layer, _ lb: Layer, p: (Double, Double), q: (Double, Double), j: (Double, Double, Double, Double),
                     shift: (Double, Double), half: Int, radius: Int, decides: Bool) -> Found? {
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
        var best = (0, 0), bestScore: Float = -2
        for oy in -radius...radius {
            for ox in -radius...radius {
                guard let c = correlation(Double(ox) * lb.scale, Double(oy) * lb.scale) else { continue }
                if c > bestScore { (best, bestScore) = ((ox, oy), c) }
            }
        }
        guard bestScore > -1 else { return nil }
        let tried = Found(shift: (shift.0 + Double(best.0) * lb.scale, shift.1 + Double(best.1) * lb.scale), score: bestScore)
        guard decides else { return tried }
        // M, in a's layer's pixels: the gradients' spread about their mean (the correlation does not see a patch made
        // brighter by the same everywhere, so a plain ramp says nothing of where it is), less what the patch's own
        // values explain of it (nor one lit more).
        var (sx, sy, sxx, sxy, syy, stx, sty, st, stt) = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        for v in 1..<(n - 1) {
            for u in 1..<(n - 1) {
                let gx = Double(t[v * n + u + 1] - t[v * n + u - 1]) / 2, gy = Double(t[(v + 1) * n + u] - t[(v - 1) * n + u]) / 2
                let c = Double(t[v * n + u] - mean)
                sx += gx; sy += gy; sxx += gx * gx; sxy += gx * gy; syy += gy * gy
                stx += c * gx; sty += c * gy; st += c; stt += c * c
            }
        }
        let inner = Double((n - 2) * (n - 2))
        (sx, sy, st) = (sx / inner, sy / inner, st / inner)
        let spread = stt / inner - st * st
        guard spread > 1e-12 else { return tried }
        let (cx, cy) = (stx / inner - st * sx, sty / inner - st * sy)
        let mxx = max(0, (sxx / inner - sx * sx - cx * cx / spread) / spread)
        let myy = max(0, (syy / inner - sy * sy - cy * cy / spread) / spread)
        let mxy = (sxy / inner - sx * sy - cx * cy / spread) / spread
        // Then for a shift of b's full picture: δa = J⁻¹ δb / a's scale.
        let det = j.0 * j.3 - j.1 * j.2
        guard abs(det) > 1e-6 else { return tried }
        let k = 1 / (det * la.scale)
        let (ia, ib, ic, id) = (j.3 * k, -j.1 * k, -j.2 * k, j.0 * k)   // J⁻¹ / a's scale
        let wxx = ia * (mxx * ia + mxy * ic) + ic * (mxy * ia + myy * ic)
        let wxy = ia * (mxx * ib + mxy * id) + ic * (mxy * ib + myy * id)
        let wyy = ib * (mxx * ib + mxy * id) + id * (mxy * ib + myy * id)
        let root = ((wxx - wyy) * (wxx - wyy) + 4 * wxy * wxy).squareRoot()
        let most = (wxx + wyy + root) / 2, least = max(0, (wxx + wyy - root) / 2)
        // The direction of `most`: (wxy, most − wxx), or (most − wyy, wxy), whichever is the longer.
        var axis = abs(most - wxx) > abs(most - wyy) ? (wxy, most - wxx) : (most - wyy, wxy)
        let length = (axis.0 * axis.0 + axis.1 * axis.1).squareRoot()
        axis = length > 1e-12 ? (axis.0 / length, axis.1 / length) : (1, 0)
        let across = (-axis.1, axis.0)

        // How far off it may be each way, in the full picture's pixels; an edge is known across itself alone.
        func off(_ m: Double) -> Double {
            m > 1e-12 ? ((2 * Double(1 - min(1, bestScore)) + 0.02) / m).squareRoot() : .infinity
        }
        let limit = loosest * lb.scale
        var known = (along: off(most), across: off(least))
        guard known.along <= limit else { return tried }
        var both = known.across <= limit
        // A top inside what was tried: both ways for a corner; for an edge, along its normal (along itself the best
        // place is anywhere, and where it fell says nothing).
        if both {
            guard abs(best.0) < radius, abs(best.1) < radius else { return tried }
        } else {
            guard abs(Double(best.0) * axis.0 + Double(best.1) * axis.1) <= Double(radius) - 1 else { return tried }
        }
        // The top of the parabola through three correlations `h` apart, from the middle one; nil when it is no top.
        func top(_ minus: Float?, _ middle: Float, _ plus: Float?, _ h: Double) -> Double? {
            guard let minus, let plus else { return nil }
            let curve = minus - 2 * middle + plus
            guard curve < -1e-6 else { return nil }
            return max(-h, min(h, h * Double(minus - plus) / Double(2 * curve)))
        }
        var centre = (Double(best.0) * lb.scale, Double(best.1) * lb.scale)
        // Along each of its own directions, a pixel apart and then half of one (three points a whole pixel apart lean
        // towards the pixel's middle).
        for h in [lb.scale, lb.scale / 2] {
            guard let middle = correlation(centre.0, centre.1) else { return tried }
            guard let e = top(correlation(centre.0 - h * axis.0, centre.1 - h * axis.1), middle,
                              correlation(centre.0 + h * axis.0, centre.1 + h * axis.1), h) else { return tried }
            var f = 0.0
            if both {
                if let found = top(correlation(centre.0 - h * across.0, centre.1 - h * across.1), middle,
                                   correlation(centre.0 + h * across.0, centre.1 + h * across.1), h) {
                    f = found
                } else {
                    both = false
                }
            }
            centre = (centre.0 + e * axis.0 + f * across.0, centre.1 + e * axis.1 + f * across.1)
            bestScore = max(middle, bestScore)
        }
        if !both { known.across = .infinity }
        return Found(shift: (shift.0 + centre.0, shift.1 + centre.1), score: bestScore, axis: axis, off: known)
    }

    /// `corners` of `a` found in `b`: those the frames' rotations put inside `b`, and whose patch correlates `least` at
    /// least: on small pictures first and the full one last, each look starting from where the one before found it.
    /// The smallest only say where to look. A place the full picture says nothing sure of (a frame the hand shook)
    /// keeps what the frames' first level found, known that much less surely. `reach`: how far from where the
    /// rotations say, in pixels of the smallest pictures compared (four of the frames' first levels'). Each place
    /// is also looked for four times as far, from pictures four times smaller again, where the frames have any that
    /// small: frames can come in a degree from where they are (the phone's own move between frames, a gyroscope's
    /// drift over a long capture), which is hundreds of a long lens's pixels. Found both near and far, it is where
    /// its surroundings are more alike (`clearly`).
    static func pair(_ a: Frame, _ b: Frame, ia: Int, ib: Int, corners: [(Double, Double)], reach: Int = 4, least: Float = 0.8) -> [Match] {
        guard !corners.isEmpty, !a.levels.isEmpty, !b.levels.isEmpty else { return [] }
        let fine = max(a.pixelAngle, b.pixelAngle)
        let middle = max(a.levels[0].scale * a.pixelAngle, b.levels[0].scale * b.pixelAngle)
        var stages: [(angle: Double, half: Int, radius: Int)] = [(middle * 4, 4, reach), (middle, 6, 3)]
        if fine < middle / 1.5 { stages.append((fine, 7, Int((middle / fine / 2).rounded(.up)) + 1)) }
        let layers = stages.map { (layer(a, angle: $0.angle), layer(b, angle: $0.angle)) }
        // The pictures to look far on, where the frames have any that small.
        let far = (layer(a, angle: middle * 16), layer(b, angle: middle * 16))
        let looksFar = far.0.scale >= 3 * layers[0].0.scale && far.1.scale >= 3 * layers[0].1.scale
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
                // The looks one after the other from `start`: what the finest sure one found, on which pixels, and
                // how alike the place's surroundings were on the small pictures.
                func found(from start: (Double, Double)) -> (found: Found, scale: Double, around: Float)? {
                    var shift = start
                    var kept: (found: Found, scale: Double, around: Float)?
                    var around: Float = 1
                    for (s, stage) in stages.enumerated() {
                        guard let found = look(layers[s].0, layers[s].1, p: p, q: q, j: j, shift: shift, half: stage.half,
                                               radius: stage.radius, decides: s > 0 || stages.count == 1) else { break }
                        if s == 0, stages.count > 1 { around = found.score }
                        shift = found.shift
                        if found.off != nil, found.score >= least { kept = (found, layers[s].1.scale, around) }
                    }
                    return kept
                }
                // From where the frames said, and from where the far look found the place if that is elsewhere: of
                // the two, the one whose surroundings are more alike, and the nearer unless the farther's clearly are.
                // A patch of the full picture finds something like itself near anywhere: of a frame 40 px from where
                // it was said, three matches in ten were of the wrong thing nearby while the far look was only tried
                // where nothing was found near, and three in a hundred so (`AdjustTests`).
                var kept = found(from: (0, 0))
                if looksFar, let guide = look(far.0, far.1, p: p, q: q, j: j, shift: (0, 0), half: 4, radius: reach, decides: false),
                   abs(guide.shift.0) + abs(guide.shift.1) > 0, let other = found(from: guide.shift) {
                    if let near = kept {
                        if other.around > near.around + clearly { kept = other }
                    } else {
                        kept = other
                    }
                }
                guard let (found, scale, _) = kept, let off = found.off else { return }
                // No surer than half a pixel of the picture it was found on, however sharp the patch.
                let along = max(off.along, 0.5 * scale), across = max(off.across, 0.5 * scale)
                o[k] = Match(a: ia, b: ib, pa: p, pb: (q.0 + found.shift.0, q.1 + found.shift.1), score: found.score,
                             axis: found.axis, sure: (1 / (along * along), across.isFinite ? 1 / (across * across) : 0), scale: scale)
            }
        }
        return out.compactMap { $0 }
    }

    /// The pairs of frames that may see the same things: their views closer than their half diagonals together.
    static func pairs(_ frames: [Frame]) -> [(Int, Int)] {
        func halfDiagonal(_ f: Frame) -> Double {
            Steady.atan((Double(f.picture.width * f.picture.width + f.picture.height * f.picture.height)).squareRoot() / 2 / f.camera.focal)
        }
        var out: [(Int, Int)] = []
        for i in frames.indices {
            let fi = frames[i].forward
            for j in frames.indices where j > i {
                let fj = frames[j].forward
                let apart = Steady.acos(max(-1, min(1, fi.0 * fj.0 + fi.1 * fj.1 + fi.2 * fj.2)))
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
