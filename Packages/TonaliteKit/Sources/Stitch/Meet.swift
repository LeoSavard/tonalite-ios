// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Frames made to meet along the seams (docs/PANORAMA.md, "Seams"). The adjustment brings the frames together as
// wholes: a turn each, the lens, where the camera stood before one surface, and a warp of 8 × 8 points fitted to
// matches spread over each frame. A phone turned at arm's length before things near and far leaves more than that
// holds: on one of the owner's captures the two frames a seam runs between were ten pixels apart at the middle
// place and thirty at one in ten, and whatever a seam could not go around showed twice or broken across it.
//
// So, once the seams are cut, the frames are compared where it counts: at places along each seam, a patch of one
// frame is looked for in the other, both drawn through all the merge knows of them. What is found between them is
// asked of the two frames' warps, half each, on a grid fine enough to follow it (29 × 29 points), as smooth as the
// places allow and held to nothing elsewhere; then the seams are measured again, three times in all. The idea is
// Lin, Jiang, Cheong, Do and Lu's ("SEAGULL: seam-guided local alignment for parallax-tolerant image stitching",
// ECCV 2016: align for the seam, not for the whole overlap), with the frames' warps of Zhang and Liu ("Parallax-
// tolerant image stitching", CVPR 2014); the comparison is a normalised cross-correlation searched coarse to fine
// (Lewis, "Fast normalized cross-correlation", Vision Interface 1995).
//
// What it cannot do: bring together a thing and what is behind it (an edge in front of a far wall sits elsewhere
// against the wall in each frame, and no smooth move of a frame serves both), or frames the adjustment left further
// apart than the search looks. Those places are left as they were.
//
// Every sum here is made in one order, with no sine or logarithm of its own: the server's merge is this one written
// again (tonality-editor, crates/merge/src/stitch/meet.rs) and is held to it by the contract. Plain Swift, tested on
// Linux.

import Foundation
import Still

public enum Meet {
    public struct Options: Sendable {
        /// The points a side of the grid a frame's warp is fitted on: 4 × 7 + 1, which holds the adjustment's 8 × 8
        /// exactly.
        public var nodes = 29
        /// How far apart two frames are looked for, each way, pixels of the frames.
        public var search = 48
        /// Half the side of the patch compared at full size, pixels of the frames.
        public var radius = 12
        /// A place is measured about every this many pixels of the picture along a seam.
        public var spacing = 18
        /// No point of a warp is moved further than this, pixels of the frame.
        public var cap = 48.0
        /// How many times the seams are measured and the warps fitted.
        public var passes = 3
        /// How much two neighbouring points of a warp are held together, and each point to nothing, against the pull
        /// of one place that is sure. Held together eight times as much, a warp went half of the way to its places
        /// at each fit, and the capture of docs/PANORAMA.md, "Frames made to meet", was 1.9 pixels apart at the
        /// middle place after three (19.8 at nine in ten) where this leaves 0.7 (4.3). Held to nothing five times
        /// as much, a warp fades nearer its places and bends the picture more sharply there, and leaves more
        /// between the frames (8.4 at nine in ten).
        public var smooth = 0.25
        public var hold = 0.01
        /// How far off a warp's fit a place counts for half, pixels of the frame. (At 2, places that were right
        /// were left out with the wrong ones: that capture's nine in ten were under 9.0 pixels, and under 4.3 at 4.)
        public var off = 4.0

        public init() {}
    }

    /// One place on a seam: the two frames, where (pixels of the picture), and how far from there `b` shows what `a`
    /// shows there (pixels of the picture).
    struct Found {
        var a: Int
        var b: Int
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        /// The frames' pixels a pixel of the picture: what was found was looked for at the frames' own size.
        var scale: Double
        /// How much it counts, from 0 (barely told) to 1.
        var worth: Double
        /// The way it is known best (across the patch's main edge), of length one, and how well the other way is
        /// known against it, from 0 (an edge alone) to 1.
        var axis: (x: Double, y: Double)
        var across: Double

