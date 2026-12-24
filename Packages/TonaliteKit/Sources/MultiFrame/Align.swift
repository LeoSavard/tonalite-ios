// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Aligning two frames: which point of one is which point of the other, as a homography (tonality-editor,
// crates/merge/src/align.rs, the owner's Apache-2.0 work, translated). The shared first step of the HDR merge
// (handheld brackets) and the focus stack (docs/MERGES.md).
//
// As the server's, written from the papers: FAST corners (Rosten and Drummond, ECCV 2006) scored and spread over a
// grid, oriented by intensity centroid and described by steered BRIEF (Calonder et al., ECCV 2010; Rublee et al.,
// "ORB", ICCV 2011, with BRIEF's own Gaussian sampling pattern, drawn from a fixed seed), matched by Hamming
// distance with Lowe's ratio test and a cross-check, and a homography by RANSAC over the normalised four-point DLT
// (Hartley and Zisserman), refined by least squares on its inliers.
//
// Everything runs on log luminance: a bracket's exposure difference is then a constant offset, which FAST's
// differences and BRIEF's comparisons ignore by construction. Plain Swift, tested on Linux.

import Foundation
import Still

/// A single-channel image, row-major.
public struct Grey: Sendable {
    public let w: Int
    public let h: Int
    public var data: [Float]

    public init(w: Int, h: Int, data: [Float]) {
        precondition(data.count == w * h, "one value a pixel")
        (self.w, self.h, self.data) = (w, h, data)
    }

    /// The picture with nothing above `top`.
    func under(_ top: Float) -> Grey { Grey(w: w, h: h, data: data.map { min($0, top) }) }

    /// The value at (x, y), the edges repeated.
    @inline(__always)
    public func at(_ x: Int, _ y: Int) -> Float {
        data[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)]
    }

    /// The floor of `logLuminance`: 12 stops under 1.
    public static let floor: Float = 1.0 / 4096

    /// Log₂ of linear luminance, floored 12 stops under 1: what the features are found on.
    public static func logLuminance(w: Int, h: Int, linear: [Float]) -> Grey {
        Grey(w: w, h: h, data: linear.map { log2($0 > floor ? $0 : floor) })
    }

    /// Half the size: each value the mean of four (of log luminance: their geometric mean).
    public func halved() -> Grey {
        let (w2, h2) = (w / 2, h / 2)
        var out = [Float](repeating: 0, count: w2 * h2)
        for y in 0..<h2 {
            for x in 0..<w2 {
                let i = 2 * y * w + 2 * x
                let top: Float = data[i] + data[i + 1]
                let bottom: Float = data[i + w] + data[i + w + 1]
                out[y * w2 + x] = (top + bottom) / 4
            }
        }
        return Grey(w: w2, h: h2, data: out)
    }

    /// A box mean of radius `r` each way, the edges cut short.
    func blurred(_ r: Int) -> Grey {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        let (w, h) = (w, h)
        data.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                Parallel.each(h) { y in
                    for x in 0..<w {
                        let a = max(x - r, 0), b = min(x + r, w - 1)
                        var sum: Float = 0
                        for i in a...b { sum += s[y * w + i] }
                        t[y * w + x] = sum / Float(b - a + 1)
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                Parallel.each(h) { y in
                    let a = max(y - r, 0), b = min(y + r, h - 1)
                    for x in 0..<w {
                        var sum: Float = 0
                        for j in a...b { sum += t[j * w + x] }
                        o[y * w + x] = sum / Float(b - a + 1)
                    }
                }
            }
        }
        return Grey(w: w, h: h, data: out)
    }
}

/// A feature: where it is, its orientation, its descriptor.
public struct Feature: Sendable {
    public var x: Float
    public var y: Float
    public var angle: Float
    /// 256 bits: BRIEF's comparisons.
    public var desc: (UInt64, UInt64, UInt64, UInt64)
}

/// A 3 × 3 homography, row-major, mapping a point of one frame to the other (the server's `H`).
public struct Homography: Sendable, Equatable {
    /// Row-major, held in place (no array to reach through for every pixel).
    var t: (Double, Double, Double, Double, Double, Double, Double, Double, Double)

    /// Row-major: `m[3 * row + column]`.
    public var m: [Double] { [t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7, t.8] }

    public init(_ m: [Double]) {
        precondition(m.count == 9, "a 3 × 3 matrix")
        t = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
    }

