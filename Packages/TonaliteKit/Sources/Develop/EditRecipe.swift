// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The edit: what the user set, in the units of Tonalité's sliders (tonality-editor, crates/color/src/params.rs), so
// the two editors' edits read alike and Tonalité's methods (Match the camera, the history's summaries) carry over.
// Small, versioned, and independent of the file's size: rendering it again gives the same picture.

import ColorScience
import Foundation

public struct EditRecipe: Codable, Sendable, Hashable {
    /// The rendering this recipe was made with. A new process (a changed curve, a new step) gets a new number, and an
    /// old recipe keeps rendering with the process it names.
    public var process: Int = EditRecipe.currentProcess

    // MARK: Crop

    /// Crop, straighten, keystone and quarter turns (`Geometry`, the server's `sc:Geometry`): `nil` is none, as every
    /// photo edited before it existed.
    public var geometry: Geometry?

    // MARK: Light

    /// Stops, −5 to 5.
    public var exposure: Double = 0
    /// −70 to 100: the slope through grey, in stops per stop, 1 + contrast / 200.
    public var contrast: Double = 0
    /// −100 to 100: the slope of the tones past 1½ stops over grey (−100: a quarter).
    public var highlights: Double = 0
    /// −100 to 100: the same under grey (+100 lifts the deep shadows to a quarter of the slope).
    public var shadows: Double = 0
    /// −100 to 100: white point, ∓2 stops (a RAW), or the levels' white (a developed file).
    public var whites: Double = 0
    /// −100 to 100: black point, ∓3 stops (a RAW), or the levels' black.
    public var blacks: Double = 0
    /// The tone curve over display-encoded values: points (x, y) in 0…1, a monotone cubic through them.
    public var curve: [CurvePoint] = CurvePoint.identity
    /// The tone map the photo's file carries (Apple's ProRAW), applied in the decode: on for a new photo, saved with
    /// each one (the owner's choice, 2026-12-08; Tonalité's `EditParams::camera_tone_map`). Nothing for a file
    /// without one.
    public var cameraToneMap = true

    /// Texture, Clarity and Dehaze (Tonalité's `Presence`); nil when all three are 0, as the web leaves it out.
    public var presence: Presence?

    /// Sharpening and noise reduction (Tonalité's `Detail`); nil when neither is asked for, as the web leaves it out.
    public var detail: Detail?
    /// Lens correction from the file's own profile (Tonalité's `Lens`); nil is off, as the web's.
    public var lens: Lens?
    /// Purple and green fringes taken out (Tonalité's `Defringe`); nil when both amounts are 0.
    public var defringe: Defringe?
    /// Heal, clone and red-eye spots (Tonalité's `spots`), applied first of all, in order; empty for none.
    public var spots: [Spot] = []
    /// A lens blur by distance, from the photo's depth map (Tonalité's `lensBlur`, Depth.swift); nil is none, as the
    /// web leaves it out. Renders where the photo has a depth map.
    public var lensBlur: LensBlur?
    /// Haze by distance, from the photo's depth map (Tonalité's `haze`): −100 takes it away, 100 adds it, 0 is none.
    public var haze: Double = 0
    /// Mask layers (Tonalité's `masks`, Masks.swift): local light and colour on top of the global edit, at most
    /// `MaskLayer.maxLayers`; empty for none.
    public var masks: [MaskLayer] = []
    /// Whose masks the model layers (subject, sky, skin, …) read: nil for the phone's own (Vision's subject, the
    /// sky, skin and hair the iPhone marked), `"server"` for the paired server's, made for this photo by its models
    /// (the owner, 2026-12-18: they arrive as a new branch of History, `History.branch(from:label:change:)`).
    public var masksFrom: String?
    /// A 3D LUT applied as a look after everything else (Tonalité's `lut`, LookLut.swift), by the id its `.cube` file
    /// is stored under; nil for none.
    public var lut: LookLut?
    /// A scanned film negative, inverted by its density before anything else (Tonalité's `negative`); nil for a
    /// positive. A RAW only, as the web offers it.
    public var negative: Negative?

