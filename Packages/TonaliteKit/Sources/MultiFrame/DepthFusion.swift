// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A series' depth from the LiDAR's map and the hand's own shake (docs/MERGES.md, "The depth of a series"). The owner,
// 2026-12-24: "look at upscaling the depth map or generating by using a mix of lidar and point tracking/paralax analysis".
//
// Through a burst's quarter of a second a hand moves the phone two or three millimetres, and what is near shifts against
// what is far by a pixel or so. By itself that gives distances up to a scale and a tilt; the LiDAR, sure of itself to
// some five metres, says both, and the shake then says what lies past it, and where its coarse map's edges truly are.
// The idea of joining the two is Chugunov et al.'s (The Implicit Values of a Good Hand Shake, CVPR 2022); what is done is
// older and simpler: patches tracked (Lucas and Kanade 1981); the turn and the move of each frame, and each patch's
// inverse distance, by least squares in turns, the turn changing along the rows as the sensor is read; every pixel's
// inverse distance then linear in how far the frames are off there; and all of it joined by a robust smoothness that
// follows slopes and lets go at the picture's edges (after Perona and Malik 1990; Bredies et al. 2010), solved by
// conjugate gradients from coarse to fine, then a median weighted by likeness in the picture (Ma et al. 2013).
// Plain Swift, tested on Linux.

import Foundation
import RawDecode
import Still

/// A single photo's depth: the LiDAR's map with its edges put where the picture's are, at a quarter of the photo's pixels each
/// way (docs/PHOTO-MODE.md, "The depth's edges"). What a series does, without its shake.
public enum PhotoDepth {
    /// `ShotWriter.Refine`: what the camera asks as it writes a photo.
    public static func refined(_ frame: MosaicDNG, _ map: DepthMap, _ camera: Shot.Camera, _ depth: ShotWriter.Depth) -> (map: DepthMap, note: String)? {
        let began = Date()
        guard let k = camera.intrinsics, let whole = map.filled(),
              let lidar = DepthFusion.Lidar(map: whole, frame: (frame.width, frame.height), intrinsics: k, lidar: depth.intrinsics,
                                            reference: depth.referenceWidth.flatMap { w in depth.referenceHeight.map { (w, $0) } },
                                            columns: depth.map.width) else { return nil }
        let made = DepthFusion.fuse(count: 1, reference: 0, focal: k[0], cx: k[2], cy: k[5], lidar: lidar) { _ in frame }
        return (made.map, made.note + String(format: ", in %.0f ms; it had measured %.0f %% of the view", Date().timeIntervalSince(began) * 1000,
                                             map.measuredShare * 100))
    }
}

enum DepthFusion {
    /// The LiDAR's map on the reference's view, its rows and columns as the sensor reads them.
    struct Lidar {
        var map: DepthMap
        /// How many of the frame's own pixels one of the LiDAR's samples covers.
        var cell: Double
        /// The part of the frame's view it saw (shares of its width and height); outside it `map` is an estimate.
        var seen: (x0: Double, y0: Double, x1: Double, y1: Double) = (0, 0, 1, 1)

        init(map: DepthMap, cell: Double) { (self.map, self.cell) = (map, cell) }

        /// `map` on the view of a `frame` with those `intrinsics`, made from a map of `columns` samples across whose camera's
        /// are `lidar`, in `reference`'s pixels. Nil where what places them is missing.
        init?(map: DepthMap, frame: (width: Int, height: Int), intrinsics k: [Double], lidar l: [Double]?, reference: (width: Int, height: Int)?,
              columns: Int) {
            guard k.count == 9, let l, l.count == 9, let reference, reference.width > 0, reference.height > 0, columns > 0,
                  k[0] > 0, k[4] > 0, l[0] > 0, l[4] > 0 else { return nil }
            func across(_ u: Double) -> Double { ((u - l[2]) / l[0] * k[0] + k[2]) / Double(frame.width) }
            func down(_ v: Double) -> Double { ((v - l[5]) / l[4] * k[4] + k[5]) / Double(frame.height) }
            self.init(map: map, cell: k[0] / (l[0] * Double(columns) / Double(reference.width)))
            seen = (across(0), down(0), across(Double(reference.width)), down(Double(reference.height)))
        }
    }

    struct Fused {
        /// On the reference's view, a quarter of its pixels each way.
        var map: DepthMap
        var note: String
    }

    /// `frames`: how each is read, `reference` among them. `focal`, `cx`, `cy`: the lens's, in a frame's pixels.
    static func fuse(count: Int, reference: Int, focal: Double, cx: Double, cy: Double, lidar: Lidar,
                     progress: (Double) -> Void = { _ in }, frame: (Int) throws -> MosaicDNG) rethrows -> Fused {
        let ref = Green(try frame(reference), colours: true)
        let eye = Eye(focal: Float(focal / 2), cx: Float(cx / 2 - 0.25), cy: Float(cy / 2 - 0.25), w: ref.sharp.w, h: ref.sharp.h)
        let sure = Sure(lidar, frameWidth: 2 * eye.w)
        var solve = Solve(ref, eye, sure)
        progress(0.1)
        let alone = "depth from the LiDAR alone, its edges put to the picture's"
        guard count > 1 else { return Fused(map: metres(solve.inverse), note: alone) }
        let patches = Patches(ref.sharp)
        var others: [(picture: Field, top: Float)] = [], tracks: [Patches.Track] = []
        for k in 0..<count where k != reference {
            var g = Green(try frame(k), colours: false)
            g.match(ref)
            tracks.append(patches.track(g.sharp))
            others.append((g.sharp, g.top))
            progress(0.1 + 0.4 * Double(others.count) / Double(count))
        }
        var note = alone
        // Two halves of the frames, each by itself: how far apart they put things is how sure the shake is. A phone that
        // stood still says nothing.
        if let fit = Shake(patches, tracks, eye, sure), fit.halves < 0.03 {
            let floor = max(0.006, 1.5 * fit.halves)
            for round in 0..<2 {
                solve.add(fit, others, ref, eye, floor: floor)
                progress(0.6 + 0.2 * Double(round + 1))
            }
            let moved = fit.moves.map { ($0.0 * $0.0 + $0.1 * $0.1 + $0.2 * $0.2).squareRoot() }.max() ?? 0
            note = String(format: "depth from the LiDAR and the hand's shake: it moved %.1f mm%@, sure to %.3f of 1/m", moved * 1000,
                          fit.weak ? " (the LiDAR sees too little to say it well)" : "", floor)
        }
        return Fused(map: metres(solve.inverse), note: note)
    }

