// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Every frame's rotation, each lens's focal length and distortion, fitted together to the things the frames both see
// (docs/PANORAMA.md, "Adjusting them together"): a bundle adjustment as Brown and Lowe's ("Automatic panoramic image
// stitching using invariant features", IJCV 2007), over matches found near where `Align` left the frames (Match.swift),
// each match counting less the farther off it is (Huber's loss), by Levenberg and Marquardt's method. The phone's
// motion holds what the pictures say nothing about: a frame stays near where it came in looking, and two frames taken
// one after the other near the turn the motion measured between them (a gyroscope drifts over a minute, not over a
// second). Where a turn alone leaves the frames far apart and the motion says how they were turned, the camera's own
// move between them is fitted too, against one smooth surface through what it saw (Lens.swift, `Surface`): the frames
// stay turned as the motion said, and stand where the pictures say. What is left after it goes to each frame's warp.
// Plain Swift, tested on Linux.

import Foundation
import Still

public enum Adjust {
    public struct Options: Sendable {
        /// Fit each lens's focal length and distortion: a lens three frames or more were taken with.
        public var lens = true
        /// Fit what is left to each frame's warp.
        public var warp = true
        /// How far a focal length may be from what its frame says, as a share (one standard deviation).
        public var focalSigma = 0.02
        /// How far a frame may turn from where it came in looking, radians.
        public var rotationSigma = 1.0 * Double.pi / 180
        /// How far two frames taken one after the other may turn against what the motion said between them, radians.
        public var relativeSigma = 0.3 * Double.pi / 180
        /// How far off a match counts less and less from: in pixels for a match known to a pixel, twice that for one
        /// known to two (Match.swift).
        public var huber = 2.0
        /// The least correlation a match needs.
        public var least: Float = 0.8
        /// Find where the camera stood for each frame (`Surface`), when a turn alone leaves the frames apart and the
        /// phone's motion says how they were turned.
        public var stand = true
        /// How far the camera may have stood from where it stood for the middle frame, as a share of the distance to
        /// what it saw; and how far between two frames taken one after the other (one standard deviation each).
        public var standSigma = 0.5
        public var stepSigma = 0.15
        /// The matches' median weighed distance above which the camera's move is tried; and the share of it the move
        /// must bring the matches it was not fitted to within, to be kept.
        public var standAbove = 1.0
        public var standGain = 0.7
        /// The least a frame's own matches must say (two things for a match known both ways, one for an edge) for
        /// the camera's move to be tried at all.
        public var standSays = 60

        public init() {}

        /// For photos taken beforehand: their focal lengths come from what each file says of its lens, to a few
        /// parts in a hundred.
        public static var photos: Options {
            var o = Options()
            o.focalSigma = 0.05
            return o
        }
    }

    /// What a lens was found to be: its focal length against what the frames said, and its distortion.
    public struct Lens: Sendable, Equatable {
        public var focal: Double
        public var k1: Double
        public var k2: Double
    }

    public struct Report: Sendable {
        public var pairs = 0
        public var matches = 0
        /// Matches kept: the others were too far off (things that moved, or matched wrongly).
        public var used = 0
        /// How far matched things are from where the frames put them, pixels (the median): as the frames came in,
        /// adjusted, and with their warps.
        public var before = 0.0
        public var after = 0.0
        public var remaining = 0.0
        public var lenses: [String: Lens] = [:]
        /// Degrees each frame was turned.
        public var turned: [Double] = []
        /// Each frame's largest warp, pixels.
        public var warped: [Double] = []
        /// When the frames are placed by where the camera stood as well as how it was turned: the surface fitted to
        /// what it saw, and the farthest it stood from where it stood for the middle frame, as a share of the
        /// distance to the surface. A number of the model's, not a measure of the hand: before a far landscape the
        /// same terms take up what else a turn does not say (a frame's own small error of projection).
        public var surface: Surface?
        public var stood = 0.0
        /// When the camera's move was tried: how far the matches it was not fitted to were (the median, each weighed
        /// by how surely it is known), with a turn alone and with the move.
        public var tried: (turn: Double, move: Double)?

        public var notes: String {
            guard used > 0 else { return "not adjusted: \(matches) matches in \(pairs) pairs" }
            var s = String(format: "adjusted on %d of %d matches in %d pairs: %.2f px apart, then %.2f", used, matches, pairs, before, after)
            for (name, l) in lenses.sorted(by: { $0.key < $1.key }) {
                s += String(format: "; %@ focal × %.4f, distortion %.4f, %.4f", name, l.focal, l.k1, l.k2)
            }
            if surface != nil {
                s += String(format: "; a turn alone left the frames apart: each is placed by where the camera stood too, before one surface fitted to the matches (up to %.3f of its distance)", stood)
            }
            if let tried {
                s += String(format: "%@ (the matches kept aside: %.2f with a turn alone, %.2f with where the camera stood%@)",
                            surface == nil ? "; where the camera stood was tried" : "", tried.turn, tried.move,
                            surface == nil ? ", and not kept" : "")
            }
            let most = warped.max() ?? 0
            if most > 0 { s += String(format: "; warped by up to %.1f px, %.2f px left", most, remaining) }
            return s
        }
    }

    // MARK: The model

    /// A rotation held in place (Rotation's is an array: one made for every match of every step is too slow).
    struct M3 {
        var m: (Double, Double, Double, Double, Double, Double, Double, Double, Double)

        init(_ r: Rotation) { let a = r.m; m = (a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8]) }
        init(_ m: (Double, Double, Double, Double, Double, Double, Double, Double, Double)) { self.m = m }

        var rotation: Rotation { Rotation([m.0, m.1, m.2, m.3, m.4, m.5, m.6, m.7, m.8]) }