    public init(rows: [[Double]]) { self.init(rows.flatMap { $0 }) }

    public static let identity = Homography([1, 0, 0, 0, 1, 0, 0, 0, 1])

    /// How far beyond a frame's last pixel a point may fall, in pixels, and still be that pixel: what the
    /// arithmetic of a homography that should land on it can be out by.
    static let edge = 1e-3

    public static func == (a: Homography, b: Homography) -> Bool { a.m == b.m }

    public subscript(row: Int, column: Int) -> Double { m[3 * row + column] }

    /// Where the point (x, y) of the first frame lies in the second.
    @inline(__always)
    public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let w = t.6 * x + t.7 * y + t.8
        return ((t.0 * x + t.1 * y + t.2) / w, (t.3 * x + t.4 * y + t.5) / w)
    }

    public func apply(_ p: [Double]) -> [Double] {
        let q = apply(p[0], p[1])
        return [q.x, q.y]
    }

    /// `a` after `b`: a point through `b`, then through `a`.
    public static func * (a: Homography, b: Homography) -> Homography {
        let (x, y) = (a.m, b.m)
        var out = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { out[3 * i + j] = x[3 * i] * y[j] + x[3 * i + 1] * y[3 + j] + x[3 * i + 2] * y[6 + j] } }
        return Homography(out)
    }

    public var inverse: Homography? {
        let m = m
        let det = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
        if abs(det) < 1e-15 { return nil }
        func c(_ r0: Int, _ c0: Int, _ r1: Int, _ c1: Int) -> Double { m[3 * r0 + c0] * m[3 * r1 + c1] - m[3 * r0 + c1] * m[3 * r1 + c0] }
        return Homography([
            c(1, 1, 2, 2) / det, -c(0, 1, 2, 2) / det, c(0, 1, 1, 2) / det,
            -c(1, 0, 2, 2) / det, c(0, 0, 2, 2) / det, -c(0, 0, 1, 2) / det,
            c(1, 0, 2, 1) / det, -c(0, 0, 2, 1) / det, c(0, 0, 1, 1) / det,
        ])
    }

    /// The scale it amounts to: the square root of its upper 2 × 2's determinant.
    public var scale: Double { abs(t.0 * t.4 - t.1 * t.3).squareRoot() }

    /// A homography found between two pictures reduced from their frames, carried to the frames themselves: `self`
    /// maps a pixel of the first picture (0 its first pixel's centre) to the second's; the first frame's pixels are
    /// `from` times finer than its picture's and the second's `to` times (the server's `to_full`, which conjugates
    /// by the scale with pixel centres at +0.5, and takes one scale for both).
    public func carried(from: Double, to: Double) -> Homography {
        // A frame that did not move against another its size: the same pixels, to the last (the products below
        // would put its last column a hair outside).
        if self == .identity, from == to { return .identity }
        let up = Homography([to, 0, 0.5 * to - 0.5, 0, to, 0.5 * to - 0.5, 0, 0, 1])
        let down = Homography([1 / from, 0, (0.5 - 0.5 * from) / from, 0, 1 / from, (0.5 - 0.5 * from) / from, 0, 0, 1])
        return up * self * down
    }

    /// The same map between pixel centres counted from the corner (a pixel's centre at +0.5), which `HDR.Accum`
    /// applies, from one between pixel indices (0 the first pixel's centre), which the features give.
    public var betweenCentres: Homography {
        Homography([1, 0, 0.5, 0, 1, 0.5, 0, 0, 1]) * self * Homography([1, 0, -0.5, 0, 1, -0.5, 0, 0, 1])
    }
}

/// What an alignment found.
public struct Alignment: Sendable {
    /// From the first frame to the second.
    public var h: Homography
    public var matches: Int
    public var inliers: Int
    /// The inliers' root-mean-square reprojection error, in pixels of the second frame.
    public var rms: Double
}

public enum Align {
    /// The Bresenham circle of radius 3 FAST tests, clockwise from the top.
    static let circle: [(Int, Int)] = [
        (0, -3), (1, -3), (2, -2), (3, -1), (3, 0), (3, 1), (2, 2), (1, 3),
        (0, 3), (-1, 3), (-2, 2), (-3, 1), (-3, 0), (-3, -1), (-2, -2), (-1, -3),
    ]

