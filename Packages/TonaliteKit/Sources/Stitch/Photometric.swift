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

    public static func none(_ count: Int) -> Photometric { Photometric(gains: Array(repeating: 0, count: count), falloff: [:]) }

    /// What a pixel at (x, y) of frame `i` is divided by.
    @inline(__always)
    public func factor(_ i: Int, _ view: Frame, x: Double, y: Double) -> Float {
        let (a, b) = falloff[view.lens] ?? (0, 0)
        let r2 = min(Self.radius2(view, x, y), reach[view.lens] ?? .infinity)
        return Float(exp(gains[i] + a * r2 + b * r2 * r2))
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
                        rows.append((coef, log(Double(va)) - log(Double(vb))))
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