        /// How far apart, pixels of the frames.
        var apart: Double { (dx * dx + dy * dy).squareRoot() * scale }
    }

    public struct Report: Sendable {
        /// The places looked at along the seams, and those where the two frames could be told apart or together.
        public var places = 0
        public var measured = 0
        /// How far apart the two frames were as the seams were cut, pixels of the frames: at the middle place, and
        /// at the place nine in ten are closer than.
        public var before = (middle: 0.0, most: 0.0)
        /// The same in the end.
        public var after = (middle: 0.0, most: 0.0)
        /// The largest displacement of a warp in the end, pixels of its frame.
        public var warped = 0.0

        public var notes: String {
            guard measured > 0 else { return "frames not moved at the seams: nothing to tell them by at \(places) places" }
            return String(format: "frames met at the seams: at %d places of %d they were %.1f px apart (nine in ten under %.1f), then %.1f (%.1f); warped by up to %.1f px",
                          measured, places, before.middle, before.most, after.middle, after.most, warped)
        }
    }

    /// `frames` moved to meet along `seams`, as cut through `plan` with the exposures `photometric` found. The seams'
    /// own cells are not moved: whoever draws from them softens them again for the frames as they now are
    /// (`Seams.decided`).
    public static func run(_ frames: inout [Frame], plan: Plan, seams: Seams, photometric: Photometric, options: Options = Options(),
                           progress: (Double) -> Void = { _ in }) -> Report {
        var report = Report()
        let places = places(seams, spacing: options.spacing)
        report.places = places.count
        guard !places.isEmpty else { return report }
        func spread(_ found: [Found]) -> (middle: Double, most: Double) {
            let d = found.map(\.apart).sorted()
            guard !d.isEmpty else { return (0, 0) }
            return (d[d.count / 2], d[min(d.count - 1, d.count * 9 / 10)])
        }
        for pass in 0..<max(1, options.passes) {
            let found = measure(frames, places, plan: plan, photometric: photometric, options: options)
            if pass == 0 { (report.measured, report.before) = (found.count, spread(found)) }
            guard !found.isEmpty else { return report }
            fit(&frames, found, plan: plan, options: options)
            progress(Double(pass + 1) / Double(options.passes + 1))
        }
        report.after = spread(measure(frames, places, plan: plan, photometric: photometric, options: options))
        report.warped = frames.compactMap { $0.warp?.largest }.max() ?? 0
        progress(1)
        return report
    }

    // MARK: Measuring

    /// The places measured: the middles of the edges between two cells of the seams' grid given to two frames, row
    /// after row (a cell's right edge, then its lower one), one in every few so that they are about `spacing` pixels
    /// apart along a seam.
    static func places(_ seams: Seams, spacing: Int) -> [(a: Int, b: Int, x: Double, y: Double)] {
        var places: [(a: Int, b: Int, x: Double, y: Double)] = []
        let (gw, gh, cell) = (seams.width, seams.height, Double(seams.cell))
        let every = max(1, (spacing + seams.cell / 2) / seams.cell)
        var count = 0
        for cy in 0..<gh {
            for cx in 0..<gw {
                let a = Int(seams.labels[cy * gw + cx])
                guard a >= 0 else { continue }
                if cx + 1 < gw {
                    let b = Int(seams.labels[cy * gw + cx + 1])
                    if b >= 0, b != a {
                        if count % every == 0 { places.append((a, b, (Double(cx) + 1) * cell - 0.5, (Double(cy) + 0.5) * cell - 0.5)) }
                        count += 1
                    }
                }
                if cy + 1 < gh {
                    let b = Int(seams.labels[(cy + 1) * gw + cx])
                    if b >= 0, b != a {
                        if count % every == 0 { places.append((a, b, (Double(cx) + 0.5) * cell - 0.5, (Double(cy) + 1) * cell - 0.5)) }
                        count += 1
                    }
                }
            }
        }
        return places
    }

