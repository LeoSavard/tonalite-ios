// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth of three cameras merged (the owner, 2026-12-25: "the individual pictures have a depth map, but as soon as they are
// merged, the depth editor is no longer available"). The LiDAR's map is the main camera's: where the merge shows what the main
// camera saw, it is that map, moved to where the merge has each of its places. The ultra wide's rim around it was measured
// by nothing: there the map goes on from its own edge, at the slope it had, across what looks alike in the picture and not
// across its edges, an estimate (docs/MERGES.md, "The depth of three cameras"). Plain Swift, tested on Linux.

import Foundation
import Still

enum MergedDepth {
    /// `map`, of all of frame `main` as the sensor lies, as `plan` shows it; and the share of it that is an estimate.
    static func drawn(_ map: DepthMap, main: Int, frames: [Frame], plan: Plan) -> (map: DepthMap, estimated: Double)? {
        guard frames.indices.contains(main), let whole = map.filled(), map.width > 1, map.height > 1 else { return nil }
        let frame = frames[main], size = (w: Double(frame.picture.width), h: Double(frame.picture.height))
        // As fine as the map is in its own frame.
        let cell = size.w / Double(map.width) * plan.focal / frame.camera.focal
        let w = max(2, Int((Double(plan.width) / cell).rounded())), h = max(2, Int((Double(plan.height) / cell).rounded()))
        let (sx, sy) = (Double(plan.width) / Double(w), Double(plan.height) / Double(h))
        func direction(_ x: Int, _ y: Int) -> (Double, Double, Double)? {
            plan.projection.direction(((Double(x) + 0.5) * sx - plan.origin.x) / plan.focal, ((Double(y) + 0.5) * sy - plan.origin.y) / plan.focal)
                .map { plan.middle.back($0) }
        }
        // How near each place is (1 / m), where the map says it; and what the widest lens sees there, for the rest.
        let near = whole.metres.map { 1 / max($0, 1e-3) }
        var says = [Float](repeating: 0, count: w * h), looks = [Float](repeating: 0, count: w * h)
        let widest = frames.min { $0.camera.focal < $1.camera.focal } ?? frame
        let seen = widest.levels.last { Double($0.width) >= Double(w) / 2 } ?? widest.levels.first
        says.withUnsafeMutableBufferPointer { says in
            looks.withUnsafeMutableBufferPointer { looks in
                let (says, looks) = (says, looks)
                Parallel.each(h) { y in
                    for x in 0..<w {
                        guard let d = direction(x, y) else { continue }
                        if let p = frame.project(d), p.0 >= 0, p.1 >= 0, p.0 <= size.w - 1, p.1 <= size.h - 1 {
                            let u = min(max((p.0 + 0.5) / size.w * Double(map.width) - 0.5, 0), Double(map.width - 1))
                            let v = min(max((p.1 + 0.5) / size.h * Double(map.height) - 0.5, 0), Double(map.height - 1))
                            let (i, j) = (min(Int(u), map.width - 2), min(Int(v), map.height - 2))
                            let (a, b) = (Float(u - Double(i)), Float(v - Double(j))), k = j * map.width + i
                            let top = near[k] + (near[k + 1] - near[k]) * a, foot = near[k + map.width] + (near[k + map.width + 1] - near[k + map.width]) * a
                            says[y * w + x] = top + (foot - top) * b
                        }
                        if let seen, let p = widest.project(d), let l = seen.sample((p.0 + 0.5) / seen.scale - 0.5, (p.1 + 0.5) / seen.scale - 0.5) {
                            looks[y * w + x] = Steady.log2(max(l, 0) + 0.002)
                        }
                    }
                }
            }
        }
        let unknown = says.reduce(0) { $0 + ($1 > 0 ? 0 : 1) }
        guard unknown < w * h else { return nil }
        if unknown > 0 { spread(&says, looks, w, h) }
        return (DepthMap(width: w, height: h, metres: says.map { 1 / max($0, 1e-4) }), Double(unknown) / Double(w * h))
    }

