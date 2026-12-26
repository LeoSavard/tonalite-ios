// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop kernel's uniforms (DevelopUniforms.swift, written by tonality-editor's tonality-capture-msl from the
// WGSL's structs; S-44) filled from the phone's parameters as the server's `pack_with` fills them
// (crates/color/src/params/pack.rs), field by field, in its order of operations wherever that decides the last bit.
// Held to the server's own bytes by `PackReferenceTests` (dev/reference's `pack` case; docs/TESTING.md, "Against the
// server's own code"). Nothing here moves a photo's pixels: the hand-written kernel (Render/Shaders/Develop.metal)
// renders until the owner decides (docs/SHADER-COMPARISON.md, step 5).

import ColorScience
import DevelopUniforms
import Foundation

public enum DevelopPack {
    /// The server's `DisplaySpace`: what `workToDisp` takes the working space to.
    public enum Display: Sendable {
        case srgb, displayP3, rec2020
    }

    /// The camera's side, where the kernel reads camera-native RGB as the server's proxy holds it (a photo from the
    /// server, or the reference test): the file's colour, its profile where the edit asks for it (`cameraProfile:
    /// "file"`), and the white the edit chose (nil: as shot). Without it the kernel reads the phone's working image —
    /// white-balanced linear Rec. 2020 with the baseline applied, as CIRAWFilter gives it — so `wbMul` is 1,
    /// `camToWork` the phone's white balance and primaries, `exposure` the person's alone; and a layer's Temperature
    /// and Tint, which the server renders as camera-space gains, stay at 1 (docs/SHADER-COMPARISON.md lists it).
    public struct Camera: Sendable {
        public var color: CameraColor
        public var profile: CameraProfile?
        public var white: Chromaticity?

        public init(color: CameraColor, profile: CameraProfile? = nil, white: Chromaticity? = nil) {
            (self.color, self.profile, self.white) = (color, profile, white)
        }
    }

    /// `mat.rs`'s `REC2020_TO_P3` and `REC2020_TO_SRGB`, as the server packs them (rows).
    static let rec2020ToP3 = Matrix3(
        rows: SIMD3(1.3435782526, -0.2821796705, -0.0613985821), SIMD3(-0.0652974528, 1.0757879158, -0.0104904631),
        SIMD3(0.0028217873, -0.0195984945, 1.0167767073))
    static let rec2020ToSRGB = Matrix3(
        rows: SIMD3(1.6604910021, -0.5876411388, -0.0728498633), SIMD3(-0.1245504745, 1.1328998971, -0.0083494226),
        SIMD3(-0.0181507634, -0.100578898, 1.1187296614))

    /// The server's `DEFAULT_BLACK_EV` and `DEFAULT_WHITE_EV`: where an edit's `blackEv` and `whiteEv` sit at Blacks
    /// and Whites 0, which the recipe holds as the sliders (`ServerEdit`'s `blackZeroEV`, `whiteZeroEV`).
    static let defaultBlackEV = -8.0
    static let defaultWhiteEV = 3.63

    /// A cyanotype's peak density, the server's `process::uniform` second lane; once.
    static let cyanotypeDMax = ProcessTones.cyanotypePeakDensity()