    // MARK: Rendering (a RAW only)

    /// 0–100, the tone pad's X: how much the curves act on R, G and B apart (hue held) rather than on luminance.
    public var perChannel: Double = 50
    /// 0–100, the tone pad's Y: bright colours taken toward white.
    public var toWhite: Double = 25
    /// 0–100: colour beyond the display met at constant lightness and hue (100), or clipped per channel (0). A new
    /// photo starts clipped (the owner's choice, 2026-12-08: "Out-of-gamut colour should be at Clip by default").
    public var gamutMap: Double = 0

    // MARK: Colour

    /// The white to make neutral; `nil` keeps the camera's (as shot).
    public var whiteBalance: WhiteBalance?
    /// The camera profile to render with (Tonalité's `cameraProfile`, CameraProfile.swift): `fileProfile` for the one
    /// the photo's file carries, `nil` for the camera's matrices alone. Renders where the phone has the camera's
    /// colour and the profile (a photo from the server); kept as it is otherwise.
    public var cameraProfile: String?
    /// `cameraProfile` for the profile the photo's own file carries (the server's `FILE_PROFILE`).
    public static let fileProfile = "file"
    /// −100 to 100: colourfulness, ×(1 + s / 100) in OKLab.
    public var saturation: Double = 0
    /// −100 to 100: the muted colours more than the strong ones.
    public var vibrance: Double = 0
    public var mixer = Mixer()
    /// Where a RAW's mixer acts (the server's `Mixer::scene`): on the scene's light (true, the phone's own), or in
    /// OKLab after the tones, as an edit from before the web's look stage keeps it.
    public var mixerScene = true
    /// The working space's red, green and blue turned and scaled (Tonalité's `primaries`): `nil` leaves them.
    public var primaries: Primaries?
    public var grading = ColorGrading()

    // MARK: Effects

    /// Colour film rendering, for a RAW (Tonalité's `Film`): `nil` is the neutral rendering.
    public var film: Film?
    /// Black and white (Tonalité's `Monochrome`): `nil` is colour. Takes precedence over `film`.
    public var monochrome: Monochrome?
    /// Grain, in colour or black and white (Tonalité's `Grain`): `nil` is none.
    public var grain: Grain?
    /// Each channel fed by another or turned off, over a background colour (Tonalité's `channels`, Channels.swift): `nil`
    /// is the picture's own channels.
    public var channels: Channels?

    /// 2 (2026-12-08): white balance in Tonalité's units, as the server reads them (`WhiteBalance`), held on green as
    /// the server balances. A process 1 recipe's white is read in its own units and kept: `init(from:)` converts it.
    /// 3 (2026-12-22): Clarity calibrated to the common range, as the server's process version 14
    /// (`CLARITY_VERSION`; `LocalMap.localContrastStops`). A process 2 recipe keeps the Clarity it was made with,
    /// exactly; the rest of process 3 is process 2's.
    public static let currentProcess = 3
    public static let processes = 1...3
    /// The first process with Clarity calibrated to the common range (the server's `CLARITY_VERSION`, 14).
    public static let clarityProcess = 3

    public init() {}

    /// What of this edit shows on a camera's moving picture (Render's LiveDevelop): not what belongs to one photo, its crop,
    /// spots, masks, lens and depth, nor what is only seen at a photo's full size, sharpening and noise reduction.
    public var live: EditRecipe {
        var r = self
        (r.geometry, r.spots, r.masks, r.masksFrom) = (nil, [], [], nil)
        (r.lens, r.defringe, r.detail, r.lensBlur, r.haze) = (nil, nil, nil, nil, 0)
        return r
    }

    /// Whether it draws otherwise from one camera's white to another's: a white of its own, a film exposed under the
    /// photo's, or the channels, which reach the photosites.
    public var readsCamera: Bool {
        whiteBalance != nil || monochrome?.light == "white-balance" || film?.light == "white-balance" || channels != nil
    }

    /// Whether Clarity is the one calibrated to the common range (process 3 on; the server's 14 on).
    public var clarityCalibrated: Bool { process >= Self.clarityProcess }