    /// The small search's reduction, and how far apart (steps of the patch's lattice) a frame's own pixels are worked
    /// out exactly: between, they are read off those, which a lens and a warp bend too little over so few pixels to
    /// tell.
    static let step = 4
    static let knot = 8

    /// From 0 at `low` to 1 at `high`: what a thing barely over its threshold counts for. Nothing here is taken or
    /// left at a threshold outright: two machines that differ in a last digit would then differ in a whole place.
    @inline(__always)
    static func ramp(_ v: Double, _ low: Double, _ high: Double) -> Double { max(0, min(1, (v - low) / (high - low))) }

    /// How far apart the two frames are at each of `places`; the places where nothing tells are left out.
    static func measure(_ frames: [Frame], _ places: [(a: Int, b: Int, x: Double, y: Double)], plan: Plan, photometric: Photometric,
                        options: Options) -> [Found] {
        var out = [Found?](repeating: nil, count: places.count)
        let (curves, tones) = photometric.curves(frames)
        let (projection, focal, origin) = (plan.projection, plan.focal, plan.origin)
        let middle = Adjust.M3(plan.middle)
        let luma = Picture.luma
        Frame.eyes(frames) { eyes in
            curves.withUnsafeBufferPointer { curves in
                tones.withUnsafeBufferPointer { tones in
                    out.withUnsafeMutableBufferPointer { out in
                        Parallel.each(places.count) { k in
                            let place = places[k]
                            // The patches' lattice: the frames' own pixels, as many to a pixel of the picture as the
                            // merge is written smaller than its frames.
                            let scale = Double(max(1, Int(eyes[place.a].camera.focal / focal)))
                            /// Frame `i`'s luminance, as the merge draws it, on the lattice out to ±`half` about the
                            /// place: nil if the frame does not see all of it.
                            func patch(_ frame: Int, _ half: Int) -> [Float]? {
                                let v = eyes[frame]
                                let (w, h) = (Double(v.pixels.width), Double(v.pixels.height))
                                // Where the frame has the lattice's knots.
                                let cells = (half + knot - 1) / knot
                                let m = 2 * cells + 1
                                var at = [Double](repeating: 0, count: m * m * 2)
                                for j in 0..<m {
                                    for i in 0..<m {
                                        let x: Double = place.x + Double((i - cells) * knot) / scale
                                        let y: Double = place.y + Double((j - cells) * knot) / scale
                                        guard let flat = projection.direction((x + 0.5 - origin.x) / focal, (y + 0.5 - origin.y) / focal),
                                              let p = v.project(middle.back(flat)),
                                              min(p.0 + 0.5, w - 0.5 - p.0, p.1 + 0.5, h - 0.5 - p.1) - Frame.edge > 0 else { return nil }
                                        at[(j * m + i) * 2] = p.0
                                        at[(j * m + i) * 2 + 1] = p.1
                                    }
                                }
                                // The frame's exposure and colour as they are at the place: over a patch they barely change.
                                let centre = (cells * m + cells) * 2
                                let f = curves[frame].factors(x: at[centre], y: at[centre + 1], tones: tones)
                                let weight: (Float, Float, Float) = (luma.0 / f.0, luma.1 / f.1, luma.2 / f.2)
                                let n = 2 * half + 1
                                var values = [Float](repeating: 0, count: n * n)
                                for row in 0..<n {
                                    let ty = Double(row - half + cells * knot) / Double(knot)
                                    let j = min(Int(ty), m - 2)
                                    let fy = ty - Double(j)
                                    for column in 0..<n {
                                        let tx = Double(column - half + cells * knot) / Double(knot)
                                        let i = min(Int(tx), m - 2)
                                        let fx = tx - Double(i)
                                        let q = (j * m + i) * 2, below = q + 2 * m
                                        let upperX: Double = at[q] * (1 - fx) + at[q + 2] * fx
                                        let lowerX: Double = at[below] * (1 - fx) + at[below + 2] * fx
                                        let upperY: Double = at[q + 1] * (1 - fx) + at[q + 3] * fx
                                        let lowerY: Double = at[below + 1] * (1 - fx) + at[below + 3] * fx
                                        guard let c = v.pixels.sample(upperX * (1 - fy) + lowerX * fy, upperY * (1 - fy) + lowerY * fy) else { return nil }
                                        values[row * n + column] = weight.0 * c.0 + weight.1 * c.1 + weight.2 * c.2
                                    }
                                }
                                return values
                            }
                            out[k] = match(place.a, place.b, place.x, place.y, scale: scale, options: options, patch: patch)
                        }
                    }
                }
            }
        }
        return out.compactMap { $0 }
    }