    /// `DevelopParams` and `MaskParams` for `p`, made from `recipe`, on `display`; `camera` as above; `models` the
    /// model masks the photo has (the server's `Provided::model_masks`: a layer on one renders only with it, and so
    /// does a colour range kept to one).
    public static func fill(
        _ p: DevelopParameters, recipe r: EditRecipe, display: Display, camera: Camera? = nil, models: Set<String> = []
    ) -> (params: DevelopParams, masks: MaskParams) {
        var u = DevelopParams()
        let developed = !p.isRAW
        // Camera RGB to the working colour, as `cam_to_work` holds it and the photosites' channels are turned over it.
        let camToWork: Matrix3
        // The white balance resolved on the camera's side (`camera::resolve`), for the multipliers, the matrix and
        // a layer's gains.
        let resolved = camera.map { c in c.color.resolved(white: c.white ?? c.color.asShot) }
        if let camera, let resolved {
            u.wbMul = SIMD3(Float(resolved.mul.x), Float(resolved.mul.y), Float(resolved.mul.z))
            // A developed file is already a picture — its own maker placed its grey — so the baseline is a RAW's alone.
            let baseline = developed ? 0 : camera.color.baselineExposure ?? CameraColor.standInBaselineEV
            u.exposure = Float(pow(2.0, r.exposure + baseline))
            var toWork = resolved.camToRec2020
            // The file's camera profile, when the edit asks for it: its forward matrix in the camera matrix's place,
            // adapted to D65 and normalised so the white maps to white (`pack_with`, `CameraProfileSource.rendering`).
            if !developed, r.cameraProfile == EditRecipe.fileProfile,
               let forward = camera.profile?.forward(at: resolved.temperature) {
                var m = RGBColorSpace.rec2020.fromXYZ * ChromaticAdaptation.matrix(from: WhitePoint.d50, to: WhitePoint.d65) * forward
                let w = m * SIMD3(1, 1, 1)
                m = Matrix3(rows: m.rows.0 / w.x, m.rows.1 / w.y, m.rows.2 / w.z)
                toWork = m
            }
            camToWork = p.primaries * toWork
        } else {
            u.wbMul = SIMD3(1, 1, 1)
            u.exposure = Float(p.gain)
            camToWork = p.primaries * p.whiteBalance
        }
        u.camToWork = columns(camToWork)
        let toDisplay: Matrix3 = switch display {
        case .srgb: rec2020ToSRGB
        case .displayP3: rec2020ToP3
        case .rec2020: Matrix3.identity
        }
        u.workToDisp = columns(toDisplay)
        // The server's `black_ev` and `white_ev`, from the sliders the recipe holds them as.
        let blackEV = defaultBlackEV - r.blacks / 100 * 3
        let whiteEV = defaultWhiteEV - r.whites / 100 * 2
        let tone = toneParams(blackEV: blackEV, whiteEV: whiteEV, ev: r.exposure, developed: developed, curve: p.stockCurve)
        u.tone = tone
        u.displayReferred = developed ? 1 : 0
        u.saturation = Float(p.saturation)
        u.toneMix = developed ? .zero : SIMD2(Float(p.perChannel), Float(p.toWhite))
        u.mixer = mixerParams(r.mixer)
        u.mono = p.mono ? SIMD4(1, Float(Spectral.grid), 0, 0) : .zero
        // Grain (`Grain::uniform`), per dye layer only where colour film is rendered from a RAW.
        if let g = r.grain, g.amount > 0 {
            u.grain = SIMD4(Float(min(g.amount, 100) / 100 * Grain.stops), Float(g.microns / Grain.frameMicrons), 0, p.grainLayers ? 1 : 0)
        }
        // The grading wheels (`ColorGrading::uniform`); the split's mid and exponent go with wheels that move (the
        // recipe has no "no grading" apart from wheels at rest).
        let g = r.grading
        u.grade = [g.shadows, g.midtones, g.highlights, g.global].map { w in
            let c = clamp(w.saturation, 0, 100) / 100 * 0.06
            let h = w.hue * (Double.pi / 180)
            return SIMD4(Float(c * cos(h)), Float(c * sin(h)), Float(clamp(w.luminance, -100, 100) / 100 * 0.15), 0)
        }
        if u.grade.contains(where: { $0 != .zero }) {
            u.gradeSplit = SIMD4(1, Float(p.gradeMid), Float(p.gradeExponent), 0)
        }
        // Highlights' keep lane as Rust's `clamp` leaves it: a −0 at Highlights 0 (Swift's `max` would make it +0).
        u.light = SIMD4(Float(p.lightH), Float(p.lightS), Float(p.lightK), Float(rustClamp(-r.highlights / 100, 0, 1)))
        u.local = p.local
        // Highlights below zero reads the pixel's surroundings from the local-contrast map.
        if u.light.w > 0 { u.local.z = max(u.local.z, 1) }
        // A developed file is a picture already, never a negative to invert.
        u.negative = developed ? .zero : f4(p.negative)
        if let c = p.stockCurve {
            u.stock = SIMD4(1, Float(c.toeAt), Float(c.toeWidth), Float(c.shoulder))
            u.shoulder = SIMD4(Float(c.shoulderAt), Float(c.shoulderWidth), 0, 0)
        } else {
            u.shoulder = SIMD4(0, 1, 0, 0)
        }
        u.film = SIMD4(Float(p.filmAmount), Float(p.filmSpread), Float(p.halation), 0)
        if let s = p.slide {
            u.slide = SIMD4(Float(p.slideAmount), Float(Spectral.grid), Float(s.side), 0)
            u.slideLogH = SIMD4(Float(s.offsets.x), Float(s.offsets.y), Float(s.offsets.z), Float(s.scale))
            u.slideTone = displayTone(blackEV: blackEV, whiteEV: whiteEV, ev: r.exposure)
            u.slideTone.w = 1
        }
        u.pipeline = SIMD4(
            Float(p.gamutMap), p.mixerScene && p.mixerOn ? 1 : 0, Float(p.vibrance), p.headroom > 1 ? Float(p.headroom) : 0)
        // The channels' tool on a RAW's photosites (`Channels::site_uniform` over `cam_to_work`, S-68): red's, green's,
        // blue's and alpha's rows over the working colour, then x 1, on; all zero at rest, on the finished picture's
        // stage, and on a developed file, which has no photosites left (`stage_on`). On the camera's side the rows are
        // the server's own steps; on the phone's working image they are what Develop made of its known camera
        // (`DevelopParameters.sites`), the hand-written kernel's, or nothing where the camera is not known.
        if camera != nil, !developed, let c = r.channels, !c.isIdentity, c.stage == .photosites {
            u.sites = siteUniform(c, camToWork: camToWork)
        } else if camera == nil, let s = p.sites {
            u.sites = s.rows.map(f4) + [SIMD4(1, 0, 0, 0)]
        }
        // Halation's reach goes where the map's blur reads it: the developer's reach lane, which colour never uses.
        if u.film.z > 0 { u.developer.y = Float(p.developerReach) }
        // Black and white's developer and development, and what they do to the grain.
        if p.mono, let m = r.monochrome {
            let d = Developer.named(m.developer)
            u.developer = SIMD4(
                Float(p.developerAdjacency), Float(p.developerReach), Float(p.developerGamma), Float(p.developerCompensation))
            u.grain.x *= Float(d.grain * Developer.developmentGrain(m.development))
            u.grain.z = Float(d.stain)
            if let pr = p.process {
                u.process = pr.kind == 1 ? SIMD4(1, Float(cyanotypeDMax), Float(pr.luminanceAbsorbance), 0) : SIMD4(2, 0, 0, 0)
                u.processDark = f4(pr.dark)
                u.processLight = f4(pr.light)
            }
        }

        var masks = MaskParams()
        for (i, m) in r.masks.prefix(MaskLayer.maxLayers).enumerated() {
            masks.count += 1
            // Kept in its slot, so texture `i` stays the recipe's layer `i`'s, at no weight.
            guard renders(m, models: models) else { continue }
            let gain = camera.flatMap { c in resolved.map { gains(c.color, global: $0, m) } } ?? SIMD3(1, 1, 1)
            let toneMap = toneParams(
                blackEV: blackEV - clamp(m.blacks, -100, 100) / 100 * 3, whiteEV: whiteEV - clamp(m.whites, -100, 100) / 100 * 2,
                ev: r.exposure + clamp(m.exposure, -5, 5), developed: developed, curve: p.stockCurve)
            var layer = DevelopUniforms.MaskLayer()
            layer.gain = SIMD4(Float(gain.x), Float(gain.y), Float(gain.z), Float(clamp(m.exposure, -5, 5)))
            layer.tone = SIMD4(unit(m.contrast), unit(m.saturation), Float(clamp(m.amount, 0, 100) / 100), m.invert ? 1 : 0)
            layer.toneMap = toneMap
            layer.flags = SIMD4(m.hasCurve ? 1 : 0, m.mixer.isZero ? 0 : 1, toneMap != tone ? 1 : 0, 0)
            layer.mixer = mixerParams(m.mixer)
            if m.mask == MaskLayer.colorKind, let c = m.color { layer.uniformity = uniformity(c) }
            masks.layers[i] = layer
        }
        return (u, masks)
    }

