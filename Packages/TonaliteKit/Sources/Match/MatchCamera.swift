// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Match the camera: a RAW's global look fitted to the camera's own rendering of it (the JPEG it embedded), with the
// editor's own controls, so the result stays an ordinary edit, every value visible and changeable. Ported from
// Tonalité (tonality-editor, web/src/lib/editor/match-camera.ts; docs/research/match-camera.md): the tone pad's X and
// Y by a small search, the tone curve from the two images' luminance, Saturation and the three grading wheels by least
// squares, the mixer's eight bands, Vibrance, and whether colour beyond the display is compressed or clipped, each kept
// only where it brings the render closer. White balance stays as shot, which is the camera's own.
//
// Pure arithmetic: the renders and the camera's image are handed in, which keeps it testable anywhere.

import ColorScience
import Develop
import Foundation

/// An image as compared: RGBA, sRGB-encoded 8-bit, `width × height`. The render and the camera's are the same size.
public struct MatchImage: Sendable {
    public let width: Int
    public let height: Int
    public let data: [UInt8]

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height * 4)
        self.width = width
        self.height = height
        self.data = data
    }
}

public enum MatchCamera {
    public typealias Render = (EditRecipe) async throws -> MatchImage

    public struct Result: Sendable {
        public let recipe: EditRecipe
        /// Mean OKLab ΔE × 100 before and after.
        public let before: Double
        public let after: Double
        public let renders: Int
    }

    /// How wide the compared images are: small, so noise and a pixel's misregistration don't count, and quick.
    public static let compareWidth = 240
    /// Where the search for the tone pad looks, on X and Y.
    static let padGrid: [Double] = [0, 50, 100]
    /// Vibrance tried, then halved or taken half again further where one helps.
    static let vibranceSteps: [Double] = [-30, 30]
    /// Where the curve's points go: on the luminance the photo has (its own quantiles), plus black and white.
    static let curveQuantiles = [0.03, 0.15, 0.35, 0.6, 0.82, 0.95]
    /// How far a wheel at 100 pushes, in OKLab chroma.
    static let gradeChroma = 0.06

    // MARK: Samples

    struct Sample {
        var r: SIMD3<Double>
        var c: SIMD3<Double>
        var xr: Double
        var xc: Double
        var clipped: Bool
    }

