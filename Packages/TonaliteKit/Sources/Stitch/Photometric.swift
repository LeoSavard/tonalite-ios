// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The frames' brightness made to agree where they overlap (docs/PANORAMA.md, "Exposure"): each frame a gain, each lens
// its corners' fall-off (1 + a r² + b r⁴, as the log of it: a r² + b r⁴, r from the middle to the half diagonal), fitted
// together by least squares on the logs of the luminance both frames see at the same points. A held exposure leaves
// the gains near 1 and the fall-off to fit; a frame exposed on its own is brought to the others. Plain Swift, tested
// on Linux.

import Foundation
import Still

public struct Photometric: Sendable {
    /// Each frame's gain, as a log: its picture divided by exp(gain) matches the reference's.
    public var gains: [Double]
    /// Each lens's fall-off, as the log: (a, b) of a r² + b r⁴.
    public var falloff: [String: (Double, Double)]
    /// The farthest r² each lens's fall-off was measured at: beyond it the correction is held, never extrapolated.
    public var reach: [String: Double] = [:]
    /// The samples the fit used, and its residual (log units).
    public var samples = 0
    public var residual = 0.0
    /// The tone smoothing (`smoothed(_:)`): for each frame, its correction's log on a grid of `toneGrid` × `toneGrid`
    /// points over the frame, corners included, bilinear between them; empty, none.
    public var tone: [[Float]] = []
    public static let toneGrid = 6

    public static func none(_ count: Int) -> Photometric { Photometric(gains: Array(repeating: 0, count: count), falloff: [:]) }

    /// What a pixel at (x, y) of frame `i` is divided by.
    @inline(__always)
    public func factor(_ i: Int, _ view: Frame, x: Double, y: Double) -> Float {
        let (a, b) = falloff[view.lens] ?? (0, 0)
        let r2 = min(Self.radius2(view, x, y), reach[view.lens] ?? .infinity)
        var log = gains[i] + a * r2 + b * r2 * r2
        if !tone.isEmpty {
            var t: Float = 0
            Self.toneNodes(view, x, y) { n, w in t += w * tone[i][n] }
            log += Double(t)
        }
        return Float(Steady.exp(log))
    }

    /// One frame's correction with its lens looked up once: what a loop over a merge's pixels divides by. `factor`
    /// looks the lens up by its name each time, which is most of a merge's time when asked for every pixel.
    public struct Curve: Sendable {
        let gain: Double
        let falloff: (Double, Double)
        let reach: Double
        let middle: (Double, Double)
        let half2: Double
        let size: (Double, Double)
        /// Where the frame's tone grid starts in `Photometric.tones`; −1, none.
        let tone: Int

        /// What a pixel at (x, y) of the frame is divided by; `tones`: the fit's own (`Photometric.tones`).
        @inline(__always)
        public func factor(x: Double, y: Double, tones: UnsafeBufferPointer<Float>) -> Float {
            let dx = x + 0.5 - middle.0, dy = y + 0.5 - middle.1
            let r2 = min((dx * dx + dy * dy) / half2, reach)
            var log = gain + falloff.0 * r2 + falloff.1 * r2 * r2
            if tone >= 0 {
                let g = Photometric.toneGrid
                let u = min(max((x + 0.5) / size.0, 0), 1) * Double(g - 1)
                let v = min(max((y + 0.5) / size.1, 0), 1) * Double(g - 1)
                let u0 = min(Int(u), g - 2), v0 = min(Int(v), g - 2)
                let fu = Float(u - Double(u0)), fv = Float(v - Double(v0))
                let i = tone + v0 * g + u0
                let upper = tones[i] + (tones[i + 1] - tones[i]) * fu
                let lower = tones[i + g] + (tones[i + g + 1] - tones[i + g]) * fu
                log += Double(upper + (lower - upper) * fv)
            }
            return Float(Steady.exp(log))
        }
    }