        @inline(__always)
        func apply(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
            (m.0 * v.0 + m.1 * v.1 + m.2 * v.2, m.3 * v.0 + m.4 * v.1 + m.5 * v.2, m.6 * v.0 + m.7 * v.1 + m.8 * v.2)
        }

        /// The other way: by the transpose.
        @inline(__always)
        func back(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
            (m.0 * v.0 + m.3 * v.1 + m.6 * v.2, m.1 * v.0 + m.4 * v.1 + m.7 * v.2, m.2 * v.0 + m.5 * v.1 + m.8 * v.2)
        }

        var transposed: M3 { M3((m.0, m.3, m.6, m.1, m.4, m.7, m.2, m.5, m.8)) }

        static func * (a: M3, b: M3) -> M3 {
            let (p, q) = (a.m, b.m)
            return M3((p.0 * q.0 + p.1 * q.3 + p.2 * q.6, p.0 * q.1 + p.1 * q.4 + p.2 * q.7, p.0 * q.2 + p.1 * q.5 + p.2 * q.8,
                       p.3 * q.0 + p.4 * q.3 + p.5 * q.6, p.3 * q.1 + p.4 * q.4 + p.5 * q.7, p.3 * q.2 + p.4 * q.5 + p.5 * q.8,
                       p.6 * q.0 + p.7 * q.3 + p.8 * q.6, p.6 * q.1 + p.7 * q.4 + p.8 * q.7, p.6 * q.2 + p.7 * q.5 + p.8 * q.8))
        }