    /// Whether it changes nothing: whatever process it names, as a recipe that sets nothing renders the same under
    /// any.
    public var isDefault: Bool {
        var current = self
        current.process = Self.currentProcess
        return current == EditRecipe()
    }

    // MARK: Stored form

    /// Identifies our data among other apps' in Photos.
    public static let formatIdentifier = "com.leosavard.tonalite.recipe"
    public static let formatVersion = "1"

    /// JSON, with sorted keys so the same recipe is the same bytes.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(_ data: Data) throws -> EditRecipe {
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: data)
        guard processes.contains(recipe.process) else { throw RecipeError.unknownProcess(recipe.process) }
        return recipe
    }

    /// Fields missing from a stored recipe take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EditRecipe()
        process = try c.decodeIfPresent(Int.self, forKey: .process) ?? 1
        geometry = try c.decodeIfPresent(Geometry.self, forKey: .geometry)
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? d.exposure
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? d.contrast
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? d.highlights
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? d.shadows
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? d.whites
        blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? d.blacks
        curve = try c.decodeIfPresent([CurvePoint].self, forKey: .curve) ?? d.curve
        cameraToneMap = try c.decodeIfPresent(Bool.self, forKey: .cameraToneMap) ?? d.cameraToneMap
        presence = try c.decodeIfPresent(Presence.self, forKey: .presence)
        detail = try c.decodeIfPresent(Detail.self, forKey: .detail)
        lens = try c.decodeIfPresent(Lens.self, forKey: .lens)
        defringe = try c.decodeIfPresent(Defringe.self, forKey: .defringe)
        spots = try c.decodeIfPresent([Spot].self, forKey: .spots) ?? []
        lensBlur = try c.decodeIfPresent(LensBlur.self, forKey: .lensBlur)
        haze = try c.decodeIfPresent(Double.self, forKey: .haze) ?? 0
        masks = try c.decodeIfPresent([MaskLayer].self, forKey: .masks) ?? []
        masksFrom = try c.decodeIfPresent(String.self, forKey: .masksFrom)
        lut = try c.decodeIfPresent(LookLut.self, forKey: .lut)
        negative = try c.decodeIfPresent(Negative.self, forKey: .negative)
        perChannel = try c.decodeIfPresent(Double.self, forKey: .perChannel) ?? d.perChannel
        toWhite = try c.decodeIfPresent(Double.self, forKey: .toWhite) ?? d.toWhite
        // Every recipe stored so far names it; one that doesn't was made when a new photo started at 100.
        gamutMap = try c.decodeIfPresent(Double.self, forKey: .gamutMap) ?? 100
        whiteBalance = try c.decodeIfPresent(WhiteBalance.self, forKey: .whiteBalance)
        cameraProfile = try c.decodeIfPresent(String.self, forKey: .cameraProfile)
        if process == 1 {
            // Process 1's temperature and tint named another white (`WhiteBalance.process1`): the same white, in
            // Tonalité's units. The rest of process 1 is process 2's.
            if let old = whiteBalance {
                whiteBalance = WhiteBalance(WhiteBalance.process1(temperature: old.temperature, tint: old.tint))
            }
            process = 2
        }
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? d.saturation
        vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? d.vibrance
        mixer = try c.decodeIfPresent(Mixer.self, forKey: .mixer) ?? d.mixer
        mixerScene = try c.decodeIfPresent(Bool.self, forKey: .mixerScene) ?? true
        primaries = try c.decodeIfPresent(Primaries.self, forKey: .primaries)
        grading = try c.decodeIfPresent(ColorGrading.self, forKey: .grading) ?? d.grading
        film = try c.decodeIfPresent(Film.self, forKey: .film)
        monochrome = try c.decodeIfPresent(Monochrome.self, forKey: .monochrome)
        grain = try c.decodeIfPresent(Grain.self, forKey: .grain)
        channels = try c.decodeIfPresent(Channels.self, forKey: .channels)
    }
}