    /// `p` (a square of side `n`) less its own mean over ±`r` about each value, for the square of side `m` whose corner
    /// is at (`x0`, `y0`): what is finer than that, the slow light gone. The mean is of what the patch has: fewer
    /// values at its edges.
    static func fine(_ p: [Float], _ n: Int, _ r: Int, x0: Int, y0: Int, _ m: Int) -> [Float] {
        // Sums along the rows the square's means reach, then down them.
        let top = max(0, y0 - r), bottom = min(n - 1, y0 + m - 1 + r)
        let height = bottom - top + 1
        var rows = [Float](repeating: 0, count: height * m)
        for v in 0..<height {
            for u in 0..<m {
                let x = x0 + u
                var sum: Float = 0
                for k in max(0, x - r)...min(n - 1, x + r) { sum += p[(top + v) * n + k] }
                rows[v * m + u] = sum
            }
        }
        var out = [Float](repeating: 0, count: m * m)
        for v in 0..<m {
            let y = y0 + v
            let (first, last) = (max(0, y - r), min(n - 1, y + r))
            for u in 0..<m {
                let x = x0 + u
                var sum: Float = 0
                for k in first...last { sum += rows[(k - top) * m + u] }
                let across = min(n - 1, x + r) - max(0, x - r) + 1
                out[v * m + u] = p[y * n + x] - sum / Float(across * (last - first + 1))
            }
        }
        return out
    }

    /// A patch's mean and the mean of its squares about it.
    static func moments(_ t: [Float]) -> (Float, Float) {
        let n = Float(t.count)
        var sum: Float = 0
        for v in t { sum += v }
        let mean = sum / n
        var squares: Float = 0
        for v in t { squares += (v - mean) * (v - mean) }
        return (mean, squares / n)
    }

    /// How alike `t` (a square of side `nt`, its mean `tm` and spread `tv`) and the part of `s` (side `ns`) whose
    /// corner is at (`ox`, `oy`) are: their correlation about their own means, from −1 to 1.
    static func score(_ t: [Float], _ nt: Int, _ s: [Float], _ ns: Int, _ ox: Int, _ oy: Int, _ tm: Float, _ tv: Float) -> Float {
        var sum: Float = 0, squares: Float = 0, cross: Float = 0
        for v in 0..<nt {
            let row = (oy + v) * ns + ox
            for u in 0..<nt {
                let q = s[row + u]
                sum += q
                squares += q * q
                cross += q * t[v * nt + u]
            }
        }
        let n = Float(nt * nt)
        let sm = sum / n
        let sv = squares / n - sm * sm
        guard sv > 1e-12, tv > 1e-12 else { return -1 }
        return (cross / n - sm * tm) / (sv * tv).squareRoot()
    }