    /// Every frame's `Curve`, and the tone grids they read, one after the other.
    public func curves(_ frames: [Frame]) -> (curves: [Curve], tones: [Float]) {
        let nodes = Self.toneGrid * Self.toneGrid
        let curves = frames.enumerated().map { i, v in
            Curve(gain: gains[i], falloff: falloff[v.lens] ?? (0, 0), reach: reach[v.lens] ?? .infinity,
                  middle: (v.camera.cx, v.camera.cy),
                  half2: Double(v.picture.width * v.picture.width + v.picture.height * v.picture.height) / 4,
                  size: (Double(v.picture.width), Double(v.picture.height)), tone: tone.isEmpty ? -1 : i * nodes)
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

    /// A tone smoothing pass over this fit: what the gains and fall-off leave of the frames' differences where they
    /// overlap (a phone's own tone curve, a lens's fall-off not of the form a r² + b r⁴, light that changed between
    /// photos), taken out gently by each frame's own smooth correction (`tone`). Least squares on the logs, as the
    /// fit, each grid point held to its neighbours and towards none, by conjugate gradients (the unknowns are many).
    public func smoothed(_ frames: [Frame]) -> Photometric {
        let g = Self.toneGrid, nodes = g * g
        let n = frames.count * nodes
        // Samples: each a pair of points, one in each frame, where both see the same place.
        var rows: [(coef: [(Int, Float)], value: Float)] = []
        for i in frames.indices {
            for j in frames.indices where j > i {
                let a = frames[i], b = frames[j]
                let la = a.levels[min(1, a.levels.count - 1)], lb = b.levels[min(1, b.levels.count - 1)]
                let step = max(1, Int((Double(la.width * la.height) / 2500).squareRoot()))
                for y in stride(from: step / 2, to: la.height, by: step) {
                    for x in stride(from: step / 2, to: la.width, by: step) {
                        let px = (Double(x) + 0.5) * la.scale - 0.5, py = (Double(y) + 0.5) * la.scale - 0.5
                        guard let q = b.project(a.direction(px, py)),
                              let vb = lb.sample((q.0 + 0.5) / lb.scale - 0.5, (q.1 + 0.5) / lb.scale - 0.5) else { continue }
                        let va = la.values[y * la.width + x]
                        guard va > 0.01, vb > 0.01, va < 0.8, vb < 0.8 else { continue }
                        let d = Steady.log(va / factor(i, a, x: px, y: py)) - Steady.log(vb / factor(j, b, x: q.0, y: q.1))
                        // A difference this large is something that moved, not a tone.
                        guard abs(d) < 0.5 else { continue }
                        var coef: [(Int, Float)] = []
                        Self.toneNodes(a, px, py) { k, w in coef.append((i * nodes + k, w)) }
                        Self.toneNodes(b, q.0, q.1) { k, w in coef.append((j * nodes + k, -w)) }
                        rows.append((coef, d))
                    }
                }
            }
        }
        guard rows.count >= 2 * nodes else { return self }
        // Each grid point held to its neighbours (smoothness) as strongly as a tenth of the samples a point has, and
        // towards none by a hundredth.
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
        var out = self
        out.tone = frames.indices.map { f in (0..<nodes).map { min(max(x[f * nodes + $0], -Self.toneLimit), Self.toneLimit) } }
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

    /// The fit, `reference` keeping a gain of 1. Without enough overlap, no change.
    ///
    /// A lens's fall-off can be told from the scene's own light only where the lens sees one place at different
    /// distances from its middle: two frames of it that overlap (a panorama). Frames of different lenses all looking
    /// one way (a shot of three cameras) share their middles, and a light falling off from the middle fits every
    /// lens's fall-off at once: only how the lenses differ can be found. There the reference's lens keeps none, and
    /// the others are fitted to agree with it.
    public static func fit(_ frames: [Frame], reference: Int, fitFalloff: Bool = true) -> Photometric {
        let fitted = fit(frames, reference: reference, falloffOf: fitFalloff ? lensesToFit(frames, reference: reference) : [])
        guard !fitted.falloff.isEmpty else { return fitted }
        // Each lens's fall-off, at the farthest it was measured, believable; else gains alone.
        for (lens, (a, b)) in fitted.falloff {
            let r2 = fitted.reach[lens] ?? 1
            if !believable.contains(a * r2 + b * r2 * r2) { return fit(frames, reference: reference, falloffOf: []) }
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

    static func fit(_ frames: [Frame], reference: Int, falloffOf lenses: [String]) -> Photometric {
        let fitFalloff = !lenses.isEmpty
        // Unknowns: a gain for each frame but the reference, then a and b for each lens.
        func gainIndex(_ i: Int) -> Int? { i == reference ? nil : (i < reference ? i : i - 1) }
        let nGains = frames.count - 1
        let nUnknowns = nGains + (fitFalloff ? 2 * lenses.count : 0)
        guard nUnknowns > 0 else { return none(frames.count) }
        var rows: [(coef: [(Int, Double)], value: Double)] = []
        var reachOf: [String: Double] = [:]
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
