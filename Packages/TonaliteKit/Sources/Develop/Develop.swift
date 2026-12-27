// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step, process 1: Tonalité's core rendering (tonality-editor, shaders/client/develop.wgsl, DESIGN.md
// §7), in double precision. Shaders/Develop.metal does exactly this per pixel, and the Mac's evidence holds the two
// together (docs/CI.md). Each formula is written as the server's WGSL writes it, its clamps included (docs/PARITY.md,
// "Numerics"). In order, on linear Rec. 2020:
//
//  1. white balance (a 3×3 matrix from the decoder's as-shot white to the chosen one: the server's own model, its
//     multipliers and camera matrix resolved at the chosen white, where the camera that made the working image is
//     known, `CameraColor.rebalance`; a re-adaptation of the working image, `ChromaticAdaptation.rebalance`, where
//     not) and exposure; Texture and Clarity (LocalMap), a gain from the source's own detail; Dehaze (HazeMap), the
//     airlight at the pixel's exposure;
//  2. the light: Highlights, Shadows and Contrast on each pixel's luminance, in stops from grey;
//     black and white: the film's exposure in place of the colour (Spectral), then what the developer makes of it
//     (Developer), its adjacency read from the frame's density map (DensityMap); grain (Grain.swift), in colour or
//     not, on the exposure the tone map is about to take;
//  3. a RAW in colour: the look stage on the scene's light (the mixer's bands and Vibrance, in J, M, h), gamut compression;
//  4. the tone map: a RAW's base curve (black and white points, logistic toe, straight segment and shoulder) or a
//     developed file's levels, then the user's curve; luminance scaled, so hue is kept; a RAW's per-channel blend
//     (the tone pad's X) and bright colours toward white (its Y);
//  5. Saturation in OKLab; a developed file's mixer (OKLab) and Vibrance; colour grading; black and white's
//     alternative process (Process.swift);
//  6. the output: the display's space (`display`: Display P3 on screen; sRGB, Display P3 or Rec. 2020 as an export
//     chooses), colour beyond it met at constant lightness and hue (a RAW) or clipped, limited to the screen's
//     headroom. The picture is left in that space, as the server's `output_transform` leaves it: Present shows it
//     as it is, and an export tags it so.
//
// The channels' tool (Channels.swift) changes a RAW's photosites' places after step 1 (`sites`), or the finished
// picture's channels after all of this and the LUT (`finish`), which also lays the background.
//
// Highlights below zero reads its ramp from the pixel's surroundings (LocalMap): `apply` takes the pixel's detail,
// and the maps' models at the pixel for Texture, Clarity and Dehaze.
//
// A black-and-white stock (Stock.swift; the web's module `film`, "5b") takes the film type's place when its model is
// given: its file's sensitivity makes the table, its fitted curve bends the exposure after the grain
// (shaders/develop/stock.wgsl), and the print's black follows its fog (`tone_params` in crates/color/src/params/pack.rs).
//
// A camera profile (CameraProfile.swift; the server's `client/profile.wgsl`) is a pass over the develop's input,
// before all of this, and its forward matrix takes the white balance's place.
//
// A colour stock (Slide.swift; the server's `client/develop.wgsl` with `develop/slide.wgsl`) takes the neutral
// rendering's place on a RAW in colour when its model and profile are given: the light as it stands after the grain
// and a stock's curve exposes the stock, and the slide that comes out is graded as a developed file is (Blacks, Whites,
// the curves), mixed in by the film's amount, after film rendering's place and before Saturation.

import ColorScience
import Foundation

