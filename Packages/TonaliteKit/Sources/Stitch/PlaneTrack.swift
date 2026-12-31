// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How a flat thing moved from one small picture of it to another (docs/PRINT.md, "The dots follow"): two pictures of a plane
// are one 3 × 3 map apart, and between two frames of the camera that map is nearly none, so it is found from the pictures'
// own values, without looking for details: the map that best lays the one over the other, by least squares, from the
// smallest size up. A few milliseconds, where finding a picture on the first photo takes a good part of a second.
//
// Written from the papers: B. Lucas and T. Kanade, "An Iterative Image Registration Technique with an Application to Stereo
// Vision", IJCAI 1981; S. Baker and I. Matthews, "Lucas-Kanade 20 Years On: A Unifying Framework", IJCV 56 (2004), for the
// inverse compositional way, which asks the first picture's slopes once. Plain Swift, tested on Linux.

import Foundation
import Still

/// One picture, ready to have others laid over it.
struct PlaneTrack: Sendable {
    /// A picture at one size: its values about their surroundings' mean, in units of how much they vary, so that light given
    /// evenly to one and not the other is not taken for a move.
    struct Level: Sendable {
        let width: Int
        let height: Int
        let values: [Float]

        init(_ g: Glimpse) {
            (width, height) = (g.width, g.height)
            let mean = Level.surroundings(g.values, g.width, g.height, reach: max(3, g.width / 14))
            var v = g.values
            var sum: Float = 0
            for i in v.indices { v[i] -= mean[i]; sum += v[i] * v[i] }
            let by = 1 / max((sum / Float(max(v.count, 1))).squareRoot(), 1e-4)
            // One very bright place (a lamp on the paper) is not to say it all.
            for i in v.indices { v[i] = min(max(v[i] * by, -3), 3) }
            values = v
        }

        /// The mean of the square around each value, by running sums.
        private static func surroundings(_ v: [Float], _ w: Int, _ h: Int, reach r: Int) -> [Float] {
            var across = [Float](repeating: 0, count: w * h), out = across
            for y in 0..<h {
                var sum: Float = 0
                for x in 0..<min(r, w) { sum += v[y * w + x] }
                for x in 0..<w {
                    if x + r < w { sum += v[y * w + x + r] }
                    if x - r - 1 >= 0 { sum -= v[y * w + x - r - 1] }
                    across[y * w + x] = sum / Float(min(x + r, w - 1) - max(x - r, 0) + 1)
                }
            }
            for x in 0..<w {
                var sum: Float = 0
                for y in 0..<min(r, h) { sum += across[y * w + x] }
                for y in 0..<h {
                    if y + r < h { sum += across[(y + r) * w + x] }
                    if y - r - 1 >= 0 { sum -= across[(y - r - 1) * w + x] }
                    out[y * w + x] = sum / Float(min(y + r, h - 1) - max(y - r, 0) + 1)
                }
            }
            return out
        }
    }

    /// A picture at its sizes, the smallest first.
    struct Sizes: Sendable {
        let levels: [Level]
        init(_ g: Glimpse) {
            var all = [g]
            while all[0].width >= 72, all.count < 4 { all.insert(all[0].halved(), at: 0) }
            levels = all.map(Level.init)
        }
    }

    let key: Sizes
    /// For each size, what each of the map's eight numbers changes at each place of the key: eight in a row.
    private let slopes: [[Float]]

    init(_ sizes: Sizes) {
        key = sizes
        slopes = sizes.levels.map { l in
            var out = [Float](repeating: 0, count: l.width * l.height * 8)
            let half = Float(l.width) / 2
            for y in 1..<(l.height - 1) {
                for x in 1..<(l.width - 1) {
                    let i = y * l.width + x
                    let gx = (l.values[i + 1] - l.values[i - 1]) / 2 * half, gy = (l.values[i + l.width] - l.values[i - l.width]) / 2 * half
                    let u = (Float(x) + 0.5 - half) / half, v = (Float(y) + 0.5 - Float(l.height) / 2) / half
                    let down = gx * u + gy * v
                    let at = i * 8
                    (out[at], out[at + 1], out[at + 2], out[at + 3]) = (gx * u, gx * v, gx, gy * u)
                    (out[at + 4], out[at + 5], out[at + 6], out[at + 7]) = (gy * v, gy, -down * u, -down * v)
                }
            }
            return out
        }
    }

    /// The map from the key's places to `other`'s, both from the picture's middle in halves of its width, begun from `from`;
    /// how alike the two then are (1: the same), and the share of the key that `other` sees. Nil where it leads nowhere.
    func map(to other: Sizes, from: [Double]) -> (map: [Double], alike: Double, seen: Double)? {
        guard other.levels.count == key.levels.count else { return nil }
        var h = from
        var alike = 0.0, seen = 0.0
        for (n, l) in key.levels.enumerated() {
            let last = n == key.levels.count - 1
            // The smallest finds how far; the shape comes with the sizes.
            for step in 0..<(n == 0 ? 10 : last ? 3 : 5) {
                guard let s = solve(l, slopes[n], other.levels[n], h, moveOnly: n == 0 && step < 6) else { return nil }
                (h, alike, seen) = (s.map, s.alike, s.seen)
                if s.moved * Double(l.width) / 2 < 0.02 { break }
            }
        }
        return (h, alike, seen)
    }

