// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The local-contrast map: what Texture and Clarity read (tonality-editor, DESIGN.md §7, "Local contrast"), and what
// Highlights below zero reads a pixel's surroundings from (§7, "Light, by region"). Ported from Tonalité's own (the
// owner's Apache-2.0 work): the whole frame averaged down (shaders/client/map_down.wgsl, crates/color/src/maps.rs),
// two self-guided filters of its log luminance (crates/engine/src/guided.rs and shaders/client/guided_*.wgsl; He,
// Sun and Tang, "Guided Image Filtering", TPAMI 2013) — the texture band's, fine, and the clarity band's, wider —
// their coefficients side by side (shaders/client/local_pack.wgsl), and what develop makes of them at each pixel
// (shaders/develop/local.wgsl: `local_contrast` and `local_detail`). In double precision; Shaders/LocalMap.metal and
// Develop.metal do the same on the GPU, and the Mac's evidence holds the two together (docs/CI.md). A third filter,
// wider and gentler, is Clarity's band from the server's process version 14 (`CLARITY_VERSION`; the phone's recipe
// process 3): Clarity calibrated to the common range, weighted to the midtones (`localContrastStops`, the mirror of
// `tonality_color::params::local_contrast_stops`); an edit from before keeps the Clarity it was made with.
//
// A scene is light falling on surfaces: the illumination varies slowly and stops at edges, the surfaces' texture
// varies fast. A guided filter's base follows the first; a pixel's log luminance less its base is the second. Texture
// is the detail finer than the fine base, Clarity what lies between the fine base and the wide one: each band raised
// or lowered as a gain on all three channels alike, so hue and saturation stay. As Highlights goes below zero its
// ramp is read from u − w·detail, w from 0 at 0 to 1 at −100, so a bright region is brought down whole and keeps its
// texture's contrast (`Develop.light`).

import Foundation

public struct LocalMap: Sendable, Equatable {
    /// The map's long edge, at most: the frame is averaged down by a whole number to fit (`MAP_LONG`).
    public static let longEdge = 1024
    /// The clarity band's window radius, a share of the frame's long edge (`CLARITY_RADIUS`).
    public static let radiusShare = 0.025
    /// Its regularisation, in log₂ units squared: texture gentler than √ε stops is smoothed into the base, an edge
    /// stronger than that kept (`CLARITY_EPS`).
    public static let eps = 0.25
    /// The texture band's: finer than this share of the long edge, gentler than √ε stops (`TEXTURE_RADIUS`,
    /// `TEXTURE_EPS`).
    public static let textureRadiusShare = 0.003
    public static let textureEps = 0.04
    /// Clarity's wide band above zero, from process version 14: further out, and a larger ε, so moderate edges count
    /// as detail and are raised with it (`CLARITY_WIDE_RADIUS`, `CLARITY_WIDE_EPS`).
    public static let wideRadiusShare = 0.03
    public static let wideEps = 0.5
    /// Clarity +100's gain on its band from process version 14 (`CLARITY_GAIN_MAX`), and the response's slope at 0 as
    /// a share of the straight line's (`CLARITY_GAIN_LINEAR`).
    public static let clarityGainMax = 2.5
    public static let clarityGainLinear = 0.5
    /// Clarity's midtone weight from process version 14: in over this many stops above black, out over the second
    /// below white (`CLARITY_SHADOW_RAMP`, `CLARITY_HIGHLIGHT_RAMP`).
    public static let clarityShadowRamp = 2.5
    public static let clarityHighlightRamp = 1.5
    /// A developed file's black and white for that weight, in stops from grey: its white is 1 in linear light
    /// (`CLARITY_DEVELOPED_RANGE`).
    public static let clarityDevelopedRange = SIMD2<Double>(-6.0, 2.47)
    /// The guide's weights and its darkest level, about 12 stops under white (`GUIDED_LUMA`, `GUIDED_LOG_FLOOR`).
    public static let guideLuma = RGB(0.2627, 0.6780, 0.0593)
    public static let logFloor = 0x1p-12
    /// The furthest detail carries a tone, in stops, approached smoothly (`LOCAL_LIMIT`).
    public static let limit = 1.5