/// Everything the develop step needs, worked out once per recipe (not per pixel).
public struct DevelopParameters: Sendable {
    /// A RAW (scene-referred) rather than a developed file (JPEG, HEIC: already rendered by the camera).
    public var isRAW: Bool
    /// The working image to white-balanced linear Rec. 2020: from the decoder's as-shot white to the chosen one
    /// (`whiteBalance(asShot:target:camera:)`), or, under a camera profile, through the camera's own multipliers and
    /// the profile's forward matrix (`CameraProfileSource.rendering`).
    public var whiteBalance: Matrix3
    /// The camera profile's pass over the develop's input (its HueSatMap and LookTable), where the edit renders
    /// with the file's profile and it has a table; nil otherwise.
    public var profile: CameraProfilePass?
    /// Primaries (`Primaries.matrix`), after the white balance and the mask layers' whites; identity when untouched.
    public var primaries = Matrix3.identity
    public var gain: Double
    /// Highlights' and Shadows' slope changes, and Contrast's slope less one.
    public var lightH: Double
    public var lightS: Double
    public var lightK: Double
    /// How far Highlights reads the pixel's surroundings (`LocalMap`), 0…1; above 0 the develop step needs the map.
    public var regional: Double
    /// Texture's and Clarity's change in their band's contrast, −1…1, and Dehaze's amount, −1…1 (`Presence`).
    public var texture: Double
    public var clarity: Double
    public var dehaze: Double
    /// Clarity calibrated to the common range (the server's process version 14, `CLARITY_VERSION`; the recipe's
    /// process 3): the wide band, `LocalMap.clarityGain` and the midtone weight. False for an edit from before,
    /// which keeps the Clarity it was made with.
    public var clarityCalibrated: Bool
    /// A RAW's base curve: black and white points (stops from grey), the toe's steepness and pivot.
    public var black: Double
    public var white: Double
    public var toeK: Double
    public var toePivot: Double
    /// The screen's headroom over grey, in stops, and the white point it shifts the shoulder to (HDR).
    public var headroomStops: Double
    public var shoulderWhite: Double
    /// A developed file's levels (−1…1) and shoulder knee.
    public var levelsBlack: Double
    public var levelsWhite: Double
    public var knee: Double
    /// The user's curve, `Tone.lutSize` entries.
    public var curve: [Double]
    public var perChannel: Double
    public var toWhite: Double
    public var gamutMap: Double
    /// Film rendering (`Film`): how far toward it, 0…1 (0 is the neutral rendering), and the interlayer spread in
    /// log exposure. A RAW only.
    public var filmAmount: Double
    public var filmSpread: Double
    /// Halation (`Film.halation`): the share of the red layer's exposure around a pixel that comes back into it
    /// (0 none), read from the density map, which then holds the red layer's exposure blurred over `developerReach`.
    public var halation: Double = 0
    /// Black and white (`Monochrome`): the film's exposure over the colour cube (`Spectral.monoTable`:
    /// `Spectral.grid`³ values, red fastest); empty in colour.
    public var monoTable: [Float]
    /// The stock the edit's black and white names, when its model was given (`init`'s `stock`): its sensitivity
    /// made `monoTable`. Nil for a film type, and for a stock that wasn't given.
    public var stock: StockModel?
    /// The stock's curve, from a RAW in black and white: on the film's exposure after the grain. A developed file's
    /// tones were already set by whatever wrote it.
    public var stockCurve: StockCurve?
    /// The developer's adjacency and its reach (a share of the frame's long edge: the density map's blur), its
    /// contrast factor above the speed point (`Developer.gamma`) and its compensation.
    public var developerAdjacency: Double = 0
    public var developerReach: Double = 0
    public var developerGamma: Double = 1
    public var developerCompensation: Double = 0
    /// Grain (`Grain`): its standard deviation in stops (0 is none), its size as a share of the frame's long edge, and
    /// how much of it a staining developer's stain hides at the white point.
    public var grainStops: Double = 0
    public var grainSize: Double = 0
    public var grainStain: Double = 0
    /// A grain of its own in each dye layer (`Grain.layered`): only where colour film is rendered from a RAW, as black
    /// and white has one emulsion and a developed file is a print.
    public var grainLayers = false
    /// A colour stock (`Film.stock`), when its model and profile were given (`init`'s `slide`) and the edit renders
    /// it: a RAW in colour, a light Tonalité knows. Nil otherwise, and the film's per-channel curves render instead.
    public var slide: SlideStock?
    /// The stock's layer responses over the colour cube under the edit's light (`Slide.exposureTable`); empty without
    /// a stock.
    public var slideExposures: [Float] = []
    /// How far toward the stock's chain, 0…1 (the film's amount).
    public var slideAmount: Double = 0
    /// The alternative process black and white is printed as; nil is a silver gelatin print.
    public var process: ProcessTones?
    public var saturation: Double
    public var vibrance: Double
    /// The mixer's bands: hue (radians), chroma factor less one, lightness.
    public var mixer: [RGB]
    public var mixerOn: Bool
    /// Where the bands act (the server's `Mixer::scene`): a RAW's on the scene's light, before the tone curve; false,
    /// in OKLab after the tones, as a developed file's always and an older edit's RAW.
    public var mixerScene: Bool
    /// The grading wheels' (a, b, lightness) shifts, shadows, midtones, highlights, global; their split.
    public var grade: [RGB]
    public var gradeOn: Bool
    public var gradeMid: Double
    public var gradeExponent: Double
    /// The brightest the output may be, relative to SDR white: 1 for SDR, more on an HDR screen.
    public var headroom: Double
    /// A film negative's base and 1/γ (`Negative.uniform`); all zero for a positive.
    public var negative = SIMD4<Double>(repeating: 0)
    /// The space the develop ends in (the server's `DisplaySpace`): what the picture is in when it leaves.
    public var display: DevelopPack.Display
    /// Linear Rec. 2020 → `display`'s linear primaries, the server's constant (`DisplayMatrices`).
    public var toDisplay: Matrix3
    /// Back from `display` to the working space, as the server would take it (`mat::inverse` of the constant): for
    /// whoever reads the developed picture back into the working space, not the develop itself, which ends in `display`.
    public var fromDisplay: Matrix3
    /// The channels' tool on the photosites, and on the finished picture with its background; nil where it is at rest.
    public var sites: ChannelSites?
    public var finish: ChannelFinish?