    /// How far from (x, y) `b` shows what `a` shows there. Both are drawn about the place (`patch`), `b` as far
    /// around as the search goes; they are compared `step` times smaller over the whole search, then at full size
    /// around the best. Nil where either frame does not see all of its patch, or nothing tells.
    static func match(_ a: Int, _ b: Int, _ x: Double, _ y: Double, scale: Double, options: Options,
                      patch: (Int, Int) -> [Float]?) -> Found? {
        let step = Meet.step
        // `a` out to twice the radius, so that its small patch is as wide as the full one; `b` the search further.
        let ra = options.radius * 2, rb = ra + options.search
        let (na, nb) = (2 * ra + 1, 2 * rb + 1)
        guard let pa = patch(a, ra) else { return nil }
        var total: Float = 0
        for v in pa { total += v }
        let level = total / Float(pa.count)
        guard level > 1e-5 else { return nil }
        /// `p` (side `n`, half side `r`) `step` times smaller: each value the mean of `step` × `step`, on a lattice
        /// through the place.
        func small(_ p: [Float], _ n: Int, _ r: Int) -> ([Float], Int) {
            let half = r / step
            let m = 2 * half + 1
            var out = [Float](repeating: 0, count: m * m)
            for v in 0..<m {
                for u in 0..<m {
                    var sum: Float = 0, count: Float = 0
                    for dv in 0..<step {
                        for du in 0..<step {
                            let (uu, vv) = (r + (u - half) * step + du - step / 2, r + (v - half) * step + dv - step / 2)
                            if uu >= 0, vv >= 0, uu < n, vv < n { sum += p[vv * n + uu]; count += 1 }
                        }
                    }
                    out[v * m + u] = sum / max(count, 1)
                }
            }
            return (out, m)
        }
        // Small, `a` first: a place with nothing in it is left before `b` is drawn at all.
        let (rawA, ma) = small(pa, na, ra)
        let sa = fine(rawA, ma, 3, x0: 0, y0: 0, ma)
        let (am, av) = moments(sa)
        var worth = ramp(Double(av.squareRoot() / level), 0.01, 0.02)
        guard worth > 0, let pb = patch(b, rb) else { return nil }
        let (rawB, mb) = small(pb, nb, rb)
        let sb = fine(rawB, mb, 3, x0: 0, y0: 0, mb)
        let reach = (mb - ma) / 2
        let wide = 2 * reach + 1
        var best: (Float, Int, Int) = (-2, 0, 0)
        var scores = [Float](repeating: -2, count: wide * wide)
        for oy in 0..<wide {
            for ox in 0..<wide {
                let s = score(sa, ma, sb, mb, ox, oy, am, av)
                scores[oy * wide + ox] = s
                if s > best.0 { best = (s, ox - reach, oy - reach) }
            }
        }
        // Inside the search (a best at its rim is only the nearest to something further), good, and clearly the best:
        // nothing two steps or more from it comes near (a thing that repeats, a fold among folds).
        guard abs(best.1) < reach, abs(best.2) < reach else { return nil }
        var next: Float = -2
        for oy in 0..<wide {
            for ox in 0..<wide where abs(ox - reach - best.1) > 2 || abs(oy - reach - best.2) > 2 {
                next = max(next, scores[oy * wide + ox])
            }
        }
        worth *= ramp(Double(best.0), 0.5, 0.7) * ramp(Double(best.0 - next), 0.1, 0.2)
        guard worth > 0 else { return nil }
        // Full size: the middle of `a`'s patch, around where the small ones said.
        let r = options.radius, n = 2 * r + 1
        let t = fine(pa, na, 6, x0: ra - r, y0: ra - r, n)
        let (tm, tv) = moments(t)
        worth *= ramp(Double(tv.squareRoot() / level), 0.01, 0.02)
        guard worth > 0 else { return nil }
        let around = step + 1
        let side = n + 2 * around
        let (cx, cy) = (rb - r + best.1 * step - around, rb - r + best.2 * step - around)
        guard cx >= 0, cy >= 0, cx + side <= nb, cy + side <= nb else { return nil }
        let window = fine(pb, nb, 6, x0: cx, y0: cy, side)
        let span = 2 * around + 1
        var top: (Float, Int, Int) = (-2, 0, 0)
        var surface = [Float](repeating: -2, count: span * span)
        for oy in 0..<span {
            for ox in 0..<span {
                let s = score(t, n, window, side, ox, oy, tm, tv)
                surface[oy * span + ox] = s
                if s > top.0 { top = (s, ox - around, oy - around) }
            }
        }
        worth *= ramp(Double(top.0), 0.6, 0.9)
        guard worth > 0 else { return nil }
        // Between pixels: a parabola through the best and its two neighbours, each way.
        func at(_ dx: Int, _ dy: Int) -> Float? {
            guard abs(dx) <= around, abs(dy) <= around else { return nil }
            return surface[(dy + around) * span + dx + around]
        }
        var (sx, sy) = (0.0, 0.0)
        if let low = at(top.1 - 1, top.2), let high = at(top.1 + 1, top.2) {
            let curve = Double(low + high - 2 * top.0)
            if curve < -1e-6 { sx = max(-0.5, min(0.5, 0.5 * Double(low - high) / curve)) }
        }
        if let low = at(top.1, top.2 - 1), let high = at(top.1, top.2 + 1) {
            let curve = Double(low + high - 2 * top.0)
            if curve < -1e-6 { sy = max(-0.5, min(0.5, 0.5 * Double(low - high) / curve)) }
        }
        // The patch's gradients: the way it is known best, and how well the other.
        var (jxx, jxy, jyy) = (0.0, 0.0, 0.0)
        for v in 1..<(n - 1) {
            for u in 1..<(n - 1) {
                let gx = Double(t[v * n + u + 1] - t[v * n + u - 1]), gy = Double(t[(v + 1) * n + u] - t[(v - 1) * n + u])
                jxx += gx * gx
                jxy += gx * gy
                jyy += gy * gy
            }
        }
        let trace = jxx + jyy, det = jxx * jyy - jxy * jxy
        let gap = max(0, trace * trace / 4 - det).squareRoot()
        let (l1, l2) = (trace / 2 + gap, max(0, trace / 2 - gap))
        var axis = (x: 1.0, y: 0.0)
        if abs(jxy) > 1e-12 * max(trace, 1e-30) {
            let (ex, ey) = (l1 - jyy, jxy)
            let length = (ex * ex + ey * ey).squareRoot()
            if length > 0 { axis = (ex / length, ey / length) }
        } else if jyy > jxx {
            axis = (0, 1)
        }
        let across = l1 > 0 ? min(1, l2 / (0.1 * l1)) : 0
        return Found(a: a, b: b, x: x, y: y, dx: (Double(best.1 * step + top.1) + sx) / scale, dy: (Double(best.2 * step + top.2) + sy) / scale,
                     scale: scale, worth: worth, axis: axis, across: across)
    }