    static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(max(v, 0), 1 / 2.4) - 0.055 }

    /// Linear sRGB → OKLab (Ottosson 2020).
    static func oklab(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z)
        let m = cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z)
        let s = cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        return SIMD3(
            0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s)
    }

    /// The two images pixel by pixel, a border left out (lens correction and the JPEG's edge differ there).
    static func samples(_ render: MatchImage, _ camera: MatchImage) -> [Sample] {
        precondition(render.width == camera.width && render.height == camera.height, "the two images differ in size")
        var out: [Sample] = []
        let bx = Int((Double(render.width) * 0.04).rounded()), by = Int((Double(render.height) * 0.04).rounded())
        out.reserveCapacity(max(0, (render.width - 2 * bx) * (render.height - 2 * by)))
        func y(_ v: SIMD3<Double>) -> Double { 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z }
        for row in by..<max(by, render.height - by) {
            for col in bx..<max(bx, render.width - bx) {
                let i = (row * render.width + col) * 4
                let re = SIMD3(Double(render.data[i]), Double(render.data[i + 1]), Double(render.data[i + 2])) / 255
                let ce = SIMD3(Double(camera.data[i]), Double(camera.data[i + 1]), Double(camera.data[i + 2])) / 255
                let r = SIMD3(decode(re.x), decode(re.y), decode(re.z))
                let c = SIMD3(decode(ce.x), decode(ce.y), decode(ce.z))
                out.append(Sample(
                    r: r, c: c, xr: encode(y(r)), xc: encode(y(c)), clipped: max(re.max(), ce.max()) >= 0.985))
            }
        }
        return out
    }

    // MARK: Tone

    /// The camera's luminance as a function of the render's: medians in equal-count bins, made non-decreasing
    /// (pool-adjacent-violators). Points of a piecewise-linear map, x ascending.
    static func toneMap(_ s: [Sample], bins requested: Int = 48) -> [(Double, Double)] {
        let v = s.map { ($0.xr, $0.xc) }.sorted { $0.0 < $1.0 }
        var bins = requested
        if v.count < bins * 4 { bins = max(4, v.count / 4) }
        var pts: [(x: Double, y: Double, n: Double)] = []
        for k in 0..<bins {
            let part = v[(k * v.count / bins)..<((k + 1) * v.count / bins)]
            if part.isEmpty { continue }
            let ys = part.map(\.1).sorted()
            pts.append((part.reduce(0) { $0 + $1.0 } / Double(part.count), ys[ys.count >> 1], Double(part.count)))
        }
        var blocks: [(x: Double, y: Double, n: Double)] = []
        for p in pts {
            blocks.append(p)
            while blocks.count > 1, blocks[blocks.count - 1].y < blocks[blocks.count - 2].y {
                let b = blocks.removeLast(), a = blocks.removeLast()
                let n = a.n + b.n
                blocks.append(((a.x * a.n + b.x * b.n) / n, (a.y * a.n + b.y * b.n) / n, n))
            }
        }
        return blocks.map { ($0.x, $0.y) }
    }

    /// A piecewise-linear map at `x`, carried past its ends by the identity's slope.
    static func at(_ map: [(Double, Double)], _ x: Double) -> Double {
        guard let first = map.first, let last = map.last else { return x }
        if x <= first.0 { return first.1 + (x - first.0) }
        if x >= last.0 { return last.1 + (x - last.0) }
        var i = 1
        while map[i].0 < x { i += 1 }
        let (x0, y0) = map[i - 1], (x1, y1) = map[i]
        return y0 + (y1 - y0) * (x - x0) / max(x1 - x0, 1e-9)
    }

    static func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }

    /// Tone-curve points that take the render's luminance to the camera's. `previous`, when the render was made with
    /// a curve already, is corrected rather than replaced.
    static func curve(from s: [Sample], previous: [CurvePoint]? = nil) -> [CurvePoint] {
        let map = toneMap(s)
        var pts: [(Double, Double)]
        if let previous, previous.count > 2 {
            pts = previous.enumerated().map { i, p in
                i == 0 || i == previous.count - 1 ? (p.x, p.y) : (p.x, clamp01(at(map, p.y)))
            }
        } else {
            let xs = s.map(\.xr).sorted()
            let qx = curveQuantiles.map { q in xs[min(xs.count - 1, Int(q * Double(xs.count)))] }
            pts = [(0, 0)] + qx.map { ($0, clamp01(at(map, $0))) } + [(1, 1)]
        }
        // At least 0.03 apart, rising: a monotone cubic needs y to rise.
        var out: [CurvePoint] = []
        for p in pts {
            if let prev = out.last, p.0 - prev.x < 0.03 { continue }
            let y = max(out.last?.y ?? 0, p.1)
            out.append(CurvePoint((p.0 * 1000).rounded() / 1000, (y * 1000).rounded() / 1000))
        }
        if out.last?.x != 1 { out.append(CurvePoint(1, 1)) }
        return out
    }

    // MARK: Colour

    /// Colour grading's tonal weights at its defaults (blending 50, balance 0).
    static func gradeWeights(_ l: Double) -> SIMD3<Double> {
        let sh = clamp01(1 - l / 0.5)
        let hi = clamp01((l - 0.5) / 0.5)
        return SIMD3(sh, 1 - sh - hi, hi)
    }

    struct Colour: Equatable {
        var k = 1.0
        var g: [SIMD2<Double>] = [.zero, .zero, .zero]
    }

    /// The camera's colour as the render's scaled, plus an offset that depends on lightness, in OKLab a and b:
    /// `c ≈ k·r + Σ wᵢ(L)·gᵢ`. Linear in its seven unknowns: least squares through the normal equations, with a little
    /// ridge so a tonal range the photo hardly has gets no wheel rather than a wild one.
    static func colourFit(_ s: [Sample]) -> (colour: Colour, n: Int) {
        let size = 7
        var a = [[Double]](repeating: [Double](repeating: 0, count: size), count: size)
        var y = [Double](repeating: 0, count: size)
        var n = 0
        for p in s where !p.clipped {
            let r = oklab(p.r), c = oklab(p.c)
            if r.x < 0.12 || r.x > 0.95 { continue }
            let w = gradeWeights(r.x)
            for axis in 1...2 {
                var row = [Double](repeating: 0, count: size)
                row[0] = r[axis]
                for j in 0..<3 { row[1 + 2 * j + (axis - 1)] = w[j] }
                let target = c[axis]
                for i in 0..<size {
                    y[i] += row[i] * target
                    for j in 0..<size { a[i][j] += row[i] * row[j] }
                }
            }
            n += 1
        }
        if n < 50 { return (Colour(), n) }
        for i in 1..<size { a[i][i] += Double(n) * 1e-3 }
        let x = solve(a, y) ?? [1, 0, 0, 0, 0, 0, 0]
        return (Colour(k: x[0], g: [SIMD2(x[1], x[2]), SIMD2(x[3], x[4]), SIMD2(x[5], x[6])]), n)
    }

    /// Gaussian elimination with partial pivoting.
    static func solve(_ a: [[Double]], _ y: [Double]) -> [Double]? {
        let n = y.count
        var m = a.enumerated().map { $0.element + [y[$0.offset]] }
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<n where abs(m[r][c]) > abs(m[p][c]) { p = r }
            if abs(m[p][c]) < 1e-12 { return nil }
            m.swapAt(c, p)
            for r in (c + 1)..<n {
                let f = m[r][c] / m[c][c]
                for k in c...n { m[r][k] -= f * m[c][k] }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var t = m[r][n]
            for k in (r + 1)..<n { t -= m[r][k] * x[k] }
            x[r] = t / m[r][r]
        }
        return x
    }

    // MARK: The mixer's bands

    /// The mixer's band centres on OKLab's hue circle (radians).
    static let mixCentres = [0.436, 0.96, 1.745, 2.443, 3.403, 4.538, 5.149, 5.76]

    /// A hue's two neighbouring bands and their raised-cosine weights.
    static func bandWeights(_ hue: Double) -> (Int, Double, Int, Double) {
        let tau = 2 * Double.pi
        let h = (hue.truncatingRemainder(dividingBy: tau) + tau).truncatingRemainder(dividingBy: tau)
        for i in 0..<8 {
            let j = (i + 1) % 8
            let c0 = mixCentres[i]
            var c1 = mixCentres[j], hh = h
            if j == 0 {
                c1 += tau
                if hh < c0 { hh += tau }
            }
            if hh >= c0, hh < c1 {
                let w0 = 0.5 + 0.5 * cos(Double.pi * (hh - c0) / (c1 - c0))
                return (i, w0, j, 1 - w0)
            }
        }
        return (0, 1, 1, 0)
    }

    struct BandStat {
        var weight: Double
        var dh: Double
        var ratio: Double
        var dl: Double
    }

    /// Per band, what the camera did to its colours: the hue it turned them by, the factor their chroma took, the
    /// lightness it added, each weighted by how much of the band a pixel is and by its chroma.
    static func bandStats(_ s: [Sample]) -> [BandStat] {
        var acc = [(w: Double, sin: Double, cos: Double, cr: Double, cc: Double, dl: Double)](
            repeating: (0, 0, 0, 0, 0, 0), count: 8)
        var total = 0.0
        for p in s where !p.clipped {
            let r = oklab(p.r), c = oklab(p.c)
            if r.x < 0.12 || r.x > 0.95 { continue }
            let cr = hypot(r.y, r.z), cc = hypot(c.y, c.z)
            if cr < 0.03 { continue }
            let g = min(1, (cr - 0.03) / 0.05)
            let (i, wi, j, wj) = bandWeights(atan2(r.z, r.y))
            let dh = atan2(c.z, c.y) - atan2(r.z, r.y)
            for (b, wb) in [(i, wi), (j, wj)] {
                let w = wb * g
                if w <= 0 { continue }
                acc[b].w += w
                acc[b].sin += w * sin(dh)
                acc[b].cos += w * cos(dh)
                acc[b].cr += w * cr
                acc[b].cc += w * cc
                acc[b].dl += w * (c.x - r.x)
            }
            total += g
        }
        return acc.map { a in
            BandStat(
                weight: total > 0 ? a.w / total : 0, dh: a.w > 0 ? atan2(a.sin, a.cos) : 0,
                ratio: a.cr > 0 ? a.cc / a.cr : 1, dl: a.w > 0 ? a.dl / a.w : 0)
        }
    }

    /// The bands moved `damp` of the way toward the camera by what `bandStats` measured.
    static func bandUpdate(_ mixer: Mixer, _ stats: [BandStat], damp: Double = 0.8) -> Mixer {
        var m = mixer
        // `+ 0` turns a rounded −0 into 0, so the recipe never reads "−0".
        func clamp(_ v: Double) -> Double { max(-100, min(100, v.rounded())) + 0 }
        for i in 0..<8 {
            let st = stats[i]
            if st.weight < 0.02 { continue }
            var b = m.bands[i]
            b.hue = clamp(b.hue + damp * st.dh * 180 / .pi / 30 * 100)
            b.saturation = clamp(((1 + b.saturation / 100) * (1 + damp * (st.ratio - 1)) - 1) * 100)
            b.luminance = clamp(b.luminance + damp * st.dl / 0.15 * 100)
            m.bands[i] = b
        }
        return m
    }

    /// How far apart the two are: mean OKLab ΔE × 100 over the pixels not clipped.
    static func distance(_ s: [Sample]) -> Double {
        var t = 0.0, n = 0
        for p in s where !p.clipped {
            let d = oklab(p.r) - oklab(p.c)
            t += (d * d).sum().squareRoot()
            n += 1
        }
        return n > 0 ? 100 * t / Double(n) : 0
    }

    // MARK: The fit

    static func wheel(_ g: SIMD2<Double>) -> GradeWheel {
        let c = hypot(g.x, g.y)
        var hue = atan2(g.y, g.x) * 180 / .pi
        hue = (hue + 360).truncatingRemainder(dividingBy: 360)
        return GradeWheel(hue: hue.rounded(), saturation: min(100, (c / gradeChroma * 100).rounded()), luminance: 0)
    }

    static func withLook(_ e: EditRecipe, _ col: Colour, _ curve: [CurvePoint]) -> EditRecipe {
        var n = e
        n.saturation = max(-100, min(100, ((col.k - 1) * 100).rounded())) + 0
        var grading = ColorGrading()
        if !col.g.allSatisfy({ hypot($0.x, $0.y) < gradeChroma / 200 }) {
            grading.shadows = wheel(col.g[0])
            grading.midtones = wheel(col.g[1])
            grading.highlights = wheel(col.g[2])
        }
        n.grading = grading
        n.curve = curve
        return n
    }

    /// What the recipe holds once rounded to its sliders: the next round starts from that.
    static func heldBy(_ e: EditRecipe) -> Colour {
        func back(_ w: GradeWheel) -> SIMD2<Double> {
            let c = w.saturation / 100 * gradeChroma, h = w.hue * .pi / 180
            return SIMD2(c * cos(h), c * sin(h))
        }
        let g = e.grading
        return Colour(k: 1 + e.saturation / 100, g: [back(g.shadows), back(g.midtones), back(g.highlights)])
    }

    static func withPad(_ e: EditRecipe, _ x: Double, _ y: Double) -> EditRecipe {
        var n = e
        n.perChannel = x
        n.toWhite = y
        return n
    }

    /// The look that makes the render match `camera`, starting from `start` (the photo's defaults, white balance as
    /// shot). Every recipe it renders is a complete look: matching replaces the look, as in Tonalité.
    public static func fit(
        start: EditRecipe, camera: MatchImage, render: Render, progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        var renders = 0
        func look(_ e: EditRecipe) async throws -> [Sample] {
            renders += 1
            return samples(try await render(e), camera)
        }
        var col = Colour()
        let identity = CurvePoint.identity
        var base = start

        progress?("Comparing with the camera…")
        var s = try await look(withLook(base, col, identity))
        let before = distance(s)

        // 1–2. Where the curves act, the tone curve and the colour, together: a spot of the pad is judged only once
        // its curve and colour are fitted on it. X along the bottom of the pad, then Y above the best X.
        struct Spot {
            var d: Double
            var x: Double
            var y: Double
            var curve: [CurvePoint]
            var col: Colour
            var s: [Sample]
        }
        func fitAt(_ x: Double, _ y: Double, first: [Sample]? = nil) async throws -> Spot {
            let e = withPad(base, x, y)
            var c0 = Colour()
            let c: [CurvePoint]
            if let first { c = Self.curve(from: first) } else { c = Self.curve(from: try await look(withLook(e, c0, identity))) }
            var si = try await look(withLook(e, c0, c))
            let f = colourFit(si).colour
            c0 = heldBy(withLook(e, f, c))
            si = try await look(withLook(e, c0, c))
            return Spot(d: distance(si), x: x, y: y, curve: c, col: c0, s: si)
        }
        progress?("Finding where the curves act…")
        let plain = base.perChannel == 0 && base.toWhite == 0
        var best = try await fitAt(0, 0, first: plain ? s : nil)
        for x in padGrid.dropFirst() {
            let r = try await fitAt(x, 0)
            if r.d < best.d { best = r }
        }
        for y in padGrid.dropFirst() {
            let r = try await fitAt(best.x, y)
            if r.d < best.d { best = r }
        }
        // Not in Tonalité's search: the start's own spot too (a new photo starts at 50, 25, off the grid), so a
        // camera that renders as the defaults do keeps them.
        if !padGrid.contains(start.perChannel) || !padGrid.contains(start.toWhite) {
            let r = try await fitAt(start.perChannel, start.toWhite, first: s)
            if r.d < best.d { best = r }
        }
        base = withPad(base, best.x, best.y)
        var curve = best.curve
        col = best.col
        s = best.s

        // The colour once more on the chosen spot: the render is already k·r + Σw·g; the camera is k₂ times that
        // plus Σw·g₂.
        progress?("Matching the colour…")
        do {
            let f = colourFit(s).colour
            let combined = Colour(k: col.k * f.k, g: (0..<3).map { col.g[$0] * f.k + f.g[$0] })
            let next = heldBy(withLook(base, combined, curve))
            let sn = try await look(withLook(base, next, curve))
            if distance(sn) < distance(s) {
                col = next
                s = sn
            }
        }

        // 3. Colour by colour: the mixer's bands, measured and moved twice.
        progress?("Matching each colour…")
        for _ in 0..<2 {
            var e = base
            e.mixer = bandUpdate(base.mixer, bandStats(s))
            let se = try await look(withLook(e, col, curve))
            if distance(se) < distance(s) {
                base = e
                s = se
            }
        }

        // 4. Vibrance, and 5. compressed or clipped colour: each kept only where it helps.
        progress?("Matching the colourfulness…")
        var d = distance(s)
        func keep(_ e: EditRecipe) async throws {
            let se = try await look(withLook(e, col, curve))
            let de = distance(se)
            if de < d {
                base = e
                s = se
                d = de
            }
        }
        for v in vibranceSteps {
            var e = base
            e.vibrance = v
            try await keep(e)
        }
        if base.vibrance != 0 {
            for v in [base.vibrance / 2, base.vibrance * 1.5] {
                var e = base
                e.vibrance = v.rounded()
                try await keep(e)
            }
        }
        var g = base
        g.gamutMap = base.gamutMap != 0 ? 0 : 100
        try await keep(g)

        // 6. Light again, on the colour as fitted: the curve's points moved to where the camera has them.
        progress?("Matching the light…")
        curve = Self.curve(from: s, previous: curve)
        let recipe = withLook(base, col, curve)
        let after = distance(try await look(recipe))
        // Not in Tonalité: a fit that ends further away than it began leaves the start as it was.
        if after >= before {
            return Result(recipe: start, before: before, after: before, renders: renders)
        }
        return Result(recipe: recipe, before: before, after: after, renders: renders)
    }
}

extension MatchImage {
    /// Linear RGB triples in `space` (the develop's output, Display P3 unless chosen otherwise) as the 8-bit sRGB picture
    /// the camera's is compared with.
    public static func fromLinear(_ rgb: [Float], space: RGBColorSpace, width: Int, height: Int) -> MatchImage {
        let toSRGB = space.conversion(to: .sRGB)
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let s = toSRGB * SIMD3(Double(rgb[3 * i]), Double(rgb[3 * i + 1]), Double(rgb[3 * i + 2]))
            for c in 0..<3 {
                data[4 * i + c] = UInt8((MatchCamera.encode(min(max(s[c], 0), 1)) * 255).rounded())
            }
        }
        return MatchImage(width: width, height: height, data: data)
    }
}