/// Local contrast at two scales and haze, each −100…100 (Tonalité's `Presence`, crates/color/src/params.rs;
/// DESIGN.md §7, "Local contrast" and "Dehaze"). Texture and Clarity: 0 leaves the picture alone, 100 doubles the
/// band's contrast in stops, −100 removes it. Dehaze: 100 removes the haze the dark channel prior finds, −100
/// doubles it.
public struct Presence: Codable, Sendable, Hashable {
    /// Fine detail: what lies within `LocalMap.textureRadiusShare` of the long edge.
    public var texture: Double = 0
    /// Middle detail, the midtones' above all: from process 3 (the server's 14), raised between that and
    /// `LocalMap.wideRadiusShare`, lowered against `LocalMap.radiusShare`'s edge-preserving band, weighted to the
    /// midtones (`LocalMap.clarityGain`); before, between that and `LocalMap.radiusShare` both ways, in proportion.
    public var clarity: Double = 0
    public var dehaze: Double = 0

    public init(texture: Double = 0, clarity: Double = 0, dehaze: Double = 0) {
        self.texture = texture
        self.clarity = clarity
        self.dehaze = dehaze
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        texture = try c.decodeIfPresent(Double.self, forKey: .texture) ?? 0
        clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0
        dehaze = try c.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0
    }

    public var isZero: Bool { texture == 0 && clarity == 0 && dehaze == 0 }
}

/// Sharpening and noise reduction (Tonalité's `Detail`, crates/color/src/params.rs; DESIGN.md "Detail"), on the
/// linear picture before the develop. Sharpening: 0…100 of Richardson–Lucy deconvolution with a Gaussian of
/// `sharpenRadius` pixels (0.5…2) over `sharpenIterations`; noise reduction 0…100 for the luminance and for the
/// colour, each a wavelet shrinkage in a variance-stabilized space (`DetailFilter`).
public struct Detail: Codable, Sendable, Hashable {
    public var sharpenAmount: Double = 0
    public var sharpenRadius: Double = 1
    public var sharpenIterations: Int = 10
    public var denoiseLuminance: Double = 0
    public var denoiseChroma: Double = 0

    public init(
        sharpenAmount: Double = 0, sharpenRadius: Double = 1, sharpenIterations: Int = 10,
        denoiseLuminance: Double = 0, denoiseChroma: Double = 0
    ) {
        self.sharpenAmount = sharpenAmount
        self.sharpenRadius = sharpenRadius
        self.sharpenIterations = sharpenIterations
        self.denoiseLuminance = denoiseLuminance
        self.denoiseChroma = denoiseChroma
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sharpenAmount = try c.decodeIfPresent(Double.self, forKey: .sharpenAmount) ?? 0
        sharpenRadius = try c.decodeIfPresent(Double.self, forKey: .sharpenRadius) ?? 1
        sharpenIterations = try c.decodeIfPresent(Int.self, forKey: .sharpenIterations) ?? 10
        denoiseLuminance = try c.decodeIfPresent(Double.self, forKey: .denoiseLuminance) ?? 0
        denoiseChroma = try c.decodeIfPresent(Double.self, forKey: .denoiseChroma) ?? 0
    }

    /// Nothing to do: no sharpening and no noise reduction, whatever the radius and iterations say.
    public var isNoop: Bool { sharpenAmount == 0 && denoiseLuminance == 0 && denoiseChroma == 0 }
    /// Whether the picture is denoised, and whether it is sharpened.
    public var denoises: Bool { denoiseLuminance > 0 || denoiseChroma > 0 }
    public var sharpens: Bool { sharpenAmount > 0 }
}

