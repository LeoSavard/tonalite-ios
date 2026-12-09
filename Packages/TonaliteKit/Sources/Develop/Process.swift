// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Alternative processes: a black-and-white rendering printed as a cyanotype, or made as a tintype — each process's own
// colours and tonal range, computed from a model of its materials under D65 rather than picked. Tonalité's own
// (tonality-editor, crates/color/src/process.rs and shaders/develop/process.wgsl; DESIGN.md §7, "Alternative
// processes"), translated.
//
// Cyanotype. Iron salts on paper, turned to Prussian blue where light reached them through the negative: the print
// darkens subtractively, its reflectance paper(λ) · 10^(−D · a(λ)) (Beer–Lambert). Prussian blue's absorbance is its
// broad intervalence band in the red, centred near 700 nm (modelled as a Gaussian of σ 110 nm), over a weak absorbance
// everywhere (15 % of the peak): it takes the red and much of the green and leaves the blue. The model is anchored to
// what is measured of the prints themselves — a cyanotype's maximum visual density, about 1.3 — by solving for the
// peak density that gives it; the spectrum's shape then decides only the colour. The paper is a cotton rag,
// reflectance 0.80 in the violet rising to 0.86 in the red.
//
// Tintype. Wet collodion on black-japanned iron, a direct positive: silver deposits are the light tones, the lacquer
// the dark ones, side by side at a scale the eye can't separate, so the plate mixes the two additively. Black japan
// reflects about 4 %; collodion silver a warm grey, 30 % in the violet rising to 50 % in the red. Collodion saw only
// blue light: the film type to pair it with is Blue-sensitive.
//
// Both are generic processes, not named products, so the materials are approximated from their published
// characteristics. Each process's lightest surface is shown at 0.9 of white (the viewer adapts to the brightest thing
// in view) with its own contrast ratio kept: a tintype is a dim object, but it is looked at as the brightest thing
// there.

import Foundation

/// A process's tones, as the develop step takes them (Tonalité's `process`, `process_dark`, `process_light`).
public struct ProcessTones: Sendable, Hashable {
    /// 1 cyanotype, 2 tintype.
    public var kind: Int
    /// A cyanotype's luminance absorbance per unit density.
    public var luminanceAbsorbance: Double
    /// A cyanotype: its absorbance per channel per unit density. A tintype: its black japan. `.w`: the end's
    /// luminance.
    public var dark: SIMD4<Double>
    /// The paper (a cyanotype) or the silver (a tintype); `.w` its luminance.
    public var light: SIMD4<Double>

    /// A cyanotype's maximum visual (luminance) reflection density, as measured on prints.
    public static let cyanotypeVisualDMax = 1.3
    /// Where the lightest surface of a process is shown.
    public static let viewedWhite = 0.9

    /// Linear Rec. 2020 of a reflectance under D65, white (reflectance 1) at Y = 1.
    static func colour(of r: (Double) -> Double) -> RGB {
        var xyz = RGB.zero
        for i in 0..<Spectral.samples {
            xyz += SpectralData.d65[i] * r(Spectral.wavelength(i)) * SpectralData.cmf[i]
        }
        return Spectral.apply(Spectral.xyzToRec2020, xyz / Spectral.norm)
    }

    static func luminance(_ c: RGB) -> Double { dot(RGB(0.2627, 0.6780, 0.0593), c) }
    static func paper(_ l: Double) -> Double { 0.80 + 0.06 * (l - 380) / 350 }
    static func prussianBlue(_ l: Double) -> Double { 0.15 + 0.85 * exp(-0.5 * pow((l - 700) / 110, 2)) }

    /// The peak density at which the print's visual density is `cyanotypeVisualDMax`, by bisection: visual density
    /// rises with it monotonically.
    static func cyanotypePeakDensity() -> Double {
        let white = luminance(colour(of: paper))
        func visual(_ d: Double) -> Double {
            -log10(luminance(colour { paper($0) * pow(10, -d * prussianBlue($0)) }) / white)
        }
        var (lo, hi) = (0.0, 10.0)
        for _ in 0..<60 {
            let mid = 0.5 * (lo + hi)
            if visual(mid) < cyanotypeVisualDMax { lo = mid } else { hi = mid }
        }
        return 0.5 * (lo + hi)
    }

    static let cyanotype: ProcessTones = {
        let dmax = cyanotypePeakDensity()
        var white = colour(of: paper)
        var dark = colour { paper($0) * pow(10, -dmax * prussianBlue($0)) }
        let scale = viewedWhite / luminance(white)
        white *= scale
        dark *= scale
        // Each channel's absorbance per unit density, fitted at the darkest: Beer–Lambert per channel.
        let k = RGB(-log10(dark.x / white.x), -log10(dark.y / white.y), -log10(dark.z / white.z)) / dmax
        let kY = -log10(luminance(dark) / luminance(white)) / dmax
        return ProcessTones(
            kind: 1, luminanceAbsorbance: kY, dark: SIMD4(k, luminance(dark)), light: SIMD4(white, luminance(white)))
    }()

    static let tintype: ProcessTones = {
        var silver = colour { 0.30 + 0.20 * ($0 - 380) / 350 }
        var japan = colour { _ in 0.04 }
        let scale = viewedWhite / luminance(silver)
        silver *= scale
        japan *= scale
        return ProcessTones(
            kind: 2, luminanceAbsorbance: 0, dark: SIMD4(japan, luminance(japan)),
            light: SIMD4(silver, luminance(silver)))
    }()

    /// The process `id` names (`cyanotype`, `tintype`); anything else is none (a silver gelatin print).
    public static func named(_ id: String) -> ProcessTones? {
        switch id {
        case "cyanotype": cyanotype
        case "tintype": tintype
        default: nil
        }
    }

    /// The picture's luminance as the process's own tones (Tonalité's `process_tones`).
    func apply(_ c: RGB) -> RGB {
        let y = clamp(dot(c, luma2020), 0, 1)
        let log2Of10 = 3.3219280949
        if kind == 1 {
            let wanted = dark.w + (light.w - dark.w) * y
            let d = -log2(max(wanted, 1e-6) / light.w) / (luminanceAbsorbance * log2Of10)
            let k = RGB(dark.x, dark.y, dark.z)
            return RGB(light.x, light.y, light.z) * RGB(exp2(-d * k.x * log2Of10), exp2(-d * k.y * log2Of10), exp2(-d * k.z * log2Of10))
        }
        return mix(RGB(dark.x, dark.y, dark.z), RGB(light.x, light.y, light.z), y)
    }
}
