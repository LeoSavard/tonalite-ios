// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photos placed by the details they share (docs/PANORAMA.md, "From photos taken before"): with no motion to say where
// each looked, the corners of every photo are described by what is around them and looked for in every other photo;
// two photos that share enough of them, all moved by one turn of the camera, are neighbours, and how they are turned
// against each other is known. The photos are then placed from the one that shares the most, outwards, each against
// all of its neighbours placed so far, and each again once all are there: one wrong pair is outvoted, and nothing hangs
// on the order they were taken in.
//
// Written from the papers: M. Brown and D. Lowe, "Automatic Panoramic Image Stitching using Invariant Features", IJCV 74
// (2007), for the whole and for when a pair is believed; D. Lowe, "Distinctive Image Features from Scale-Invariant
// Keypoints", IJCV 60 (2004), for the description of a corner and the ratio of the two nearest; J. Shi and C. Tomasi,
// "Good Features to Track", CVPR 1994, for the corners; M. Fischler and R. Bolles, "Random Sample Consensus", CACM 24
// (1981). The lenses are known (EXIF), so a detail is looked for at one size, on pictures whose pixels span the same
// angle, and a pair is one rotation, which two details give.

import Foundation
import Still

struct Details: Sendable {
    /// Which way each detail is from its camera, a vector of length one in the camera's axes.
    var rays: [(Double, Double, Double)] = []
    /// Where it is, in working pixels: two that are nearly one place are not told apart by what is around them.
    var at: [(Float, Float)] = []
    /// What is around each, `Details.size` numbers of a vector of length one.
    var around: [Float] = []

    static let size = 128
    var count: Int { rays.count }

    // MARK: Finding them