/// Black and white (Tonalité's `Monochrome`, crates/color/src/params.rs; DESIGN.md §7, "Black and white"): the light as
/// a film type sees it — each colour's spectrum, lit by the scene's light, through a filter on the lens and the film's
/// spectral sensitivity (`Spectral`) — then what the developer makes of the negative (`Developer`), printed as silver
/// gelatin or an alternative process (`ProcessTones`). Ids are Tonalité's, so an edit reads the same in both editors;
/// defaults are left out of the stored edit, as Tonalité leaves them out.
public struct Monochrome: Codable, Sendable, Hashable {
    /// `panchromatic`, `panchromatic-extended`, `orthochromatic` or `blue-sensitive`, or a stock's id (`stock`): a
    /// stock renders from its file's model (`StockModel`, given to `DevelopParameters`); without it, as panchromatic
    /// with no curve of its own, as Tonalité packs a stock it lacks.
    public var film = "panchromatic"
    /// `none`, `yellow`, `orange`, `red` or `green`.
    public var filter = "none"
    /// The light the scene was lit by: `daylight`, `tungsten` or `white-balance` (the white balance's temperature).
    public var light = "daylight"
    /// `standard`, `fine-grain`, `acutance`, `compensating` or `staining`.
    public var developer = "standard"
    /// −2 … 2: the zone system's N−2 … N+2.
    public var development: Double = 0
    /// An alternative process: `cyanotype` or `tintype`; empty is a silver gelatin print.
    public var process = ""

    /// Black and white's film classes (the web's `CLASSES`): built in, never a stock.
    public static let classes = ["panchromatic", "panchromatic-extended", "orthochromatic", "blue-sensitive"]

    /// The stock the edit names: `film` when it is no class (the web's `Need::Stock`). The photo renders as the edit
    /// was made only with that stock's file (`StockLibrary`).
    public var stock: String? { Self.classes.contains(film) ? nil : film }

    enum CodingKeys: String, CodingKey { case film, filter, light, developer, development, process }

    public init(film: String = "panchromatic", filter: String = "none") {
        self.film = film
        self.filter = filter
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        film = try c.decodeIfPresent(String.self, forKey: .film) ?? "panchromatic"
        filter = try c.decodeIfPresent(String.self, forKey: .filter) ?? "none"
        light = try c.decodeIfPresent(String.self, forKey: .light) ?? "daylight"
        developer = try c.decodeIfPresent(String.self, forKey: .developer) ?? "standard"
        development = try c.decodeIfPresent(Double.self, forKey: .development) ?? 0
        process = try c.decodeIfPresent(String.self, forKey: .process) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(film, forKey: .film)
        try c.encode(filter, forKey: .filter)
        if light != "daylight" { try c.encode(light, forKey: .light) }
        if developer != "standard" { try c.encode(developer, forKey: .developer) }
        if development != 0 { try c.encode(development, forKey: .development) }
        if !process.isEmpty { try c.encode(process, forKey: .process) }
    }
}

/// Grain (Tonalité's `Grain`, crates/color/src/params.rs; DESIGN.md §7, "Grain"): the exposure each spot of the
/// negative got, made to flicker by its grains (`GrainNoise`), sized on a 35 mm frame so it keeps its share of the
/// picture at any size.
public struct Grain: Codable, Sendable, Hashable {
    /// 0–100: at 100, a grain's exposure varies by `stops` (one standard deviation) in the densest parts.
    public var amount: Double = 40
    /// 0–100: the grain's size on a 35 mm frame (`microns`), 5 µm to 40 µm.
    public var size: Double = 50
    /// In colour film rendering, a grain of its own in each dye layer (Tonalité's film module).
    public var layered = false

    /// Amount 100's standard deviation, in stops (`GRAIN_STOPS`).
    public static let stops = 0.6
    /// A 35 mm frame's long edge, in µm (`FRAME_MICRONS`).
    public static let frameMicrons = 36_000.0

    enum CodingKeys: String, CodingKey { case amount, size, layered }

    public init(amount: Double = 40, size: Double = 50) {
        self.amount = amount
        self.size = size
    }

    /// The grain's size on a 35 mm frame, in µm: 5 at size 0, doubling every third of the slider to 40.
    public static func microns(size: Double) -> Double { 5 * pow(8, clamp(size, 0, 100) / 100) }
    public var microns: Double { Self.microns(size: size) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 40
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 50
        layered = try c.decodeIfPresent(Bool.self, forKey: .layered) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(amount, forKey: .amount)
        try c.encode(size, forKey: .size)
        if layered { try c.encode(layered, forKey: .layered) }
    }
}