    /// - Parameters:
    ///   - asShot: the white the decoder made neutral (CIRAWFilter's neutral chromaticity; D65 for other files).
    ///   - headroom: the brightest the output may be, relative to SDR white.
    ///   - isRAW: whether the source is scene-referred (a RAW through CIRAWFilter with its look off).
    ///   - stock: the model of the stock the edit's black and white names (`Monochrome.stock`), from its file
    ///     (`StockLibrary.model`); one of another id is not used. Without it, a stock renders as panchromatic film
    ///     with no curve of its own, as Tonalité packs a stock it lacks.
    ///   - camera: the photo's camera and the profile its file carries, where the phone has them (a photo from the
    ///     server): an edit that asks for the file's profile (`EditRecipe.cameraProfile`) on a RAW renders with it.
    ///     Without it such an edit renders with the camera's matrices alone; callers hold it back instead
    ///     (`ServerEdit.missing`).
    ///   - slide: the colour stock the edit's film names (`Film.stock`), from the server's model and profile; one of
    ///     another id is not used. Without it the film renders with its per-channel curves, as the server packs a
    ///     stock it can't render; callers hold such an edit back instead (`ServerEdit.missing`).
    ///   - sensor: the photo's camera, where it is known (`DecodedImage.camera`): what the channels' tool needs to reach
    ///     the photosites. Without it that swap is made on the finished picture, as on a developed file; the panel offers
    ///     it only with it.
    ///   - balance: the camera whose multipliers and matrix made the working image (`CameraColor.proxyMatrix`: the
    ///     phone's own decode of a mosaic, a server's proxy; `DecodedImage.balance`): the global white balance is then
    ///     the server's, resolved at the chosen white (`CameraColor.rebalance`). Without it (a RAW Core Image decoded,
    ///     a developed file) the working image is re-adapted from the as-shot white to the chosen one instead
    ///     (`ChromaticAdaptation.rebalance`). The owner's choice, 2026-12-26; the mask layers' own white is as it was.
    ///   - opaque: what is rendered holds no transparency: the channels' tool with no fill is over black.
    ///   - display: the space the develop ends in: Display P3 (the screen's) unless an export or video chooses another.
    public init(
        _ r: EditRecipe, asShot: Chromaticity, headroom: Double, isRAW: Bool, stock: StockModel? = nil,
        camera: CameraProfileSource? = nil, slide: SlideStock? = nil, sensor: CameraColor? = nil,
        balance: CameraColor? = nil, opaque: Bool = true, display: DevelopPack.Display = .displayP3
    ) {
        self.isRAW = isRAW
        self.display = display
        let target = r.whiteBalance?.chromaticity ?? asShot
        whiteBalance = Self.whiteBalance(asShot: asShot, target: target, camera: balance)
        if isRAW, r.cameraProfile == EditRecipe.fileProfile, let camera {
            (whiteBalance, profile) = camera.rendering(white: target, exposure: r.exposure)
        }
        if let pr = r.primaries, !pr.isZero { primaries = pr.matrix }
        gain = exp2(clamp(r.exposure, -5, 5))
        lightH = clamp(r.highlights, -100, 100) / 100 * Tone.lightSlopeRange
        lightS = clamp(r.shadows, -100, 100) / 100 * Tone.lightSlopeRange
        lightK = max(clamp(r.contrast, -70, 100) / 100 * Tone.lightContrastGain, -0.9)
        regional = Tone.regional(highlights: r.highlights)
        texture = clamp(r.presence?.texture ?? 0, -100, 100) / 100
        clarity = clamp(r.presence?.clarity ?? 0, -100, 100) / 100
        dehaze = clamp(r.presence?.dehaze ?? 0, -100, 100) / 100
        clarityCalibrated = r.clarityCalibrated

        self.headroom = max(1, headroom)
        // A RAW's alone: "A developed file is a picture already, never a negative to invert" (the server's `pack_with`
        // zeroes it); the phone rendered one inverted until the whole-develop vectors showed it (2026-12-22).
        negative = isRAW ? r.negative?.uniform ?? SIMD4(repeating: 0) : SIMD4(repeating: 0)
        // A RAW's points in stops, unclamped as the server keeps `black_ev` and `white_ev`: a mask layer's Whites and
        // Blacks add to the global ones past ±100 (`layer_edit`); a developed file's levels stay within ±1.
        black = Tone.cameraBlackEV - r.blacks / 100 * 3
        white = Tone.cameraWhiteEV - r.whites / 100 * 2
        toeK = Tone.contrastScale
        toePivot = Tone.pivot(black: black, white: white, k: toeK)
        headroomStops = Tone.headroomStops + log2(self.headroom)
        shoulderWhite = white + log2(self.headroom)
        levelsBlack = clamp(r.blacks, -100, 100) / 100
        levelsWhite = clamp(r.whites, -100, 100) / 100
        knee = r.exposure > 0 ? clamp(1 - 0.3 * r.exposure, 0.4, 1) : 1
        curve = Tone.curveLUT(r.curve)

        perChannel = isRAW ? clamp(r.perChannel, 0, 100) / 100 : 0
        toWhite = isRAW ? clamp(r.toWhite, 0, 100) / 100 : 0
        gamutMap = isRAW ? clamp(r.gamutMap, 0, 100) / 100 : 0
        // Black and white: a film type by its id; a stock by its file's sensitivity; a stock that wasn't given as
        // panchromatic; a filter or light it doesn't know leaves the photo in colour, as Tonalité does.
        let stock = stock.flatMap { s in r.monochrome?.stock == s.id ? s : nil }
        self.stock = stock
        monoTable = r.monochrome.flatMap { m in
            let temperature = m.light == "white-balance" ? (r.whiteBalance ?? WhiteBalance(asShot)).temperature : 6504
            if let s = stock, s.sensitivity.count == Spectral.samples {
                return Spectral.monoTable(
                    stock: s.id, sensitivity: s.sensitivity, filter: m.filter, light: m.light, temperature: temperature)
            }
            let film = Spectral.filmSensitivity(m.film) != nil ? m.film : "panchromatic"
            return Spectral.monoTable(film: film, filter: m.filter, light: m.light, temperature: temperature)
        } ?? []
        let mono = !monoTable.isEmpty
        // A stock's print puts its fog just above paper black, half a stop under the floor its toe flattens the
        // shadows into, as a printer chooses exposure and grade for a negative; Blacks still moves it from there. The
        // steepness follows the narrower range, so the midtones keep the contrast they have without a stock.
        if isRAW, mono, let curve = stock?.curve {
            stockCurve = curve
            let pointsBlack = black
            black = min(pointsBlack - Tone.cameraBlackEV + curve.floor - 0.5, white - 1)
            toeK *= (white - black) / (white - pointsBlack)
            toePivot = Tone.pivot(black: black, white: white, k: toeK)
        }
        // A colour stock: its chain from its sensitivities under the scene's light, tabulated per edit. Black and white
        // and a developed file both take precedence, as they do over film rendering.
        if isRAW, !mono, let f = r.film, let s = slide, !f.stock.isEmpty, f.stock == s.id {
            let temperature = f.light == "white-balance" ? (r.whiteBalance ?? WhiteBalance(asShot)).temperature : 6504
            if let table = Slide.exposureTable(s, light: f.light, temperature: temperature) {
                self.slide = s
                slideExposures = table
                slideAmount = clamp(f.amount, 0, 100) / 100
            }
        }
        // Film rendering gives way to black and white, and to a developed file; its curves, interlayer spread and
        // halation, to a colour stock, whose chain is its sheet's alone.
        let curves = self.slide == nil
        filmAmount = isRAW && !mono && curves ? r.film.map { clamp($0.amount, 0, 100) / 100 } ?? 0 : 0
        filmSpread = isRAW && !mono && curves
            ? r.film.map { clamp($0.interlayer, 0, 100) / 100 * Film.interlayerSpread } ?? 0 : 0
        halation = isRAW && !mono && curves ? r.film.map { clamp($0.halation, 0, 100) / 100 * Film.halationMax } ?? 0 : 0
        // Halation's reach goes where the map's blur reads it: the developer's, which colour never uses.
        if halation > 0 { developerReach = Film.halationMM * 1000 / Grain.frameMicrons }
        if let g = r.grain, g.amount > 0 {
            grainStops = min(g.amount, 100) / 100 * Grain.stops
            grainSize = g.microns / Grain.frameMicrons
            grainLayers = isRAW && !mono && r.film != nil && g.layered
        }
        // Black and white's developer and development, and what they do to the grain.
        if mono, let m = r.monochrome {
            let d = Developer.named(m.developer)
            developerAdjacency = d.adjacency
            developerReach = d.reachMM * 1000 / Grain.frameMicrons
            developerGamma = Developer.gamma(m.development)
            developerCompensation = d.compensation
            grainStops *= d.grain * Developer.developmentGrain(m.development)
            grainStain = d.stain
            process = ProcessTones.named(m.process)
        }
        saturation = clamp(r.saturation, -100, 100) / 100
        vibrance = clamp(r.vibrance, -100, 100) / 100
        mixer = r.mixer.bands.map {
            RGB(clamp($0.hue, -100, 100) / 100 * 30 * .pi / 180, clamp($0.saturation, -100, 100) / 100,
                clamp($0.luminance, -100, 100) / 100 * 0.15)
        }
        mixerOn = !r.mixer.isZero
        mixerScene = isRAW && r.mixerScene
        let g = r.grading
        grade = [g.shadows, g.midtones, g.highlights, g.global].map { w in
            let c = clamp(w.saturation, 0, 100) / 100 * 0.06
            let h = w.hue * .pi / 180
            return RGB(c * cos(h), c * sin(h), clamp(w.luminance, -100, 100) / 100 * 0.15)
        }
        gradeOn = grade.contains { $0 != .zero }
        gradeMid = 0.5 - clamp(g.balance, -100, 100) / 100 * 0.25
        gradeExponent = 2 * pow(0.25, clamp(g.blending, 0, 100) / 100)

        // The server's constants (`mat.rs`), not a derivation of the phone's own.
        toDisplay = display.fromRec2020
        fromDisplay = display == .rec2020 ? .identity : DisplayMatrices.inverse(toDisplay)

        if let c = r.channels, !c.isIdentity {
            let known = isRAW ? sensor ?? camera?.camera : nil
            let stage: ChannelStage = known == nil ? .picture : c.stage
            if let known, stage == .photosites {
                // White-balanced camera RGB to the working colour, through the working image the decoder made of it.
                let balanced = Matrix3(diagonal: RGB(repeating: 1) / known.resolved(white: target).mul)
                sites = ChannelSites(c, toWork: primaries * whiteBalance * known.proxyMatrix(developed: true) * balanced)
            }
            finish = ChannelFinish(c, stage: stage, opaque: opaque, display: display)
        }
    }

