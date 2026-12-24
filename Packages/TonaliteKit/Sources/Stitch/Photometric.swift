// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The frames' brightness and colour made to agree where they overlap (docs/PANORAMA.md, "Exposure"): each frame a
// gain, each lens its corners' fall-off (1 + a r² + b r⁴, as the log of it: a r² + b r⁴, r from the middle to the half
// diagonal), fitted together by least squares on the logs of the luminance both frames see at the same points; then
// each frame a colour (one more gain for each of red, green and blue) and its own smooth correction for each of the
// three. A held exposure in a steady light leaves the gains near 1 and the fall-off to fit; a frame exposed on its
// own, or taken when the light had changed (a screen lighting a room, a cloud over the sun), is brought to the
// others, in brightness and in colour. Plain Swift, tested on Linux.

import Foundation
import Still

public struct Photometric: Sendable {
    /// Each frame's gain, as a log: its picture divided by exp(gain) matches the others'.
    public var gains: [Double]
    /// Each lens's fall-off, as the log: (a, b) of a r² + b r⁴.
    public var falloff: [String: (Double, Double)]
    /// The farthest r² each lens's fall-off was measured at: beyond it the correction is held, never extrapolated.
    public var reach: [String: Double] = [:]
    /// The samples the fit used, and its residual (log units).
    public var samples = 0
    public var residual = 0.0
    /// Each frame's colour (`coloured(_:)`): the logs of what its red, green and blue are divided by, besides its
    /// gain; empty, none.
    public var colour: [[Double]] = []
    /// The tone smoothing (`smoothed(_:)`): for each frame, its correction's log on a grid of `toneGrid` × `toneGrid`
    /// points over the frame, corners included, bilinear between them: red's grid, then green's, then blue's; empty,
    /// none.
    public var tone: [[Float]] = []
    public static let toneGrid = 6
    /// The points of one grid.
    static let nodes = toneGrid * toneGrid

    public static func none(_ count: Int) -> Photometric { Photometric(gains: Array(repeating: 0, count: count), falloff: [:]) }

    /// What the luminance of a pixel at (x, y) of frame `i` is divided by: where its red, green and blue are each
    /// divided by their own (`factors`), the three weighed as a luminance weighs them.
    @inline(__always)
    public func factor(_ i: Int, _ view: Frame, x: Double, y: Double) -> Float {
        let (log, more) = logs(i, view, x: x, y: y)
        guard let more else { return Float(Steady.exp(log)) }
        return Float(Steady.exp(log + Double(Picture.luma.0) * more.0 + Double(Picture.luma.1) * more.1 + Double(Picture.luma.2) * more.2))
    }

    /// What the red, green and blue of a pixel at (x, y) of frame `i` are divided by.
    @inline(__always)
    public func factors(_ i: Int, _ view: Frame, x: Double, y: Double) -> (Float, Float, Float) {
        let (log, more) = logs(i, view, x: x, y: y)
        guard let more else { let f = Float(Steady.exp(log)); return (f, f, f) }
        return (Float(Steady.exp(log + more.0)), Float(Steady.exp(log + more.1)), Float(Steady.exp(log + more.2)))
    }

    /// The log of what frame `i` is divided by at (x, y): its gain and its lens's fall-off, and what its colour and
    /// its tones add for red, green and blue; nil, nothing.
    @inline(__always)
    func logs(_ i: Int, _ view: Frame, x: Double, y: Double) -> (Double, (Double, Double, Double)?) {
        let log = plain(i, view, x: x, y: y)
        guard !colour.isEmpty || !tone.isEmpty else { return (log, nil) }
        var more = colour.isEmpty ? (0.0, 0.0, 0.0) : (colour[i][0], colour[i][1], colour[i][2])
        if !tone.isEmpty {
            let n = Self.nodes
            var t: (Float, Float, Float) = (0, 0, 0)
            Self.toneNodes(view, x, y) { k, w in
                t.0 += w * tone[i][k]; t.1 += w * tone[i][n + k]; t.2 += w * tone[i][2 * n + k]
            }
            more = (more.0 + Double(t.0), more.1 + Double(t.1), more.2 + Double(t.2))
        }
        return (log, more)
    }

