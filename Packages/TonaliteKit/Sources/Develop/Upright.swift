// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Upright: straighten and keystone from the photo's own lines (Tonalité's crates/color/src/upright.rs; its DESIGN.md
// §15, "Upright").
//
// Lines are found as the line-segment detector finds them (Grompone von Gioi, Jakubowicz, Morel and Randall, "LSD: a
// fast line segment detector with a false detection control", PAMI 2010 — from the paper; its reference code is AGPL
// and nothing of it is used): pixels whose gradient points the same way, grown into regions, each region's line its
// principal axis. Segments within `nearVertical` of vertical are the picture's verticals, within `nearHorizontal` of
// horizontal its horizontals. A photo's near-vertical edges are not all verticals — fur, hair, a car's flank — but
// the true ones share a vanishing point, which the camera's tilt put there: each family's vanishing point is found by
// RANSAC (Fischler and Bolles, 1981) over pairs of its segments, scored by the length of the segments that point at
// it within `consensus`, and only those are solved for.
//
// The correction is the editor's own geometry — a virtual camera turned about its centre (`Geometry`, K·R·K⁻¹), then
// straightened — so the result is ordinary sliders the person can carry on adjusting. The sliders are solved for
// numerically, through the geometry's own map, so the answer is whatever makes the mapped lines vertical (and
// horizontal) in the picture that is actually shown: Level is Straighten alone; Vertical adds Vertical, so converging
// verticals are made parallel; Full adds Horizontal, so the horizontals are level too. The virtual camera's focal
// length is fixed (`Geometry.focalDiagonals`); the real lens's, when the photo says it, sets Aspect.

import ColorScience
import Foundation

/// A segment in picture coordinates (0…1 of width and height).
public struct Segment: Sendable, Equatable {
    public var a: SIMD2<Double>
    public var b: SIMD2<Double>

    public init(a: SIMD2<Double>, b: SIMD2<Double>) {
        self.a = a
        self.b = b
    }
}

public enum Upright {
    public enum Mode: String, Sendable, CaseIterable {
        case level, vertical, full
    }

    /// How far from vertical, and from horizontal, a segment may lean and still be taken for one, degrees.
    public static let nearVertical = 20.0
    public static let nearHorizontal = 15.0
    /// The shortest segment counted, as a share of the picture's diagonal.
    public static let shortest = 0.03
    /// How far a segment may point from a vanishing point and still be one of its lines, degrees.
    public static let consensusDegrees = 1.0
    /// The least a vanishing point needs: this many segments, and this share of the family's length.
    public static let leastLines = 3
    public static let leastShare = 0.25

