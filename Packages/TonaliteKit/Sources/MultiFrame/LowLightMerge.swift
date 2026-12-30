// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Frames of one exposure in little light, merged on their own mosaic (docs/MERGES.md, "Low light"): each frame is
// placed on the reference, each colour's sensels by themselves, and summed where it shows what the reference shows.
// The sum is a mosaic still, with its values under black (noise about nothing is as often under as over), and the
// sum of the weights says how many frames each sensel had. One frame at a time: the sums, the reference and the
// frame being added are all it holds. Plain Swift, tested on Linux.

import Foundation
import Still

struct MosaicMerge {
    let w: Int
    let h: Int
    /// A colour's plane: one sensel of each 2 × 2.
    var pw: Int { w / 2 }
    var ph: Int { h / 2 }
    /// The colour (0 red, 1 green, 2 blue) of each of the 2 × 2's sensels.
    let colours: [Int]
    let black: Float
    /// Levels above black from which a sensel measured nothing.
    let clip: Float
    /// The reference, levels above black.
    private(set) var reference: [Float]
    private let grey: [Float]
    private let coarse: [Float]
    private var sum: [Float]
    private var weights: [Float]
    /// The reference's own fine noise as it goes with the light, each of the 2 × 2's sensels: what a frame's
    /// distance from it is held against.
    private let fineNoise: [Law]
    /// The frames added, the reference among them.
    private(set) var count = 1

    /// A sensel is clipped from this share of the way from black to white.
    static let clipShare: Float = 0.97
    /// The rule's numbers (docs/MERGES.md, "Low light"): a place's mean squared distance from the reference, in its
    /// noise, counts whole under `whole` and not at all over `none`; one sample counts for `most` at most; `share` of
    /// the light is allowed beside the noise.
    static let whole: Float = 2
    static let none: Float = 4
    static let most: Float = 16
    /// Under every noise a distance is held against: a frame that is the reference's twin, or of one value, has none.
    static let least: Float = 1e-12
    static let share: Float = 0.03
    static let coarseShare: Float = 0.05
    static let coarseSigma: Float = 3
    /// A frame whose distance from the reference has this many times the reference's own fine noise shows
    /// something else, and is left out whole (two frames of one scene have 0.6 to 2 times it).
    static let other: Float = 6

    /// What marks a placed value a clipped sensel had a part in, and the value without it.
    static let marked: Float = 1_048_576
    @inline(__always)
    static func value(_ p: Float) -> Float { p < marked / 2 ? p : p - marked }

    /// What a frame gave.
    struct Added {
        var place = PhaseShift.Place()
        /// The share of its samples that count for less than a half, and the share of its weight it lost in all.
        var dropped = 0.0
        var lost = 0.0
        /// Its distance from the reference in the reference's own fine noise, and whether that left it out.
        var apart: Float = 0
        var other = false
    }

    init(reference d: MosaicDNG) {
        let (w, h, black, across) = (d.width / 2 * 2, d.height / 2 * 2, d.black, d.width)
        let colours = d.pattern.map(Int.init), clip = MosaicMerge.clipShare * (d.white - d.black)
        var r = [Float](repeating: 0, count: w * h)
        d.sensels.withUnsafeBufferPointer { s in r.withUnsafeMutableBufferPointer { r in
            Parallel.each(h) { y in for x in 0..<w { r[y * w + x] = Float(s[y * across + x]) - black } }
        } }
        (self.w, self.h, self.colours, self.black, self.clip) = (w, h, colours, black, clip)
        let (pw, ph) = (w / 2, h / 2)
        fineNoise = (0..<4).map { c in
            let plane = r.withUnsafeBufferPointer { r in Planes.made(pw * ph) { r[(2 * ($0 / pw) + (c >> 1)) * w + 2 * ($0 % pw) + (c & 1)] } }
            let smooth = Planes.filtered(plane, pw, ph, kernel: Planes.b3, reflect: false)
            return MosaicMerge.noiseByLight(zip(plane, smooth).map { $0 - $1 }, Planes.blurred(plane, pw, ph, sigma: 2), pw, ph)
        }
        grey = MosaicMerge.grey(of: r, w, h, colours)
        coarse = Planes.blurred(grey, w / 2, h / 2, sigma: MosaicMerge.coarseSigma)
        // A clipped sensel of the reference's measured nothing, and stays the reference's own.
        sum = r.map { $0 >= clip ? 0 : $0 }
        weights = r.map { $0 >= clip ? 0 : 1 }
        reference = r
    }