    // MARK: Fitting

    /// What one place asks of one frame's warp: at (x, y) of the frame, that much more displacement, known along
    /// `axis` as surely as `along` and across it as `across`.
    struct Pull {
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        var axis: (x: Double, y: Double)
        var along: Double
        var across: Double
    }

    /// Each frame's warp moved by what the places it has along the seams ask: the two frames of a place meet half
    /// way.
    static func fit(_ frames: inout [Frame], _ found: [Found], plan: Plan, options: Options) {
        let middle = Adjust.M3(plan.middle)
        func direction(_ x: Double, _ y: Double) -> (Double, Double, Double)? {
            plan.projection.direction((x + 0.5 - plan.origin.x) / plan.focal, (y + 0.5 - plan.origin.y) / plan.focal).map { middle.back($0) }
        }
        var pulls = [[Pull]](repeating: [], count: frames.count)
        for f in found {
            // At the picture's (x, y) + d / 2, `a` is to show what it has at (x, y), and `b` what it has at (x, y) + d.
            let (hx, hy) = (f.x + f.dx / 2, f.y + f.dy / 2)
            for (i, sx, sy) in [(f.a, f.x, f.y), (f.b, f.x + f.dx, f.y + f.dy)] {
                let v = frames[i]
                guard let dh = direction(hx, hy), let ds = direction(sx, sy), let qh = v.project(dh), let qs = v.project(ds),
                      // Where a pinhole draws the half-way place: a warp is read there.
                      let from = Frame.seen(dh, from: v.stand),
                      let p = Frame.drawn(v.rotation.apply(from), camera: v.camera, lens: v.distortion) else { continue }
                // The way it is known best, in the frame's own pixels.
                var axis = f.axis
                if let de = direction(hx + 4 * f.axis.x, hy + 4 * f.axis.y), let qe = v.project(de) {
                    let (ex, ey) = (qe.0 - qh.0, qe.1 - qh.1)
                    let length = (ex * ex + ey * ey).squareRoot()
                    if length > 1e-9 { axis = (ex / length, ey / length) }
                }
                pulls[i].append(Pull(x: p.0, y: p.1, dx: qh.0 - qs.0, dy: qh.1 - qs.1, axis: axis, along: f.worth, across: f.worth * f.across))
            }
        }
        let n = options.nodes
        var fitted = [Warp?](repeating: nil, count: frames.count)
        fitted.withUnsafeMutableBufferPointer { out in
            Parallel.each(frames.count) { i in
                let v = frames[i]
                let (w, h) = (Double(v.picture.width), Double(v.picture.height))
                guard let more = grid(pulls[i], side: n, width: w, height: h, options: options) else { return }
                // What the frame's warp is now, on this grid, and what the places add.
                var dx = more.0, dy = more.1
                if let old = v.warp {
                    for row in 0..<n {
                        for column in 0..<n {
                            let d = old.at(Double(column) / Double(n - 1) * w - 0.5, Double(row) / Double(n - 1) * h - 0.5)
                            dx[row * n + column] += d.0
                            dy[row * n + column] += d.1
                        }
                    }
                }
                for k in 0..<(n * n) {
                    let d = (dx[k] * dx[k] + dy[k] * dy[k]).squareRoot()
                    if d > options.cap { (dx[k], dy[k]) = (dx[k] * options.cap / d, dy[k] * options.cap / d) }
                }
                out[i] = Warp(width: w, height: h, dx: dx.map { Float($0) }, dy: dy.map { Float($0) })
            }
        }
        for i in frames.indices { if let w = fitted[i] { frames[i].warp = w } }
    }