    /// Fills the zeros of `v`, inverse distances, from what is around them, each place counted by how alike it looks to the
    /// next. A flat surface's inverse distance is linear across a picture: so the slope goes on too (a floor nearer
    /// towards one's feet, a wall farther along its length) and is let go slowly, by half in some quarter of the grid.
    /// A quadratic in the distance and its two slopes (after Bredies et al. 2010), by conjugate gradients from coarse to
    /// fine, on a grid of at most 480 places a side. No place comes out over twice as near as the nearest known or as
    /// far as the farthest.
    static func spread(_ v: inout [Float], _ looks: [Float], _ w: Int, _ h: Int) {
        let f = max(1, Int((Double(max(w, h)) / 480).rounded(.up)))
        guard let first = Rim(v, looks, w, h, by: f) else { return }
        var grids = [first]
        while min(grids.last!.w, grids.last!.h) > 24, let next = Rim(grids.last!.says, grids.last!.looks, grids.last!.w, grids.last!.h, by: 2) { grids.append(next) }
        for k in grids.indices.reversed() {
            grids[k].begin(from: k + 1 < grids.count ? grids[k + 1] : nil)
            grids[k].solve()
        }
        let (d, cw, ch) = (grids[0].d, grids[0].w, grids[0].h)
        let known = v.lazy.filter { $0 > 0 }, least = (known.min() ?? 0) / 2, most = (known.max() ?? 0) * 2
        for y in 0..<h {
            for x in 0..<w where v[y * w + x] <= 0 {
                let u = min(max((Float(x) + 0.5) / Float(f) - 0.5, 0), Float(cw - 1)), t = min(max((Float(y) + 0.5) / Float(f) - 0.5, 0), Float(ch - 1))
                let (i, j) = (min(Int(u), max(cw - 2, 0)), min(Int(t), max(ch - 2, 0))), (a, b) = (u - Float(i), t - Float(j))
                let k = j * cw + i, right = cw > 1 ? 1 : 0, down = ch > 1 ? cw : 0
                let top = d[k] + (d[k + right] - d[k]) * a, foot = d[k + down] + (d[k + down + right] - d[k + down]) * a
                v[y * w + x] = min(max(top + (foot - top) * b, least), most)
            }
        }
    }

    /// `spread`'s grid at one size: the least of Σ l (∂d − s)² + β l |∂s|² + δ |s|², l how alike two neighbours look, s the
    /// slope, δ only where nothing is known.
    private struct Rim {
        let w: Int, h: Int
        /// The known inverse distances (0: none), and how each place looks.
        let says: [Float], looks: [Float]
        private let across: [Float], down: [Float], beta: Float
        private(set) var d: [Float], sx: [Float], sy: [Float]
        private static let damp: Float = 1e-3