    /// The global white balance on the working image, from `asShot` (the white its decoder made neutral) to `target`
    /// (the edit's): the server's model where `camera` made the image (`CameraColor.rebalance`: its multipliers and
    /// matrix resolved at `target`, so the phone's pixels are the server's), the re-adaptation of the working image
    /// where the phone has no such camera (`ChromaticAdaptation.rebalance`; the two are the same matrix for a camera
    /// whose RGB is Rec. 2020's). Measured by the develop vectors' white-balance edits (docs/TESTING.md, "The whole
    /// develop"). The identity when the two whites are one.
    public static func whiteBalance(asShot: Chromaticity, target: Chromaticity, camera: CameraColor?) -> Matrix3 {
        if let camera { return camera.rebalance(from: asShot, to: target) }
        return ChromaticAdaptation.rebalance(in: .rec2020, asShot: asShot, target: target)
    }

    /// The white that makes `mean`, a colour of the working image, grey under `whiteBalance(asShot:target:camera:)`
    /// with it as the target: the camera's own neutral where `camera` made the image
    /// (`CameraColor.white(neutralising:developedAt:)`, the server's `neutral_xy`), the re-adaptation's inverse
    /// without (`ChromaticAdaptation.white(neutralising:)`). What the film negative starts from (the web's
    /// `setNegative`): the inverted picture's mean made grey. The two picks differ for a camera of its own, so the
    /// pick must be the model's that renders.
    public static func white(neutralising mean: SIMD3<Double>, asShot: Chromaticity, camera: CameraColor?) -> Chromaticity {
        if let camera { return camera.white(neutralising: mean, developedAt: asShot) }
        return ChromaticAdaptation.white(neutralising: mean, in: .rec2020, asShot: asShot)
    }