    /// A grid of `n` × `n` displacements as smooth as its pulls allow: a membrane, held a little to nothing, solved
    /// by conjugate gradients (Hestenes and Stiefel, 1952), five times over with the pulls far off the fit counting
    /// less (Cauchy's weight, `off` pixels its scale: a place that asks for something else altogether, a thing that
    /// moved or a patch found where it is not, is all but left out). Nil for too few pulls to say anything.
    static func grid(_ pulls: [Pull], side n: Int, width w: Double, height h: Double, options: Options) -> ([Double], [Double])? {
        guard pulls.count >= 8 else { return nil }
        var worth = 0.0
        for s in pulls { worth += (s.along + s.across) / 2 }
        guard worth >= 4 else { return nil }
        let count = n * n, size = 2 * count
        let (smooth, hold, off2) = (options.smooth, options.hold, options.off * options.off)
        let corners: [(Int, (Double, Double, Double, Double))] = pulls.map { s in
            let (u0, v0, fu, fv) = Warp.around(s.x, s.y, width: w, height: h, side: n)
            return (v0 * n + u0, ((1 - fu) * (1 - fv), fu * (1 - fv), (1 - fu) * fv, fu * fv))
        }
        var weights = [Double](repeating: 1, count: pulls.count)
        var g = [Double](repeating: 0, count: size)
        /// What a pull's four points have of `x`, and what it gives back to them of (fx, fy).
        func read(_ k: Int, _ x: [Double]) -> (Double, Double) {
            let (i, share) = corners[k]
            return (share.0 * x[i] + share.1 * x[i + 1] + share.2 * x[i + n] + share.3 * x[i + n + 1],
                    share.0 * x[count + i] + share.1 * x[count + i + 1] + share.2 * x[count + i + n] + share.3 * x[count + i + n + 1])
        }
        func give(_ k: Int, _ fx: Double, _ fy: Double, to out: inout [Double]) {
            let (i, share) = corners[k]
            out[i] += share.0 * fx; out[i + 1] += share.1 * fx; out[i + n] += share.2 * fx; out[i + n + 1] += share.3 * fx
            out[count + i] += share.0 * fy; out[count + i + 1] += share.1 * fy
            out[count + i + n] += share.2 * fy; out[count + i + n + 1] += share.3 * fy
        }
        /// (ex, ey) weighed as pull `k` is known: along its axis and across it.
        func weighed(_ k: Int, _ ex: Double, _ ey: Double) -> (Double, Double) {
            let s = pulls[k]
            let (ea, ec) = (ex * s.axis.x + ey * s.axis.y, ey * s.axis.x - ex * s.axis.y)
            let (fa, fc) = (weights[k] * s.along * ea, weights[k] * s.across * ec)
            return (fa * s.axis.x - fc * s.axis.y, fa * s.axis.y + fc * s.axis.x)
        }
        func apply(_ x: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: size)
            for k in pulls.indices {
                let e = read(k, x)
                let f = weighed(k, e.0, e.1)
                give(k, f.0, f.1, to: &out)
            }
            for part in [0, count] {
                for v in 0..<n {
                    for u in 0..<n {
                        let i = part + v * n + u
                        out[i] += hold * x[i]
                        if u + 1 < n { let d = smooth * (x[i] - x[i + 1]); out[i] += d; out[i + 1] -= d }
                        if v + 1 < n { let d = smooth * (x[i] - x[i + n]); out[i] += d; out[i + n] -= d }
                    }
                }
            }
            return out
        }
        func dot(_ p: [Double], _ q: [Double]) -> Double {
            var sum = 0.0
            for k in 0..<size { sum += p[k] * q[k] }
            return sum
        }
        for _ in 0..<5 {
            var b = [Double](repeating: 0, count: size)
            for k in pulls.indices {
                let f = weighed(k, pulls[k].dx, pulls[k].dy)
                give(k, f.0, f.1, to: &b)
            }
            // Conjugate gradients, from where the grid stands.
            let ag = apply(g)
            var r = [Double](repeating: 0, count: size)
            for k in 0..<size { r[k] = b[k] - ag[k] }
            var p = r
            var rr = dot(r, r)
            let stop = 1e-10 * max(dot(b, b), 1e-30)
            for _ in 0..<400 {
                guard rr > stop else { break }
                let ap = apply(p)
                let pap = dot(p, ap)
                guard pap > 0 else { break }
                let alpha = rr / pap
                for k in 0..<size { g[k] += alpha * p[k]; r[k] -= alpha * ap[k] }
                let next = dot(r, r)
                let beta = next / rr
                rr = next
                for k in 0..<size { p[k] = r[k] + beta * p[k] }
            }
            for k in pulls.indices {
                let s = pulls[k]
                let at = read(k, g)
                let (ex, ey) = (at.0 - s.dx, at.1 - s.dy)
                let (ea, ec) = (ex * s.axis.x + ey * s.axis.y, ey * s.axis.x - ex * s.axis.y)
                let e = (s.along * ea * ea + s.across * ec * ec).squareRoot()
                weights[k] = off2 / (off2 + e * e)
            }
        }
        return (Array(g[..<count]), Array(g[count...]))
    }
}