    /// The map's size, in texels.
    public let width: Int
    public let height: Int
    /// The clarity band's smoothed linear model q = a·I + b at each texel, row by row: the base is a·I + b for the
    /// guide I.
    public let a: [Double]
    public let b: [Double]
    /// The texture band's.
    public let fineA: [Double]
    public let fineB: [Double]
    /// Clarity's wide band's, from process version 14 (the server's map layer 3).
    public let wideA: [Double]
    public let wideB: [Double]

    /// How many of the frame's pixels a texel averages in each direction (`map_scale`).
    public static func scale(width: Int, height: Int) -> Int {
        max(1, (max(width, height) + longEdge - 1) / longEdge)
    }

    /// A band's window radius in texels, for a frame `width` × `height` (crates/engine `local_map`, then the guided
    /// filter's rounding): the clarity band's by default.
    public static func radius(width: Int, height: Int, share: Double = radiusShare) -> Int {
        let texels = Double(max(width, height)) / Double(scale(width: width, height: height))
        return max(1, Int(Float(max(share * texels, 1)).rounded()))
    }

    /// The guide: a colour's log₂ luminance.
    public static func guide(_ c: RGB) -> Double {
        log2(max((c * guideLuma).sum(), logFloor))
    }

    /// The map of a frame of linear RGB pixels, `width` × `height`, row by row, three values each.
    public init(rgb: [Float], width: Int, height: Int) {
        let k = Self.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        self.width = w
        self.height = h
        // The frame averaged down, then the guide of each texel and its square.
        var guide = [Double](repeating: 0, count: w * h)
        for ty in 0..<h {
            for tx in 0..<w {
                var sum = RGB.zero
                var n = 0.0
                for y in (ty * k)..<min((ty + 1) * k, height) {
                    for x in (tx * k)..<min((tx + 1) * k, width) {
                        let i = 3 * (y * width + x)
                        sum += RGB(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
                        n += 1
                    }
                }
                guide[ty * w + tx] = Self.guide(sum / max(n, 1))
            }
        }
        // Self-guided, so the input is the guide: its covariance with itself is its variance.
        let mid = Self.guided(guide: guide, input: guide, w, h, Self.radius(width: width, height: height), Self.eps)
        let fine = Self.guided(
            guide: guide, input: guide, w, h, Self.radius(width: width, height: height, share: Self.textureRadiusShare),
            Self.textureEps)
        let wide = Self.guided(
            guide: guide, input: guide, w, h, Self.radius(width: width, height: height, share: Self.wideRadiusShare),
            Self.wideEps)
        (a, b) = mid
        (fineA, fineB) = fine
        (wideA, wideB) = wide
    }

    /// The guided filter's smoothed coefficients (He, Sun and Tang): `input` filtered against `guide`, both `w` × `h`,
    /// windows of radius `r`, regularised by `eps` (shaders/client/guided_stats.wgsl, guided_box.wgsl,
    /// guided_coef.wgsl). Self-guided when the input is the guide.
    static func guided(guide: [Double], input: [Double], _ w: Int, _ h: Int, _ r: Int, _ eps: Double) -> (a: [Double], b: [Double]) {
        let meanI = box(guide, w, h, r)
        let meanP = box(input, w, h, r)
        let meanIP = box((0..<(w * h)).map { guide[$0] * input[$0] }, w, h, r)
        let meanII = box(guide.map { $0 * $0 }, w, h, r)
        var a = [Double](repeating: 0, count: w * h), b = a
        for i in 0..<(w * h) {
            let variance = max(meanII[i] - meanI[i] * meanI[i], 0)
            let covariance = meanIP[i] - meanI[i] * meanP[i]
            a[i] = covariance / (variance + eps)
            b[i] = meanP[i] - a[i] * meanI[i]
        }
        return (box(a, w, h, r), box(b, w, h, r))
    }

    /// A box mean of radius `r`, across then down; at the edge the window is cut and the mean is over what remains
    /// (shaders/client/guided_box.wgsl).
    static func box(_ v: [Double], _ w: Int, _ h: Int, _ r: Int) -> [Double] {
        func pass(_ v: [Double], across: Bool) -> [Double] {
            var out = v
            for y in 0..<h {
                for x in 0..<w {
                    var sum = 0.0, n = 0.0
                    for k in -r...r {
                        let (px, py) = across ? (x + k, y) : (x, y + k)
                        guard px >= 0, px < w, py >= 0, py < h else { continue }
                        sum += v[py * w + px]
                        n += 1
                    }
                    out[y * w + x] = sum / n
                }
            }
            return out
        }
        return pass(pass(v, across: true), across: false)
    }

    /// The clarity band's model at a point of the map, `f` in texels (0 the first texel's centre), bilinear, clamped
    /// at the edges (shaders/client/develop.wgsl, `map_texel`).
    public func coefficients(at f: SIMD2<Double>) -> (a: Double, b: Double) {
        let m = Self.bilinear([a, b], width: width, height: height, at: f)
        return (m[0], m[1])
    }

    /// Both bands' models at a point of the map: the texture band's (a, b), then the clarity band's, as the GPU's map
    /// packs them.
    public func model(at f: SIMD2<Double>) -> SIMD4<Double> {
        let m = Self.bilinear([fineA, fineB, a, b], width: width, height: height, at: f)
        return SIMD4(m[0], m[1], m[2], m[3])
    }

    /// Clarity's wide band's model at a point of the map (the server's layer 3, read with the same `map_texel`).
    public func wideModel(at f: SIMD2<Double>) -> SIMD2<Double> {
        let m = Self.bilinear([wideA, wideB], width: width, height: height, at: f)
        return SIMD2(m[0], m[1])
    }

    /// `planes`, each `width` × `height` row by row, read at `f` in texels (0 the first texel's centre), bilinear,
    /// clamped at the edges.
    static func bilinear(_ planes: [[Double]], width: Int, height: Int, at f: SIMD2<Double>) -> [Double] {
        let fx = f.x.rounded(.down), fy = f.y.rounded(.down)
        let tx = f.x - fx, ty = f.y - fy
        let (x0, y0) = (Int(fx), Int(fy))
        func index(_ x: Int, _ y: Int) -> Int { min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1) }
        let (i00, i10, i01, i11) = (index(x0, y0), index(x0 + 1, y0), index(x0, y0 + 1), index(x0 + 1, y0 + 1))
        func lerp(_ p: Double, _ q: Double, _ t: Double) -> Double { p + (q - p) * t }
        return planes.map { v in lerp(lerp(v[i00], v[i10], tx), lerp(v[i01], v[i11], tx), ty) }
    }