    /// Whether the photo is rendered in black and white.
    public var mono: Bool { !monoTable.isEmpty }

    /// Whether Texture or Clarity moves the picture.
    public var localContrastOn: Bool { texture != 0 || clarity != 0 }
    /// Whether the develop step reads the frame's local-contrast map (`LocalMap`): Texture, Clarity, or Highlights
    /// below zero.
    public var needsLocalMap: Bool { localContrastOn || regional > 0 }
    /// Whether the develop step reads the frame's haze map (`HazeMap`).
    public var needsHazeMap: Bool { dehaze != 0 }
    /// The develop uniform's `local` (`LocalMap.uniform`, the server's `Presence::uniform`): Texture, Clarity's gain
    /// on its band, which Clarity (0 at rest, 1 before process version 14, 2 from it), Dehaze.
    public var local: SIMD4<Float> {
        LocalMap.uniform(units: texture, clarity, dehaze, calibrated: clarityCalibrated)
    }
    /// Black and white in stops from grey, for Clarity's midtone weight from process version 14: a RAW's points (the
    /// server's `tone` x and y), a developed file's `LocalMap.clarityDevelopedRange`.
    public var clarityRange: SIMD2<Double> { isRAW ? SIMD2(black, white) : LocalMap.clarityDevelopedRange }

    /// Whether the develop step reads the frame's density map (`DensityMap`): black and white with a developer that
    /// has adjacency, or colour film's halation.
    public var needsDensityMap: Bool { mono ? developerAdjacency != 0 : halation > 0 }

    /// The display's white, encoded: where a developed file's shoulder lands (`tone_top`).
    public var encodedTop: Double { headroom <= 1 ? 1 : Tone.encode(headroom, headroom: headroom) }
}