    private func solve(_ k: Level, _ slope: [Float], _ o: Level, _ h: [Double], moveOnly: Bool) -> (map: [Double], alike: Double, seen: Double, moved: Double)? {
        let (w, wide, high) = (k.width, k.width, k.height)
        let half = Float(w) / 2, middle = Float(high) / 2
        let m = h.map { Float($0) }
        var a = [Float](repeating: 0, count: 36), b = [Float](repeating: 0, count: 8)
        var (kk, oo, ko) = (Float(0), Float(0), Float(0)), n = 0
        k.values.withUnsafeBufferPointer { kv in
            o.values.withUnsafeBufferPointer { ov in
                slope.withUnsafeBufferPointer { sv in
                    a.withUnsafeMutableBufferPointer { a in
                        b.withUnsafeMutableBufferPointer { b in
                            for y in 2..<(high - 2) {
                                let v = (Float(y) + 0.5 - middle) / half
                                // A row's sums apart: small numbers are not lost in large ones.
                                for x in 2..<(wide - 2) {
                                    let u = (Float(x) + 0.5 - half) / half
                                    let z = m[6] * u + m[7] * v + m[8]
                                    guard z > 0.2 else { continue }
                                    let px = (m[0] * u + m[1] * v + m[2]) / z * half + half - 0.5, py = (m[3] * u + m[4] * v + m[5]) / z * half + middle - 0.5
                                    guard px >= 1, py >= 1, px < Float(w - 2), py < Float(high - 2) else { continue }
                                    let (ix, iy) = (Int(px), Int(py)), (fx, fy) = (px - Float(ix), py - Float(iy))
                                    let j = iy * w + ix
                                    let top = ov[j] + (ov[j + 1] - ov[j]) * fx, low = ov[j + w] + (ov[j + w + 1] - ov[j + w]) * fx
                                    let value = top + (low - top) * fy, own = kv[y * w + x]
                                    n += 1
                                    kk += own * own; oo += value * value; ko += own * value
                                    // What differs much is not the print: a hand, a reflection.
                                    let e = min(max(value - own, -1), 1)
                                    let s = sv.baseAddress! + (y * w + x) * 8
                                    var t = 0
                                    for p in 0..<8 {
                                        b[p] += s[p] * e
                                        for q in p..<8 { a[t] += s[p] * s[q]; t += 1 }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let seen = Double(n) / Double((wide - 4) * (high - 4))
        guard seen > 0.25, kk > 0, oo > 0 else { return nil }
        let alike = Double(ko / (kk * oo).squareRoot())
        var full = [Double](repeating: 0, count: 64), t = 0
        for p in 0..<8 { for q in p..<8 { (full[p * 8 + q], full[q * 8 + p]) = (Double(a[t]), Double(a[t])); t += 1 } }
        var right = b.map(Double.init)
        if moveOnly {
            // Across and down alone.
            for p in 0..<8 where p != 2 && p != 5 {
                for q in 0..<8 { (full[p * 8 + q], full[q * 8 + p]) = (0, 0) }
                (full[p * 8 + p], right[p]) = (1, 0)
            }
        } else {
            // A picture with little on it says little of its shape: held back a little.
            for p in 0..<8 { full[p * 9] = full[p * 9] * 1.001 + 1e-3 }
        }
        guard let d = PrintSolve.gauss(full, right, 8) else { return nil }
        // The step is the key's: taken the other way round, before the map.
        guard let back = PlaneTrack.inverse([1 + d[0], d[1], d[2], d[3], 1 + d[4], d[5], d[6], d[7], 1]) else { return nil }
        let next = PlaneTrack.times(h, back)
        return (next, alike, seen, max(abs(d[2]), abs(d[5]), abs(d[0]), abs(d[1]), abs(d[3]), abs(d[4])))
    }

    // MARK: Maps

    /// `a` after `b`, its last number 1.
    static func times(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { out[r * 3 + c] = a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c] } }
        let by = abs(out[8]) > 1e-12 ? 1 / out[8] : 1
        return out.map { $0 * by }
    }

    static func inverse(_ m: [Double]) -> [Double]? {
        let c = [m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
                 m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
                 m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3]]
        let d = m[0] * c[0] + m[1] * c[3] + m[2] * c[6]
        guard abs(d) > 1e-12, abs(c[8] / d) > 1e-12 else { return nil }
        return c.map { $0 / c[8] }
    }

    static let same: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
}
