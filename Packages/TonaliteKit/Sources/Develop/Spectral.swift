// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Spectra for colours, and black-and-white film through them: Tonalité's own (tonality-editor,
// crates/color/src/spectral.rs; DESIGN.md §7, "Black and white"), translated.
//
// Three numbers can't say which spectrum a colour came from: many spectra give the same colour. This picks the one of
// Jakob and Hanika's family — a sigmoid of a quadratic in wavelength, s(λ) = ½ + x / (2√(1 + x²)), x = c₀t² + c₁t +
// c₂ — whose colour under D65 is the target's: always a valid reflectance (0–1), smooth as real surfaces' reflectances
// are, and exactly the colour it came from. Implemented from the paper (W. Jakob, J. Hanika, "A Low-Dimensional
// Function Space for Efficient Spectral Upsampling", Computer Graphics Forum 38(2), 2019): Newton's method on the
// CIELAB difference, from grey out to the colour in steps, each step starting from the last. t is wavelength
// normalised to 0–1 over 380–730 nm.
//
// Black-and-white film then sees that spectrum as a reflectance, lit by the scene's light (`light`), through a filter
// and its own spectral sensitivity: one exposure per colour. `monoTable` tabulates it over the colour cube for the
// develop step.

import Foundation

public enum Spectral {
    /// Samples: 380–730 nm, every 10 nm.
    public static let samples = 36

    static func wavelength(_ i: Int) -> Double { 380 + 10 * Double(i) }

    /// Linear Rec. 2020 → XYZ (D65), as colour-science gives it (Tonalité's `REC2020_TO_XYZ`).
    static let rec2020ToXYZ: (RGB, RGB, RGB) = (
        RGB(0.6369580483, 0.1446169036, 0.1688809752),
        RGB(0.262700212, 0.6779980715, 0.0593017165),
        RGB(0.0, 0.028072693, 1.0609850577))
    /// XYZ (D65) → linear Rec. 2020 (Tonalité's `mat::XYZ_TO_REC2020`).
    static let xyzToRec2020: (RGB, RGB, RGB) = (
        RGB(1.716651188, -0.3556707838, -0.2533662814),
        RGB(-0.6666843518, 1.6164812366, 0.0157685458),
        RGB(0.0176398574, -0.0427706133, 0.9421031212))

    static func apply(_ m: (RGB, RGB, RGB), _ v: RGB) -> RGB { RGB(dot(m.0, v), dot(m.1, v), dot(m.2, v)) }

    /// The reflectance of coefficients `c` at sample `i`.
    static func reflectance(_ c: RGB, _ i: Int) -> Double {
        let t = Double(i) / Double(samples - 1)
        let x = c.x * t * t + c.y * t + c.z
        return 0.5 + x / (2 * (1 + x * x).squareRoot())
    }

    /// D65's luminance in this tabulation: what makes a reflectance of 1 Y = 1.
    static let norm: Double = {
        var n = 0.0
        for i in 0..<samples { n += SpectralData.d65[i] * SpectralData.cmf[i].y }
        return n
    }()

    /// XYZ of a reflectance under D65, white at Y = 1.
    static func xyz(_ c: RGB) -> RGB {
        var out = RGB.zero
        for i in 0..<samples { out += reflectance(c, i) * SpectralData.d65[i] * SpectralData.cmf[i] }
        return out / norm
    }

    /// D65's white in this tabulation, so a reflectance of 1 is exactly white.
    static let white: RGB = {
        var out = RGB.zero
        for i in 0..<samples { out += SpectralData.d65[i] * SpectralData.cmf[i] }
        return out / norm
    }()

    static func labF(_ t: Double) -> Double { t > 216 / 24389 ? cbrt(t) : (24389 / 27 * t + 16) / 116 }