/// Film rendering (Tonalité's `Film`, crates/color/src/params.rs): each of red, green and blue through the base
/// curve on its own, as a colour film's three emulsion layers each have their own characteristic curve, instead of
/// one curve on luminance with the hue held. Highlights fade toward white and midtones gain colour, as on film.
/// Before the curves, each layer's development holds its neighbours back (interlayer effects, from the inhibitors
/// couplers release), modelled as a spread in log exposure away from the pixel's mean: more separation, more
/// colour, greys untouched. And halation: light that crossed the emulsion, reflected off the back of the film base
/// and exposed the red-sensitive bottom layer again, a red glow around bright things. A RAW only: a developed file
/// was already rendered by whatever wrote it. Tonalité's colour stocks (a reversal film's datasheet, rendered
/// spectrally) are not here yet (docs/PORT.md).
public struct Film: Codable, Sendable, Hashable {
    /// 0–100: how far from the neutral rendering toward film's.
    public var amount: Double = 100
    /// 0–100: interlayer effects, at 100 a spread of `interlayerSpread` in log exposure.
    public var interlayer: Double = 45
    /// 0–100: halation. 100 is a film with no anti-halation backing (`halationMax`); 0, and absent, is none.
    public var halation: Double = 0
    /// A colour reversal stock of the server's, by id (the server's `Film.stock`), rendered spectrally from its model
    /// and profile (`SlideStock`, Slide.swift) in place of the per-channel curves; empty (the default, left out) is
    /// the approximation. Interlayer and halation have no part in a stock's chain.
    public var stock: String = ""
    /// What lit the scene, as `Monochrome.light` names it; only read with a `stock`. Daylight, the default, is left
    /// out.
    public var light: String = "daylight"

    /// Interlayer 100 → each channel moves this far again from the mean of the three, in log exposure
    /// (`FILM_INTERLAYER`).
    public static let interlayerSpread = 0.6
    /// Halation 100: the share of the red layer's exposure reflected back into it, as off a film base with no
    /// anti-halation backing, where a backed film keeps it near 1 % (`HALATION_MAX`).
    public static let halationMax = 0.15
    /// How far halation spreads: a Gaussian of this standard deviation in mm on a 36 mm frame, most of its weight
    /// within the ring about 0.24 mm out that light reflected off a 0.13 mm base at the critical angle lands in
    /// (`HALATION_MM`).
    public static let halationMM = 0.12
    /// The share of the halo that exposes the green layer too: the reflected light is mostly red
    /// (`HALATION_GREEN`).
    public static let halationGreen = 0.15

    enum CodingKeys: String, CodingKey { case amount, interlayer, halation, stock, light }

    public init(amount: Double = 100, interlayer: Double = 45, halation: Double = 0, stock: String = "",
                light: String = "daylight") {
        self.amount = amount
        self.interlayer = interlayer
        self.halation = halation
        self.stock = stock
        self.light = light
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 100
        interlayer = try c.decodeIfPresent(Double.self, forKey: .interlayer) ?? 45
        halation = try c.decodeIfPresent(Double.self, forKey: .halation) ?? 0
        stock = try c.decodeIfPresent(String.self, forKey: .stock) ?? ""
        light = try c.decodeIfPresent(String.self, forKey: .light) ?? "daylight"
    }

    /// Halation, a stock and a light other than daylight are left out until they are set, as the server leaves them
    /// out.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(amount, forKey: .amount)
        try c.encode(interlayer, forKey: .interlayer)
        if halation != 0 { try c.encode(halation, forKey: .halation) }
        if !stock.isEmpty { try c.encode(stock, forKey: .stock) }
        if light != "daylight" { try c.encode(light, forKey: .light) }
    }
}

/// A point of the tone curve, both coordinates display-encoded, 0…1.
public struct CurvePoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static let identity = [CurvePoint(0, 0), CurvePoint(1, 1)]
}

/// One band of the mixer, −100…100 each: hue turned up to 30°, chroma ×(1 + s / 100), lightness ±0.15.
public struct MixerBand: Codable, Sendable, Hashable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public var isZero: Bool { hue == 0 && saturation == 0 && luminance == 0 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        luminance = try c.decodeIfPresent(Double.self, forKey: .luminance) ?? 0
    }
}