public enum Develop {
    /// A film negative's inversion of the source (`Negative.invert`), from the uniform; a positive passes untouched.
    public static func invert(_ c: RGB, _ n: SIMD4<Double>) -> RGB {
        guard n.w > 0 else { return c }
        func one(_ v: Double, _ b: Double) -> Double { max(pow(b / max(v, b * 1e-6), n.w) - 1, 0) * Negative.scale }
        return RGB(one(c.x, n.x), one(c.y, n.y), one(c.z, n.z))
    }

    /// One pixel: linear Rec. 2020 in (scene-referred for a RAW), the display's linear space out (`display`, Display
    /// P3 unless the caller chose another; display-referred, 0 to the headroom). `detail`: the pixel's detail against its surroundings (`LocalMap.detail`), 0
    /// where there is no map; `local`: both bands' models at the pixel (`LocalMap.model`), which Texture and Clarity
    /// read, nil without a map; `wide`: Clarity's wide band's model there (`LocalMap.wideModel`), read from process
    /// version 14 on; `haze`: the transmission's model at the pixel (`HazeMap.model`) and the airlight,
    /// nil without a map. `place`: where the pixel is in the whole frame, for grain. `around`: the density map at the
    /// pixel (`DensityMap.around`), for a developer's adjacency; without it, there is none. `masks`: what the mask
    /// layers add at the pixel (`MaskParameters.mix`); nil is none. The maps (`detail`, `local`, `haze`, `around`) are
    /// of the image as decoded: under a camera profile the pixel's colour goes through its pass, and what the maps
    /// are read against stays the decoded pixel.
    public static func apply(
        _ input: RGB, _ global: DevelopParameters, detail: Double = 0, local: SIMD4<Double>? = nil,
        wide: SIMD2<Double> = .zero, haze: (model: SIMD2<Double>, air: RGB)? = nil, at place: FramePlace = .none, around: Double? = nil,
        masks: MaskMix? = nil
    ) -> RGB {
        develop(input, global, detail: detail, local: local, wide: wide, haze: haze, at: place, around: around, masks: masks).colour
    }