    static let patch = 15

    /// FAST-9 at `(x, y)` with threshold `t`: the corner's score (sum of the arc's excess over `t`), or 0.
    @inline(__always)
    static func fast(_ img: UnsafeBufferPointer<Float>, _ w: Int, _ x: Int, _ y: Int, _ t: Float,
                     _ offsets: UnsafeBufferPointer<Int>) -> Float {
        // Inside the margin every tap is in the picture: no clamping needed.
        let at = y * w + x
        let p = img[at]
        var best: Float = 0
        var sign: Float = 1
        for _ in 0..<2 {
            var run = 0
            var score: Float = 0
            // Twice round, so a run can wrap.
            for k in 0..<32 {
                let d = sign * (img[at + offsets[k & 15]] - p) - t
                if d > 0 {
                    run += 1
                    score += d
                    if run >= 9 { best = max(best, score) }
                } else {
                    run = 0
                    score = 0
                }
            }
            sign = -1
        }
        return best
    }

    /// BRIEF's sampling pattern: 256 pairs from an isotropic Gaussian of σ = patch/5 (Calonder et al., G II),
    /// clipped to the patch, from a fixed seed so every run describes alike. Four numbers a pair: the first point's
    /// x and y, then the second's.
    static let pattern: [Float] = {
        var s: UInt64 = 0x2545_F491_4F6C_DD1D
        func u() -> Double {
            s ^= s >> 12
            s ^= s << 25
            s ^= s >> 27
            return (Double((s &* 0x2545_F491_4F6C_DD1D) >> 11) + 0.5) / Double(UInt64(1) << 53)
        }
        let sigma = Double(2 * patch + 1) / 5
        func g() -> Float {
            let a = u(), b = u()
            let v = (-2 * log(a)).squareRoot() * cos(2 * Double.pi * b) * sigma
            return Float(min(max(v, -(Double(patch) - 1)), Double(patch) - 1))
        }
        var out: [Float] = []
        out.reserveCapacity(256 * 4)
        for _ in 0..<(256 * 4) { out.append(g()) }
        return out
    }()