    private static func metres(_ inverse: Field) -> DepthMap {
        DepthMap(width: inverse.w, height: inverse.h, metres: inverse.v.map { 1 / max($0, farthest) })
    }

    /// The least inverse distance written: 333 m, beyond which nothing tells.
    static let farthest: Float = 0.003

    /// The lens as a picture of half the frame's size sees through it.
    struct Eye {
        var focal: Float, cx: Float, cy: Float
        var w: Int, h: Int
    }

    // MARK: The pictures

    /// A frame's green, the mean of each four sensels' two, at half its size; its square root, which has about the same
    /// noise everywhere.
    struct Green {
        var sharp: Field
        /// Red and blue likewise, for telling things apart.
        var red: Field?, blue: Field?
        /// What the sensor's white is in it: near it nothing was measured.
        var top: Float

        init(_ d: MosaicDNG, colours: Bool) {
            let (w, h, unit) = (d.width / 2, d.height / 2, 1 / max(d.white - d.black, 1))
            let greens = (0..<4).filter { d.pattern[$0] == 1 }
            func plane(_ at: [Int]) -> Field {
                d.sensels.withUnsafeBufferPointer { s in
                    Field(w, h) { y, out in
                        for x in 0..<w {
                            var sum: Float = 0
                            for k in at { sum += Float(s[(2 * y + k / 2) * d.width + 2 * x + k % 2]) }
                            out[x] = (max(sum / Float(at.count) - d.black, 0) * unit + 1e-3).squareRoot()
                        }
                    }
                }
            }
            sharp = plane(greens).blurred(0.7)
            top = 0.97
            if colours {
                red = plane([d.pattern.firstIndex(of: 0) ?? 0])
                blue = plane([d.pattern.firstIndex(of: 2) ?? 3])
            }
        }

        /// As bright as `ref`: another exposure, or the light changed.
        mutating func match(_ ref: Green) {
            var ratios: [Float] = []
            for i in stride(from: 0, to: sharp.v.count, by: 211) where sharp.v[i] < 0.9 && ref.sharp.v[i] < 0.9 && min(sharp.v[i], ref.sharp.v[i]) > 0.06 {
                ratios.append(ref.sharp.v[i] / sharp.v[i])
            }
            guard ratios.count > 50 else { return }
            ratios.sort()
            let r = ratios[ratios.count / 2]
            for i in sharp.v.indices { sharp.v[i] *= r }
            top *= r
        }
    }

    // MARK: The LiDAR

    /// The LiDAR's map as inverse distances (1/m), and how far each may be off: a hundredth and a little near, much
    /// more past its range, and at a step from one thing to another, which its map blurs and puts some way off.
    struct Sure {
        let inverse: Field
        let off: Field
        /// One of its samples, in the map's own pixels.
        let sample: Double
        let cell: Double
        /// `off`, the worst of the places around: for a patch, or a place near a step.
        let around: Field

        init(_ l: Lidar, frameWidth: Int) {
            let (w, h) = (l.map.width, l.map.height)
            inverse = Field(w, h, l.map.metres.map { 1 / max($0, 0.1) })
            cell = l.cell
            // The map may be of more samples than were measured (a telephoto's view, resampled).
            sample = max(1, l.cell * Double(w) / Double(frameWidth))
            let r = max(2, Int((2 * sample).rounded()))
            let lo = inverse.extreme(r, most: false), hi = inverse.extreme(r, most: true), d = inverse
            off = Field(w, h) { y, out in
                for x in 0..<w {
                    let i = y * w + x, v = d.v[i], u = (Double(x) + 0.5) / Double(w), t = (Double(y) + 0.5) / Double(h)
                    var s = 0.003 + 0.012 * v + 0.5 * max(hi.v[i] - lo.v[i] - 0.08 * v - 0.02, 0)
                    if v < 0.21 { s += 1.5 * (0.21 - v) + 0.02 }
                    if u < l.seen.x0 || u > l.seen.x1 || t < l.seen.y0 || t > l.seen.y1 { s += 0.3 }
                    out[x] = s
                }
            }
            around = off.extreme(max(1, Int(sample.rounded())), most: true)
        }
    }

    // MARK: Patches tracked

    /// Patches of the reference, 32 pixels wide, every 28.
    struct Patches {
        static let half = 16
        let ref: Field
        let levels: [Field]
        let places: [(x: Int, y: Int)]
        private let window: [Float]
        private let gx: Field, gy: Field

        struct Track {
            var x: [Float], y: [Float]
            /// How far off it may be, squared, along its worst direction.
            var variance: [Float]
        }