    /// Texture and Clarity on a pixel (`local_contrast`): `source` the pixel as decoded, whose log luminance is the
    /// guide; `c` the pixel on the scene's light so far; `model` both bands' coefficients at the pixel; `texture` and
    /// `clarity` each band's change in contrast, −1…1. The bands are the differences between the pixel and its fine
    /// base, and between the fine base and the wide one; their change is bounded and applied as a gain. Clarity as
    /// before process version 14: the edge-preserving band, in proportion.
    public static func localContrast(_ source: RGB, _ c: RGB, model: SIMD4<Double>, texture: Double, clarity: Double) -> RGB {
        let l = guide(source)
        let fineBase = model.x * l + model.y
        let midBase = model.z * l + model.w
        let delta = texture * (l - fineBase) + clarity * (fineBase - midBase)
        return c * exp2(limit * tanh(delta / limit))
    }

    /// Texture and Clarity on a pixel as the edit's uniform says (`local_contrast`): `amount` is `uniform`'s (Texture,
    /// Clarity's gain, which Clarity, Dehaze); `wide` the wide band's coefficients at the pixel; `range` the picture's
    /// black and white in stops from grey (a RAW's points, a developed file's `clarityDevelopedRange`). Before
    /// process version 14 (`amount.z` 1) exactly `localContrast(_:_:model:texture:clarity:)`.
    public static func localContrast(
        _ source: RGB, _ c: RGB, model: SIMD4<Double>, wide: SIMD2<Double>, amount: SIMD4<Float>, range: SIMD2<Double>
    ) -> RGB {
        guard amount.z > 1.5 else {
            return localContrast(source, c, model: model, texture: Double(amount.x), clarity: Double(amount.y))
        }
        let stops = localContrastStops(
            l: guide(source), exposed: guide(c), coef: model, wide: wide, local: amount, range: range)
        return c * exp2(stops)
    }

    /// Clarity's gain on its band from process version 14, for `c` = Clarity / 100 (`Presence::clarity_gain`): the
    /// band's contrast in stops is multiplied by 1 + gain. r = c·(λ + (1 − λ)·|c|) is odd, rises with c and is gentle
    /// near 0; above zero it is scaled to `clarityGainMax` on the wide band, below it reaches −1 at −100.
    public static func clarityGain(_ c: Double) -> Double {
        let c = min(max(c, -1), 1)
        let r = c * (clarityGainLinear + (1 - clarityGainLinear) * abs(c))
        return c > 0 ? clarityGainMax * r : r
    }