    /// Up to `max` features of `img` (log luminance), spread over a grid so one textured corner can't take them all.
    public static func features(_ img: Grey, max: Int) -> [Feature] {
        let smooth = img.blurred(2)
        let t: Float = 0.15  // a 10 % step in light
        let margin = patch + 4
        let (w, h) = (img.w, img.h)
        if w <= 2 * margin || h <= 2 * margin { return [] }
        var scores = [Float](repeating: 0, count: w * h)
        let offsets = circle.map { $0.1 * w + $0.0 }
        smooth.data.withUnsafeBufferPointer { sm in
            scores.withUnsafeMutableBufferPointer { out in
                offsets.withUnsafeBufferPointer { offsets in
                    Parallel.each(h - 2 * margin) { r in
                        let y = r + margin
                        for x in margin..<(w - margin) { out[y * w + x] = fast(sm, w, x, y, t, offsets) }
                    }
                }
            }
        }
        // Local maxima over 5 × 5, by grid cell.
        let cell = Swift.max(Swift.max(w, h) / 24, 16)
        let (cw, ch) = ((w + cell - 1) / cell, (h + cell - 1) / cell)
        var cells = [[(Float, Int, Int)]](repeating: [], count: cw * ch)
        scores.withUnsafeBufferPointer { score in
            for y in margin..<(h - margin) {
                for x in margin..<(w - margin) {
                    let s = score[y * w + x]
                    if s <= 0 { continue }
                    var peak = true
                    search: for dy in -2...2 {
                        for dx in -2...2 where !(dx == 0 && dy == 0) {
                            let o = score[(y + dy) * w + x + dx]
                            // An equal neighbour gives way if it comes later in reading order.
                            if !(o < s || (o == s && (dy > 0 || (dy == 0 && dx > 0)))) {
                                peak = false
                                break search
                            }
                        }
                    }
                    if peak { cells[(y / cell) * cw + x / cell].append((s, x, y)) }
                }
            }
        }
        let perCell = Swift.max(max / cells.count, 2)
        var picked: [(Float, Int, Int)] = []
        for var c in cells {
            // Strongest first, those of one strength in reading order (the server's sort keeps their order).
            c.sort { $0.0 != $1.0 ? $0.0 > $1.0 : ($0.2, $0.1) < ($1.2, $1.1) }
            picked.append(contentsOf: c.prefix(perCell))
        }
        let order = picked.indices.sorted { picked[$0].0 != picked[$1].0 ? picked[$0].0 > picked[$1].0 : $0 < $1 }
        let chosen = order.prefix(max).map { picked[$0] }
        var out = [Feature](repeating: Feature(x: 0, y: 0, angle: 0, desc: (0, 0, 0, 0)), count: chosen.count)
        let pat = pattern
        smooth.data.withUnsafeBufferPointer { sm in
            out.withUnsafeMutableBufferPointer { out in
                pat.withUnsafeBufferPointer { pat in
                    Parallel.each(chosen.count) { k in
                        let (_, x, y) = chosen[k]
                        // Orientation: the intensity centroid of the patch, on the smoothed image.
                        var m10: Float = 0, m01: Float = 0
                        for dy in -patch...patch {
                            for dx in -patch...patch where dx * dx + dy * dy <= patch * patch {
                                let v = sm[(y + dy) * w + x + dx]
                                m10 += Float(dx) * v
                                m01 += Float(dy) * v
                            }
                        }
                        let angle = atan2(m01, m10)
                        let (s, c) = (sin(angle), cos(angle))
                        // Each pair of the pattern, turned with the patch; the edges repeated beyond the picture.
                        var desc: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
                        for i in 0..<256 {
                            var pair: (Float, Float) = (0, 0)
                            for end in 0..<2 {
                                let (px, py) = (pat[i * 4 + end * 2], pat[i * 4 + end * 2 + 1])
                                let rx = (c * px - s * py).rounded(), ry = (s * px + c * py).rounded()
                                let xx = min(Swift.max(x + Int(rx), 0), w - 1), yy = min(Swift.max(y + Int(ry), 0), h - 1)
                                if end == 0 { pair.0 = sm[yy * w + xx] } else { pair.1 = sm[yy * w + xx] }
                            }
                            guard pair.0 < pair.1 else { continue }
                            let bit: UInt64 = 1 << UInt64(i % 64)
                            switch i / 64 {
                            case 0: desc.0 |= bit
                            case 1: desc.1 |= bit
                            case 2: desc.2 |= bit
                            default: desc.3 |= bit
                            }
                        }
                        out[k] = Feature(x: Float(x), y: Float(y), angle: angle, desc: desc)
                    }
                }
            }
        }
        return out
    }

    @inline(__always)
    static func hamming(_ a: Feature, _ b: Feature) -> Int {
        (a.desc.0 ^ b.desc.0).nonzeroBitCount + (a.desc.1 ^ b.desc.1).nonzeroBitCount
            + (a.desc.2 ^ b.desc.2).nonzeroBitCount + (a.desc.3 ^ b.desc.3).nonzeroBitCount
    }

    /// Matches from `a` to `b`: index pairs that pass Lowe's ratio test (best under `ratio` of the second best) and
    /// are each other's best.
    public static func matches(_ a: [Feature], _ b: [Feature], ratio: Float) -> [(Int, Int)] {
        // For each of `from`: its nearest of `to`, that distance and the next one's (Int.max where there is none).
        func best(_ from: [Feature], _ to: [Feature]) -> [(Int, Int, Int)] {
            var out = [(Int, Int, Int)](repeating: (-1, Int.max, Int.max), count: from.count)
            from.withUnsafeBufferPointer { from in
                to.withUnsafeBufferPointer { to in
                    out.withUnsafeMutableBufferPointer { out in
                        Parallel.each(from.count) { i in
                            var (i0, d0, d1) = (-1, Int.max, Int.max)
                            for j in 0..<to.count {
                                let d = hamming(from[i], to[j])
                                if d < d0 {
                                    d1 = d0
                                    d0 = d
                                    i0 = j
                                } else if d < d1 {
                                    d1 = d
                                }
                            }
                            out[i] = (i0, d0, d1)
                        }
                    }
                }
            }
            return out
        }
        let (ab, ba) = (best(a, b), best(b, a))
        var out: [(Int, Int)] = []
        for (i, m) in ab.enumerated() {
            let (j, d0, d1) = m
            guard j >= 0 else { continue }
            let ok = (d1 == Int.max || Float(d0) < ratio * Float(d1)) && d0 <= 80
            if ok && ba[j].0 == i { out.append((i, j)) }
        }
        return out
    }