        init(_ ref: Field) {
            self.ref = ref
            var l = [ref]
            while max(l.last!.w, l.last!.h) > 160 { l.append(l.last!.halved()) }
            levels = l
            let half = Self.half, step = 28, edge = half + 24, (w, h) = (ref.w, ref.h)
            var places: [(Int, Int)] = []
            for y in stride(from: edge, to: h - edge, by: step) { for x in stride(from: edge, to: w - edge, by: step) { places.append((x, y)) } }
            self.places = places
            window = (0..<(4 * half * half)).map { i in
                let (dx, dy) = (Float(i % (2 * half) - half), Float(i / (2 * half) - half)), s = 0.6 * Float(half)
                return exp(-(dx * dx + dy * dy) / (2 * s * s))
            }
            gx = Field(w, h) { y, out in for x in 1..<(w - 1) { out[x] = 0.5 * (ref.v[y * w + x + 1] - ref.v[y * w + x - 1]) } }
            gy = Field(w, h) { y, out in if y > 0, y < h - 1 { for x in 0..<w { out[x] = 0.5 * (ref.v[(y + 1) * w + x] - ref.v[(y - 1) * w + x]) } } }
        }

        /// The whole picture's shift, from the smallest pictures to the largest.
        private func shift(_ other: Field) -> (x: Float, y: Float) {
            var o = [other]
            while o.count < levels.count { o.append(o.last!.halved()) }
            var (sx, sy) = (0, 0)
            for l in levels.indices.reversed() {
                let (a, b) = (levels[l], o[l]), reach = l == levels.count - 1 ? 8 : 1
                if l < levels.count - 1 { (sx, sy) = (2 * sx, 2 * sy) }
                var best = (Float.infinity, sx, sy)
                let step = max(1, a.w / 300)
                for dy in -reach...reach { for dx in -reach...reach {
                    let (tx, ty) = (sx + dx, sy + dy)
                    let x0 = max(1, -tx), x1 = min(a.w - 1, a.w - tx) - 1, y0 = max(1, -ty), y1 = min(a.h - 1, a.h - ty) - 1
                    guard x1 - x0 > a.w / 2, y1 - y0 > a.h / 2 else { continue }
                    var sum: Float = 0, n: Float = 0
                    // Slopes, not levels: the light may have changed.
                    for y in stride(from: y0, to: y1, by: step) { for x in stride(from: x0, to: x1, by: step) {
                        let i = y * a.w + x, j = (y + ty) * a.w + x + tx
                        sum += abs((a.v[i + 1] - a.v[i]) - (b.v[j + 1] - b.v[j])) + abs((a.v[i + a.w] - a.v[i]) - (b.v[j + a.w] - b.v[j]))
                        n += 1
                    } }
                    if sum / n < best.0 { best = (sum / n, tx, ty) }
                } }
                (sx, sy) = (best.1, best.2)
            }
            return (Float(sx), Float(sy))
        }

        func track(_ other: Field) -> Track {
            let start = shift(other), n = places.count, side = 2 * Self.half, (w, h) = (ref.w, ref.h)
            var x = [Float](repeating: start.x, count: n), y = [Float](repeating: start.y, count: n), variance = [Float](repeating: 1, count: n)
            x.withUnsafeMutableBufferPointer { px in y.withUnsafeMutableBufferPointer { py in variance.withUnsafeMutableBufferPointer { pv in
                Parallel.each(n) { k in
                    let (cx, cy) = (places[k].x - Self.half, places[k].y - Self.half)
                    var a: Float = 0, b: Float = 0, c: Float = 0, total: Float = 0
                    for j in 0..<side { for i in 0..<side {
                        let g = window[j * side + i], at = (cy + j) * w + cx + i, (u, v) = (gx.v[at], gy.v[at])
                        a += g * u * u; b += g * u * v; c += g * v * v; total += g
                    } }
                    let det = a * c - b * b
                    guard det > 1e-12 else { return }
                    var (fx, fy, r2) = (px[k], py[k], Float(1))
                    var lines = [Float](repeating: 0, count: side * (side + 3)), errors = [Float](repeating: 0, count: side * side)
                    for _ in 0..<7 {
                        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
                        guard cx + ix >= 1, cy + iy >= 1, cx + ix + side + 2 < w, cy + iy + side + 2 < h else { r2 = 1; break }
                        let tx = DepthFusion.cubic(fx - Float(ix)), ty = DepthFusion.cubic(fy - Float(iy))
                        for j in 0..<(side + 3) {
                            let row = (cy + iy + j - 1) * w + cx + ix - 1
                            for i in 0..<side {
                                lines[j * side + i] = tx[0] * other.v[row + i] + tx[1] * other.v[row + i + 1] + tx[2] * other.v[row + i + 2] + tx[3] * other.v[row + i + 3]
                            }
                        }
                        var mean: Float = 0
                        for j in 0..<side { for i in 0..<side {
                            let at = j * side + i
                            let v = ty[0] * lines[at] + ty[1] * lines[at + side] + ty[2] * lines[at + 2 * side] + ty[3] * lines[at + 3 * side]
                            errors[at] = ref.v[(cy + j) * w + cx + i] - v
                            mean += window[at] * errors[at]
                        } }
                        mean /= total
                        var u: Float = 0, v: Float = 0
                        r2 = 0
                        for j in 0..<side { for i in 0..<side {
                            let at = j * side + i, e = errors[at] - mean, g = window[at] * e, p = (cy + j) * w + cx + i
                            u += g * gx.v[p]; v += g * gy.v[p]; r2 += g * e
                        } }
                        r2 /= total
                        var (dx, dy) = ((c * u - b * v) / det, (a * v - b * u) / det)
                        let length = (dx * dx + dy * dy).squareRoot()
                        if length > 1 { dx /= length; dy /= length }
                        fx += dx; fy += dy
                        if length < 0.002 { break }
                    }
                    let worst = (a + c) / 2 - (((a - c) / 2) * ((a - c) / 2) + b * b).squareRoot()
                    (px[k], py[k], pv[k]) = (fx, fy, worst > 1e-9 ? min(2 * r2 / worst, 1) : 1)
                }
            } } }
            return Track(x: x, y: y, variance: variance)
        }
    }