    /// A mosaic's grey, one value a 2 × 2: its sensels, blue for half (it is the noisiest).
    static func grey(of m: [Float], _ w: Int, _ h: Int, _ colours: [Int]) -> [Float] {
        let (pw, ph) = (w / 2, h / 2), k = colours.map { $0 == 2 ? Float(0.5) : 1 }, total = k.reduce(0, +)
        var out = [Float](repeating: 0, count: pw * ph)
        m.withUnsafeBufferPointer { m in out.withUnsafeMutableBufferPointer { out in
            Parallel.each(ph) { y in
                for x in 0..<pw {
                    let i = 2 * y * w + 2 * x
                    out[y * pw + x] = (k[0] * m[i] + k[1] * m[i + 1] + k[2] * m[i + w] + k[3] * m[i + w + 1]) / total
                }
            }
        } }
        return out
    }

    /// How sharp a frame is under its noise: the power of its grey between two blurs, where the picture still shows
    /// and the noise adds the same to every frame.
    static func sharpness(_ d: MosaicDNG) -> Double {
        let (w, h) = (d.width / 2 * 2, d.height / 2 * 2)
        var m = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { m[y * w + x] = Float(d.sensels[y * d.width + x]) - d.black } }
        let g = grey(of: m, w, h, d.pattern.map(Int.init))
        let a = Planes.blurred(g, w / 2, h / 2, sigma: 2), b = Planes.blurred(g, w / 2, h / 2, sigma: 6)
        return zip(a, b).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) } / Double(a.count)
    }

    /// The noise of a difference `d` as it goes with the light `light`: the spread in twelve bins of the light, joined
    /// by straight lines, never falling as the light grows.
    static func noiseByLight(_ d: [Float], _ light: [Float], _ w: Int, _ h: Int) -> Law {
        // One place in nine; the bins' edges from one in eight of those, sorted.
        let bins = 12
        var edges: [Float] = []
        edges.reserveCapacity(w * h / 72 + 1)
        var k = 0
        for y in stride(from: 0, to: h, by: 3) { for x in stride(from: 0, to: w, by: 3) { if k % 8 == 0 { edges.append(light[y * w + x]) }; k += 1 } }
        edges.sort()
        edges = (1..<bins).map { edges[$0 * edges.count / bins] }
        var (lights, differences) = ([[Float]](repeating: [], count: bins), [[Float]](repeating: [], count: bins))
        for b in 0..<bins { lights[b].reserveCapacity(w * h / (9 * bins) * 2); differences[b].reserveCapacity(w * h / (9 * bins) * 2) }
        for y in stride(from: 0, to: h, by: 3) { for x in stride(from: 0, to: w, by: 3) {
            let l = light[y * w + x]
            var (lo, hi) = (0, bins - 1)
            while lo < hi { let mid = (lo + hi) / 2; if l < edges[mid] { hi = mid } else { lo = mid + 1 } }
            lights[lo].append(l); differences[lo].append(d[y * w + x])
        } }
        var points = [(x: Float, v: Float)?](repeating: nil, count: bins)
        for b in 0..<bins where lights[b].count > 50 { points[b] = (Planes.median(&lights[b]), Planes.spread(&differences[b])) }
        var (at, variance): ([Float], [Float]) = ([], [])
        for p in points.compactMap({ $0 }) { at.append(p.x); variance.append(max(p.v, variance.last ?? 0)) }
        guard at.count > 1 else { return Law(at: at.isEmpty ? [0] : at, variance: variance.isEmpty ? [1e-12] : variance, slope: 0) }
        return Law(at: at, variance: variance, slope: max((variance.last! - variance[0]) / max(at.last! - at[0], 1e-6), 0))
    }

    /// A noise's variance as it goes with the light: points joined by lines, and a slope beyond the last.
    struct Law {
        var at: [Float]
        var variance: [Float]
        var slope: Float

        @inline(__always)
        func callAsFunction(_ l: Float) -> Float {
            let n = at.count
            if l >= at[n - 1] { return variance[n - 1] + slope * (l - at[n - 1]) }
            if l <= at[0] { return variance[0] }
            var k = 1
            while at[k] < l { k += 1 }
            let t = (l - at[k - 1]) / max(at[k] - at[k - 1], 1e-12)
            return variance[k - 1] * (1 - t) + variance[k] * t
        }
    }

    /// Adds a frame like the reference.
    mutating func add(_ d: MosaicDNG) -> Added {
        var added = Added()
        let (w, h, pw, ph, black, clip, across) = (w, h, pw, ph, black, clip, d.width)
        // Where it lies.
        var own = [Float](repeating: 0, count: w * h)
        d.sensels.withUnsafeBufferPointer { s in own.withUnsafeMutableBufferPointer { o in
            Parallel.each(h) { y in for x in 0..<w { o[y * w + x] = Float(s[y * across + x]) - black } }
        } }
        added.place = PhaseShift.place(grey, MosaicMerge.grey(of: own, w, h, colours), pw, ph)
        let place = added.place
        // Each colour's plane drawn on the reference's, by lines between its own sensels; what a clipped sensel
        // had a part in is marked (`marked` added: no sensel reads so much).
        var placed = [Float](repeating: 0, count: w * h)
        own.withUnsafeBufferPointer { o in placed.withUnsafeMutableBufferPointer { p in place.tiles.withUnsafeBufferPointer { tiles in
            Parallel.each(ph) { y in
                for x in 0..<pw {
                    let s = place.at(x, y, pw, ph, tiles)
                    let fx = min(max(Float(x) + s.dx, 0), Float(pw - 1)), fy = min(max(Float(y) + s.dy, 0), Float(ph - 1))
                    let x0 = min(Int(fx), max(pw - 2, 0)), y0 = min(Int(fy), max(ph - 2, 0)), x1 = min(x0 + 1, pw - 1), y1 = min(y0 + 1, ph - 1)
                    let (u, v) = (fx - Float(x0), fy - Float(y0))
                    for c in 0..<4 {
                        let (ox, oy) = (c & 1, c >> 1)
                        let (a, b, e, f) = (o[(2 * y0 + oy) * w + 2 * x0 + ox], o[(2 * y0 + oy) * w + 2 * x1 + ox],
                                            o[(2 * y1 + oy) * w + 2 * x0 + ox], o[(2 * y1 + oy) * w + 2 * x1 + ox])
                        let clipped = (a >= clip && (1 - u) * (1 - v) > 0) || (b >= clip && u * (1 - v) > 0) || (e >= clip && (1 - u) * v > 0) || (f >= clip && u * v > 0)
                        p[(2 * y + oy) * w + 2 * x + ox] = (a * (1 - u) + b * u) * (1 - v) + (e * (1 - u) + f * u) * v + (clipped ? MosaicMerge.marked : 0)
                    }
                }
            }
        } } }
        own = []
        // How far each place is from the reference's, the four colours together, in the noise of each.
        var distance = [Float](repeating: 0, count: pw * ph), apart: [Float] = []
        for c in 0..<4 {
            let (ox, oy) = (c & 1, c >> 1)
            var (d, mine) = ([Float](repeating: 0, count: pw * ph), [Float](repeating: 0, count: pw * ph))
            placed.withUnsafeBufferPointer { p in reference.withUnsafeBufferPointer { r in d.withUnsafeMutableBufferPointer { d in mine.withUnsafeMutableBufferPointer { mine in
                Parallel.each(ph) { y in
                    for x in 0..<pw {
                        let i = (2 * y + oy) * w + 2 * x + ox
                        mine[y * pw + x] = r[i]
                        d[y * pw + x] = MosaicMerge.value(p[i]) - r[i]
                    }
                }
            } } } }
            let light = Planes.blurred(mine, pw, ph, sigma: 2)
            mine = []
            let law = MosaicMerge.noiseByLight(d, light, pw, ph)
            var noise = [Float](repeating: 0, count: pw * ph)
            light.withUnsafeBufferPointer { light in noise.withUnsafeMutableBufferPointer { noise in
                Parallel.each(ph) { y in
                    for i in (y * pw)..<((y + 1) * pw) { noise[i] = law(light[i]) }
                }
            } }
            for (l, v) in zip(law.at, law.variance) { apart.append(v / max(fineNoise[c](l), 1e-12)) }
            MosaicMerge.byPlace(&noise, d, pw, ph)
            d.withUnsafeBufferPointer { d in noise.withUnsafeBufferPointer { noise in light.withUnsafeBufferPointer { light in distance.withUnsafeMutableBufferPointer { distance in
                Parallel.each(ph) { y in
                    for i in (y * pw)..<((y + 1) * pw) {
                        let s = MosaicMerge.share * abs(light[i])
                        distance[i] += min(d[i] * d[i] / (noise[i] + s * s + MosaicMerge.least), MosaicMerge.most) / 4
                    }
                }
            } } } }
        }
        // The rule below measures a frame by itself, and would take one that differs everywhere for a noisy one.
        added.apart = Planes.median(&apart)
        if added.apart > MosaicMerge.other {
            (added.other, added.dropped, added.lost) = (true, 1, 1)
            return added
        }
        distance = Planes.around(distance, pw, ph, least: false)
        var some: [Float] = []
        for y in stride(from: 0, to: ph, by: 3) { for x in stride(from: 0, to: pw, by: 3) { some.append(distance[y * pw + x]) } }
        // A still picture's middle is a little under its mean, 1.
        let unit = 0.8 / max(Planes.median(&some), 1e-6)
        // The same blurred, which sees a faint thing a little larger; the two together.
        let mine = Planes.blurred(MosaicMerge.grey(of: placed.map(MosaicMerge.value), w, h, colours), pw, ph, sigma: MosaicMerge.coarseSigma)
        some = []
        for y in stride(from: 0, to: ph, by: 3) { for x in stride(from: 0, to: pw, by: 3) { some.append(mine[y * pw + x] - coarse[y * pw + x]) } }
        let coarseNoise = Planes.spread(&some)
        var weight = [Float](repeating: 0, count: pw * ph)
        distance.withUnsafeBufferPointer { distance in mine.withUnsafeBufferPointer { mine in coarse.withUnsafeBufferPointer { coarse in weight.withUnsafeMutableBufferPointer { weight in
            Parallel.each(ph) { y in
                for i in (y * pw)..<((y + 1) * pw) {
                    let fine = min(max((MosaicMerge.none - distance[i] * unit) / (MosaicMerge.none - MosaicMerge.whole), 0), 1)
                    let d = mine[i] - coarse[i], s = MosaicMerge.coarseShare * abs(coarse[i]), q = d * d / (8 * (coarseNoise + s * s) + MosaicMerge.least)
                    weight[i] = min(fine, 1 / (1 + q * q))
                }
            }
        } } } }
        // What moved, and a place around it.
        weight = Planes.blurred(Planes.around(weight, pw, ph, least: true), pw, ph, sigma: 0.7)
        var (low, total) = ([Int](repeating: 0, count: ph), [Double](repeating: 0, count: ph))
        placed.withUnsafeBufferPointer { p in weight.withUnsafeBufferPointer { weight in sum.withUnsafeMutableBufferPointer { sum in
            weights.withUnsafeMutableBufferPointer { weights in low.withUnsafeMutableBufferPointer { low in total.withUnsafeMutableBufferPointer { total in
                Parallel.each(ph) { y in
                    for x in 0..<pw {
                        let k = weight[y * pw + x]
                        if k < 0.5 { low[y] += 1 }
                        total[y] += Double(k)
                        for c in 0..<4 {
                            let i = (2 * y + (c >> 1)) * w + 2 * x + (c & 1)
                            if p[i] < MosaicMerge.marked / 2 { sum[i] += k * p[i]; weights[i] += k }
                        }
                    }
                }
            } } }
        } } }
        added.dropped = Double(low.reduce(0, +)) / Double(pw * ph)
        added.lost = 1 - total.reduce(0, +) / Double(pw * ph)
        count += 1
        return added
    }

    /// The noise of a plane's difference `d`, where a part of the picture has more than its light says: by tiles of
    /// 32 (the lens's shading is made up for towards the corners), then by row and by column (the phone's frames
    /// are three or four times noisier in their last rows). 0.455: the middle of a squared normal value.
    static func byPlace(_ noise: inout [Float], _ d: [Float], _ w: Int, _ h: Int) {
        let tile = 32, (tw, th) = (w / tile, h / tile)
        if tw >= 2, th >= 2 {
            var factor = [Float](repeating: 1, count: tw * th)
            d.withUnsafeBufferPointer { d in noise.withUnsafeBufferPointer { noise in factor.withUnsafeMutableBufferPointer { factor in
                Parallel.each(th) { j in
                    for i in 0..<tw {
                        var v: [Float] = []
                        for k in stride(from: 0, to: tile * tile, by: 3) {
                            let at = (j * tile + k / tile) * w + i * tile + k % tile
                            v.append(d[at] * d[at] / noise[at])
                        }
                        factor[j * tw + i] = Planes.median(&v) / 0.455
                    }
                }
            } } }
            factor = Planes.blurred(factor, tw, th, sigma: 1).map { min(max($0, 1), 2.5) }
            factor.withUnsafeBufferPointer { factor in noise.withUnsafeMutableBufferPointer { noise in
                Parallel.each(h) { y in for x in 0..<w { noise[y * w + x] *= Planes.between(factor, tw, th, min(x, tw * tile - 1), min(y, th * tile - 1), by: tile) } }
            } }
        }
        func along(_ n: Int, _ m: Int, _ at: (Int, Int) -> Int, _ noise: [Float]) -> [Float] {
            var f = [Float](repeating: 1, count: n)
            d.withUnsafeBufferPointer { d in noise.withUnsafeBufferPointer { noise in f.withUnsafeMutableBufferPointer { f in
                Parallel.each(n) { a in
                    var v: [Float] = []
                    for b in stride(from: 0, to: m, by: 7) { let i = at(a, b); v.append(d[i] * d[i] / noise[i]) }
                    f[a] = Planes.median(&v) / 0.455
                }
            } } }
            let g = Planes.gaussian(2), r = g.count / 2
            return (0..<n).map { a in min(max((0..<g.count).reduce(Float(0)) { $0 + g[$1] * f[Planes.fold(a + $1 - r, n, reflect: true)] }, 1), 60) }
        }
        let rows = along(h, w, { $0 * w + $1 }, noise)
        for y in 0..<h { for x in 0..<w { noise[y * w + x] *= rows[y] } }
        let columns = along(w, h, { $1 * w + $0 }, noise)
        for y in 0..<h { for x in 0..<w { noise[y * w + x] *= columns[x] } }
    }

    /// The merge, levels above black, and how many frames each 2 × 2 had (the sum of their weights).
    func finish() -> (mosaic: [Float], frames: [Float]) {
        var out = [Float](repeating: 0, count: w * h), frames = [Float](repeating: 0, count: pw * ph)
        let (w, pw, clip) = (w, pw, clip)
        sum.withUnsafeBufferPointer { sum in weights.withUnsafeBufferPointer { weights in reference.withUnsafeBufferPointer { r in
            out.withUnsafeMutableBufferPointer { out in frames.withUnsafeMutableBufferPointer { frames in
                Parallel.each(ph) { y in
                    for x in 0..<pw {
                        var n: Float = 0
                        for c in 0..<4 {
                            let i = (2 * y + (c >> 1)) * w + 2 * x + (c & 1)
                            // Where the reference clips, its own value; where nothing counted, its own too.
                            let mean = sum[i] / weights[i]
                            out[i] = r[i] >= clip || !(weights[i] > 0) || !mean.isFinite ? r[i] : mean
                            n += r[i] >= clip || !weights[i].isFinite ? 1 : max(weights[i], 1)
                        }
                        frames[y * pw + x] = n / 4
                    }
                }
            } }
        } } }
        return (out, frames)
    }
}