    /// The details of `f` on a picture of it whose pixels span `angle` radians: at most `most`, spread over it.
    static func of(_ f: Frame, angle: Double, most: Int) -> Details {
        var out = Details()
        guard var l = picture(f, angle: angle) else { return out }
        blur(&l.values, l.width, l.height)
        let (w, h) = (l.width, l.height)
        let border = 16
        guard w > 2 * border + 8, h > 2 * border + 8 else { return out }
        // The gradient, everywhere.
        var gx = [Float](repeating: 0, count: w * h), gy = gx
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                gx[i] = l.values[i + 1] - l.values[i - 1]
                gy[i] = l.values[i + w] - l.values[i - w]
            }
        }
        // How much the surroundings change in the direction they change least.
        var xx = zip(gx, gx).map { $0 * $1 }, xy = zip(gx, gy).map { $0 * $1 }, yy = zip(gy, gy).map { $0 * $1 }
        blur(&xx, w, h); blur(&xy, w, h); blur(&yy, w, h)
        var corner = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let d = xx[i] - yy[i]
            corner[i] = ((xx[i] + yy[i]) - (d * d + 4 * xy[i] * xy[i]).squareRoot()) / 2
        }
        var found: [(x: Int, y: Int, size: Float)] = []
        for y in border..<(h - border) {
            for x in border..<(w - border) {
                let i = y * w + x, c = corner[i]
                guard c > 1e-7 else { continue }
                var top = true
                search: for dy in -2...2 {
                    for dx in -2...2 where dx != 0 || dy != 0 {
                        let o = corner[i + dy * w + dx]
                        // Of two alike, the first.
                        if o > c || (o == c && (dy < 0 || (dy == 0 && dx < 0))) { top = false; break search }
                    }
                }
                if top { found.append((x, y, c)) }
            }
        }
        found.sort { ($1.size, $0.y, $0.x) < ($0.size, $1.y, $1.x) }
        // The strongest, but no part of the photo has them all: a lit window beside a dark wall.
        let across = 12, cells = across * across
        var held = [Int](repeating: 0, count: cells)
        let each = max(2, 3 * most / cells)
        for p in found {
            guard out.count < most else { break }
            let cell = p.y * across / h * across + p.x * across / w
            guard held[cell] < each else { continue }
            held[cell] += 1
            // Between the pixels, by a parabola each way.
            func peak(_ a: Float, _ b: Float, _ c: Float) -> Float { let d = a - 2 * b + c; return d < 0 ? min(0.5, max(-0.5, (a - c) / (2 * d))) : 0 }
            let i = p.y * w + p.x
            let x = Float(p.x) + peak(corner[i - 1], corner[i], corner[i + 1]), y = Float(p.y) + peak(corner[i - w], corner[i], corner[i + w])
            let k = angle / f.pixelAngle
            let u = ((Double(x) + 0.5) * k - f.camera.cx) / f.camera.focal, v = ((Double(y) + 0.5) * k - f.camera.cy) / f.camera.focal
            let length = (u * u + v * v + 1).squareRoot()
            let d = (u / length, v / length, 1 / length)
            for turn in turns(gx, gy, w, h, p.x, p.y) {
                out.around.append(contentsOf: describe(gx, gy, w, h, x, y, turn))
                out.rays.append(d)
                out.at.append((x, y))
            }
        }
        return out
    }

    /// The log of the frame's luminance on pixels of `angle` radians, from its nearest finer level.
    private static func picture(_ f: Frame, angle: Double) -> Luminance? {
        let scale = angle / f.pixelAngle
        guard let from = f.levels.last(where: { $0.scale <= scale * 1.01 }) ?? f.levels.first else { return nil }
        let w = Int(Double(f.picture.width) / scale), h = Int(Double(f.picture.height) / scale)
        guard w > 0, h > 0 else { return nil }
        let step = scale / from.scale, taps = step > 1.2 ? 2 : 1
        var out = [Float](repeating: 0, count: w * h)
        var mean = 0.0
        for y in 0..<h {
            for x in 0..<w {
                var sum: Float = 0, n: Float = 0
                for b in 0..<taps {
                    for a in 0..<taps {
                        let u = (Double(x) + (Double(a) + 0.5) / Double(taps)) * step - 0.5, v = (Double(y) + (Double(b) + 0.5) / Double(taps)) * step - 0.5
                        if let s = from.sample(min(max(u, 0), Double(from.width - 1)), min(max(v, 0), Double(from.height - 1))) { sum += s; n += 1 }
                    }
                }
                out[y * w + x] = max(0, sum / max(n, 1))
                mean += Double(out[y * w + x])
            }
        }
        // A light added that is small beside the photo's own: under it, a photo's differences are its noise.
        let least = Float(max(1e-7, 0.02 * mean / Double(w * h)))
        for i in out.indices { out[i] = Steady.log(out[i] + least) }
        return Luminance(width: w, height: h, scale: scale, values: out)
    }

    /// [1, 4, 6, 4, 1] / 16 each way.
    private static func blur(_ v: inout [Float], _ w: Int, _ h: Int) {
        guard w > 4, h > 4 else { return }
        var t = v
        for y in 0..<h {
            for x in 2..<(w - 2) {
                let i = y * w + x
                t[i] = (v[i - 2] + v[i + 2] + 4 * (v[i - 1] + v[i + 1]) + 6 * v[i]) / 16
            }
        }
        for y in 2..<(h - 2) {
            for x in 0..<w {
                let i = y * w + x
                v[i] = (t[i - 2 * w] + t[i + 2 * w] + 4 * (t[i - w] + t[i + w]) + 6 * t[i]) / 16
            }
        }
    }

    /// Which way most of the surroundings change (radians), and another way if nearly as much: a description turned with
    /// it is the same however the photo was held.
    private static func turns(_ gx: [Float], _ gy: [Float], _ w: Int, _ h: Int, _ x: Int, _ y: Int) -> [Float] {
        let bins = 36, reach = 10
        var way = [Float](repeating: 0, count: bins)
        for dy in -reach...reach {
            for dx in -reach...reach where dx * dx + dy * dy <= reach * reach {
                let i = (y + dy) * w + x + dx
                let (a, b) = (gx[i], gy[i])
                let size = (a * a + b * b).squareRoot()
                guard size > 0 else { continue }
                let angle = Steady.atan2(Double(b), Double(a)) / (2 * .pi) * Double(bins)
                let k = Int(angle.rounded(.down)), t = Float(angle - angle.rounded(.down))
                let weight = size * fall[dx * dx + dy * dy]
                way[(k + bins) % bins] += weight * (1 - t)
                way[(k + 1 + bins) % bins] += weight * t
            }
        }
        for _ in 0..<2 { way = (0..<bins).map { (way[($0 + bins - 1) % bins] + 2 * way[$0] + way[($0 + 1) % bins]) / 4 } }
        guard let most = way.max(), most > 0 else { return [] }
        var out: [(Float, Float)] = []
        for k in 0..<bins {
            let (a, b, c) = (way[(k + bins - 1) % bins], way[k], way[(k + 1) % bins])
            guard b >= 0.8 * most, b > a, b >= c else { continue }
            let d = a - 2 * b + c
            out.append((b, (Float(k) + (d < 0 ? (a - c) / (2 * d) : 0)) * 2 * .pi / Float(bins)))
        }
        return out.sorted { $0.0 > $1.0 }.prefix(2).map(\.1)
    }

    /// exp(−r² / (2 · 5²)) by r².
    private static let fall: [Float] = (0...100).map { Float(Steady.exp(-Double($0) / 50)) }

    /// What is around (x, y), turned by `turn`: 4 × 4 cells of 5 pixels, each with how much the picture changes in 8
    /// directions; every pixel shared between the cells and directions next to it, the farther the less; of length one,
    /// no number over 0.2 before the last time it is made so (a glint counts for no more than that).
    private static func describe(_ gx: [Float], _ gy: [Float], _ w: Int, _ h: Int, _ x: Float, _ y: Float, _ turn: Float) -> [Float] {
        let cell: Float = 5, reach = 15
        var out = [Float](repeating: 0, count: size)
        let (c, s) = (Float(Steady.cos(Double(turn))), Float(Steady.sin(Double(turn))))
        let (px, py) = (Int(x.rounded()), Int(y.rounded()))
        for dy in -reach...reach {
            let iy = py + dy
            guard iy > 0, iy < h - 1 else { continue }
            for dx in -reach...reach {
                let ix = px + dx
                guard ix > 0, ix < w - 1 else { continue }
                let (ax, ay) = (Float(ix) - x, Float(iy) - y)
                let u = (ax * c + ay * s) / cell + 1.5, v = (ay * c - ax * s) / cell + 1.5
                guard u > -1, v > -1, u < 4, v < 4 else { continue }
                let i = iy * w + ix
                let (gu, gv) = (gx[i] * c + gy[i] * s, gy[i] * c - gx[i] * s)
                let amount = (gu * gu + gv * gv).squareRoot()
                guard amount > 0 else { continue }
                var way = Float(Steady.atan2(Double(gv), Double(gu))) * 8 / (2 * .pi)
                if way < 0 { way += 8 }
                let (du, dv) = (Double(u) - 1.5, Double(v) - 1.5)
                let weight: Float = amount * Float(Steady.exp(-(du * du + dv * dv) / 8))
                let (u0, v0, k0) = (u.rounded(.down), v.rounded(.down), way.rounded(.down))
                let (fu, fv, fk) = (u - u0, v - v0, way - k0)
                for b in 0...1 {
                    let row = Int(v0) + b
                    guard row >= 0, row < 4 else { continue }
                    for a in 0...1 {
                        let column = Int(u0) + a
                        guard column >= 0, column < 4 else { continue }
                        let (su, sv): (Float, Float) = (a == 0 ? 1 - fu : fu, b == 0 ? 1 - fv : fv)
                        let share = weight * su * sv
                        let at = (row * 4 + column) * 8
                        out[at + Int(k0) % 8] += share * (1 - fk)
                        out[at + (Int(k0) + 1) % 8] += share * fk
                    }
                }
            }
        }
        for pass in 0..<2 {
            let length = max(out.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-12)
            for i in out.indices { out[i] = pass == 0 ? min(0.2, out[i] / length) : out[i] / length }
        }
        return out
    }

    // MARK: The same ones in two photos

    /// The details of `a` found in `b`: each one's nearest there, whose own nearest it is, and clearly nearer than any
    /// other place in `b` (0.8 of its distance).
    static func shared(_ a: Details, _ b: Details) -> [(Int, Int)] {
        let (n, m) = (a.count, b.count)
        guard n > 1, m > 1 else { return [] }
        var best = [(score: Float, at: Int)](repeating: (-2, -1), count: n), second = [Float](repeating: -2, count: n)
        var back = [(score: Float, at: Int)](repeating: (-2, -1), count: m)
        a.around.withUnsafeBufferPointer { p in
            b.around.withUnsafeBufferPointer { q in
                var row = [Float](repeating: 0, count: m)
                for i in 0..<n {
                    let u = UnsafeRawPointer(p.baseAddress! + i * size)
                    for j in 0..<m {
                        let v = UnsafeRawPointer(q.baseAddress! + j * size)
                        var sum = SIMD16<Float>.zero
                        for k in 0..<(size / 16) {
                            sum += u.loadUnaligned(fromByteOffset: k * 64, as: SIMD16<Float>.self) * v.loadUnaligned(fromByteOffset: k * 64, as: SIMD16<Float>.self)
                        }
                        let s = sum.sum()
                        row[j] = s
                        if s > best[i].score { best[i] = (s, j) }
                        if s > back[j].score { back[j] = (s, i) }
                    }
                    let near = b.at[best[i].at]
                    for j in 0..<m where row[j] > second[i] {
                        if abs(b.at[j].0 - near.0) > 6 || abs(b.at[j].1 - near.1) > 6 { second[i] = row[j] }
                    }
                }
            }
        }
        var out: [(Int, Int)] = []
        for i in 0..<n where back[best[i].at].at == i && 1 - best[i].score < 0.64 * (1 - second[i]) { out.append((i, best[i].at)) }
        return out
    }

    // MARK: Placing the photos

    /// Two photos that see the same things: the details they share that one turn explains.
    struct Pair: Sendable {
        var a: Int
        var b: Int
        /// Which way each shared detail is from each camera.
        var rays: [(a: (Double, Double, Double), b: (Double, Double, Double))]
        /// From `a`'s axes to `b`'s.
        var turn: Rotation
    }

    struct Placed: Sendable {
        /// Every photo's rotation; nil for one that shares nothing with those placed.
        var rotations: [Rotation?]
        var pairs: [Pair]
    }

    /// How far a detail may be from where a pair's turn says, in working pixels: the camera moves a little between
    /// photos, the lens is known to a few parts in a hundred, and what is left is the matches' to find.
    static let loose = 9.0

    /// Where each of `frames` looked, by the details they share; the first of those placed as `frames` has it.
    static func place(_ frames: [Frame], progress: (Double) -> Void = { _ in }) -> Placed {
        let count = frames.count
        // One size for all: the coarsest photo's first level, at most a thousand pixels on its long side.
        let angle = frames.map { f in max(f.levels[0].scale, Double(max(f.picture.width, f.picture.height)) / 1000) * f.pixelAngle }.max() ?? 1
        // At that size, and at half and a quarter of it for what was shaken or is lost in the noise.
        let sizes = [(angle, 800), (2 * angle, 400), (4 * angle, 200)]
        var details = [[Details]](repeating: [], count: count)
        details.withUnsafeMutableBufferPointer { o in
            Parallel.each(count) { i in o[i] = sizes.map { of(frames[i], angle: $0.0, most: $0.1) } }
        }
        progress(0.3)
        var pairs: [(Int, Int)] = []
        for i in 0..<count { for j in (i + 1)..<max(i + 1, count) { pairs.append((i, j)) } }
        var found = [Pair?](repeating: nil, count: pairs.count)
        found.withUnsafeMutableBufferPointer { o in
            Parallel.each(pairs.count) { k in
                let (i, j) = pairs[k]
                var rays: [(a: (Double, Double, Double), b: (Double, Double, Double))] = []
                for (a, b) in zip(details[i], details[j]) { rays += shared(a, b).map { (a.rays[$0.0], b.rays[$0.1]) } }
                o[k] = agree(rays, i, j, frames, loose * angle)
            }
        }
        progress(0.9)
        let kept = found.compactMap { $0 }
        return Placed(rotations: assemble(kept, count: count, loose: loose * angle), pairs: kept)
    }

    /// The one turn most of the shared details agree on, if enough of them do: more than chance would have, of those the
    /// two photos would both see if it were so (Brown and Lowe's test: over 5.9 and 0.22 of them; 8 here, as few more).
    private static func agree(_ rays: [(a: (Double, Double, Double), b: (Double, Double, Double))], _ i: Int, _ j: Int, _ frames: [Frame],
                              _ loose: Double) -> Pair? {
        guard rays.count >= 8 else { return nil }
        let near = 2 * (1 - Steady.cos(loose))
        func agreeing(_ r: Rotation) -> [Int] { rays.indices.filter { apart(r.apply(rays[$0].a), rays[$0].b) < near } }
        // The same tries on every machine and every time.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15 &+ UInt64(i) &* 1_000_003 &+ UInt64(j)
        func next(_ n: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(n))
        }
        var best: (count: Int, turn: Rotation) = (0, .identity)
        for _ in 0..<600 {
            let p = next(rays.count), q = next(rays.count)
            guard p != q, let r = turn(rays[p], rays[q], loose) else { continue }
            var n = 0
            for s in rays where apart(r.apply(s.a), s.b) < near { n += 1 }
            if n > best.count { best = (n, r) }
        }
        guard best.count >= 8 else { return nil }
        // Settled on all of those that agree, and again on those that agree then.
        var r = best.turn
        for _ in 0..<3 { r = settle(r, agreeing(r).map { (from: rays[$0].a, to: rays[$0].b) }, loose) }
        let inside = agreeing(r)
        // Of the details matched, those that would be in both pictures.
        func sees(_ f: Frame, _ d: (Double, Double, Double)) -> Bool {
            guard let p = Frame.drawn(d, camera: f.camera, lens: f.distortion) else { return false }
            return p.0 >= 0 && p.1 >= 0 && p.0 < Double(f.picture.width) && p.1 < Double(f.picture.height)
        }
        let both = rays.filter { sees(frames[j], r.apply($0.a)) && sees(frames[i], r.back($0.b)) }.count
        guard Double(inside.count) > 8 + 0.22 * Double(both) else { return nil }
        return Pair(a: i, b: j, rays: inside.map { rays[$0] }, turn: r)
    }

    /// The square of how far apart two directions are.
    @inline(__always)
    private static func apart(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let d = (a.0 - b.0, a.1 - b.1, a.2 - b.2)
        return d.0 * d.0 + d.1 * d.1 + d.2 * d.2
    }

    /// The turn that takes two directions to two others; nil when they are not as far apart in both photos.
    private static func turn(_ p: (a: (Double, Double, Double), b: (Double, Double, Double)), _ q: (a: (Double, Double, Double), b: (Double, Double, Double)),
                             _ loose: Double) -> Rotation? {
        func axes(_ u: (Double, Double, Double), _ v: (Double, Double, Double)) -> [Double]? {
            // Their middle, across them, and the third.
            var m = (u.0 + v.0, u.1 + v.1, u.2 + v.2), c = (u.1 * v.2 - u.2 * v.1, u.2 * v.0 - u.0 * v.2, u.0 * v.1 - u.1 * v.0)
            let (lm, lc) = ((m.0 * m.0 + m.1 * m.1 + m.2 * m.2).squareRoot(), (c.0 * c.0 + c.1 * c.1 + c.2 * c.2).squareRoot())
            guard lm > 1e-9, lc > 3 * loose else { return nil }
            (m, c) = ((m.0 / lm, m.1 / lm, m.2 / lm), (c.0 / lc, c.1 / lc, c.2 / lc))
            return [m.0, m.1, m.2, c.0, c.1, c.2, m.1 * c.2 - m.2 * c.1, m.2 * c.0 - m.0 * c.2, m.0 * c.1 - m.1 * c.0]
        }
        guard abs(apart(p.a, q.a).squareRoot() - apart(p.b, q.b).squareRoot()) < 2 * loose, let a = axes(p.a, q.a), let b = axes(p.b, q.b) else { return nil }
        return Rotation(b).transposed * Rotation(a)
    }

    /// `start` turned a little until it takes `from` to `to` as nearly as they agree (Gauss and Newton's way), those far
    /// off counting less (Cauchy's weight, half of `loose` its scale).
    private static func settle(_ start: Rotation, _ rays: [(from: (Double, Double, Double), to: (Double, Double, Double))], _ loose: Double) -> Rotation {
        guard rays.count >= 2 else { return start }
        var r = start
        let scale = (loose / 2) * (loose / 2)
        for _ in 0..<8 {
            var A = [[Double]](repeating: [0, 0, 0], count: 3), v = [0.0, 0, 0]
            for s in rays {
                let p = r.apply(s.from), q = s.to
                let weight = 1 / (1 + apart(p, q) / scale)
                // A small turn t moves p by t × p.
                let c = (p.1 * q.2 - p.2 * q.1, p.2 * q.0 - p.0 * q.2, p.0 * q.1 - p.1 * q.0)
                let u = [p.0, p.1, p.2]
                for i in 0..<3 { for j in 0..<3 { A[i][j] += weight * ((i == j ? 1 : 0) - u[i] * u[j]) } }
                v[0] += weight * c.0; v[1] += weight * c.1; v[2] += weight * c.2
            }
            guard let t = Align.solve3(A, v), t.allSatisfy(\.isFinite) else { return r }
            r = Align.turn((t[0], t[1], t[2])) * r
            if t.map(abs).max()! < 1e-9 { break }
        }
        return r
    }

    /// The photos placed from the one that shares the most, outwards.
    private static func assemble(_ pairs: [Pair], count: Int, loose: Double) -> [Rotation?] {
        var out = [Rotation?](repeating: nil, count: count)
        guard !pairs.isEmpty else { return out }
        var beside = [[Int]](repeating: [], count: count)
        for (k, p) in pairs.enumerated() { beside[p.a].append(k); beside[p.b].append(k) }
        let share = beside.map { $0.reduce(0) { $0 + pairs[$1].rays.count } }
        let first = (0..<count).max { (share[$0], $1) < (share[$1], $0) }!
        out[first] = Rotation.camera(yaw: 0, pitch: 0)
        // What photo `i` shares with those placed: where in the world, and which way from `i`.
        func seen(_ i: Int) -> [(from: (Double, Double, Double), to: (Double, Double, Double))] {
            beside[i].flatMap { k -> [(from: (Double, Double, Double), to: (Double, Double, Double))] in
                let p = pairs[k]
                guard let other = out[p.a == i ? p.b : p.a] else { return [] }
                return p.rays.map { p.a == i ? (other.back($0.b), $0.a) : (other.back($0.a), $0.b) }
            }
        }
        while true {
            var next: (photo: Int, share: Int)?
            for i in 0..<count where out[i] == nil {
                let n = beside[i].reduce(0) { $0 + (out[pairs[$1].a == i ? pairs[$1].b : pairs[$1].a] == nil ? 0 : pairs[$1].rays.count) }
                if n > (next?.share ?? 0) { next = (i, n) }
            }
            guard let i = next?.photo else { break }
            let all = seen(i)
            // From each neighbour's word, the one that most of what is shared agrees with.
            var best: (Rotation, Int)?
            for k in beside[i] {
                let p = pairs[k]
                guard let other = out[p.a == i ? p.b : p.a] else { continue }
                let r = p.a == i ? p.turn.transposed * other : p.turn * other
                let near = 4 * loose * loose
                let n = all.filter { apart(r.apply($0.from), $0.to) < near }.count
                if n > (best?.1 ?? -1) { best = (r, n) }
            }
            out[i] = settle(best!.0, all, loose)
        }
        // Each again against all its neighbours, now that all are there: what did not close is shared out.
        for _ in 0..<20 { for i in 0..<count where i != first && out[i] != nil { out[i] = settle(out[i]!, seen(i), loose) } }
        return out
    }
}