    /// The develop uniform's `local` for Texture, Clarity and Dehaze (each −100…100) at a process version
    /// (`Presence::uniform`): x Texture's change (−1…1); y Clarity's gain on its band; z 0 when both are at rest, else
    /// 1 for Clarity before version 14 (`calibrated` false) and 2 from it; w Dehaze (−1…1).
    public static func uniform(texture: Double, clarity: Double, dehaze: Double, calibrated: Bool) -> SIMD4<Float> {
        func unit(_ v: Double) -> Double { min(max(v, -100), 100) / 100 }
        return uniform(units: unit(texture), unit(clarity), unit(dehaze), calibrated: calibrated)
    }

    /// The same from the three already over 100 and clamped (`DevelopParameters`'s `texture`, `clarity`, `dehaze`).
    public static func uniform(units t: Double, _ c: Double, _ d: Double, calibrated: Bool) -> SIMD4<Float> {
        if t == 0 && c == 0 { return SIMD4(0, 0, 0, Float(d)) }
        guard calibrated else { return SIMD4(Float(t), Float(c), 1, Float(d)) }
        return SIMD4(Float(t), Float(clarityGain(c)), 2, Float(d))
    }

    /// Texture and Clarity's change to one pixel, in stops (`tonality_color::params::local_contrast_stops`, the
    /// mirror of the server's shader): `l` the source's log₂ luminance (`guide`), `exposed` the same of the pixel as
    /// develop has it when Clarity acts (after white balance, exposure and the primaries), `coef` both bands' model
    /// at the pixel, `wide` the wide band's, `local` the uniform's (`uniform`), `range` black and white in stops
    /// from grey. The pixel is multiplied by 2 to the result.
    public static func localContrastStops(
        l: Double, exposed: Double, coef: SIMD4<Double>, wide: SIMD2<Double>, local: SIMD4<Float>, range: SIMD2<Double>
    ) -> Double {
        let (t, c) = (Double(local.x), Double(local.y))
        let fine = coef.x * l + coef.y
        let mid = coef.z * l + coef.w
        let delta: Double
        if local.z > 1.5 {
            let wideBase = wide.x * l + wide.y
            // Raised, the wide band, moderate edges and all; lowered, the edge-preserving one, so edges stay.
            let band = c > 0 ? fine - wideBase : fine - mid
            // The surroundings' level: this pixel's exposed light less its own detail against the wide base.
            let level = exposed - log2(0.18) - (l - wideBase)
            func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
                let u = min(max((x - a) / (b - a), 0), 1)
                return u * u * (3 - 2 * u)
            }
            let weight = smooth(range.x, range.x + clarityShadowRamp, level)
                * (1 - smooth(range.y - clarityHighlightRamp, range.y, level))
            delta = t * (l - fine) + c * weight * band
        } else {
            delta = t * (l - fine) + c * (fine - mid)
        }
        return limit * tanh(delta / limit)
    }

    /// Where pixel (x, y) of a frame `width` pixels across lands on its own map, in texels: its centre over the
    /// scale, less half a texel.
    public static func position(x: Int, y: Int, width: Int, height: Int) -> SIMD2<Double> {
        let k = Double(scale(width: width, height: height))
        return SIMD2((Double(x) + 0.5) / k - 0.5, (Double(y) + 0.5) / k - 0.5)
    }

    /// A pixel's detail against its base, in stops, bounded (`local_detail`): `source` is the pixel as decoded.
    public static func detail(_ source: RGB, a: Double, b: Double) -> Double {
        let l = guide(source)
        return limit * tanh((l - (a * l + b)) / limit)
    }

    /// Every pixel of the frame the map was made from, its detail: what the develop step reads (`Develop.apply`).
    public func detail(rgb: [Float], width frameWidth: Int, height frameHeight: Int) -> [Double] {
        (0..<(frameWidth * frameHeight)).map { i in
            let (x, y) = (i % frameWidth, i / frameWidth)
            let (a, b) = coefficients(at: Self.position(x: x, y: y, width: frameWidth, height: frameHeight))
            let source = RGB(Double(rgb[3 * i]), Double(rgb[3 * i + 1]), Double(rgb[3 * i + 2]))
            return Self.detail(source, a: a, b: b)
        }
    }
}