    // MARK: The server's helpers, in its order of operations

    /// `tone_params`: a RAW's black and white points, steepness and pivot (a stock's curve moving the black and the
    /// steepness as a printer would); a developed file's `display_tone`.
    static func toneParams(blackEV: Double, whiteEV: Double, ev: Double, developed: Bool, curve: StockCurve?) -> SIMD4<Float> {
        if developed { return displayTone(blackEV: blackEV, whiteEV: whiteEV, ev: ev) }
        let pointsBlack = blackEV - defaultBlackEV + Tone.cameraBlackEV
        let white = whiteEV - defaultWhiteEV + Tone.cameraWhiteEV
        var black = pointsBlack, k = Tone.contrastScale
        if let curve {
            black = min(blackEV - defaultBlackEV + curve.floor - 0.5, white - 1)
            k *= (white - black) / (white - pointsBlack)
        }
        return SIMD4(Float(black), Float(white), Float(k), Float(Tone.pivot(black: black, white: white, k: k)))
    }

    /// `display_tone`: Blacks and Whites as −1…1, and the shoulder's knee under a positive exposure.
    static func displayTone(blackEV: Double, whiteEV: Double, ev: Double) -> SIMD4<Float> {
        let blacks = clamp((defaultBlackEV - blackEV) / 3, -1, 1)
        let whites = clamp((defaultWhiteEV - whiteEV) / 2, -1, 1)
        let knee = ev > 0 ? clamp(1 - 0.3 * ev, 0.4, 1) : 1
        return SIMD4(Float(blacks), Float(whites), 1, Float(knee))
    }