    /// The log of frame `i`'s gain and its lens's fall-off at (x, y).
    @inline(__always)
    func plain(_ i: Int, _ view: Frame, x: Double, y: Double) -> Double {
        let (a, b) = falloff[view.lens] ?? (0, 0)
        let r2 = min(Self.radius2(view, x, y), reach[view.lens] ?? .infinity)
        return gains[i] + a * r2 + b * r2 * r2
    }

    /// One frame's correction with its lens looked up once: what a loop over a merge's pixels divides by. `factors`
    /// looks the lens up by its name each time, which is most of a merge's time when asked for every pixel.
    public struct Curve: Sendable {
        let gain: Double
        let falloff: (Double, Double)
        let reach: Double
        let middle: (Double, Double)
        let half2: Double
        let size: (Double, Double)
        /// The frame's colour; nil, none.
        let colour: (Double, Double, Double)?
        /// Where the frame's three tone grids start in `Photometric.curves`' tones; −1, none.
        let tone: Int

        /// What the red, green and blue of a pixel at (x, y) of the frame are divided by; `tones`: the fit's own
        /// (`Photometric.curves`).
        @inline(__always)
        public func factors(x: Double, y: Double, tones: UnsafeBufferPointer<Float>) -> (Float, Float, Float) {
            let dx = x + 0.5 - middle.0, dy = y + 0.5 - middle.1
            let r2 = min((dx * dx + dy * dy) / half2, reach)
            let log = gain + falloff.0 * r2 + falloff.1 * r2 * r2
            guard colour != nil || tone >= 0 else { let f = Float(Steady.exp(log)); return (f, f, f) }
            var more = colour ?? (0, 0, 0)
            if tone >= 0 {
                let g = Photometric.toneGrid, n = Photometric.nodes
                let u = min(max((x + 0.5) / size.0, 0), 1) * Double(g - 1)
                let v = min(max((y + 0.5) / size.1, 0), 1) * Double(g - 1)
                let u0 = min(Int(u), g - 2), v0 = min(Int(v), g - 2)
                let fu = Float(u - Double(u0)), fv = Float(v - Double(v0))
                @inline(__always) func grid(_ i: Int) -> Float {
                    let upper = tones[i] + (tones[i + 1] - tones[i]) * fu
                    let lower = tones[i + g] + (tones[i + g + 1] - tones[i + g]) * fu
                    return upper + (lower - upper) * fv
                }
                let i = tone + v0 * g + u0
                more = (more.0 + Double(grid(i)), more.1 + Double(grid(i + n)), more.2 + Double(grid(i + 2 * n)))
            }
            return (Float(Steady.exp(log + more.0)), Float(Steady.exp(log + more.1)), Float(Steady.exp(log + more.2)))
        }
    }

    /// Every frame's `Curve`, and the tone grids they read, one after the other.
    public func curves(_ frames: [Frame]) -> (curves: [Curve], tones: [Float]) {
        let curves = frames.enumerated().map { i, v in
            Curve(gain: gains[i], falloff: falloff[v.lens] ?? (0, 0), reach: reach[v.lens] ?? .infinity,
                  middle: (v.camera.cx, v.camera.cy),
                  half2: Double(v.picture.width * v.picture.width + v.picture.height * v.picture.height) / 4,
                  size: (Double(v.picture.width), Double(v.picture.height)),
                  colour: colour.isEmpty ? nil : (colour[i][0], colour[i][1], colour[i][2]),
                  tone: tone.isEmpty ? -1 : i * 3 * Self.nodes)
        }
        return (curves, tone.flatMap { $0 })
    }