        /// `Rotation.turn`, in place.
        @inline(__always)
        static func turn(_ a: (Double, Double, Double)) -> M3 {
            let t = (a.0 * a.0 + a.1 * a.1 + a.2 * a.2).squareRoot()
            guard t > 1e-15 else { return M3((1, 0, 0, 0, 1, 0, 0, 0, 1)) }
            let (x, y, z) = (a.0 / t, a.1 / t, a.2 / t)
            let c = Steady.cos(t), s = Steady.sin(t), C = 1 - c
            return M3((c + x * x * C, x * y * C - z * s, x * z * C + y * s,
                       y * x * C + z * s, c + y * y * C, y * z * C - x * s,
                       z * x * C - y * s, z * y * C + x * s, c + z * z * C))
        }
    }

    /// A frame's camera: its focal length, its middle, its lens.
    struct Optics {
        var focal: Double
        var cx: Double
        var cy: Double
        var lens: Distortion
    }

    /// Where `b` sees what `a` has at `p`: as `Frame.direction` then `Frame.project`, without the warps. With a
    /// `surface`, the cameras stood at `ca` and `cb`: a's ray to the surface, the point seen from b.
    @inline(__always)
    static func transfer(_ p: (Double, Double), _ ra: M3, _ oa: Optics, _ rb: M3, _ ob: Optics,
                         _ ca: (Double, Double, Double) = (0, 0, 0), _ cb: (Double, Double, Double) = (0, 0, 0),
                         _ surface: Surface? = nil) -> (Double, Double)? {
        var xn = (p.0 + 0.5 - oa.cx) / oa.focal, yn = (p.1 + 0.5 - oa.cy) / oa.focal
        if !oa.lens.isNone { (xn, yn) = oa.lens.undistort(xn, yn) }
        var ray = ra.back((xn, yn, 1))
        if let surface {
            guard let point = surface.point(from: ca, along: ray) else { return nil }
            ray = (point.0 - cb.0, point.1 - cb.1, point.2 - cb.2)
        }
        let v = rb.apply(ray)
        guard v.2 > 1e-6 else { return nil }
        var x = v.0 / v.2, y = v.1 / v.2
        if !ob.lens.isNone {
            guard let drawn = ob.lens.distort(x, y) else { return nil }
            (x, y) = drawn
        }
        return (ob.focal * x + ob.cx - 0.5, ob.focal * y + ob.cy - 0.5)
    }

    /// What is fitted, and to what.
    struct Problem {
        var matches: [Match]
        var keep: [Bool]
        /// Where each frame came in looking, and what the motion said of each, if it said.
        let prior: [M3]
        let said: [M3]?
        /// Each frame's camera as it came in, and its lens's place among the lenses.
        let base: [Optics]
        let lensOf: [Int]
        /// Where each frame's three numbers and each lens's three are among the unknowns; −1, held.
        let frameSlot: [Int]
        let lensSlot: [Int]
        /// Where each frame's place (three numbers) and the surface's four are; −1, held or not fitted at all.
        let standSlot: [Int]
        let surfaceSlot: Int
        let count: Int
        let options: Options
        var rotations: [M3]
        /// Each lens: the log of its focal length against the frames', k1, k2.
        var lenses: [(s: Double, k1: Double, k2: Double)]
        /// Where the camera stood for each frame, and the surface it saw: nil, a turn alone.
        var stands: [(Double, Double, Double)]
        var surface: Surface?

        static let k1Sigma = 0.3, k2Sigma = 0.15
        /// How far the surface may be from a sphere (each of its four numbers; one standard deviation).
        static let surfaceSigma = 1.0
        /// The unknowns a match touches: its two frames' turns, their lenses, their places, the surface.
        static let touched = 22

        /// `moves`: the camera's own move between frames is fitted too, against a surface (a sphere to begin with).
        init(_ frames: [Frame], prior: [Rotation], said: [Rotation]?, root: Int, lensOf: [Int], free: [Bool], options: Options,
             moves: Bool = false) {
            (matches, keep) = ([], [])
            self.prior = prior.map(M3.init)
            self.said = said.map { $0.map(M3.init) }
            base = frames.map { Optics(focal: $0.camera.focal, cx: $0.camera.cx, cy: $0.camera.cy, lens: .none) }
            self.lensOf = lensOf
            var next = 0
            frameSlot = frames.indices.map { i in
                guard i != root else { return -1 }
                next += 3
                return next - 3
            }
            lensSlot = free.map { isFree in
                guard isFree else { return -1 }
                next += 3
                return next - 3
            }
            standSlot = frames.indices.map { i in
                guard moves, i != root else { return -1 }
                next += 3
                return next - 3
            }
            if moves {
                surfaceSlot = next
                next += 4
            } else {
                surfaceSlot = -1
            }
            stands = Array(repeating: (0, 0, 0), count: frames.count)
            surface = moves ? .sphere : nil
            count = next
            self.options = options
            rotations = frames.map { M3($0.rotation) }
            lenses = free.indices.map { l in
                let first = frames.indices.first { lensOf[$0] == l }.map { frames[$0].distortion } ?? .none
                return (0, first.k1, first.k2)
            }
        }

        @inline(__always)
        func optics(_ i: Int, _ l: (s: Double, k1: Double, k2: Double)) -> Optics {
            Optics(focal: base[i].focal * Steady.exp(l.s), cx: base[i].cx, cy: base[i].cy, lens: Distortion(k1: l.k1, k2: l.k2))
        }

        func optics(_ i: Int) -> Optics { optics(i, lenses[lensOf[i]]) }

        /// How far each match is from where the frames put it: each way weighed by how surely the match is known
        /// there (`Match.weighed`: pixels for one known to a pixel), which is what the fit makes least, and in plain
        /// pixels (an edge's across itself: where along it the match fell says nothing); nil where the frames put
        /// it nowhere.
        func distances() -> [(weighed: Double, pixels: Double)?] {
            let all = base.indices.map { optics($0) }
            return matches.map { m in
                guard let q = Adjust.transfer(m.pa, rotations[m.a], all[m.a], rotations[m.b], all[m.b], stands[m.a], stands[m.b], surface) else { return nil }
                let w = m.weighed(q)
                let (rx, ry) = (q.0 - m.pb.x, q.1 - m.pb.y)
                return ((w.0 * w.0 + w.1 * w.1).squareRoot(),
                        m.sure.across > 0 ? (rx * rx + ry * ry).squareRoot() : abs(rx * m.axis.x + ry * m.axis.y))
            }
        }

        /// The median weighed distance of every match, kept or not: how well the frames fit what they both see.
        func spread() -> Double {
            let d = distances().map { $0?.weighed ?? .infinity }.sorted()
            return d.isEmpty ? 0 : d[d.count / 2]
        }

        /// The median weighed distance of the matches kept.
        func median() -> Double {
            let d = zip(distances(), keep).compactMap { $1 ? $0?.weighed : nil }.sorted()
            return d.isEmpty ? 0 : d[d.count / 2]
        }

        /// The median distance in pixels of the matches kept that say it best: those known both ways on the finest
        /// pictures any was found on; of all the matches kept when none is known both ways.
        func pixels() -> Double {
            let finest = zip(matches, keep).compactMap { $1 && $0.sure.across > 0 ? $0.scale : nil }.min()
            var d: [Double] = []
            for ((m, kept), distance) in zip(zip(matches, keep), distances()) where kept {
                guard let distance else { continue }
                if let finest, !(m.sure.across > 0 && m.scale == finest) { continue }
                d.append(distance.pixels)
            }
            d.sort()
            return d.isEmpty ? 0 : d[d.count / 2]
        }

        /// What is made least: half the matches' squared weighed distances (Huber's beyond `huber`) and the priors'.
        func cost() -> Double {
            let delta = options.huber
            var sum = 0.0
            for (d, kept) in zip(distances(), keep) where kept {
                // A match the frames put nowhere: free for a turn alone (it is behind the camera); with a surface, as
                // dear as one a hundred pixels off, or the fit would turn the surface away from what it cannot bring together.
                guard let d = d?.weighed else {
                    if surface != nil { sum += delta * (100 - delta / 2) }
                    continue
                }
                sum += d <= delta ? d * d / 2 : delta * (d - delta / 2)
            }
            return sum + priors(nil, nil)
        }

        /// The priors' cost; and, given `h` and `g`, their share of the normal equations.
        func priors(_ h: UnsafeMutableBufferPointer<Double>?, _ g: UnsafeMutableBufferPointer<Double>?) -> Double {
            var sum = 0.0
            let n = count
            let wr = 1 / (options.rotationSigma * options.rotationSigma)
            for i in rotations.indices where frameSlot[i] >= 0 {
                let v = (rotations[i] * prior[i].transposed).rotation.vector
                sum += wr * (v.0 * v.0 + v.1 * v.1 + v.2 * v.2) / 2
                if let h, let g {
                    let s = frameSlot[i]
                    for (k, value) in [v.0, v.1, v.2].enumerated() {
                        h[(s + k) * n + s + k] += wr
                        g[s + k] += wr * value
                    }
                }
            }
            if let said {
                let w = 1 / (options.relativeSigma * options.relativeSigma)
                for i in 0..<(rotations.count - 1) {
                    let j = i + 1
                    let a = rotations[j] * rotations[i].transposed
                    let v = (a * (said[j] * said[i].transposed).transposed).rotation.vector
                    sum += w * (v.0 * v.0 + v.1 * v.1 + v.2 * v.2) / 2
                    guard let h, let g else { continue }
                    let (si, sj) = (frameSlot[i], frameSlot[j])
                    let vv = [v.0, v.1, v.2]
                    // The turn of j adds to it as it is; the turn of i, taken back through the turn between them.
                    let am = [a.m.0, a.m.1, a.m.2, a.m.3, a.m.4, a.m.5, a.m.6, a.m.7, a.m.8]
                    if sj >= 0 { for k in 0..<3 { h[(sj + k) * n + sj + k] += w; g[sj + k] += w * vv[k] } }
                    if si >= 0 {
                        for k in 0..<3 {
                            h[(si + k) * n + si + k] += w
                            g[si + k] -= w * (am[k] * vv[0] + am[3 + k] * vv[1] + am[6 + k] * vv[2])
                        }
                    }
                    if si >= 0, sj >= 0 {
                        for r in 0..<3 { for c in 0..<3 { h[(sj + r) * n + si + c] -= w * am[r * 3 + c]; h[(si + c) * n + sj + r] -= w * am[r * 3 + c] } }
                    }
                }
            }
            for (l, lens) in lenses.enumerated() where lensSlot[l] >= 0 {
                let s = lensSlot[l]
                let weights = [1 / (options.focalSigma * options.focalSigma), 1 / (Problem.k1Sigma * Problem.k1Sigma), 1 / (Problem.k2Sigma * Problem.k2Sigma)]
                for (k, value) in [lens.s, lens.k1, lens.k2].enumerated() {
                    sum += weights[k] * value * value / 2
                    if let h, let g { h[(s + k) * n + s + k] += weights[k]; g[s + k] += weights[k] * value }
                }
            }
            guard let surface, surfaceSlot >= 0 else { return sum }
            // The camera stood near where it stood for the middle frame, and nearer still where it stood a moment
            // before (a hand does not jump): a frame nothing else places stands between its neighbours in time.
            let wc = 1 / (options.standSigma * options.standSigma), ws = 1 / (options.stepSigma * options.stepSigma)
            for i in stands.indices {
                let c = [stands[i].0, stands[i].1, stands[i].2]
                let s = standSlot[i]
                if s >= 0 {
                    for k in 0..<3 {
                        sum += wc * c[k] * c[k] / 2
                        if let h, let g { h[(s + k) * n + s + k] += wc; g[s + k] += wc * c[k] }
                    }
                }
                guard i + 1 < stands.count else { continue }
                let d = [stands[i + 1].0 - c[0], stands[i + 1].1 - c[1], stands[i + 1].2 - c[2]]
                let t = standSlot[i + 1]
                for k in 0..<3 {
                    sum += ws * d[k] * d[k] / 2
                    guard let h, let g else { continue }
                    if t >= 0 { h[(t + k) * n + t + k] += ws; g[t + k] += ws * d[k] }
                    if s >= 0 { h[(s + k) * n + s + k] += ws; g[s + k] -= ws * d[k] }
                    if s >= 0, t >= 0 { h[(s + k) * n + t + k] -= ws; h[(t + k) * n + s + k] -= ws }
                }
            }
            // The surface near a sphere: what nothing says otherwise (cameras that did not move say nothing of it).
            let wf = 1 / (Problem.surfaceSigma * Problem.surfaceSigma)
            for (k, value) in [surface.round - 1, surface.x, surface.y, surface.z].enumerated() {
                sum += wf * value * value / 2
                if let h, let g { h[(surfaceSlot + k) * n + surfaceSlot + k] += wf; g[surfaceSlot + k] += wf * value }
            }
            return sum
        }

        /// The normal equations at where the frames are: JᵀWJ and JᵀWr, the derivatives by differences.
        func linearised() -> (h: [Double], g: [Double]) {
            let n = count, total = matches.count
            var res = [Double](repeating: 0, count: total * 2)
            let width = Problem.touched * 2
            var jac = [Double](repeating: 0, count: total * width)
            var ok = [Bool](repeating: false, count: total)
            let all = base.indices.map { optics($0) }
            let chunk = 256
            res.withUnsafeMutableBufferPointer { res in
                jac.withUnsafeMutableBufferPointer { jac in
                    ok.withUnsafeMutableBufferPointer { ok in
                        Parallel.each((total + chunk - 1) / chunk) { c in
                            let e = 1e-6
                            for k in (c * chunk)..<min(total, (c + 1) * chunk) where keep[k] {
                                let m = matches[k]
                                let (ra, rb, oa, ob) = (rotations[m.a], rotations[m.b], all[m.a], all[m.b])
                                let (ca, cb, f) = (stands[m.a], stands[m.b], surface)
                                guard let q = Adjust.transfer(m.pa, ra, oa, rb, ob, ca, cb, f) else { continue }
                                ok[k] = true
                                let at = m.weighed(q)
                                (res[k * 2], res[k * 2 + 1]) = at
                                func put(_ slot: Int, _ moved: (Double, Double)?) {
                                    guard let moved else { return }
                                    let there = m.weighed(moved)
                                    jac[k * width + slot * 2] = (there.0 - at.0) / e
                                    jac[k * width + slot * 2 + 1] = (there.1 - at.1) / e
                                }
                                for axis in 0..<3 {
                                    let t = M3.turn((axis == 0 ? e : 0, axis == 1 ? e : 0, axis == 2 ? e : 0))
                                    if frameSlot[m.a] >= 0 { put(axis, Adjust.transfer(m.pa, t * ra, oa, rb, ob, ca, cb, f)) }
                                    if frameSlot[m.b] >= 0 { put(3 + axis, Adjust.transfer(m.pa, ra, oa, t * rb, ob, ca, cb, f)) }
                                }
                                if let f, surfaceSlot >= 0 {
                                    for axis in 0..<3 {
                                        let step = (axis == 0 ? e : 0, axis == 1 ? e : 0, axis == 2 ? e : 0)
                                        if standSlot[m.a] >= 0 {
                                            put(12 + axis, Adjust.transfer(m.pa, ra, oa, rb, ob, (ca.0 + step.0, ca.1 + step.1, ca.2 + step.2), cb, f))
                                        }
                                        if standSlot[m.b] >= 0 {
                                            put(15 + axis, Adjust.transfer(m.pa, ra, oa, rb, ob, ca, (cb.0 + step.0, cb.1 + step.1, cb.2 + step.2), f))
                                        }
                                    }
                                    for which in 0..<4 {
                                        var nudged = f
                                        switch which { case 0: nudged.round += e; case 1: nudged.x += e; case 2: nudged.y += e; default: nudged.z += e }
                                        put(18 + which, Adjust.transfer(m.pa, ra, oa, rb, ob, ca, cb, nudged))
                                    }
                                }
                                let (la, lb) = (lensOf[m.a], lensOf[m.b])
                                for which in 0..<3 {
                                    func nudged(_ l: Int) -> (s: Double, k1: Double, k2: Double) {
                                        var v = lenses[l]
                                        if which == 0 { v.s += e } else if which == 1 { v.k1 += e } else { v.k2 += e }
                                        return v
                                    }
                                    if lensSlot[la] >= 0 {
                                        let na = optics(m.a, nudged(la))
                                        put(6 + which, Adjust.transfer(m.pa, ra, na, rb, la == lb ? optics(m.b, nudged(lb)) : ob, ca, cb, f))
                                    }
                                    if lb != la, lensSlot[lb] >= 0 {
                                        put(9 + which, Adjust.transfer(m.pa, ra, oa, rb, optics(m.b, nudged(lb)), ca, cb, f))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            var h = [Double](repeating: 0, count: n * n), g = [Double](repeating: 0, count: n)
            let delta = options.huber
            h.withUnsafeMutableBufferPointer { h in
                g.withUnsafeMutableBufferPointer { g in
                    let touched = Problem.touched
                    var slots = [Int](repeating: -1, count: touched)
                    for k in 0..<total where ok[k] {
                        let m = matches[k]
                        let (la, lb) = (lensOf[m.a], lensOf[m.b])
                        for axis in 0..<3 {
                            slots[axis] = frameSlot[m.a] >= 0 ? frameSlot[m.a] + axis : -1
                            slots[3 + axis] = frameSlot[m.b] >= 0 ? frameSlot[m.b] + axis : -1
                            slots[6 + axis] = lensSlot[la] >= 0 ? lensSlot[la] + axis : -1
                            slots[9 + axis] = lb != la && lensSlot[lb] >= 0 ? lensSlot[lb] + axis : -1
                            slots[12 + axis] = standSlot[m.a] >= 0 ? standSlot[m.a] + axis : -1
                            slots[15 + axis] = standSlot[m.b] >= 0 ? standSlot[m.b] + axis : -1
                        }
                        for which in 0..<4 { slots[18 + which] = surfaceSlot >= 0 ? surfaceSlot + which : -1 }
                        let (rx, ry) = (res[k * 2], res[k * 2 + 1])
                        let d = (rx * rx + ry * ry).squareRoot()
                        let w = d <= delta ? 1 : delta / d
                        for p in 0..<touched where slots[p] >= 0 {
                            let (px, py) = (jac[k * width + p * 2], jac[k * width + p * 2 + 1])
                            g[slots[p]] += w * (px * rx + py * ry)
                            for q in p..<touched where slots[q] >= 0 {
                                let v = w * (px * jac[k * width + q * 2] + py * jac[k * width + q * 2 + 1])
                                h[slots[p] * n + slots[q]] += v
                                if q != p { h[slots[q] * n + slots[p]] += v }
                            }
                        }
                    }
                    _ = priors(h, g)
                }
            }
            return (h, g)
        }

        /// The frames moved by a step of the unknowns.
        func moved(by step: [Double]) -> Problem {
            var out = self
            for i in rotations.indices where frameSlot[i] >= 0 {
                let s = frameSlot[i]
                out.rotations[i] = M3.turn((step[s], step[s + 1], step[s + 2])) * rotations[i]
            }
            for l in lenses.indices where lensSlot[l] >= 0 {
                let s = lensSlot[l]
                out.lenses[l] = (lenses[l].s + step[s], lenses[l].k1 + step[s + 1], lenses[l].k2 + step[s + 2])
            }
            guard let surface, surfaceSlot >= 0 else { return out }
            for i in stands.indices where standSlot[i] >= 0 {
                let s = standSlot[i]
                out.stands[i] = (stands[i].0 + step[s], stands[i].1 + step[s + 1], stands[i].2 + step[s + 2])
            }
            // The surface kept to one size: twice as near with the cameras moved half as far is the same pictures.
            let f = surfaceSlot
            let (kept, places) = Surface(round: surface.round + step[f], x: surface.x + step[f + 1], y: surface.y + step[f + 2],
                                         z: surface.z + step[f + 3]).normalised()
            out.surface = kept
            out.stands = out.stands.map { ($0.0 * places, $0.1 * places, $0.2 * places) }
            return out
        }

        /// Levenberg and Marquardt's steps until the cost stops falling.
        mutating func descend(steps: Int = 40) {
            guard count > 0, keep.contains(true) else { return }
            var now = cost()
            var damping = 1e-3
            for _ in 0..<steps {
                let (h, g) = linearised()
                var better = false
                for _ in 0..<10 {
                    var a = h
                    for k in 0..<count { a[k * count + k] += damping * h[k * count + k] + 1e-12 }
                    if let step = Adjust.solve(a, g.map { -$0 }, count) {
                        let tried = moved(by: step)
                        let cost = tried.cost()
                        if cost.isFinite, cost < now {
                            let gained = now - cost
                            (self, now, better) = (tried, cost, true)
                            damping = max(damping / 3, 1e-9)
                            if gained < 1e-7 * max(now, 1e-12) { return }
                            break
                        }
                    }
                    damping *= 4
                }
                if !better { return }
            }
        }

        /// The fit: all the matches, then without those left far off (things that moved, matches that are none).
        mutating func fit() {
            descend()
            let d = distances()
            let limit = max(2 * options.huber, 4 * median())
            for k in matches.indices { keep[k] = (d[k]?.weighed ?? .infinity) <= limit }
            descend()
        }
    }

    /// x with A x = b, A symmetric and positive (Cholesky's way); nil when it is not.
    static func solve(_ a: [Double], _ b: [Double], _ n: Int) -> [Double]? {
        var l = a, x = b
        var fine = true
        l.withUnsafeMutableBufferPointer { l in
            for j in 0..<n {
                var d = l[j * n + j]
                for k in 0..<j { d -= l[j * n + k] * l[j * n + k] }
                guard d.isFinite, d > 1e-300 else { fine = false; return }
                let s = d.squareRoot()
                l[j * n + j] = s
                for i in (j + 1)..<n {
                    var v = l[i * n + j]
                    for k in 0..<j { v -= l[i * n + k] * l[j * n + k] }
                    l[i * n + j] = v / s
                }
            }
            for i in 0..<n {
                var v = x[i]
                for k in 0..<i { v -= l[i * n + k] * x[k] }
                x[i] = v / l[i * n + i]
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                var v = x[i]
                for k in (i + 1)..<n { v -= l[k * n + i] * x[k] }
                x[i] = v / l[i * n + i]
            }
        }
        return fine && x.allSatisfy(\.isFinite) ? x : nil
    }

    // MARK: The warps

    /// One thing a frame's warp is fitted to: at (x, y) of the frame, the displacement wanted there, and how much it
    /// counts along `axis` (of length one) and across it: 1 for a match known to a pixel, nothing across for an edge
    /// (which says where it is along its normal alone).
    struct Pull {
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        var axis: (x: Double, y: Double) = (1, 0)
        var along = 1.0
        var across = 1.0
    }

    /// A frame's warp from where its matches still are against where the frames put them. A grid as smooth as its
    /// samples are few, pulled to nothing where it has none; a sample far from its neighbours' counts less; no node
    /// more than `cap`. Nil for too few samples, or a warp of under a fifth of a pixel.
    static func warp(_ samples: [Pull], width: Int, height: Int, cap: Double) -> Warp? {
        let worth = samples.reduce(0) { $0 + ($1.along + $1.across) / 2 }
        guard samples.count >= 12, worth >= 12 else { return nil }
        let n = Warp.nodes, count = n * n, size = 2 * count
        let (w, h) = (Double(width), Double(height))
        let density = max(1, worth / Double((n - 1) * (n - 1)))
        let smooth = density, pull = 0.02 * density
        var weights = [Double](repeating: 1, count: samples.count)
        // The nodes' displacements: every x, then every y (an edge ties the two together).
        var g = [Double](repeating: 0, count: size)
        func at(_ s: Pull) -> ([Int], [Double]) {
            let (u0, v0, fu, fv) = Warp.around(s.x, s.y, width: w, height: h)
            let i = v0 * n + u0
            return ([i, i + 1, i + n, i + n + 1], [(1 - fu) * (1 - fv), fu * (1 - fv), (1 - fu) * fv, fu * fv])
        }
        for _ in 0..<3 {
            var a = [Double](repeating: 0, count: size * size), b = [Double](repeating: 0, count: size)
            for (k, s) in samples.enumerated() {
                let (index, share) = at(s)
                // along · axis axisᵀ + across · (the other way)(the other way)ᵀ
                let wxx = weights[k] * (s.along * s.axis.x * s.axis.x + s.across * s.axis.y * s.axis.y)
                let wxy = weights[k] * (s.along - s.across) * s.axis.x * s.axis.y
                let wyy = weights[k] * (s.along * s.axis.y * s.axis.y + s.across * s.axis.x * s.axis.x)
                for p in 0..<4 {
                    let (xp, yp) = (index[p], count + index[p])
                    b[xp] += share[p] * (wxx * s.dx + wxy * s.dy)
                    b[yp] += share[p] * (wxy * s.dx + wyy * s.dy)
                    for q in 0..<4 {
                        let (xq, yq) = (index[q], count + index[q])
                        let c = share[p] * share[q]
                        a[xp * size + xq] += c * wxx
                        a[xp * size + yq] += c * wxy
                        a[yp * size + xq] += c * wxy
                        a[yp * size + yq] += c * wyy
                    }
                }
            }
            for part in [0, count] {
                for v in 0..<n {
                    for u in 0..<n {
                        let i = part + v * n + u
                        a[i * size + i] += pull
                        for j in [u + 1 < n ? i + 1 : -1, v + 1 < n ? i + n : -1] where j >= 0 {
                            a[i * size + i] += smooth; a[j * size + j] += smooth
                            a[i * size + j] -= smooth; a[j * size + i] -= smooth
                        }
                    }
                }
            }
            guard let solved = solve(a, b, size) else { return nil }
            g = solved
            for (k, s) in samples.enumerated() {
                let (index, share) = at(s)
                var (ex, ey) = (-s.dx, -s.dy)
                for p in 0..<4 { ex += share[p] * g[index[p]]; ey += share[p] * g[count + index[p]] }
                let (ea, ec) = (ex * s.axis.x + ey * s.axis.y, ey * s.axis.x - ex * s.axis.y)
                let e = (s.along * ea * ea + s.across * ec * ec).squareRoot()
                weights[k] = e <= 1 ? 1 : 1 / e
            }
        }
        var most = 0.0
        var (gx, gy) = (Array(g[..<count]), Array(g[count...]))
        for i in 0..<count {
            let d = (gx[i] * gx[i] + gy[i] * gy[i]).squareRoot()
            if d > cap { (gx[i], gy[i]) = (gx[i] * cap / d, gy[i] * cap / d) }
            most = max(most, min(d, cap))
        }
        guard most >= 0.2 else { return nil }
        return Warp(width: w, height: h, dx: gx.map { Float($0) }, dy: gy.map { Float($0) })
    }

    // MARK: The whole

    /// Adjusts `frames` together: their rotations (`root`'s held), their lenses, where the camera stood for each if
    /// it moved between them, their warps. `said`: what the phone's motion said of each frame, in the order they were
    /// taken, for frames that were.
    @discardableResult
    public static func run(_ frames: inout [Frame], root: Int, said: [Rotation]? = nil, options: Options = Options(),
                           progress: (Double) -> Void = { _ in }) -> Report {
        var report = Report()
        report.turned = Array(repeating: 0, count: frames.count)
        report.warped = Array(repeating: 0, count: frames.count)
        guard frames.count >= 2, frames.allSatisfy({ !$0.levels.isEmpty }) else { return report }
        let start = frames.map(\.rotation)
        var names: [String] = []
        let lensOf: [Int] = frames.map { f in
            if let i = names.firstIndex(of: f.lens) { return i }
            names.append(f.lens)
            return names.count - 1
        }
        var found = Matches.all(frames, least: options.least) { progress($0 * 0.5) }
        (report.pairs, report.matches) = (found.pairs, found.matches.count)
        guard found.matches.count >= 12 else { return report }
        // A lens is fitted when three frames or more were taken with it, and enough of their matches say.
        func free(_ matches: [Match]) -> [Bool] {
            names.indices.map { l in
                options.lens && lensOf.filter { $0 == l }.count >= 3
                    && matches.filter { lensOf[$0.a] == l || lensOf[$0.b] == l }.count >= 60
            }
        }
        let motion = said.flatMap { $0.count == frames.count ? $0 : nil }
        var problem = Problem(frames, prior: start, said: motion, root: root, lensOf: lensOf, free: free(found.matches), options: options)
        (problem.matches, problem.keep) = (found.matches, Array(repeating: true, count: found.matches.count))
        report.before = problem.pixels()
        problem.fit()
        func apply(_ problem: Problem, to frames: inout [Frame]) {
            for i in frames.indices {
                let o = problem.optics(i)
                frames[i].rotation = problem.rotations[i].rotation
                frames[i].camera = Intrinsics(focal: o.focal, cx: o.cx, cy: o.cy)
                frames[i].distortion = o.lens
                frames[i].stand = problem.surface.map { Stand(problem.stands[i], surface: $0) }
            }
        }
        // A turn alone leaves the frames apart, and the motion says how they were turned: the camera moved between
        // them. The frames go back to where the motion said they looked, and stand where `Align` showed them looking
        // from (a camera that stood to the right saw what a camera turned to the right would have, on a sphere).
        // A model with more to move always brings the matches it was fitted to closer: so it is fitted to three
        // matches in four, and kept when it brings the fourth, which it never saw, much closer than the turn alone
        // did (which saw them all). And it is tried only where every frame's own matches say where it stood: a frame
        // of plain wall stands wherever its neighbours' places leave it, and on a surface that is not the wall's
        // (things at several distances have no one surface) that is far from where its picture belongs.
        var stood = false
        if options.stand, let motion, frames.count >= 3 {
            let apart = problem.spread()
            var moving = Problem(frames, prior: motion, said: motion, root: root, lensOf: lensOf, free: free(found.matches),
                                 options: options, moves: true)
            let seen = found.matches.indices.filter { $0 % 4 != 3 }.map { found.matches[$0] }
            let unseen = found.matches.indices.filter { $0 % 4 == 3 }.map { found.matches[$0] }
            // A match known both ways says two things, an edge one.
            var says = [Int](repeating: 0, count: frames.count)
            for m in seen {
                let n = m.sure.across > 0 ? 2 : 1
                says[m.a] += n; says[m.b] += n
            }
            if apart > options.standAbove, says.allSatisfy({ $0 >= options.standSays }) {
                (moving.matches, moving.keep) = (seen, Array(repeating: true, count: seen.count))
                moving.lenses = problem.lenses
                for i in frames.indices where i != root {
                    let saw = problem.rotations[i].back((0, 0, 1)), looked = M3(motion[i]).back((0, 0, 1))
                    let along = saw.0 * looked.0 + saw.1 * looked.1 + saw.2 * looked.2
                    moving.rotations[i] = M3(motion[i])
                    moving.stands[i] = (saw.0 - along * looked.0, saw.1 - along * looked.1, saw.2 - along * looked.2)
                }
                moving.fit()
                func check(_ fitted: Problem) -> Double {
                    var p = fitted
                    (p.matches, p.keep) = (unseen, Array(repeating: true, count: unseen.count))
                    return p.spread()
                }
                let tried = (turn: check(problem), move: check(moving))
                report.tried = tried
                if tried.move < options.standGain * tried.turn {
                    (moving.matches, moving.keep) = (found.matches, Array(repeating: true, count: found.matches.count))
                    moving.fit()
                    (problem, stood) = (moving, true)
                }
            }
        }
        // Where a lens was found to draw things more than a pixel and a half from where a pinhole would, at its
        // corner, matches were looked for in the wrong places near the edges: once more, from the frames as they are.
        var moved = 0.0
        for i in frames.indices {
            let o = problem.optics(i)
            let r = (Double(frames[i].picture.width * frames[i].picture.width + frames[i].picture.height * frames[i].picture.height)).squareRoot() / 2 / problem.base[i].focal
            let r2 = min(r * r, o.lens.reach2)
            moved = max(moved, abs(o.focal * r * (1 + o.lens.k1 * r2 + o.lens.k2 * r2 * r2) - problem.base[i].focal * r))
        }
        apply(problem, to: &frames)
        // The same where the camera was found to have moved (frames that matched nothing where a turn put them now
        // stand between their neighbours, and may match), and where the frames came in far from where they are
        // (things were looked for at the end of the matcher's reach, drawn as a frame turned otherwise would see
        // them); twice at most, while more matches are found.
        var rounds = stood ? 2 : moved > 1.5 || report.before > 8 ? 1 : 0
        while rounds > 0 {
            rounds -= 1
            let again = Matches.all(frames, least: options.least) { progress(0.5 + $0 * 0.3) }
            guard again.matches.count >= 12 else { break }
            let more = Double(again.matches.count) > 1.1 * Double(found.matches.count)
            found = again
            report.matches = found.matches.count
            (problem.matches, problem.keep) = (found.matches, Array(repeating: true, count: found.matches.count))
            problem.fit()
            apply(problem, to: &frames)
            if !more { break }
        }
        if stood {
            report.surface = problem.surface
            report.stood = problem.stands.map { ($0.0 * $0.0 + $0.1 * $0.1 + $0.2 * $0.2).squareRoot() }.max() ?? 0
        }
        progress(0.85)
        report.used = problem.keep.filter { $0 }.count
        report.after = problem.pixels()
        for i in frames.indices { report.turned[i] = (frames[i].rotation * start[i].transposed).angle * 180 / .pi }
        for (l, name) in names.enumerated() where problem.lensSlot[l] >= 0 {
            report.lenses[name] = Lens(focal: Steady.exp(problem.lenses[l].s), k1: problem.lenses[l].k1, k2: problem.lenses[l].k2)
        }
        report.remaining = report.after
        guard options.warp else { progress(1); return report }
        // What is left: each match's two frames each take half of it, at where the other puts the thing in them.
        let caps = frames.map { max(2, 0.015 * Double(min($0.picture.width, $0.picture.height))) }
        var samples = [[Pull]](repeating: [], count: frames.count)
        let all = frames.indices.map { problem.optics($0) }
        for m in problem.matches {
            func seen(_ pa: (Double, Double)) -> (Double, Double)? {
                transfer(pa, problem.rotations[m.a], all[m.a], problem.rotations[m.b], all[m.b], problem.stands[m.a], problem.stands[m.b], problem.surface)
            }
            guard let q = seen(m.pa),
                  let p = transfer((m.pb.x, m.pb.y), problem.rotations[m.b], all[m.b], problem.rotations[m.a], all[m.a],
                                   problem.stands[m.b], problem.stands[m.a], problem.surface) else { continue }
            var (bx, by) = ((q.0 - m.pb.x) / 2, (q.1 - m.pb.y) / 2)
            var (ax, ay) = ((p.0 - m.pa.x) / 2, (p.1 - m.pa.y) / 2)
            // The way it is known best, in a's picture: a's pixels move b's by J, so what b knows along `axis`, a
            // knows along Jᵀ axis.
            var inA = m.axis
            if m.sure.across < m.sure.along {
                let h = 8.0
                guard let qx = seen((m.pa.x + h, m.pa.y)), let qy = seen((m.pa.x, m.pa.y + h)) else { continue }
                let n = (m.axis.x * (qx.0 - q.0) + m.axis.y * (qx.1 - q.1), m.axis.x * (qy.0 - q.0) + m.axis.y * (qy.1 - q.1))
                let length = (n.0 * n.0 + n.1 * n.1).squareRoot()
                guard length > 1e-9 else { continue }
                inA = (n.0 / length, n.1 / length)
            }
            if m.sure.across <= 0 {
                // An edge: where the match fell along it says nothing, and is left out of what is asked.
                let (b, a) = (bx * m.axis.x + by * m.axis.y, ax * inA.x + ay * inA.y)
                ((bx, by), (ax, ay)) = ((b * m.axis.x, b * m.axis.y), (a * inA.x, a * inA.y))
            }
            guard (bx * bx + by * by).squareRoot() <= caps[m.b], (ax * ax + ay * ay).squareRoot() <= caps[m.a] else { continue }
            let (along, across) = (min(1, m.sure.along), min(1, m.sure.across))
            samples[m.b].append(Pull(x: q.0, y: q.1, dx: bx, dy: by, axis: m.axis, along: along, across: across))
            samples[m.a].append(Pull(x: p.0, y: p.1, dx: ax, dy: ay, axis: inA, along: along, across: across))
        }
        for i in frames.indices {
            frames[i].warp = warp(samples[i], width: frames[i].picture.width, height: frames[i].picture.height, cap: caps[i])
            report.warped[i] = frames[i].warp?.largest ?? 0
        }
        if report.warped.contains(where: { $0 > 0 }) {
            var left: [Double] = []
            let finest = problem.matches.compactMap { $0.sure.across > 0 ? $0.scale : nil }.min() ?? 1
            for (m, kept) in zip(problem.matches, problem.keep) where kept && m.sure.across > 0 && m.scale == finest {
                guard let q = frames[m.b].project(frames[m.a].direction(m.pa.x, m.pa.y)) else { continue }
                left.append(((q.0 - m.pb.x) * (q.0 - m.pb.x) + (q.1 - m.pb.y) * (q.1 - m.pb.y)).squareRoot())
            }
            left.sort()
            if !left.isEmpty { report.remaining = left[left.count / 2] }
        }
        progress(1)
        return report
    }
}