    /// Solve `m · x = v` (8 unknowns, `m` eight rows of nine: the ninth is `v`) by Gaussian elimination with
    /// partial pivoting.
    static func solve8(_ matrix: [[Double]]) -> [Double]? {
        var m = matrix
        for c in 0..<8 {
            var p = c
            for r in c..<8 where abs(m[r][c]) >= abs(m[p][c]) { p = r }
            if abs(m[p][c]) < 1e-12 { return nil }
            m.swapAt(c, p)
            let pivot = m[c]
            for r in 0..<8 where r != c {
                let f = m[r][c] / pivot[c]
                for k in c..<9 { m[r][k] -= f * pivot[k] }
            }
        }
        return (0..<8).map { m[$0][8] / m[$0][$0] }
    }

    /// Hartley's normalisation: the points centred and scaled to mean distance √2, and the transform that does it.
    static func normalise(_ pts: [(Double, Double)]) -> ([(Double, Double)], Homography) {
        let n = Double(pts.count)
        var (cx, cy) = (0.0, 0.0)
        for p in pts { cx += p.0 / n; cy += p.1 / n }
        var d = 0.0
        for p in pts { d += ((p.0 - cx) * (p.0 - cx) + (p.1 - cy) * (p.1 - cy)).squareRoot() }
        d /= n
        let s = d > 0 ? 2.0.squareRoot() / d : 1
        return (pts.map { (s * ($0.0 - cx), s * ($0.1 - cy)) }, Homography([s, 0, -s * cx, 0, s, -s * cy, 0, 0, 1]))
    }

    /// The homography from `src` to `dst` by DLT on normalised points (h₃₃ = 1), least squares when more than four.
    public static func dlt(_ src: [(Double, Double)], _ dst: [(Double, Double)]) -> Homography? {
        if src.count < 4 { return nil }
        let (s, ts) = normalise(src)
        let (d, td) = normalise(dst)
        // Normal equations AᵀA x = Aᵀb over every correspondence's two rows.
        var ata = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for (p, q) in zip(s, d) {
            let rows: [([Double], Double)] = [
                ([p.0, p.1, 1, 0, 0, 0, -p.0 * q.0, -p.1 * q.0], q.0),
                ([0, 0, 0, p.0, p.1, 1, -p.0 * q.1, -p.1 * q.1], q.1),
            ]
            for (a, b) in rows {
                for i in 0..<8 {
                    for j in 0..<8 { ata[i][j] += a[i] * a[j] }
                    ata[i][8] += a[i] * b
                }
            }
        }
        guard let x = solve8(ata), let back = td.inverse else { return nil }
        let h = back * Homography([x[0], x[1], x[2], x[3], x[4], x[5], x[6], x[7], 1]) * ts
        let k = h.t.8
        return abs(k) > 1e-12 ? Homography(h.m.map { $0 / k }) : nil
    }