    static func lab(_ xyz: RGB, _ white: RGB) -> RGB {
        let fx = labF(xyz.x / white.x), fy = labF(xyz.y / white.y), fz = labF(xyz.z / white.z)
        return RGB(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// CIELAB of coefficients `c`, and its derivative by each coefficient (exact: the family is smooth). The
    /// Jacobian's rows are L, a, b; its columns c₀, c₁, c₂.
    static func labAndJacobian(_ c: RGB, _ white: RGB) -> (RGB, (RGB, RGB, RGB)) {
        var xyz = RGB.zero
        // dxyz.k: XYZ component k's derivative by (c₀, c₁, c₂).
        var dX = RGB.zero, dY = RGB.zero, dZ = RGB.zero
        for i in 0..<samples {
            let t = Double(i) / Double(samples - 1)
            let x = c.x * t * t + c.y * t + c.z
            let root = (1 + x * x).squareRoot()
            let s = 0.5 + x / (2 * root)
            let ds = 1 / (2 * root * root * root)
            let dx = RGB(t * t, t, 1)
            let w = SpectralData.d65[i] * SpectralData.cmf[i]
            xyz += s * w
            dX += ds * dx * w.x
            dY += ds * dx * w.y
            dZ += ds * dx * w.z
        }
        xyz /= norm
        let df = { (t: Double) -> Double in
            t > 216 / 24389 ? 1 / (3 * pow(cbrt(t), 2)) : 24389 / 27 / 116
        }
        let r = xyz / white
        let fx = labF(r.x), fy = labF(r.y), fz = labF(r.z)
        // d f(xyz_k / white_k) / dc
        let gx = df(r.x) * dX / norm / white.x
        let gy = df(r.y) * dY / norm / white.y
        let gz = df(r.z) * dZ / norm / white.z
        return (RGB(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)), (116 * gy, 500 * (gx - gy), 200 * (gy - gz)))
    }

    /// Newton's method from `c` toward the coefficients whose colour is `target` (CIELAB), a step that would make it
    /// worse halved. A colour no reflectance has (more saturated than any surface) ends at the nearest it reaches in
    /// the iterations it gets.
    static func refine(_ start: RGB, _ target: RGB, _ white: RGB) -> RGB {
        var c = start
        func err(_ l: RGB) -> Double { ((l - target) * (l - target)).sum() }
        for _ in 0..<15 {
            let (l, j) = labAndJacobian(c, white)
            let before = err(l)
            if before < 1e-8 { break }
            guard let delta = solve(j, target - l) else { break }
            var step = 1.0
            var moved = false
            for _ in 0..<6 {
                let trial = c + step * delta
                if err(lab(xyz(trial), white)) < before {
                    c = trial
                    moved = true
                    break
                }
                step *= 0.5
            }
            if !moved { break }
        }
        return c
    }

    /// a·x = b for 3×3 (`a` by rows), by Cramer's rule; nil when singular.
    static func solve(_ a: (RGB, RGB, RGB), _ b: RGB) -> RGB? {
        func det(_ m: (RGB, RGB, RGB)) -> Double {
            m.0.x * (m.1.y * m.2.z - m.1.z * m.2.y)
                - m.0.y * (m.1.x * m.2.z - m.1.z * m.2.x)
                + m.0.z * (m.1.x * m.2.y - m.1.y * m.2.x)
        }
        let d = det(a)
        if abs(d) < 1e-14 { return nil }
        func replaced(_ k: Int) -> (RGB, RGB, RGB) {
            var m = a
            m.0[k] = b.x
            m.1[k] = b.y
            m.2[k] = b.z
            return m
        }
        return RGB(det(replaced(0)) / d, det(replaced(1)) / d, det(replaced(2)) / d)
    }

    /// The coefficients for a linear Rec. 2020 colour inside the unit cube: from the grey of its luminance, in steps.
    public static func coefficients(_ colour: RGB) -> RGB {
        let rgb = colour.clamped(lowerBound: .zero, upperBound: RGB(repeating: 1))
        let y = clamp(dot(rec2020ToXYZ.1, rgb), 1e-3, 0.999)
        // The flat spectrum at that grey: s = y everywhere.
        var c = RGB(0, 0, (2 * y - 1) / (2 * (y * (1 - y)).squareRoot()))
        let steps = 4
        for k in 1...steps {
            let f = Double(k) / Double(steps)
            let target = RGB(repeating: y) + (rgb - RGB(repeating: y)) * f
            c = refine(c, lab(apply(rec2020ToXYZ, target), white), white)
        }
        return c
    }

    /// A spectral curve as knots (nm, value), linear between them and 0 beyond the ends.
    static func sampled(_ knots: [(Double, Double)]) -> [Double] {
        (0..<samples).map { i in
            let l = wavelength(i)
            for k in 0..<(knots.count - 1) where knots[k].0 <= l && l <= knots[k + 1].0 {
                let (a, b) = (knots[k], knots[k + 1])
                return a.1 + (b.1 - a.1) * (l - a.0) / (b.0 - a.0)
            }
            return 0
        }
    }

    /// A black-and-white film type: its spectral sensitivity, relative, per wavelength. The classes' shapes — where
    /// panchromatic, orthochromatic and blue-sensitive emulsions begin and stop seeing. Generic classes only: a named
    /// stock needs its own datasheet.
    public static func filmSensitivity(_ id: String) -> [Double]? {
        let knots: [(Double, Double)]
        switch id {
        // Classic panchromatic, as the class's datasheets draw it: blue-heavy, a dip in the green, sensitising out to
        // the orange-red and gone by about 680 nm, which is why reds print darker than the eye sees them.
        case "panchromatic":
            knots = [
                (380, 0.55), (400, 0.8), (430, 0.95), (460, 1.0), (490, 0.85), (510, 0.7), (530, 0.75), (560, 0.85),
                (590, 0.9), (620, 0.9), (640, 0.7), (660, 0.3), (680, 0.05), (700, 0.0),
            ]
        // Modern panchromatic with an extended red: flatter, seeing further into the red.
        case "panchromatic-extended":
            knots = [
                (380, 0.5), (400, 0.75), (440, 0.9), (480, 0.9), (510, 0.8), (540, 0.85), (580, 0.95), (620, 1.0),
                (650, 0.9), (670, 0.65), (690, 0.3), (710, 0.05), (720, 0.0),
            ]
        // Orthochromatic: blind to red past about 600 nm — reds go black, skies stay bright.
        case "orthochromatic":
            knots = [
                (380, 0.6), (400, 0.85), (440, 1.0), (480, 0.95), (520, 0.85), (550, 0.8), (570, 0.6), (590, 0.2),
                (600, 0.05), (610, 0.0),
            ]
        // Blue-sensitive, as wet collodion and the earliest plates: ultraviolet to blue only (the ultraviolet itself
        // no camera records).
        case "blue-sensitive":
            knots = [(380, 1.0), (400, 1.0), (430, 0.9), (460, 0.6), (480, 0.35), (500, 0.12), (520, 0.02), (530, 0.0)]
        default:
            return nil
        }
        return sampled(knots)
    }

    /// A filter on the lens: its transmission per wavelength. Generic shapes after the classic yellow, orange, red
    /// and green filters (a long-pass edge, or a band for green).
    public static func filterTransmission(_ id: String) -> [Double]? {
        func edge(_ at: Double, _ width: Double) -> [Double] {
            (0..<samples).map { 1 / (1 + exp(-(wavelength($0) - at) / width)) }
        }
        switch id {
        case "none": return [Double](repeating: 1, count: samples)
        case "yellow": return edge(500, 12)
        case "orange": return edge(555, 10)
        case "red": return edge(600, 8)
        case "green":
            let (rise, fall) = (edge(490, 12), edge(590, 12))
            return (0..<samples).map { 0.8 * rise[$0] * (1 - fall[$0]) }
        default: return nil
        }
    }

    /// A black body at `t` kelvin (Planck's law), 100 at 560 nm. `c2` is the second radiation constant in m·K:
    /// 1.4388e-2 today; CIE illuminant A is defined at 2,848 K with the older 1.435e-2 (2,856 K today).
    public static func planck(_ t: Double, c2: Double) -> [Double] {
        func at(_ nm: Double) -> Double {
            let l = nm * 1e-9
            return pow(l, -5) / (exp(c2 / (l * t)) - 1)
        }
        let n = at(560)
        return (0..<samples).map { 100 * at(wavelength($0)) / n }
    }

    /// CIE daylight at a correlated colour temperature `t` (4,000–25,000 K), 100 at 560 nm: its chromaticity from the
    /// temperature, then S0 + M1·S1 + M2·S2, as CIE 15 defines it.
    public static func daylight(_ temperature: Double) -> [Double] {
        let t = clamp(temperature, 4000, 25000)
        let x = t <= 7000
            ? -4.6070e9 / pow(t, 3) + 2.9678e6 / pow(t, 2) + 0.09911e3 / t + 0.244063
            : -2.0064e9 / pow(t, 3) + 1.9018e6 / pow(t, 2) + 0.24748e3 / t + 0.237040
        let y = -3 * x * x + 2.870 * x - 0.275
        let m = 0.0241 + 0.2562 * x - 0.7341 * y
        let m1 = (-1.3515 - 1.7703 * x + 5.9114 * y) / m
        let m2 = (0.0300 - 31.4424 * x + 30.0717 * y) / m
        let raw = (0..<samples).map {
            SpectralData.daylightS0[$0] + m1 * SpectralData.daylightS1[$0] + m2 * SpectralData.daylightS2[$0]
        }
        // 560 nm is sample 18.
        return raw.map { 100 * $0 / raw[18] }
    }

    /// The light a scene was lit by, by id: `daylight` (D65, the default), `tungsten` (CIE illuminant A, a household
    /// bulb at 2,856 K), or `white-balance` — the temperature the edit's white balance names, as a black body below
    /// 5,000 K and daylight above (the split CIE's colour-rendering index uses). nil for a light this version doesn't
    /// know.
    public static func light(_ id: String, temperature: Double) -> [Double]? {
        switch id {
        case "daylight": SpectralData.d65
        case "tungsten": planck(2848, c2: 1.435e-2)
        case "white-balance" where temperature < 5000: planck(max(temperature, 1000), c2: 1.4388e-2)
        case "white-balance": daylight(temperature)
        default: nil
        }
    }

    /// The side of the cube `monoTable` covers: `grid`³ colours.
    public static let grid = 17

    /// The brightness each colour is fitted at, as a reflectance: middle grey's.
    static let surfaceY = 0.18

    /// The scale a colour of the cube is fitted at: its luminance brought to middle grey's, its largest channel kept
    /// under 0.95. Light is linear, so any scale gives the same exposure once it is divided back out — but not the
    /// same spectrum: the family's spectrum for a colour depends on its brightness, and a colour scaled up until a
    /// channel reaches 1 is brighter and more saturated than any surface, which the family can only meet with odd
    /// shapes — a red that rises again in the violet, unseen by the eye and seen by blue-sensitive film. At a
    /// surface's brightness, a red is a red: low in the blue and violet.
    static func fitScale(_ rgb: RGB) -> Double {
        let y = dot(rec2020ToXYZ.1, rgb)
        let m = rgb.max()
        if y <= 1e-6 || m <= 1e-6 { return 1 }
        return min(surfaceY / y, 0.95 / m)
    }

    /// For each colour of the cube (red fastest), its spectrum's reflectance at each sample, fitted at `fitScale` and
    /// divided by that scale: `samples` values per colour. Fitted once, the first time black and white is asked for;
    /// a table is then one weighted sum per colour.
    static let gridReflectances: [Double] = {
        let n = grid * grid * grid
        var out = [Double](repeating: 0, count: n * samples)
        func at(_ i: Int) -> Double { Double(i) / Double(grid - 1) }
        for k in 0..<n {
            let rgb = RGB(at(k % grid), at(k / grid % grid), at(k / (grid * grid)))
            let scale = fitScale(rgb)
            let c = coefficients(rgb * scale)
            for i in 0..<samples { out[k * samples + i] = reflectance(c, i) / scale }
        }
        return out
    }()

    /// The exposure black-and-white film `film` behind filter `filter` gets from each colour of the unit cube (linear
    /// Rec. 2020, white-balanced), `grid`³ values, red fastest, white at 1. Each colour is a surface — the reflectance
    /// whose colour under D65 it is, which is what white balance makes of it — lit by `light` (`light(_:temperature:)`):
    /// film isn't white-balanced, so under tungsten it gets far less blue than red, and the meter (white at 1) makes up
    /// the rest. A colour beyond the cube is scaled into it by its largest channel, which then scales the exposure:
    /// light is linear. nil for a film or filter this version doesn't know.
    public static func monoTable(film: String, filter: String, light: [Double]) -> [Float]? {
        guard let s = filmSensitivity(film) else { return nil }
        return monoTable(sensitivity: s, filter: filter, light: light)
    }

    /// `monoTable` for a film, filter and light by their ids, the light's temperature for `white-balance`. The last
    /// table is kept: the develop step asks for it at every draw, and a table is a weighted sum over the whole cube.
    public static func monoTable(film: String, filter: String, light: String, temperature: Double) -> [Float]? {
        let key = "\(film)|\(filter)|\(light)|\(light == "white-balance" ? temperature : 0)"
        if let table = lastTable.get(key) { return table }
        guard let spectrum = Spectral.light(light, temperature: temperature),
              let table = monoTable(film: film, filter: filter, light: spectrum)
        else { return nil }
        lastTable.set(key, table)
        return table
    }

    /// `monoTable` for a stock (`StockModel`: its file's sensitivity, by the id an edit names it by), a filter and a
    /// light by their ids. The last table is kept, as a film type's is; a stock imported again under its id, its
    /// sensitivity corrected, gets a new one.
    public static func monoTable(
        stock id: String, sensitivity: [Double], filter: String, light: String, temperature: Double
    ) -> [Float]? {
        guard sensitivity.count == samples else { return nil }
        let key = "stock \(id)|\(filter)|\(light)|\(light == "white-balance" ? temperature : 0)"
        if let table = lastTable.get(key, sensitivity) { return table }
        guard let spectrum = Spectral.light(light, temperature: temperature),
              let table = monoTable(sensitivity: sensitivity, filter: filter, light: spectrum)
        else { return nil }
        lastTable.set(key, table, sensitivity)
        return table
    }

    /// The last table `monoTable(film:filter:light:temperature:)` or `monoTable(stock:…)` made, and what it was made
    /// for (a stock's sensitivity too; a film type has none here).
    private final class LastTable: @unchecked Sendable {
        private let lock = NSLock()
        private var key = ""
        private var sensitivity: [Double] = []
        private var table: [Float] = []

        func get(_ key: String, _ sensitivity: [Double] = []) -> [Float]? {
            lock.lock()
            defer { lock.unlock() }
            return key == self.key && sensitivity == self.sensitivity ? table : nil
        }

        func set(_ key: String, _ table: [Float], _ sensitivity: [Double] = []) {
            lock.lock()
            defer { lock.unlock() }
            self.key = key
            self.sensitivity = sensitivity
            self.table = table
        }
    }
    private static let lastTable = LastTable()

    /// Fits the cube's spectra now, so the first photo turned black and white doesn't wait for it (a few tenths of a
    /// second on a phone). Call it away from the main thread.
    public static func prepare() { _ = gridReflectances.count }

    /// `monoTable` for a film's sensitivity `s` itself.
    public static func monoTable(sensitivity s: [Double], filter: String, light: [Double]) -> [Float]? {
        guard let f = filterTransmission(filter) else { return nil }
        let weight = (0..<samples).map { light[$0] * s[$0] * f[$0] }
        let total = weight.reduce(0, +)
        let n = grid * grid * grid
        let exposures = gridReflectances.withUnsafeBufferPointer { r in
            (0..<n).map { k in
                var e = 0.0
                for i in 0..<samples { e += r[k * samples + i] * weight[i] }
                return e / total
            }
        }
        // White is a flat spectrum, so it is its own exposure whatever the film; dividing by it only takes out the
        // fit's last thousandth.
        let white = exposures[n - 1]
        return exposures.map { Float($0 / white) }
    }

    /// The exposure a colour gives, read from `table` (`monoTable`): the colour scaled into the cube by its largest
    /// channel, which scales the exposure back, the eight corners around it blended (Tonalité's `mono_exposure`).
    public static func exposure(_ c: RGB, table: [Float]) -> Double {
        let rgb = pointwiseMax(c, .zero)
        let m = rgb.max()
        if m <= 1e-10 { return 0 }
        let last = grid - 1
        let p = (rgb / m).clamped(lowerBound: .zero, upperBound: RGB(repeating: 1)) * Double(last)
        let i0 = SIMD3<Int>(min(Int(p.x.rounded(.down)), last), min(Int(p.y.rounded(.down)), last),
                            min(Int(p.z.rounded(.down)), last))
        let i1 = SIMD3<Int>(min(i0.x + 1, last), min(i0.y + 1, last), min(i0.z + 1, last))
        let f = p - p.rounded(.down)
        func t(_ x: Int, _ y: Int, _ z: Int) -> Double { Double(table[x + y * grid + z * grid * grid]) }
        func lerp(_ a: Double, _ b: Double, _ s: Double) -> Double { a + (b - a) * s }
        let c00 = lerp(t(i0.x, i0.y, i0.z), t(i1.x, i0.y, i0.z), f.x)
        let c10 = lerp(t(i0.x, i1.y, i0.z), t(i1.x, i1.y, i0.z), f.x)
        let c01 = lerp(t(i0.x, i0.y, i1.z), t(i1.x, i0.y, i1.z), f.x)
        let c11 = lerp(t(i0.x, i1.y, i1.z), t(i1.x, i1.y, i1.z), f.x)
        return m * lerp(lerp(c00, c10, f.y), lerp(c01, c11, f.y), f.z)
    }
}