    /// Catmull and Rom's cubic through four values in a row, `t` past the second.
    @inline(__always)
    static func cubic(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)
    }

    // MARK: The hand

    /// How the phone turned and moved from the reference to each frame. nil where too little can be tracked.
    struct Shake {
        /// Each frame's nine: the turn about x, y and z, each at the middle row and its change from there to the last,
        /// then the move, in metres.
        let frames: [[Double]]
        let halves: Double
        /// The LiDAR's unsure readings had to be used: the sure ones are too few or at one distance.
        let weak: Bool

        var moves: [(Double, Double, Double)] { frames.map { ($0[6], $0[7], $0[8]) } }

        /// What each of a frame's nine shifts the picture by at (`x`, `y`), in focal lengths from its middle, `r` of the
        /// way from the middle row to the last, `d` its inverse distance.
        @inline(__always)
        static func turn(_ p: [Double], _ x: Double, _ y: Double, _ r: Double) -> (Double, Double) {
            let a = p[0] + p[1] * r, b = p[2] + p[3] * r, c = p[4] + p[5] * r
            return (-a * (1 + x * x) + b * x * y + c * y, -a * x * y + b * (1 + y * y) - c * x)
        }

        init?(_ patches: Patches, _ tracks: [Patches.Track], _ eye: Eye, _ sure: Sure) {
            let all = patches.places.indices.filter { i in tracks.allSatisfy { $0.variance[i] < 0.08 * 0.08 } }
            guard tracks.count >= 1, all.count >= 150 else { return nil }
            let n = all.count, f = Double(eye.focal), half = Double(eye.h) / 2
            let xs = all.map { (Double(patches.places[$0].x) - Double(eye.cx)) / f }, ys = all.map { (Double(patches.places[$0].y) - Double(eye.cy)) / f }
            let rs = all.map { Double(patches.places[$0].y) / half - 1 }
            // What the LiDAR says at each.
            var says = [Double](repeating: 0, count: n), off = [Double](repeating: 0, count: n)
            let (sx, sy) = (Float(sure.inverse.w) / Float(eye.w), Float(sure.inverse.h) / Float(eye.h))
            for (k, i) in all.enumerated() {
                let (x, y) = ((Float(patches.places[i].x) + 0.5) * sx - 0.5, (Float(patches.places[i].y) + 0.5) * sy - 0.5)
                (says[k], off[k]) = (Double(sure.inverse.at(x, y)), Double(sure.around.at(x, y)))
            }
            let sound = (0..<n).filter { off[$0] < 0.05 }, near = sound.map { says[$0] }.sorted()
            let weak = Double(sound.count) < 0.06 * Double(patches.places.count) || near[near.count * 9 / 10] - near[near.count / 10] < 0.12
            let trust = off.map { o -> Double in weak ? (o < 0.25 ? 1 / (2.25 * o * o) : 0) : (o < 0.05 ? 1 / (o * o) : 0) }
            guard trust.contains(where: { $0 > 0 }) else { return nil }

            func fit(_ which: [Int]) -> (frames: [[Double]], d: [Double])? {
                let m = which.count
                // Each patch's shift in each frame, in focal lengths, and its weight.
                var u = [[Double]](), v = [[Double]](), w0 = [[Double]]()
                for t in which {
                    u.append(all.map { Double(tracks[t].x[$0]) / f }); v.append(all.map { Double(tracks[t].y[$0]) / f })
                    w0.append(all.map { f * f / (Double(tracks[t].variance[$0]) + 0.0004) })
                }
                var d = (0..<n).map { trust[$0] > 0 ? says[$0] : 0 }, weights = w0.map { row in (0..<n).map { trust[$0] > 0 ? row[$0] : 0 } }
                var frames = [[Double]](repeating: [Double](repeating: 0, count: 9), count: m), held = trust
                // How far each patch may be used to say how the phone moved: not one the LiDAR contradicts.
                var fair = [Double](repeating: 1, count: n)
                func posed(_ d: [Double]) -> Bool {
                    for k in 0..<m {
                        var a = [Double](repeating: 0, count: 81), b = [Double](repeating: 0, count: 9)
                        for i in 0..<n where weights[k][i] * fair[i] > 0 {
                            let (x, y, r, z, g) = (xs[i], ys[i], rs[i], d[i], weights[k][i] * fair[i])
                            let across = (-(1 + x * x), -(1 + x * x) * r, x * y, x * y * r, y, y * r, -z, 0.0, x * z)
                            let down = (-x * y, -x * y * r, 1 + y * y, (1 + y * y) * r, -x, -x * r, 0.0, -z, y * z)
                            withUnsafeBytes(of: across) { p in withUnsafeBytes(of: down) { q in
                                let p = p.bindMemory(to: Double.self), q = q.bindMemory(to: Double.self)
                                for s in 0..<9 {
                                    b[s] += g * (p[s] * u[k][i] + q[s] * v[k][i])
                                    for t in s..<9 { a[s * 9 + t] += g * (p[s] * p[t] + q[s] * q[t]) }
                                }
                            } }
                        }
                        for s in 0..<9 {
                            a[s * 9 + s] += s < 6 ? 1e-6 * f * f : 2500
                            for t in 0..<s { a[s * 9 + t] = a[t * 9 + s] }
                        }
                        guard let p = DepthFusion.solved(a, b) else { return false }
                        frames[k] = p
                    }
                    return true
                }
                /// What the frames alone say of a patch: its inverse distance times how surely, and that.
                func seen(_ i: Int) -> (Double, Double) {
                    var top = 0.0, under = 0.0
                    for k in 0..<m {
                        let p = frames[k], (tu, tv) = Self.turn(p, xs[i], ys[i], rs[i]), (eu, ev) = (-p[6] + p[8] * xs[i], -p[7] + p[8] * ys[i])
                        top += weights[k][i] * (eu * (u[k][i] - tu) + ev * (v[k][i] - tv))
                        under += weights[k][i] * (eu * eu + ev * ev)
                    }
                    return (top, under)
                }
                func against(_ i: Int, _ top: Double, _ under: Double) -> Double {
                    let e = top / under - says[i]
                    return e * e / (1 / trust[i] + 1 / under + 1e-4)
                }

                // Where to begin: the LiDAR reads a moment after the frames, and a thing that moved meanwhile is one great
                // wrong reading. So from a few parts of the picture at a time, and the start most of the readings agree with.
                let part = (0..<n).map { min(Int((xs[$0] * f + Double(eye.cx)) / Double(eye.w) * 4), 3) + 4 * min(Int((rs[$0] + 1) * 2), 3) }
                let parts = Set((0..<n).filter { trust[$0] > 0 }.map { part[$0] }).sorted()
                if parts.count > 5 {
                    var best = (cost: Double.infinity, frames: frames, fair: fair), seed: UInt64 = 7
                    let given = weights
                    for turn in 0..<40 {
                        var chosen = Set<Int>()
                        while chosen.count < min(5, parts.count - 1) {
                            seed = seed &* 6364136223846793005 &+ 1442695040888963407
                            chosen.insert(parts[Int((seed >> 33) % UInt64(parts.count))])
                        }
                        // The first start is from all of them.
                        fair = (0..<n).map { turn == 0 || chosen.contains(part[$0]) ? 1 : 0 }
                        weights = given
                        guard posed(d) else { continue }
                        weights = w0
                        var cost = 0.0, q = [Double](repeating: 0, count: n)
                        for i in 0..<n where trust[i] > 0 {
                            let (top, under) = seen(i)
                            guard under > 0 else { continue }
                            q[i] = against(i, top, under)
                            cost += min(q[i], 12)
                        }
                        if cost < best.cost { best = (cost, frames, q.map { 1 / ((1 + $0 / 6) * (1 + $0 / 6)) }) }
                    }
                    (frames, fair, weights) = (best.frames, best.fair, given)
                    for i in 0..<n { held[i] = trust[i] * fair[i] }
                }
                for step in 0..<70 {
                    guard posed(d) else { return nil }
                    if step == 0 { weights = w0 }
                    // Each patch's inverse distance from every frame and the LiDAR; and what does not fit counts less.
                    for i in 0..<n {
                        let (top, under) = seen(i)
                        // Where the frames say something else, as where a thing has gone from or come to since, the LiDAR is
                        // not believed, nor the patch.
                        if step >= 3, trust[i] > 0, under > 0 {
                            let q = against(i, top, under)
                            fair[i] = 1 / ((1 + q / 6) * (1 + q / 6))
                            held[i] = trust[i] * fair[i]
                        }
                        d[i] = (top + held[i] * says[i]) / max(under + held[i], 1e-9)
                        // No distance there is: something that moves by itself.
                        if d[i] > 6 || d[i] < -0.5 { fair[i] = 0 } else if trust[i] == 0 { fair[i] = 1 }
                        for k in 0..<m {
                            let p = frames[k], (tu, tv) = Self.turn(p, xs[i], ys[i], rs[i])
                            let (ru, rv) = (f * (u[k][i] - tu - d[i] * (-p[6] + p[8] * xs[i])), f * (v[k][i] - tv - d[i] * (-p[7] + p[8] * ys[i])))
                            let s = 1 + (ru * ru + rv * rv) / (0.08 * 0.08)
                            weights[k][i] = w0[k][i] / (s * s)
                        }
                    }
                }
                return (frames, d)
            }

            guard let whole = fit(Array(tracks.indices)), whole.frames.allSatisfy({ abs($0[6]) + abs($0[7]) + abs($0[8]) < 0.06 }) else { return nil }
            (frames, self.weak) = (whole.frames, weak)
            if tracks.count >= 2, let a = fit(tracks.indices.filter { $0 % 2 == 0 }), let b = fit(tracks.indices.filter { $0 % 2 == 1 }) {
                let apart = zip(a.d, b.d).map { abs($0 - $1) }.sorted()
                halves = apart[apart.count / 2]
            } else {
                halves = 0.02
            }
        }
    }

    /// Nine equations in nine unknowns (or as many as `b`), by elimination, each column's largest first.
    static func solved(_ matrix: [Double], _ right: [Double]) -> [Double]? {
        var a = matrix, b = right
        let n = b.count
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<max(n, c + 1) where abs(a[r * n + c]) > abs(a[p * n + c]) { p = r }
            guard abs(a[p * n + c]) > 1e-12 else { return nil }
            if p != c {
                for k in 0..<n { a.swapAt(c * n + k, p * n + k) }
                b.swapAt(c, p)
            }
            for r in (c + 1)..<max(n, c + 1) {
                let q = a[r * n + c] / a[c * n + c]
                if q == 0 { continue }
                for k in c..<n { a[r * n + k] -= q * a[c * n + k] }
                b[r] -= q * b[c]
            }
        }
        for c in (0..<n).reversed() {
            for k in (c + 1)..<max(n, c + 1) { b[c] -= a[c * n + k] * b[k] }
            b[c] /= a[c * n + c]
        }
        return b.allSatisfy(\.isFinite) ? b : nil
    }

    // MARK: Every pixel

    /// The inverse distances, a quarter of a frame's pixels each way, from what is known of them so far.
    struct Solve {
        private let guide: [Field]
        private let links: [(x: Field, y: Field)]
        private let says: Field, weight: Field
        private let cell: Double
        private(set) var inverse: Field

        init(_ ref: Green, _ eye: Eye, _ sure: Sure) {
            // Green twice: it is the least noisy, and most of what is seen.
            guide = [ref.sharp, ref.red ?? ref.sharp, ref.blue ?? ref.sharp].map { $0.halved().blurred(0.6) }
            let (w, h) = (guide[0].w, guide[0].h)
            links = Self.links(guide)
            says = sure.inverse.resized(w, h)
            let off = (sure.cell < 24 ? sure.around : sure.off).resized(w, h)
            weight = Field(w, h, off.v.map { 1 / ($0 * $0) })
            cell = sure.cell / 4
            inverse = Self.smooth(says, weight, links)
            inverse = settled(inverse, near: max(3, Int(cell.rounded())))
        }

        /// How alike each place is to the next along its row, and along its column, against how much the picture varies
        /// around; at every size from the largest down.
        private static func links(_ guide: [Field]) -> [(x: Field, y: Field)] {
            var g = guide, out: [(Field, Field)] = []
            for level in 0..<5 {
                if level > 0 { g = g.map { $0.halved() } }
                let (w, h) = (g[0].w, g[0].h), soft = g[0].blurred(2), first = g[0]
                let busy = Field(w, h, zip(first.v, soft.v).map { abs($0 - $1) }).blurred(6)
                func link(_ dx: Int, _ dy: Int) -> Field {
                    Field(w, h) { y, out in
                        guard y + dy < h else { return }
                        for x in 0..<(w - dx) {
                            let i = y * w + x, j = i + dx + dy * w, s = 1.2 * (busy.v[i] + busy.v[j] + 0.008)
                            out[x] = exp(-DepthFusion.apart(g, i, j) / (s * s)) + 1e-3
                        }
                    }
                }
                out.append((link(1, 0), link(0, 1)))
            }
            return out
        }

        /// One round of the shake: what the frames say of each place about what is thought of it now, joined with the LiDAR.
        mutating func add(_ shake: Shake, _ others: [(picture: Field, top: Float)], _ ref: Green, _ eye: Eye, floor: Double) {
            let (w, h) = (eye.w, eye.h), now = inverse.resized(w, h), r = ref.sharp, f = Double(eye.focal)
            var under = Field(w, h), top = Field(w, h)
            for (k, other) in others.enumerated() {
                let p = shake.frames[k], o = other.picture
                var slope = Field(w, h)
                var error = Field(w, h, of: .nan)
                slope.v.withUnsafeMutableBufferPointer { slope in error.v.withUnsafeMutableBufferPointer { error in
                    o.v.withUnsafeBufferPointer { o in r.v.withUnsafeBufferPointer { r in
                        Parallel.each(h) { y in
                            guard y > 0, y < h - 1 else { return }
                            let v = (Double(y) - Double(eye.cy)) / f, row = Double(y) / (Double(h) / 2) - 1
                            for x in 1..<(w - 1) {
                                let u = (Double(x) - Double(eye.cx)) / f, i = y * w + x
                                let (tu, tv) = Shake.turn(p, u, v, row), eu = Float(f * (-p[6] + p[8] * u)), ev = Float(f * (-p[7] + p[8] * v))
                                let px = Float(x) + Float(f * tu) + now.v[i] * eu, py = Float(y) + Float(f * tv) + now.v[i] * ev
                                guard px >= 2, py >= 2, px < Float(w - 3), py < Float(h - 3), r[i] < ref.top else { continue }
                                let ix = Int(px), iy = Int(py), cx = DepthFusion.cubic(px - Float(ix)), cy = DepthFusion.cubic(py - Float(iy))
                                var s: Float = 0
                                for j in 0..<4 {
                                    let at = (iy + j - 1) * w + ix - 1
                                    s += cy[j] * (cx * SIMD4(o[at], o[at + 1], o[at + 2], o[at + 3])).sum()
                                }
                                guard s < other.top else { continue }
                                error[i] = r[i] - s
                                slope[i] = 0.5 * ((r[i + 1] - r[i - 1]) * eu + (r[i + w] - r[i - w]) * ev)
                            }
                        }
                    } }
                } }
                // Less what is off all around: the light changed, not the place.
                let held = Field(w, h, error.v.map { $0.isNaN ? 0 : $0 })
                let wide = held.halved().halved().blurred(3).resized(w, h)
                let e = Field(w, h, zip(held.v, wide.v).map { $0 - $1 })
                let noise = Field(w, h, e.v.map { $0 * $0 }).blurred(3), usual = noise.quantile(0.5) + 9e-6
                under.v.withUnsafeMutableBufferPointer { under in top.v.withUnsafeMutableBufferPointer { top in
                    Parallel.each(h) { y in
                        for i in (y * w)..<((y + 1) * w) where !error.v[i].isNaN {
                            // A place the model does not explain, something that moved, counts little.
                            let s = noise.v[i] + 9e-6, g = 3 * usual / ((s + usual) * (s + 3 * usual))
                            under[i] += g * slope.v[i] * slope.v[i]
                            top[i] += g * slope.v[i] * e.v[i]
                        }
                    }
                } }
            }
            under = under.blurred(1.6)
            top = top.blurred(1.6)
            // No place better than 0.03 of a pixel in all the frames together.
            let moved = shake.moves.reduce(0) { $0 + $1.0 * $1.0 + $1.1 * $1.1 } * f * f, least = Float(9e-4 / max(moved, 1e-9))
            let (qw, qh) = (inverse.w, inverse.h), here = inverse, lo = here.extreme(2, most: false), hi = here.extreme(2, most: true), known = Float(floor * floor)
            var both = Field(qw, qh), joined = Field(qw, qh)
            both.v.withUnsafeMutableBufferPointer { both in joined.v.withUnsafeMutableBufferPointer { joined in
                Parallel.each(qh) { y in
                    for x in 0..<qw {
                        let i = y * qw + x
                        var sum: Float = 0, value: Float = 0
                        for j in (2 * y)..<min(2 * y + 2, h) { for k in (2 * x)..<min(2 * x + 2, w) {
                            let at = j * w + k, n = under.v[at]
                            guard n > 0 else { continue }
                            let g = 11 / (1 / (0.35 * n) + least)
                            sum += g
                            value += g * (now.v[at] + top.v[at] / n)
                        } }
                        var a = weight.v[i]
                        // Past its range the LiDAR says no more than "at least so far": what is farther is not held to it.
                        if says.v[i] < 0.2, sum <= 0 || value / sum < says.v[i] + 0.05 { a *= 0.01 }
                        guard sum > 0 else { (both[i], joined[i]) = (a, says.v[i]); continue }
                        let seen = min(max(value / sum, here.v[i] - 0.25), here.v[i] + 0.25)
                        // Near a step a pixel's surroundings hold both sides: there the picture's edge decides.
                        let step = (hi.v[i] - lo.v[i]) / (0.05 * hi.v[i] + 0.02), b = 1 / (1 / sum + known) / (1 + step * step)
                        // The LiDAR a moment later, as in `Shake`.
                        let e = value / sum - says.v[i], q = e * e / (1 / a + 1 / b + 1e-4)
                        a /= (1 + q / 6) * (1 + q / 6)
                        (both[i], joined[i]) = (a + b, (a * says.v[i] + b * seen) / (a + b))
                    }
                }
            } }
            var next = Self.smooth(joined, both, links)
            for i in next.v.indices { next.v[i] = max(next.v[i], DepthFusion.farthest) }
            inverse = settled(next, near: 3)
        }

        /// Steps put where the picture's are: the median of the places around, by likeness and by how far from a step.
        private func settled(_ d: Field, near: Int) -> Field {
            let r = min(max(Int((3 * cell).rounded()), 8), 24)
            return median(median(d, reach: r, near: near, step: r < 14 ? 2 : 4), reach: 8, near: 3, step: 2)
        }

        private func median(_ d: Field, reach r: Int, near: Int, step: Int) -> Field {
            let (w, h) = (d.w, d.h), lo = d.extreme(near, most: false), hi = d.extreme(near, most: true)
            let sound = Field(w, h, zip(lo.v, hi.v).map { let s = ($1 - $0) / (0.06 * $1 + 0.02); return 1 / (1 + s * s) + 1e-3 })
            let least = d.extreme(r, most: false), most = d.extreme(r, most: true), wide = 2 * (0.6 * Float(r)) * (0.6 * Float(r))
            var around: [(x: Int, y: Int, g: Float)] = []
            for y in stride(from: -r, through: r, by: step) { for x in stride(from: -r, through: r, by: step) where x * x + y * y <= r * r {
                around.append((x, y, exp(-Float(x * x + y * y) / wide)))
            } }
            return Field(w, h) { y, out in
                var found = [(d: Float, g: Float)](repeating: (0, 0), count: around.count)
                for x in 0..<w {
                    let i = y * w + x
                    // Nothing to choose between.
                    guard most.v[i] - least.v[i] > 0.03 * most.v[i] + 0.01 else { out[x] = d.v[i]; continue }
                    var sum: Float = 0
                    for (k, a) in around.enumerated() {
                        let j = min(max(y + a.y, 0), h - 1) * w + min(max(x + a.x, 0), w - 1)
                        let g = sound.v[j] * a.g * exp(-DepthFusion.apart(guide, i, j) / 0.0009)
                        found[k] = (d.v[j], g)
                        sum += g
                    }
                    found.sort { $0.d < $1.d }
                    var run: Float = 0
                    out[x] = d.v[i]
                    for v in found {
                        run += v.g
                        if run >= sum / 2 { out[x] = v.d; break }
                    }
                }
            }
        }

        /// What `says` says, as surely as `weight`, joined into surfaces: neighbours alike in the picture go on along the
        /// slope around them, and a step costs little once it is one. From the coarsest size to the finest.
        private static func smooth(_ says: Field, _ weight: Field, _ links: [(x: Field, y: Field)]) -> Field {
            var levels = [(says, weight)]
            for _ in 1..<links.count {
                let (s, g) = levels.last!
                let sum = g.halved(), both = Field(s.w, s.h, zip(s.v, g.v).map { $0 * $1 }).halved()
                levels.append((Field(sum.w, sum.h, zip(both.v, sum.v).map { $0 / max($1, 1e-12) }), Field(sum.w, sum.h, sum.v.map { 4 * $0 })))
            }
            var d: Field?
            for (level, (s, g)) in levels.enumerated().reversed() {
                let from: Field
                if let d {
                    from = Field(s.w, s.h) { y, out in for x in out.indices { out[x] = d.v[(y / 2) * d.w + x / 2] } }.blurred(0.7)
                } else {
                    let sum = g.v.reduce(0.0) { $0 + Double($1) }, all = zip(s.v, g.v).reduce(0.0) { $0 + Double($1.0) * Double($1.1) }
                    from = Field(s.w, s.h, of: Float(all / max(sum, 1e-12)))
                }
                d = relaxed(from, s, g, links[level])
            }
            return d!
        }

        private static func relaxed(_ from: Field, _ says: Field, _ weight: Field, _ link: (x: Field, y: Field)) -> Field {
            let (w, h) = (from.w, from.h), strength: Float = 1e5, step: Float = 0.003
            var d = from
            /// The slope around, from the neighbours that are of one surface.
            func along(_ dx: Int, _ dy: Int, _ l: Field) -> (step: Field, slope: Field) {
                let jump = Field(w, h) { y, out in
                    guard y + dy < h else { return }
                    for x in 0..<(w - dx) { out[x] = d.v[(y + dy) * w + x + dx] - d.v[y * w + x] }
                }
                let one = Field(w, h, zip(l.v, jump.v).map { let s = $1 / (2 * step), q = s * s; return $0 / (1 + q * q) })
                let a = Field(w, h, zip(one.v, jump.v).map { $0 * $1 }).blurred(4), b = one.blurred(4)
                return (jump, Field(w, h, zip(a.v, b.v).map { $0 / ($1 + 1e-3) }))
            }
            for _ in 0..<5 {
                let (jx, sx) = along(1, 0, link.x), (jy, sy) = along(0, 1, link.y)
                func hold(_ l: Field, _ j: Field, _ s: Field) -> Field {
                    Field(w, h) { y, out in for x in 0..<w { let i = y * w + x, q = (j.v[i] - s.v[i]) / step; out[x] = strength * l.v[i] / (1 + q * q) } }
                }
                let rx = hold(link.x, jx, sx), ry = hold(link.y, jy, sy)
                // (weight + links) z; and the same with what the slopes ask for taken off.
                func apply(_ z: Field, less sloped: Bool = false) -> Field {
                    z.v.withUnsafeBufferPointer { z in rx.v.withUnsafeBufferPointer { rx in ry.v.withUnsafeBufferPointer { ry in
                        Field(w, h) { y, out in
                            for x in 0..<w {
                                let i = y * w + x, c = z[i]
                                var o = weight.v[i] * c
                                if x > 0 { o += rx[i - 1] * (c - z[i - 1] - (sloped ? sx.v[i - 1] : 0)) }
                                if x < w - 1 { o -= rx[i] * (z[i + 1] - c - (sloped ? sx.v[i] : 0)) }
                                if y > 0 { o += ry[i - w] * (c - z[i - w] - (sloped ? sy.v[i - w] : 0)) }
                                if y < h - 1 { o -= ry[i] * (z[i + w] - c - (sloped ? sy.v[i] : 0)) }
                                out[x] = o
                            }
                        }
                    } } }
                }
                func dot(_ a: Field, _ b: Field) -> Double {
                    var rows = [Double](repeating: 0, count: h)
                    rows.withUnsafeMutableBufferPointer { rows in
                        Parallel.each(h) { y in
                            var s: Float = 0
                            for i in (y * w)..<((y + 1) * w) { s += a.v[i] * b.v[i] }
                            rows[y] = Double(s)
                        }
                    }
                    return rows.reduce(0, +)
                }
                let own = Field(w, h) { y, out in
                    for x in 0..<w {
                        let i = y * w + x
                        out[x] = weight.v[i] + rx.v[i] + ry.v[i] + (x > 0 ? rx.v[i - 1] : 0) + (y > 0 ? ry.v[i - w] : 0)
                    }
                }
                let start = apply(d, less: true)
                var left = Field(w, h) { y, out in for x in 0..<w { let i = y * w + x; out[x] = weight.v[i] * says.v[i] - start.v[i] } }
                func eased(_ r: Field) -> Field { Field(w, h) { y, out in for x in 0..<w { let i = y * w + x; out[x] = r.v[i] / max(own.v[i], 1e-9) } } }
                var z = eased(left), p = z, rz = dot(left, z)
                for _ in 0..<40 {
                    let q = apply(p), pq = dot(p, q)
                    guard pq > 1e-20, rz > 1e-12 else { break }
                    let a = Float(rz / pq)
                    d = Field(w, h) { y, out in for x in 0..<w { let i = y * w + x; out[x] = d.v[i] + a * p.v[i] } }
                    left = Field(w, h) { y, out in for x in 0..<w { let i = y * w + x; out[x] = left.v[i] - a * q.v[i] } }
                    z = eased(left)
                    let next = dot(left, z), b = Float(next / rz)
                    p = Field(w, h) { y, out in for x in 0..<w { let i = y * w + x; out[x] = z.v[i] + b * p.v[i] } }
                    rz = next
                }
            }
            return d
        }
    }

    /// How unlike two places of a picture are, squared: green counts twice.
    @inline(__always)
    static func apart(_ g: [Field], _ i: Int, _ j: Int) -> Float {
        let (a, b, c) = (g[0].v[i] - g[0].v[j], g[1].v[i] - g[1].v[j], g[2].v[i] - g[2].v[j])
        return (2 * a * a + b * b + c * c) / 3
    }
}