    /// RANSAC over four-point DLTs, then a least-squares refit on the inliers. `threshold` is the reprojection
    /// error, in pixels, under which a match counts as an inlier.
    public static func homography(_ a: [Feature], _ b: [Feature], _ m: [(Int, Int)], threshold: Double) -> Alignment? {
        if m.count < 8 { return nil }
        let src = m.map { (Double(a[$0.0].x), Double(a[$0.0].y)) }
        let dst = m.map { (Double(b[$0.1].x), Double(b[$0.1].y)) }
        func err(_ h: Homography, _ k: Int) -> Double {
            let p = h.apply(src[k].0, src[k].1)
            return ((p.x - dst[k].0) * (p.x - dst[k].0) + (p.y - dst[k].1) * (p.y - dst[k].1)).squareRoot()
        }
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func pick() -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(m.count))
        }
        var best: (Int, Homography?) = (0, nil)
        for _ in 0..<2000 {
            let idx = [pick(), pick(), pick(), pick()]
            if idx[0] == idx[1] || idx[0] == idx[2] || idx[0] == idx[3] || idx[1] == idx[2] || idx[1] == idx[3] || idx[2] == idx[3] { continue }
            guard let h = dlt(idx.map { src[$0] }, idx.map { dst[$0] }) else { continue }
            var n = 0
            for k in 0..<m.count where err(h, k) < threshold { n += 1 }
            if n > best.0 { best = (n, h) }
        }
        guard var h = best.1 else { return nil }
        // Refit on the inliers twice: the refit can admit a few more.
        for _ in 0..<2 {
            let inl = (0..<m.count).filter { err(h, $0) < threshold }
            if inl.count < 8 { return nil }
            guard let refit = dlt(inl.map { src[$0] }, inl.map { dst[$0] }) else { return nil }
            h = refit
        }
        let inl = (0..<m.count).filter { err(h, $0) < threshold }
        let rms = (inl.reduce(0.0) { $0 + err(h, $1) * err(h, $1) } / Double(Swift.max(inl.count, 1))).squareRoot()
        return Alignment(h: h, matches: m.count, inliers: inl.count, rms: rms)
    }

    /// Refine where a point `p` of `a` lies in `b`, starting from `h`'s mapping of it, by Gauss–Newton on the patch
    /// around it (Lucas and Kanade, IJCAI 1981): the patch of `a` mapped through `h`, then shifted by a translation
    /// and offset by a constant (log luminance: an exposure difference) until it matches `b` best. The detector's
    /// corner positions slide along curved edges as a view changes; the patch's content does not. Nil when the patch
    /// has too little texture, the shift runs away, or the match stays poor.
    public static func refine(_ a: Grey, _ b: Grey, _ h: Homography, _ p: (Double, Double)) -> (Double, Double)? {
        let r = 7
        func bil(_ g: Grey, _ x: Double, _ y: Double) -> Double {
            let (x0, y0) = (x.rounded(.down), y.rounded(.down))
            let (fx, fy) = (x - x0, y - y0)
            let (xi, yi) = (Int(x0), Int(y0))
            func v(_ i: Int, _ j: Int) -> Double { Double(g.at(i, j)) }
            return (v(xi, yi) * (1 - fx) + v(xi + 1, yi) * fx) * (1 - fy) + (v(xi, yi + 1) * (1 - fx) + v(xi + 1, yi + 1) * fx) * fy
        }
        var samples: [((Double, Double), Double)] = []
        samples.reserveCapacity((2 * r + 1) * (2 * r + 1))
        for dy in -r...r {
            for dx in -r...r {
                let q = (p.0 + Double(dx), p.1 + Double(dy))
                let to = h.apply(q.0, q.1)
                samples.append(((to.x, to.y), Double(a.at(Int(q.0), Int(q.1)))))
            }
        }
        let start = h.apply(p.0, p.1)
        if start.x < Double(r + 2) || start.y < Double(r + 2) || start.x > Double(b.w - r - 3) || start.y > Double(b.h - r - 3) {
            return nil
        }
        var t = (0.0, 0.0)
        var c = 0.0
        var error = Double.greatestFiniteMagnitude
        for _ in 0..<10 {
            // Normal equations over (tx, ty, c).
            var m = [[Double]](repeating: [0, 0, 0], count: 3)
            var g = [0.0, 0.0, 0.0]
            var e2 = 0.0
            for (q, va) in samples {
                let (x, y) = (q.0 + t.0, q.1 + t.1)
                let vb = bil(b, x, y)
                let gx = 0.5 * (bil(b, x + 1, y) - bil(b, x - 1, y))
                let gy = 0.5 * (bil(b, x, y + 1) - bil(b, x, y - 1))
                let res = vb - va - c
                let jac = [gx, gy, -1.0]
                for i in 0..<3 {
                    for j in 0..<3 { m[i][j] += jac[i] * jac[j] }
                    g[i] += jac[i] * res
                }
                e2 += res * res
            }
            error = (e2 / Double(samples.count)).squareRoot()
            // Too little texture in one direction: the patch can't fix a position.
            let det = m[0][0] * m[1][1] - m[0][1] * m[0][1]
            let trace = m[0][0] + m[1][1]
            if det < 1e-6 * trace * trace || trace < 1e-3 { return nil }
            guard let x = solve3(m, g.map { -$0 }) else { return nil }
            t.0 += x[0]
            t.1 += x[1]
            c += x[2]
            if (t.0 * t.0 + t.1 * t.1).squareRoot() > 3 { return nil }
            if (x[0] * x[0] + x[1] * x[1]).squareRoot() < 1e-3 { break }
        }
        return error < 0.25 ? (start.x + t.0, start.y + t.1) : nil
    }

    static func solve3(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let d = det(m)
        if abs(d) < 1e-300 { return nil }
        return (0..<3).map { k in
            var mk = m
            for r in 0..<3 { mk[r][k] = b[r] }
            return det(mk) / d
        }
    }

    /// The share of frame `a` (`aw × ah`) that lands inside frame `b` under `h`.
    public static func overlap(_ h: Homography, aw: Int, ah: Int, bw: Int, bh: Int) -> Double {
        let n = 40
        var inside = 0
        for j in 0..<n {
            for i in 0..<n {
                let p = h.apply((Double(i) + 0.5) / Double(n) * Double(aw), (Double(j) + 0.5) / Double(n) * Double(ah))
                if p.x >= 0, p.y >= 0, p.x < Double(bw), p.y < Double(bh) { inside += 1 }
            }
        }
        return Double(inside) / Double(n * n)
    }

    /// The RANSAC threshold `align` takes for a picture `w × h`: 3 pixels at 1600 on the long side, no less than
    /// half of that.
    public static func threshold(w: Int, h: Int) -> Double { 3 * Swift.max(Double(Swift.max(w, h)) / 1600, 0.5) }

    /// Align `a` to `b` (both log luminance): features, matches, homography.
    public static func align(_ a: Grey, _ b: Grey) -> Alignment? {
        align(features(a, max: 2000), aw: a.w, ah: a.h, features(b, max: 2000))
    }

    /// The same from both frames' features, `a`'s frame `aw × ah` (a bracket aligns every frame to one reference,
    /// a stack each frame to two neighbours: the features are found once).
    public static func align(_ fa: [Feature], aw: Int, ah: Int, _ fb: [Feature]) -> Alignment? {
        homography(fa, fb, matches(fa, fb, ratio: 0.8), threshold: threshold(w: aw, h: ah))
    }

    /// Whether an alignment is to be believed (Brown and Lowe's test, as the server asks of a stack's neighbours):
    /// twenty matches agree at least, and more than 8 + 0.3 × the matches.
    public static func trusted(_ a: Alignment) -> Bool {
        a.inliers >= 20 && Double(a.inliers) > 8 + 0.3 * Double(a.matches)
    }

    /// A frame's features at its own size and at a half and a quarter of it, each found when first asked for.
    public final class Pyramid {
        public let grey: Grey
        var levels: [(grey: Grey, features: [Feature])?] = [nil, nil, nil]

        public init(_ grey: Grey) { self.grey = grey }

        /// The picture `1 << k` times smaller, and its features.
        func level(_ k: Int) -> (grey: Grey, features: [Feature]) {
            if let l = levels[k] { return l }
            let g = k == 0 ? grey : level(k - 1).grey.halved()
            let l = (g, Align.features(g, max: 2000))
            levels[k] = l
            return l
        }
    }

    /// Align `a` to `b` at their own size, as `align`, and on both at half the size and a quarter, each homography
    /// carried back to their own pixels. Frames focused far apart show few corners alike at their own size (a blur
    /// of two pixels is enough to lose them); halved, the blur is half as wide. Of the sizes whose matches are to be
    /// believed (`trusted`), the largest at which at least half as many agree as at the best is taken (finer is
    /// more exact, while enough agree), with how many times smaller it was; if none is to be believed, the one most
    /// matches agreed at. The phone's: the server aligns at one size (docs/MERGES.md).
    public static func align(_ a: Pyramid, _ b: Pyramid) -> (alignment: Alignment, reduced: Int)? {
        var found: [(alignment: Alignment, reduced: Int)] = []
        for k in 0..<3 {
            let (la, lb) = (a.level(k), b.level(k))
            guard la.grey.w > 2 * (patch + 4), la.grey.h > 2 * (patch + 4),
                  var at = align(la.features, aw: la.grey.w, ah: la.grey.h, lb.features) else { continue }
            let by = Double(1 << k)
            at.h = at.h.carried(from: by, to: by)
            at.rms *= by
            found.append((at, 1 << k))
        }
        let believed = found.filter { trusted($0.alignment) }
        guard let most = believed.map(\.alignment.inliers).max() else {
            return found.max { $0.alignment.inliers < $1.alignment.inliers }
        }
        return believed.first { 2 * $0.alignment.inliers >= most }
    }
}