        /// `v` and `looks` at 1 / `by` of their size; nil if nothing is known.
        init?(_ v: [Float], _ looks: [Float], _ fw: Int, _ fh: Int, by f: Int) {
            let (w, h) = ((fw + f - 1) / f, (fh + f - 1) / f)
            var c = [Float](repeating: 0, count: w * h), g = c
            for y in 0..<h {
                for x in 0..<w {
                    var (sum, n, light, m) = (Float(0), Float(0), Float(0), Float(0))
                    for yy in (y * f)..<min((y + 1) * f, fh) { for xx in (x * f)..<min((x + 1) * f, fw) {
                        let i = yy * fw + xx
                        if v[i] > 0 { sum += v[i]; n += 1 }
                        light += looks[i]; m += 1
                    } }
                    (c[y * w + x], g[y * w + x]) = (n > 0 ? sum / n : 0, light / max(m, 1))
                }
            }
            guard c.contains(where: { $0 > 0 }) else { return nil }
            func link(_ i: Int, _ j: Int) -> Float { let a = (g[i] - g[j]) / 0.25; return 1 / (1 + a * a * a * a) + 0.003 }
            var (lx, ly) = (c, c)
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                lx[i] = x < w - 1 ? link(i, i + 1) : 0
                ly[i] = y < h - 1 ? link(i, i + w) : 0
            } }
            (self.w, self.h, says, self.looks, across, down) = (w, h, c, g, lx, ly)
            // Over the same part of the picture at every size.
            let side = Float(max(w, h)) / 84
            beta = side * side
            (d, sx, sy) = (c, c, c)
        }

        /// From the coarser grid's answer; from what fills the LiDAR's own holes at the coarsest.
        mutating func begin(from coarse: Rim?) {
            if let coarse {
                func fine(_ m: [Float], _ x: Int, _ y: Int) -> Float {
                    let u = min(max((Float(x) + 0.5) / 2 - 0.5, 0), Float(coarse.w - 1)), t = min(max((Float(y) + 0.5) / 2 - 0.5, 0), Float(coarse.h - 1))
                    let (i, j) = (min(Int(u), max(coarse.w - 2, 0)), min(Int(t), max(coarse.h - 2, 0))), (a, b) = (u - Float(i), t - Float(j))
                    let k = j * coarse.w + i, right = min(1, coarse.w - 1), under = coarse.h > 1 ? coarse.w : 0
                    let top = m[k] + (m[k + right] - m[k]) * a, foot = m[k + under] + (m[k + under + right] - m[k + under]) * a
                    return top + (foot - top) * b
                }
                for y in 0..<h { for x in 0..<w {
                    let i = y * w + x
                    if says[i] <= 0 { d[i] = fine(coarse.d, x, y) }
                    (sx[i], sy[i]) = (fine(coarse.sx, x, y) / 2, fine(coarse.sy, x, y) / 2)
                } }
            } else {
                d = DepthMap(width: w, height: h, metres: says).filled()?.metres ?? says
                for i in sx.indices { (sx[i], sy[i]) = (0, 0) }
            }
        }

        /// What the quadratic's slope is at `d`, `sx`, `sy` (half of it), nothing where `d` is known.
        private func applied(_ d: [Float], _ sx: [Float], _ sy: [Float], _ od: inout [Float], _ ox: inout [Float], _ oy: inout [Float]) {
            let (w, h, beta) = (w, h, beta)
            for i in 0..<(w * h) { let k = says[i] > 0 ? 1e-7 : Self.damp; od[i] = 0; ox[i] = k * sx[i]; oy[i] = k * sy[i] }
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    if x < w - 1 {
                        let l = across[i], r = l * (d[i + 1] - d[i] - sx[i]), a = beta * l * (sx[i + 1] - sx[i]), b = beta * l * (sy[i + 1] - sy[i])
                        od[i] -= r; od[i + 1] += r; ox[i] -= r + a; ox[i + 1] += a; oy[i] -= b; oy[i + 1] += b
                    }
                    if y < h - 1 {
                        let l = down[i], r = l * (d[i + w] - d[i] - sy[i]), a = beta * l * (sx[i + w] - sx[i]), b = beta * l * (sy[i + w] - sy[i])
                        od[i] -= r; od[i + w] += r; oy[i] -= r + b; oy[i + w] += b; ox[i] -= a; ox[i + w] += a
                    }
                }
            }
            for i in 0..<(w * h) where says[i] > 0 { od[i] = 0 }
        }

        mutating func solve() {
            // More where a round costs less: what is far from anything known is settled on the coarse grids.
            let n = w * h, rounds = min(3000, max(150, 12_000_000 / n)), zero = [Float](repeating: 0, count: n)
            // One over the diagonal, for each of the three.
            var (md, mx, my) = (zero, zero, zero)
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x, left = x > 0 ? across[i - 1] : 0, over = y > 0 ? down[i - w] : 0, all = left + over + across[i] + down[i]
                let k = says[i] > 0 ? 1e-7 : Self.damp
                (md[i], mx[i], my[i]) = (says[i] > 0 ? 0 : 1 / max(all, 1e-9), 1 / (across[i] + beta * all + k), 1 / (down[i] + beta * all + k))
            } }
            var (rd, rx, ry, ad, ax, ay) = (zero, zero, zero, zero, zero, zero)
            applied(d, sx, sy, &rd, &rx, &ry)
            for i in 0..<n { (rd[i], rx[i], ry[i]) = (-rd[i], -rx[i], -ry[i]) }
            var (pd, px, py) = (zero, zero, zero), before = 0.0, begun = 0.0
            for round in 0..<rounds {
                var now = 0.0
                for i in 0..<n { now += Double(rd[i] * rd[i] * md[i] + rx[i] * rx[i] * mx[i] + ry[i] * ry[i] * my[i]) }
                if round == 0 { begun = now }
                guard now > 1e-12 * begun, now > 0 else { break }
                let b = round == 0 ? 0 : Float(now / before)
                for i in 0..<n { pd[i] = rd[i] * md[i] + b * pd[i]; px[i] = rx[i] * mx[i] + b * px[i]; py[i] = ry[i] * my[i] + b * py[i] }
                applied(pd, px, py, &ad, &ax, &ay)
                var under = 0.0
                for i in 0..<n { under += Double(pd[i] * ad[i] + px[i] * ax[i] + py[i] * ay[i]) }
                guard under > 0 else { break }
                let a = Float(now / under)
                for i in 0..<n {
                    d[i] += a * pd[i]; sx[i] += a * px[i]; sy[i] += a * py[i]
                    rd[i] -= a * ad[i]; rx[i] -= a * ax[i]; ry[i] -= a * ay[i]
                }
                before = now
            }
        }
    }
}