    /// `apply`, with the opacity the photosites feeding alpha gave (`ChannelSites`); 1 everywhere else. The finished
    /// picture's channels and the background come after the LUT: `DevelopParameters.finish`.
    public static func develop(
        _ input: RGB, _ global: DevelopParameters, detail: Double = 0, local: SIMD4<Double>? = nil,
        wide: SIMD2<Double> = .zero, haze: (model: SIMD2<Double>, air: RGB)? = nil, at place: FramePlace = .none, around: Double? = nil,
        masks: MaskMix? = nil
    ) -> (colour: RGB, opacity: Double) {
        // The camera profile's pass first, on the image as decoded (the server's order: the pass, then the develop).
        // A negative is inverted before anything else of the develop, as the web's develop reads its source.
        let plain = invert(input, global.negative)
        let input = global.profile.map { invert($0.apply(input), global.negative) } ?? plain
        // The layers move the white balance, the exposure, the tone map's points, the mixer's bands and the
        // saturation where they are; grain stays on the global tone map, as the web's does.
        let p = masks.map { $0.shape(global) } ?? global
        // The user's curve, then each layer's own where its mask is.
        func curves(_ v: Double) -> Double {
            let e = Tone.sample(p.curve, v, headroom: p.headroom)
            return masks?.curved(e) ?? e
        }
        var c = p.primaries * (p.whiteBalance * input) * p.gain
        // Texture and Clarity, on the scene's light: a gain from the source's own detail, so exposure and white
        // balance don't move the bands. Then Dehaze: the airlight scaled into this pixel's exposure, the transmission
        // at this pixel's own luminance.
        if p.localContrastOn, let local {
            if p.clarityCalibrated {
                // From process version 14: the server's uniform and its black and white, the global edit's as the
                // server's `tone` is.
                c = LocalMap.localContrast(plain, c, model: local, wide: wide, amount: p.local, range: global.clarityRange)
            } else {
                c = LocalMap.localContrast(plain, c, model: local, texture: p.texture, clarity: p.clarity)
            }
        }
        if p.dehaze != 0, let haze {
            c = HazeMap.apply(c, air: haze.air * p.gain, t: HazeMap.transmission(plain, model: haze.model), amount: p.dehaze)
        }
        // The photosites' channels changed places: every tool after this one works on what they became.
        var opacity = 1.0
        if let sites = global.sites {
            opacity = sites.opacity(c)
            c = sites.colour(c)
        }
        c = light(c, p, detail: detail)
        // Black and white: the film's exposure in place of the colour, before the tone map, as film is exposed; then
        // what the developer makes of it, its adjacency from the exposure around the pixel.
        if p.mono {
            let e = Spectral.exposure(c, table: p.monoTable)
            c = RGB(repeating: Developer.apply(
                e, local: around ?? 0, adjacency: around == nil ? 0 : p.developerAdjacency, gamma: p.developerGamma,
                compensation: p.developerCompensation))
        }
        if p.isRAW, !p.mono, (p.mixerOn && p.mixerScene) || p.vibrance != 0 {
            c = ColourSteps.sceneLook(c, p.mixer, bandsOn: p.mixerOn && p.mixerScene, vibrance: p.vibrance)
        }
        // Halation, colour film's: the red layer's exposure around this place, from the map, as light before the
        // grain.
        if !p.mono, p.halation > 0, let around { c = halation(c, halo: around, share: p.halation) }
        // Grain, in the exposure the tone map is about to take, placed on the whole frame (none without one).
        if p.grainStops > 0, place.longEdge > 0 {
            let at = SIMD2(place.x, place.y), size = p.grainSize * place.longEdge
            if p.grainLayers {
                // Colour film's: a grain of its own in each dye layer.
                let n = RGB(
                    GrainNoise.noise(at, size: size, layer: 1), GrainNoise.noise(at, size: size, layer: 2),
                    GrainNoise.noise(at, size: size, layer: 3))
                c = GrainNoise.applyLayers(
                    c, n, stops: p.grainStops, stain: p.grainStain, black: global.black, white: global.white)
            } else {
                c = GrainNoise.apply(
                    c, GrainNoise.noise(at, size: size), stops: p.grainStops, stain: p.grainStain, black: global.black,
                    white: global.white, developed: !p.isRAW)
            }
        }
        // A stock's curve: the shadows, grain and all, bent into its fog, the highlights over its shoulder.
        if let curve = p.stockCurve { c = RGB(repeating: curve.print(c.x)) }
        // The light a colour stock is exposed to: the colour as it stands here, grain and all, before the neutral
        // path compresses it into the display's gamut and tone-maps it.
        let scene = c
        var e: Double
        if p.isRAW {
            c = ColourSteps.gamutCompress(c)
            let y = dot(c, luma2020)
            e = y <= 1e-10 ? 0 : rawCurve(log2(y / 0.18), p)
        } else {
            e = displayCurve(c, p)
        }
        e = curves(e)
        let before = c
        c = toneApply(c, e, developed: !p.isRAW, headroom: p.headroom)
        if p.perChannel > 0 {
            let lowest = 0.18 * exp2(p.black - 4)
            let x = RGB(
                log2(max(before.x, lowest) / 0.18), log2(max(before.y, lowest) / 0.18),
                log2(max(before.z, lowest) / 0.18))
            let o = RGB(
                Tone.decode(curves(rawCurve(x.x, p)), headroom: p.headroom),
                Tone.decode(curves(rawCurve(x.y, p)), headroom: p.headroom),
                Tone.decode(curves(rawCurve(x.z, p)), headroom: p.headroom))
            c = mix(c, ColourSteps.hueHold(before, o), p.perChannel)
        }
        c = ColourSteps.toWhite(c, p.toWhite)
        if p.filmAmount > 0 { c = mix(c, film(before, p, curves: curves), p.filmAmount) }
        // A colour stock's chain in place of the neutral rendering, mixed in by its amount. What comes out is a slide
        // on a light table, so Blacks, Whites and the curves grade it as they grade a developed file, the knee held
        // at white: Exposure already moved the film along its own curve, whose shoulder is the sheet's.
        if let slide = global.slide, global.slideAmount > 0 {
            let s = Slide.colour(scene, exposures: global.slideExposures, stock: slide)
            let graded = curves(displayCurve(s, p, black: global.levelsBlack, white: global.levelsWhite, knee: 1))
            c = mix(c, toneApply(s, graded, developed: true, headroom: p.headroom), global.slideAmount)
        }
        if let masks, masks.contrast != 0 { c = MaskMix.contrast(c, masks.contrast, headroom: p.headroom) }
        c = ColourSteps.saturate(c, p.saturation)
        if !p.mixerScene, p.mixerOn { c = ColourSteps.mixerOKLab(c, p.mixer) }
        if !p.isRAW, p.vibrance != 0 { c = ColourSteps.sceneLook(c, p.mixer, bandsOn: false, vibrance: p.vibrance) }
        if p.gradeOn { c = ColourSteps.grade(c, p.grade, mid: p.gradeMid, exponent: p.gradeExponent) }
        if let masks { c = MaskMix.uniformity(c, masks.pulls) }
        if let process = p.process { c = process.apply(c) }
        return (output(c, p), opacity)
    }

    /// Halation (Tonalité's `film_halation`, shaders/develop/film.wgsl): the red layer's exposure around this place
    /// (`halo`, blurred over the base's reflection) back into the red layer and a little of the green at `share` of
    /// it. Normalised so a flat field is left as it was, as a print's colour correction takes out the cast a uniform
    /// reflection gives: what is left is the glow beside bright things.
    public static func halation(_ c: RGB, halo: Double, share: Double) -> RGB {
        let into = RGB(1, Film.halationGreen, 0) * share
        return (c + into * halo) / (RGB(repeating: 1) + into)
    }