    /// `mixer_params`: each band's hue turn (radians), chroma factor less one and lightness.
    static func mixerParams(_ m: Mixer) -> [SIMD4<Float>] {
        m.bands.map { b in
            SIMD4(Float(clamp(b.hue, -100, 100) / 100 * (30 * (Double.pi / 180))), unit(b.saturation), Float(clamp(b.luminance, -100, 100) / 100 * 0.15), 0)
        }
    }

    /// `mask_gains`: a layer's Temperature and Tint as camera-space gains over the global white balance's.
    static func gains(_ camera: CameraColor, global: CameraColor.Resolved, _ m: MaskLayer) -> SIMD3<Double> {
        if m.temperature == 0 && m.tint == 0 { return SIMD3(1, 1, 1) }
        // Warmer means assuming a bluer light: a higher temperature, a lower mired value.
        let mired = clamp(1e6 / global.temperature - 0.4 * clamp(m.temperature, -100, 100), 20, 1000)
        let tint = global.tint + 0.3 * clamp(m.tint, -100, 100)
        let local = camera.resolved(white: WhiteBalance(temperature: 1e6 / mired, tint: tint).chromaticity)
        return local.mul / global.mul
    }

    /// `ColorRange::uniformity`: the pulls 0…1, the centre's hue in radians and its saturation as chroma over lightness.
    static func uniformity(_ c: ColorRange) -> SIMD4<Float> {
        let (h, s) = (clamp(c.uniformityHue, 0, 100), clamp(c.uniformitySaturation, 0, 100))
        if h == 0, s == 0 { return .zero }
        var centre = c.hue.truncatingRemainder(dividingBy: 360)
        if centre < 0 { centre += 360 }
        return SIMD4(Float(h / 100), Float(s / 100), Float(centre * (Double.pi / 180)), Float((c.saturation[0] + c.saturation[1]) / 2 / 200))
    }