/// The colour mixer's eight bands, in hue order.
public struct Mixer: Codable, Sendable, Hashable {
    public static let bandNames = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
    public var bands = [MixerBand](repeating: MixerBand(), count: 8)

    public init() {}

    public var isZero: Bool { bands.allSatisfy(\.isZero) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try c.decodeIfPresent([MixerBand].self, forKey: .bands) ?? []
        bands = (0..<8).map { $0 < stored.count ? stored[$0] : MixerBand() }
    }
}

/// Primaries, −100…100 each (Tonalité's `Primaries`, crates/color/src/params.rs): a primary's hue turned up to
/// `hueDegrees` either way, its strength scaled from ×(1 − `strength`) to ×(1 + `strength`). White stays white.
public struct Primaries: Codable, Sendable, Hashable {
    public static let hueDegrees = 20.0
    public static let strength = 0.5

    public var redHue: Double = 0
    public var redSaturation: Double = 0
    public var greenHue: Double = 0
    public var greenSaturation: Double = 0
    public var blueHue: Double = 0
    public var blueSaturation: Double = 0

    public init(
        redHue: Double = 0, redSaturation: Double = 0, greenHue: Double = 0, greenSaturation: Double = 0,
        blueHue: Double = 0, blueSaturation: Double = 0
    ) {
        (self.redHue, self.redSaturation, self.greenHue) = (redHue, redSaturation, greenHue)
        (self.greenSaturation, self.blueHue, self.blueSaturation) = (greenSaturation, blueHue, blueSaturation)
    }

    public var isZero: Bool {
        redHue == 0 && redSaturation == 0 && greenHue == 0 && greenSaturation == 0 && blueHue == 0 && blueSaturation == 0
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        redHue = try c.decodeIfPresent(Double.self, forKey: .redHue) ?? 0
        redSaturation = try c.decodeIfPresent(Double.self, forKey: .redSaturation) ?? 0
        greenHue = try c.decodeIfPresent(Double.self, forKey: .greenHue) ?? 0
        greenSaturation = try c.decodeIfPresent(Double.self, forKey: .greenSaturation) ?? 0
        blueHue = try c.decodeIfPresent(Double.self, forKey: .blueHue) ?? 0
        blueSaturation = try c.decodeIfPresent(Double.self, forKey: .blueSaturation) ?? 0
    }
}

/// One colour-grading wheel: a push toward `hue` (degrees) of `saturation` (0–100), and a lightness shift (±100).
public struct GradeWheel: Codable, Sendable, Hashable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        luminance = try c.decodeIfPresent(Double.self, forKey: .luminance) ?? 0
    }
}

/// Colour grading: three wheels by tonal range and one for everything, after the tones (Tonalité's `ColorGrading`).
public struct ColorGrading: Codable, Sendable, Hashable {
    public var shadows = GradeWheel()
    public var midtones = GradeWheel()
    public var highlights = GradeWheel()
    public var global = GradeWheel()
    /// 0–100: how far the ranges overlap.
    public var blending: Double = 50
    /// −100…100: where shadows give way to highlights.
    public var balance: Double = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shadows = try c.decodeIfPresent(GradeWheel.self, forKey: .shadows) ?? GradeWheel()
        midtones = try c.decodeIfPresent(GradeWheel.self, forKey: .midtones) ?? GradeWheel()
        highlights = try c.decodeIfPresent(GradeWheel.self, forKey: .highlights) ?? GradeWheel()
        global = try c.decodeIfPresent(GradeWheel.self, forKey: .global) ?? GradeWheel()
        blending = try c.decodeIfPresent(Double.self, forKey: .blending) ?? 50
        balance = try c.decodeIfPresent(Double.self, forKey: .balance) ?? 0
    }
}

public enum RecipeError: Error, CustomStringConvertible {
    case unknownProcess(Int)

    public var description: String {
        switch self {
        case .unknownProcess(let p): "This edit was made by a newer version of Tonalité (process \(p))."
        }
    }
}