    /// Film rendering (Tonalité's `film_curve_in`, shaders/develop/film.wgsl): each channel through the base curve
    /// and the curves (`curves`: the user's, then the mask layers') on its own, after interlayer effects spread the channels apart in log exposure. `c` is
    /// the light the tone curve takes.
    static func film(_ c: RGB, _ p: DevelopParameters, curves: (Double) -> Double) -> RGB {
        // A channel at zero has no log: hold it four stops under the black point, where the curve is flat anyway.
        let lowest = 0.18 * exp2(p.black - 4)
        let x = RGB(log2(max(c.x, lowest) / 0.18), log2(max(c.y, lowest) / 0.18), log2(max(c.z, lowest) / 0.18))
        let mean = (x.x + x.y + x.z) / 3
        let s = x + (x - RGB(repeating: mean)) * p.filmSpread
        return RGB(
            Tone.decode(curves(rawCurve(s.x, p)), headroom: p.headroom), Tone.decode(curves(rawCurve(s.y, p)), headroom: p.headroom),
            Tone.decode(curves(rawCurve(s.z, p)), headroom: p.headroom))
    }

    /// The light stage: a new luminance, the colour's ratios kept. Highlights' ramp is read at the pixel's level
    /// less `regional` times its detail: its surroundings' level, so a region brought down keeps its texture.
    static func light(_ c: RGB, _ p: DevelopParameters, detail: Double) -> RGB {
        if p.lightH == 0, p.lightS == 0, p.lightK == 0 { return c }
        let y = dot(c, luma2020)
        if y <= 1e-10 { return c }
        let u = log2(y / 0.18)
        let v = Tone.lightStops(u, h: p.lightH, s: p.lightS, k: p.lightK, base: u - p.regional * detail)
        return c * exp2(v - u)
    }

    /// A RAW's base curve (`tone_curve_stops`): the encoded value it gives light `u` stops from grey. The shoulder's
    /// white and the headroom over grey carry the screen's extra stops, and the encoding reaches the screen's headroom
    /// (`tone_encode`; `srgb_encode1` on an SDR screen).
    public static func rawCurve(_ u: Double, _ p: DevelopParameters) -> Double {
        if u >= 0 {
            return Tone.encode(
                0.18 * exp2(Tone.straightStops(u, white: p.shoulderWhite, order: Tone.shoulderOrder, headroom: p.headroomStops)),
                headroom: p.headroom)
        }
        let x = clamp((u - p.black) / (p.white - p.black), 0, 1)
        return Tone.normalized(x, p.toeK, p.toePivot)
    }

    /// A developed file's tones: its own encoded luminance, a shoulder when exposure pushes it past white, levels.
    static func displayCurve(_ c: RGB, _ p: DevelopParameters) -> Double {
        displayCurve(c, p, black: p.levelsBlack, white: p.levelsWhite, knee: p.knee)
    }

    /// `displayCurve` with these levels and knee (a colour stock's slide: the edit's own, the knee at white).
    static func displayCurve(_ c: RGB, _ p: DevelopParameters, black: Double, white: Double, knee: Double) -> Double {
        let y = max(dot(c, luma2020), 0)
        // Not `Tone.encode`, which clamps at white: exposure can take values past it, and the shoulder below is what
        // brings them back (`tone_display_curve_in`).
        var e = y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
        let top = p.encodedTop
        if e > knee {
            e = knee < top ? knee + (top - knee) * (1 - exp((knee - e) / (top - knee))) : top
        }
        let inLo = max(-black, 0) * Tone.blacksRange
        let outLo = max(black, 0) * Tone.blacksRange
        let inHi = 1 - max(white, 0) * Tone.whitesRange
        let outHi = 1 + min(white, 0) * Tone.whitesRange
        let x = (e - inLo) / (inHi - inLo)
        if x > 1, p.headroom > 1 {
            // Past SDR white on an HDR screen: what the file holds above it, at its own slope, up to the screen.
            return min(outHi + (x - 1) * (inHi - inLo), top)
        }
        return outLo + (outHi - outLo) * clamp(x, 0, 1)
    }

    /// `c` scaled to the luminance the curves settled on, `e` encoded (`tone_apply`).
    static func toneApply(_ c: RGB, _ e: Double, developed: Bool, headroom: Double) -> RGB {
        let yOut = Tone.decode(e, headroom: headroom)
        let y = dot(c, luma2020)
        if y <= 1e-10 { return developed ? RGB(repeating: yOut) : .zero }
        return c * (yOut / y)
    }

    /// `output_to`: to the display's space, colour beyond it met (a RAW) or clipped, limited to the headroom; the
    /// picture stays in that space.
    static func output(_ c: RGB, _ p: DevelopParameters) -> RGB {
        var d = p.toDisplay * c
        if p.gamutMap > 0 {
            d = ColourSteps.gamutMapJMh(c, toDisplay: p.toDisplay, amount: p.gamutMap, ceiling: p.headroom)
        }
        return RGB(clamp(d.x, 0, p.headroom), clamp(d.y, 0, p.headroom), clamp(d.z, 0, p.headroom))
    }
}