    /// `MaskAdjustment::renders_with`: a brush, a gradient with its shape, a colour range (kept to a model's mask only
    /// with that mask), or a layer on a model's mask the photo has.
    static func renders(_ m: MaskLayer, models: Set<String>) -> Bool {
        let known = { (name: String) in MaskLayer.isModelMask(name) && models.contains(name) }
        let color = m.mask == MaskLayer.colorKind && (m.color?.within.map(known) ?? true)
        return m.mask == MaskLayer.brush || color || (m.mask == MaskLayer.gradientKind && m.gradient != nil) || known(m.mask)
    }

    /// `Channels::site_uniform`: the photosites' swap as rows over the working colour, `m` camera RGB → working, in the
    /// server's own steps (its `mat::inverse` written out below): `ChannelSites` reaches the same rows by the phone's
    /// inverse, which rounds a lane a Float's ulp apart now and then.
    static func siteUniform(_ c: Channels, camToWork m: Matrix3) -> [SIMD4<Float>] {
        let back = serverInverse(m)
        // A row over camera RGB, as one over the working colour.
        let rows: [SIMD4<Double>] = c.rows.map { r in
            func column(_ j: Int) -> Double { r.x * back[0, j] + r.y * back[1, j] + r.z * back[2, j] }
            return SIMD4(column(0), column(1), column(2), r.w)
        }
        func out(_ i: Int) -> SIMD4<Float> {
            func lane(_ j: Int) -> Float { Float(m[i, 0] * rows[0][j] + m[i, 1] * rows[1][j] + m[i, 2] * rows[2][j]) }
            return SIMD4(lane(0), lane(1), lane(2), lane(3))
        }
        return [out(0), out(1), out(2), f4(rows[3]), SIMD4(1, 0, 0, 0)]
    }

    /// `mat::inverse`, operation for operation, so a lane rounds as the server's does.
    static func serverInverse(_ m: Matrix3) -> Matrix3 {
        let (a, b, c) = (m[0, 0], m[0, 1], m[0, 2])
        let (d, e, f) = (m[1, 0], m[1, 1], m[1, 2])
        let (g, h, i) = (m[2, 0], m[2, 1], m[2, 2])
        let (ca, cb, cc) = (e * i - f * h, -(d * i - f * g), d * h - e * g)
        let det = a * ca + b * cb + c * cc
        return Matrix3(
            rows: SIMD3(ca / det, -(b * i - c * h) / det, (b * f - c * e) / det),
            SIMD3(cb / det, (a * i - c * g) / det, -(a * f - c * d) / det),
            SIMD3(cc / det, -(a * h - b * g) / det, (a * e - b * d) / det))
    }

    static func unit(_ v: Double) -> Float { Float(clamp(v, -100, 100) / 100) }

    /// Rust's `f64::clamp`: `x` itself unless below `lo` or above `hi`, so a −0 stays a −0 (Swift's `max(−0, 0)` is +0).
    static func rustClamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { x < lo ? lo : (x > hi ? hi : x) }

    static func f4(_ v: SIMD4<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) }

    /// A row-major matrix as the three columns a `mat3x3f` holds (`to_mat3`).
    static func columns(_ m: Matrix3) -> [SIMD3<Float>] {
        (0..<3).map { j in SIMD3(Float(m[0, j]), Float(m[1, j]), Float(m[2, j])) }
    }
}