    /// Line segments in a luminance image (`w × h`, linear or log, any scale), by gradient-orientation region
    /// growing.
    public static func segments(_ lum: [Float], width w: Int, height h: Int) -> [Segment] {
        // Work at most 800 across: segments are long, and noise at full size only fragments them.
        let k = max(1, (max(w, h) + 799) / 800)
        let (sw, sh) = (w / k, h / k)
        if sw < 8 || sh < 8 { return [] }
        var img = [Float](repeating: 0, count: sw * sh)
        for i in 0..<sw * sh {
            let (x, y) = (i % sw * k, i / sw * k)
            var s: Float = 0
            for yy in y..<y + k { for xx in x..<x + k { s += max(lum[yy * w + xx], 0) } }
            img[i] = log2(s / Float(k * k) + 1e-4)
        }
        // Gradients by 2 × 2 differences (LSD's choice: the least spatial spread).
        var mag = [Float](repeating: 0, count: sw * sh)
        var ang = [Float](repeating: 0, count: sw * sh)
        for y in 0..<sh - 1 {
            for x in 0..<sw - 1 {
                let (a, b, c, d) = (img[y * sw + x], img[y * sw + x + 1], img[(y + 1) * sw + x], img[(y + 1) * sw + x + 1])
                let gx = (b + d - a - c) / 2, gy = (c + d - a - b) / 2
                mag[y * sw + x] = (gx * gx + gy * gy).squareRoot()
                // The level line's direction: across the gradient.
                ang[y * sw + x] = atan2(gx, -gy)
            }
        }
        // Only gradients that stand out: LSD's ρ, a quantisation-noise floor, here a fixed share of a stop.
        let rho: Float = 0.08
        let tau = Float(22.5 * Double.pi / 180)
        let order = (0..<sw * sh).filter { mag[$0] > rho }.sorted { mag[$0] > mag[$1] }
        var used = [Bool](repeating: false, count: sw * sh)
        let shortestLength = shortest * Double(sw * sw + sh * sh).squareRoot()
        var out: [Segment] = []
        func diff(_ a: Float, _ b: Float) -> Float {
            // Angles of lines, so modulo π.
            let pi = Float.pi
            var d = (a - b).truncatingRemainder(dividingBy: pi)
            if d < 0 { d += pi }
            return min(d, pi - d)
        }
        for seed in order where !used[seed] {
            var region = [seed]
            used[seed] = true
            // The region's angle as the mean of doubled angles, so opposite directions agree.
            var s2x = Double(cos(2 * ang[seed])), s2y = Double(sin(2 * ang[seed]))
            var head = 0
            while head < region.count {
                let p = region[head]
                head += 1
                let (px, py) = (p % sw, p / sw)
                let theta = Float(atan2(s2y, s2x) / 2)
                for (dx, dy) in [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)] {
                    let (nx, ny) = (px + dx, py + dy)
                    if nx < 0 || ny < 0 || nx >= sw || ny >= sh { continue }
                    let q = ny * sw + nx
                    if used[q] || mag[q] <= rho || diff(ang[q], theta) > tau { continue }
                    used[q] = true
                    region.append(q)
                    s2x += Double(cos(2 * ang[q]))
                    s2y += Double(sin(2 * ang[q]))
                }
            }
            if region.count < 10 { continue }
            // Principal axis, weighted by gradient.
            var wsum = 0.0, mx = 0.0, my = 0.0
            for p in region {
                let m = Double(mag[p])
                wsum += m
                mx += m * Double(p % sw)
                my += m * Double(p / sw)
            }
            mx /= wsum
            my /= wsum
            var cxx = 0.0, cxy = 0.0, cyy = 0.0
            for p in region {
                let m = Double(mag[p])
                let (dx, dy) = (Double(p % sw) - mx, Double(p / sw) - my)
                cxx += m * dx * dx
                cxy += m * dx * dy
                cyy += m * dy * dy
            }
            let t = 0.5 * atan2(2 * cxy, cxx - cyy)
            let (ux, uy) = (cos(t), sin(t))
            var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude, spread = 0.0
            for p in region {
                let (dx, dy) = (Double(p % sw) - mx, Double(p / sw) - my)
                let along = dx * ux + dy * uy
                lo = min(lo, along)
                hi = max(hi, along)
                let across = dx * uy - dy * ux
                spread += Double(mag[p]) * across * across
            }
            let width = (spread / wsum).squareRoot()
            if hi - lo < shortestLength || width > 1.5 { continue }
            func at(_ s: Double) -> SIMD2<Double> {
                SIMD2((mx + s * ux + 0.5) * Double(k) / Double(w), (my + s * uy + 0.5) * Double(k) / Double(h))
            }
            out.append(Segment(a: at(lo), b: at(hi)))
        }
        return out
    }

    /// A segment's direction in the isotropic frame (picture heights), and its length there.
    static func direction(_ s: Segment, _ aspect: Double) -> (SIMD2<Double>, Double) {
        let d = SIMD2((s.b.x - s.a.x) * aspect, s.b.y - s.a.y)
        let len = (d.x * d.x + d.y * d.y).squareRoot()
        return (d / len, len)
    }

    /// The segments near vertical and near horizontal in the picture, as they are.
    public static func families(_ segs: [Segment], aspect: Double) -> (verticals: [Segment], horizontals: [Segment]) {
        var v: [Segment] = [], h: [Segment] = []
        for s in segs {
            let (d, _) = direction(s, aspect)
            let lean = asin(min(1, abs(d.x))) * 180 / .pi
            if lean <= nearVertical { v.append(s) } else if 90 - lean <= nearHorizontal { h.append(s) }
        }
        return (v, h)
    }

    /// The segments of one family that share its strongest vanishing point: RANSAC over pairs, each pair's lines
    /// meeting at a candidate (in the isotropic frame, homogeneous, so parallel lines meet at infinity), a segment
    /// its line if it points at the candidate within `consensusDegrees`, the candidate scored by its lines' total
    /// length. Empty when no candidate gathers `leastLines` and `leastShare` of the family's length.
    public static func consensus(_ family: [Segment], aspect: Double) -> [Segment] {
        func iso(_ p: SIMD2<Double>) -> SIMD3<Double> { SIMD3((p.x - 0.5) * aspect, p.y - 0.5, 1) }
        func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        let lines = family.map { cross(iso($0.a), iso($0.b)) }
        func length(_ s: Segment) -> Double { direction(s, aspect).1 }
        let total = family.reduce(0.0) { $0 + length($1) }
        let tolerance = sin(consensusDegrees * .pi / 180)
        // Does segment `s` point at the homogeneous point `v`?
        func agrees(_ s: Segment, _ v: SIMD3<Double>) -> Bool {
            let (a, b) = (iso(s.a), iso(s.b))
            let m = SIMD2((a.x + b.x) / 2, (a.y + b.y) / 2)
            let d = SIMD2(b.x - a.x, b.y - a.y)
            // The direction from the midpoint to v (a direction itself when v is at infinity).
            let t = abs(v.z) < 1e-12 ? SIMD2(v.x, v.y) : SIMD2(v.x / v.z - m.x, v.y / v.z - m.y)
            let ld = (d.x * d.x + d.y * d.y).squareRoot(), lt = (t.x * t.x + t.y * t.y).squareRoot()
            return lt > 1e-12 && abs((d.x * t.y - d.y * t.x) / (ld * lt)) < tolerance
        }
        let n = family.count
        var best: (score: Double, inliers: [Int]) = (0, [])
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func pick() -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(max(n, 1)))
        }
        if n >= 2 {
            for _ in 0..<min(n * n, 2000) {
                let (i, j) = (pick(), pick())
                if i == j { continue }
                let v = cross(lines[i], lines[j])
                if abs(v.x) < 1e-15 && abs(v.y) < 1e-15 && abs(v.z) < 1e-15 { continue }
                let inliers = (0..<n).filter { agrees(family[$0], v) }
                let score = inliers.reduce(0.0) { $0 + length(family[$1]) }
                if score > best.score { best = (score, inliers) }
            }
        }
        if best.inliers.count < leastLines || best.score < leastShare * total { return [] }
        return best.inliers.map { family[$0] }
    }

    /// Each segment's angle from where it should be — vertical or horizontal — once mapped through `g`, weighted by
    /// its length in the picture: the cost the solve minimises (sum of squared sines, so the long ones count).
    static func cost(_ g: Geometry, _ aspect: Double, _ verticals: [Segment], _ horizontals: [Segment]) -> Double {
        // Picture → plane, isotropic.
        let toPlane = g.planeToPicture(aspect).inverse
        let iso = Geometry.toIso(aspect)
        func through(_ p: SIMD2<Double>) -> SIMD2<Double> { Geometry.map(toPlane, Geometry.map(iso, p)) }
        // Weighted by the segment's length in the picture, which the sliders don't change: weighting by the mapped
        // length would let the solve lower the cost by shrinking lines, which keystone does.
        func off(_ s: Segment, vertical: Bool) -> Double {
            let (a, b) = (through(s.a), through(s.b))
            let d = b - a
            let len = max((d.x * d.x + d.y * d.y).squareRoot(), 1e-12)
            let sine = vertical ? d.x / len : d.y / len
            return direction(s, aspect).1 * sine * sine
        }
        return verticals.reduce(0.0) { $0 + off($1, vertical: true) } + horizontals.reduce(0.0) { $0 + off($1, vertical: false) }
    }

    /// Nelder–Mead over a few of the geometry's sliders, from where they are.
    static func minimise(_ f: ([Double]) -> Double, start: [Double], step: Double) -> [Double] {
        let n = start.count
        var pts: [[Double]] = [start]
        for i in 0..<n {
            var p = start
            p[i] += step
            pts.append(p)
        }
        var vals = pts.map(f)
        for _ in 0..<400 * n {
            let idx = (0...n).sorted { vals[$0] < vals[$1] }
            pts = idx.map { pts[$0] }
            vals = idx.map { vals[$0] }
            if abs(vals[n] - vals[0]) < 1e-14 { break }
            let centroid = (0..<n).map { j in pts[..<n].reduce(0.0) { $0 + $1[j] } / Double(n) }
            func along(_ t: Double) -> [Double] { (0..<n).map { j in centroid[j] + t * (pts[n][j] - centroid[j]) } }
            let r = along(-1)
            let fr = f(r)
            if fr < vals[0] {
                let e = along(-2)
                let fe = f(e)
                (pts[n], vals[n]) = fe < fr ? (e, fe) : (r, fr)
            } else if fr < vals[n - 1] {
                (pts[n], vals[n]) = (r, fr)
            } else {
                let c = along(0.5)
                let fc = f(c)
                if fc < vals[n] {
                    (pts[n], vals[n]) = (c, fc)
                } else {
                    for i in 1...n {
                        pts[i] = (0..<n).map { j in pts[0][j] + 0.5 * (pts[i][j] - pts[0][j]) }
                        vals[i] = f(pts[i])
                    }
                }
            }
        }
        let best = (0...n).min { vals[$0] < vals[$1] }!
        return pts[best]
    }

    /// Aspect that makes the virtual camera's correction the shape the real lens's would be, for the vertical tilt
    /// the solve chose: with the real focal length `focal` (picture diagonals), find the tilt that sends the same
    /// vanishing point to infinity, and compare the two corrections' vertical-to-horizontal scale at the centre.
    /// Nil when the photo doesn't give its focal length.
    static func aspect(for g: Geometry, focal: Double?) -> Double? {
        guard let focal else { return nil }
        if g.vertical == 0 { return 0 }
        let virt = Geometry.focalDiagonals
        let tilt = (min(max(g.vertical, -100), 100) / 100 * Geometry.maxTiltDegrees) * .pi / 180
        // A vertical's vanishing point lies at y = f·cot(tilt) from the centre (in diagonals) for the virtual
        // camera; the real camera, seeing the same point, was tilted by atan(f_real / y).
        let y = virt / tan(tilt)
        let real = atan(focal / y)
        // A rotation homography about the horizontal axis scales the centre by 1 / cos²(tilt) vertically and
        // 1 / cos(tilt) across, so its vertical-over-horizontal stretch there is 1 / cos(tilt). The real camera's
        // correction stretches by 1 / cos(real), the virtual one's by 1 / cos(tilt): Aspect (the output's height
        // scaled by 2^(aspect·aspectStops)) makes up the difference.
        let ratio = cos(tilt) / cos(real)
        return min(max(log2(ratio) / Geometry.aspectStops * 100, -100), 100)
    }

    /// Upright `g` from the segments found in the picture (`aspect` is its width ÷ height): the sliders `mode` asks
    /// for solved so the lines stand true, the rest of `g` kept, the crop refitted. `focal` is the lens's focal
    /// length in picture diagonals, when known, for Aspect. Nil when the picture hasn't the lines the mode needs.
    public static func solve(_ g: Geometry, aspect: Double, segments segs: [Segment], mode: Mode, focal: Double?) -> Geometry? {
        let (allVerticals, allHorizontals) = families(segs, aspect: aspect)
        let needH = mode == .full
        let verticals = consensus(allVerticals, aspect: aspect)
        let horizontals = needH ? consensus(allHorizontals, aspect: aspect) : []
        if verticals.count < (mode == .level ? 1 : 2) || (needH && horizontals.count < 2) { return nil }
        var base = g
        base.angle = 0
        base.vertical = 0
        base.horizontal = 0
        base.aspect = 0
        func with(_ p: [Double]) -> Geometry {
            var t = base
            t.angle = p[0]
            if mode != .level { t.vertical = p[1] }
            if needH { t.horizontal = p[2] }
            return t
        }
        // Out of range is out of the slider: a steep penalty.
        func f(_ p: [Double]) -> Double {
            let over = max(abs(p[0]) - Geometry.maxAngleDegrees, 0) + p.dropFirst().reduce(0.0) { $0 + max(abs($1) - 100, 0) }
            return cost(with(p), aspect, verticals, horizontals) + over * over
        }
        let n = switch mode { case .level: 1; case .vertical: 2; case .full: 3 }
        var p = minimise(f, start: [Double](repeating: 0, count: n), step: 5)
        // Again from there, smaller: Nelder–Mead settles faster than it converges.
        p = minimise(f, start: p, step: 0.5)
        var out = with(p)
        if mode != .level, let a = Self.aspect(for: out, focal: focal) { out.aspect = a }
        out.angle = (out.angle * 100).rounded() / 100
        out.vertical = (out.vertical * 10).rounded() / 10
        out.horizontal = (out.horizontal * 10).rounded() / 10
        out.aspect = out.aspect.rounded()
        return out.fitted(from: g, aspect)
    }
}