    /// The four grid points around (x, y) in `view`, and their bilinear weights.
    @inline(__always)
    static func toneNodes(_ view: Frame, _ x: Double, _ y: Double, _ each: (Int, Float) -> Void) {
        let g = toneGrid
        let u = min(max((x + 0.5) / Double(view.picture.width), 0), 1) * Double(g - 1)
        let v = min(max((y + 0.5) / Double(view.picture.height), 0), 1) * Double(g - 1)
        let u0 = min(Int(u), g - 2), v0 = min(Int(v), g - 2)
        let fu = Float(u - Double(u0)), fv = Float(v - Double(v0))
        each(v0 * g + u0, (1 - fu) * (1 - fv))
        each(v0 * g + u0 + 1, fu * (1 - fv))
        each((v0 + 1) * g + u0, (1 - fu) * fv)
        each((v0 + 1) * g + u0 + 1, fu * fv)
    }

    /// The most the tone smoothing may change a point: a stop either way.
    static let toneLimit: Float = Float(M_LN2)

    /// The middle one of `values`: of an even number, the mean of the two in the middle.
    static func middle(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Each frame's colour found (`colour`): for each of red, green and blue, what the gains and the fall-off leave
    /// of the frames' differences at `sights`, as one more gain a frame. Light that changed between frames changes
    /// their colour too (a screen that lit the room went dark, the sun went behind a cloud; photos taken before each
    /// have their own white balance): with a gain alone such a frame is a patch of another colour in the picture.
    /// Least squares on the logs, twelve times over, each sample weighed by how near the fit before it is (Cauchy's
    /// weight, from no colour at all): the fit settles on what most samples say, and a thing that moved or a place
    /// seen past another pulls it little. Of the frames that share places, the middle one of each colour keeps none.
    func coloured(_ frames: [Frame], sights: [Sight]) -> Photometric {
        var out = self
        out.colour = []
        guard frames.count >= 2, sights.count >= 20 * frames.count else { return out }
        var shares = [Bool](repeating: false, count: frames.count)
        for s in sights { shares[s.a] = true; shares[s.b] = true }
        var colour = [[Double]](repeating: [0, 0, 0], count: frames.count)
        for c in 0..<3 {
            let rows = sights.map { s -> (coef: [(Int, Double)], value: Double) in
                ([(s.a, 1), (s.b, -1)],
                 s.apart(c) - plain(s.a, frames[s.a], x: s.pa.0, y: s.pa.1) + plain(s.b, frames[s.b], x: s.pb.0, y: s.pb.1))
            }
            var x = [Double](repeating: 0, count: frames.count)
            for _ in 0..<12 {
                let errors = rows.map { r in r.value - r.coef.reduce(0) { $0 + $1.1 * x[$1.0] } }
                // How far off a sample still counts for half: the middle error's size, as a deviation, between 0.04
                // and 0.15.
                let scale = min(0.15, max(0.04, 1.4826 * Self.middle(errors.map { abs($0) })))
                let weighed = zip(rows, errors).map { r, e -> (coef: [(Int, Double)], value: Double) in
                    let w = (1 / (1 + (e / scale) * (e / scale))).squareRoot()
                    return (r.coef.map { ($0.0, $0.1 * w) }, r.value * w)
                }
                guard let next = Self.solve(weighed, unknowns: frames.count) else { return out }
                x = next
            }
            let middle = Self.middle(frames.indices.filter { shares[$0] }.map { x[$0] })
            for i in frames.indices where shares[i] { colour[i][c] = x[i] - middle }
        }
        out.colour = colour
        return out
    }

    /// A tone smoothing pass over this fit: what the gains, the fall-off and the colours leave of the frames'
    /// differences where they overlap (a phone's own tone curve, a lens's fall-off not of the form a r² + b r⁴, light
    /// that changed between photos, in one part of a frame more than another), taken out gently by each frame's own
    /// smooth correction for each of red, green and blue (`tone`). Least squares on the logs, as the fit, each grid
    /// point held to its neighbours and towards none, by conjugate gradients (the unknowns are many).
    public func smoothed(_ frames: [Frame]) -> Photometric { smoothed(frames, sights: Self.sights(frames)) }

    func smoothed(_ frames: [Frame], sights: [Sight]) -> Photometric {
        let g = Self.toneGrid, nodes = Self.nodes
        let n = frames.count * nodes
        var grids = [[Float]](repeating: [], count: frames.count)
        for c in 0..<3 {
            // Samples: each a pair of points, one in each frame, where both see the same place.
            var rows: [(coef: [(Int, Float)], value: Float)] = []
            for s in sights {
                let d = s.apart(c) - plain(s.a, frames[s.a], x: s.pa.0, y: s.pa.1) + plain(s.b, frames[s.b], x: s.pb.0, y: s.pb.1)
                    - (colour.isEmpty ? 0 : colour[s.a][c] - colour[s.b][c])
                // A difference this large is something that moved, not a tone.
                guard abs(d) < 0.5 else { continue }
                var coef: [(Int, Float)] = []
                Self.toneNodes(frames[s.a], s.pa.0, s.pa.1) { k, w in coef.append((s.a * nodes + k, w)) }
                Self.toneNodes(frames[s.b], s.pb.0, s.pb.1) { k, w in coef.append((s.b * nodes + k, -w)) }
                rows.append((coef, Float(d)))
            }
            guard rows.count >= 2 * nodes else { return self }
            // Each grid point held to its neighbours (smoothness) as strongly as a tenth of the samples a point has,
            // and towards none by a hundredth.
            let perNode = Float(rows.count * 8) / Float(n)
            let smooth = max(1, perNode * 0.1), ridge = max(0.1, perNode * 0.01)
            func normal(_ x: [Float]) -> [Float] {
                var out = [Float](repeating: 0, count: n)
                for r in rows {
                    var ax: Float = 0
                    for (k, c) in r.coef { ax += c * x[k] }
                    for (k, c) in r.coef { out[k] += c * ax }
                }
                for f in frames.indices {
                    for v in 0..<g {
                        for u in 0..<g {
                            let k = f * nodes + v * g + u
                            out[k] += ridge * x[k]
                            if u + 1 < g { let d = smooth * (x[k] - x[k + 1]); out[k] += d; out[k + 1] -= d }
                            if v + 1 < g { let d = smooth * (x[k] - x[k + g]); out[k] += d; out[k + g] -= d }
                        }
                    }
                }
                return out
            }
            var rhs = [Float](repeating: 0, count: n)
            for r in rows { for (k, c) in r.coef { rhs[k] += c * r.value } }
            // Conjugate gradients from none.
            var x = [Float](repeating: 0, count: n)
            var r = rhs, p = rhs
            var rr = r.reduce(0) { $0 + $1 * $1 }
            let stop = rr * 1e-8
            for _ in 0..<300 where rr > stop {
                let ap = normal(p)
                let pap = zip(p, ap).reduce(0) { $0 + $1.0 * $1.1 }
                guard pap > 0 else { break }
                let alpha = rr / pap
                for k in 0..<n { x[k] += alpha * p[k]; r[k] -= alpha * ap[k] }
                let next = r.reduce(0) { $0 + $1 * $1 }
                let beta = next / rr
                for k in 0..<n { p[k] = r[k] + beta * p[k] }
                rr = next
            }
            for f in frames.indices {
                grids[f] += (0..<nodes).map { min(max(x[f * nodes + $0], -Self.toneLimit), Self.toneLimit) }
            }
        }
        var out = self
        out.tone = grids
        return out
    }

    /// The squared distance from the middle, the half diagonal 1.
    @inline(__always)
    static func radius2(_ v: Frame, _ x: Double, _ y: Double) -> Double {
        let dx = x + 0.5 - v.camera.cx, dy = y + 0.5 - v.camera.cy
        let half2 = Double(v.picture.width * v.picture.width + v.picture.height * v.picture.height) / 4
        return (dx * dx + dy * dy) / half2
    }

    /// The most a lens's fall-off may be believed: its log at the farthest point measured, from 3 stops down to half
    /// a stop up. A fit beyond is a fit of something else (parallax, a lamp, moving things): gains alone instead.
    static let believable = (-3 * M_LN2)...(0.5 * M_LN2)

    /// The fit, `reference` keeping a gain of 1; or, `level`, the middle one of the frames' gains: a panorama's frames
    /// are one exposure, and the frame the others are placed from is no more the right one than its neighbours (the
    /// owner's capture of 2026-12-23 had it taken when the room's light was down: every other frame was brought down
    /// to it, and the picture came out a stop and a half dark). Without enough overlap, no change.
    ///
    /// A lens's fall-off can be told from the scene's own light only where the lens sees one place at different
    /// distances from its middle: two frames of it that overlap (a panorama). Frames of different lenses all looking
    /// one way (a shot of three cameras) share their middles, and a light falling off from the middle fits every
    /// lens's fall-off at once: only how the lenses differ can be found. There the reference's lens keeps none, and
    /// the others are fitted to agree with it.
    public static func fit(_ frames: [Frame], reference: Int, fitFalloff: Bool = true, level: Bool = false) -> Photometric {
        let fitted = fit(frames, reference: reference, falloffOf: fitFalloff ? lensesToFit(frames, reference: reference) : [], level: level)
        guard !fitted.falloff.isEmpty else { return fitted }
        // Each lens's fall-off, at the farthest it was measured, believable; else gains alone.
        for (lens, (a, b)) in fitted.falloff {
            let r2 = fitted.reach[lens] ?? 1
            if !believable.contains(a * r2 + b * r2 * r2) { return fit(frames, reference: reference, falloffOf: [], level: level) }
        }
        return fitted
    }

    /// The lenses whose fall-off the frames can tell: all when one lens has two frames, else all but the reference's.
    static func lensesToFit(_ frames: [Frame], reference: Int) -> [String] {
        let lenses = Array(Set(frames.map(\.lens))).sorted()
        let counts = Dictionary(grouping: frames, by: \.lens).mapValues(\.count)
        if counts.values.contains(where: { $0 >= 2 }) { return lenses }
        return lenses.filter { $0 != frames[reference].lens }
    }

    static func fit(_ frames: [Frame], reference: Int, falloffOf lenses: [String], level: Bool = false) -> Photometric {
        let fitFalloff = !lenses.isEmpty
        // Unknowns: a gain for each frame but the reference, then a and b for each lens.
        func gainIndex(_ i: Int) -> Int? { i == reference ? nil : (i < reference ? i : i - 1) }
        let nGains = frames.count - 1
        let nUnknowns = nGains + (fitFalloff ? 2 * lenses.count : 0)
        guard nUnknowns > 0 else { return none(frames.count) }
        var rows: [(coef: [(Int, Double)], value: Double)] = []
        var reachOf: [String: Double] = [:]
        // The frames that share a place with another.
        var shares = [Bool](repeating: false, count: frames.count)
        for i in frames.indices {
            for j in frames.indices where j > i {
                let a = frames[i], b = frames[j]
                let la = a.levels[min(1, a.levels.count - 1)], lb = b.levels[min(1, b.levels.count - 1)]
                let step = max(1, Int((Double(la.width * la.height) / 1500).squareRoot()))
                for y in stride(from: step / 2, to: la.height, by: step) {
                    for x in stride(from: step / 2, to: la.width, by: step) {
                        let px = (Double(x) + 0.5) * la.scale - 0.5, py = (Double(y) + 0.5) * la.scale - 0.5
                        guard let q = b.project(a.direction(px, py)),
                              let vb = lb.sample((q.0 + 0.5) / lb.scale - 0.5, (q.1 + 0.5) / lb.scale - 0.5) else { continue }
                        let va = la.values[y * la.width + x]
                        // Neither dark nor near white, where a log means something.
                        guard va > 0.01, vb > 0.01, va < 0.8, vb < 0.8 else { continue }
                        let ra = radius2(a, px, py), rb = radius2(b, q.0, q.1)
                        var coef: [(Int, Double)] = []
                        if let gi = gainIndex(i) { coef.append((gi, 1)) }
                        if let gj = gainIndex(j) { coef.append((gj, -1)) }
                        if let li = lenses.firstIndex(of: a.lens) {
                            coef.append((nGains + 2 * li, ra)); coef.append((nGains + 2 * li + 1, ra * ra))
                            reachOf[a.lens] = max(reachOf[a.lens] ?? 0, ra)
                        }
                        if let lj = lenses.firstIndex(of: b.lens) {
                            coef.append((nGains + 2 * lj, -rb)); coef.append((nGains + 2 * lj + 1, -rb * rb))
                            reachOf[b.lens] = max(reachOf[b.lens] ?? 0, rb)
                        }
                        rows.append((coef, Steady.log(Double(va)) - Steady.log(Double(vb))))
                        shares[i] = true; shares[j] = true
                    }
                }
            }
        }
        guard rows.count >= 20 * nUnknowns else { return none(frames.count) }
        // Least squares twice, the second without the samples far off the first (a moving thing, a misplaced edge).
        var keep = rows
        var solution = [Double](repeating: 0, count: nUnknowns)
        var residual = 0.0
        for pass in 0..<2 {
            guard let x = solve(keep, unknowns: nUnknowns) else { return none(frames.count) }
            solution = x
            let errors = keep.map { r in r.value - r.coef.reduce(0) { $0 + $1.1 * x[$1.0] } }
            residual = (errors.reduce(0) { $0 + $1 * $1 } / Double(max(errors.count, 1))).squareRoot()
            if pass == 0 {
                let limit = max(3 * residual, 0.02)
                keep = zip(keep, errors).filter { abs($0.1) < limit }.map(\.0)
            }
        }
        var gains = [Double](repeating: 0, count: frames.count)
        for i in frames.indices { if let g = gainIndex(i) { gains[i] = solution[g] } }
        if level {
            let middle = Self.middle(frames.indices.filter { shares[$0] }.map { gains[$0] })
            for i in frames.indices where shares[i] { gains[i] -= middle }
        }
        var falloff: [String: (Double, Double)] = [:]
        if fitFalloff {
            for (k, lens) in lenses.enumerated() { falloff[lens] = (solution[nGains + 2 * k], solution[nGains + 2 * k + 1]) }
        }
        var out = Photometric(gains: gains, falloff: falloff)
        out.reach = reachOf.filter { falloff[$0.key] != nil }
        out.samples = keep.count
        out.residual = residual
        return out
    }

    /// Least squares by the normal equations, a little ridge to keep a lens's fall-off finite where no overlap says.
    static func solve(_ rows: [(coef: [(Int, Double)], value: Double)], unknowns n: Int) -> [Double]? {
        var a = [Double](repeating: 0, count: n * n), b = [Double](repeating: 0, count: n)
        for r in rows {
            for (i, ci) in r.coef {
                b[i] += ci * r.value
                for (j, cj) in r.coef { a[i * n + j] += ci * cj }
            }
        }
        for i in 0..<n { a[i * n + i] += 1e-6 * Double(rows.count) }
        // Gaussian elimination with partial pivoting.
        for c in 0..<n {
            guard let p = (c..<n).max(by: { abs(a[$0 * n + c]) < abs(a[$1 * n + c]) }), abs(a[p * n + c]) > 1e-12 else { return nil }
            if p != c {
                for k in 0..<n { a.swapAt(c * n + k, p * n + k) }
                b.swapAt(c, p)
            }
            for r in (c + 1)..<n {
                let f = a[r * n + c] / a[c * n + c]
                guard f != 0 else { continue }
                for k in c..<n { a[r * n + k] -= f * a[c * n + k] }
                b[r] -= f * b[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<n { s -= a[r * n + k] * x[k] }
            x[r] = s / a[r * n + r]
        }
        return x
    }
}
