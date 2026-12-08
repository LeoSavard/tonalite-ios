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
    /// −100 to 100: colourfulness, ×(1 + s / 100) in OKLab.
    public var saturation: Double = 0
    /// −100 to 100: the muted colours more than the strong ones.
    public var vibrance: Double = 0
    public var mixer = Mixer()
    public var grading = ColorGrading()

    // MARK: Effects

    /// Colour film rendering, for a RAW (Tonalité's `Film`): `nil` is the neutral rendering.
    public var film: Film?

    /// 2 (2026-12-08): white balance in Tonalité's units, as the server reads them (`WhiteBalance`), held on green as
    /// the server balances. A process 1 recipe's white is read in its own units and kept: `init(from:)` converts it.
    public static let currentProcess = 2
    public static let processes = 1...2

    public init() {}

    /// Whether it changes nothing.
    public var isDefault: Bool { self == EditRecipe() }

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
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? d.exposure
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? d.contrast
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? d.highlights
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? d.shadows
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? d.whites
        blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? d.blacks
        curve = try c.decodeIfPresent([CurvePoint].self, forKey: .curve) ?? d.curve
        cameraToneMap = try c.decodeIfPresent(Bool.self, forKey: .cameraToneMap) ?? d.cameraToneMap
        perChannel = try c.decodeIfPresent(Double.self, forKey: .perChannel) ?? d.perChannel
        toWhite = try c.decodeIfPresent(Double.self, forKey: .toWhite) ?? d.toWhite
        // Every recipe stored so far names it; one that doesn't was made when a new photo started at 100.
        gamutMap = try c.decodeIfPresent(Double.self, forKey: .gamutMap) ?? 100
        whiteBalance = try c.decodeIfPresent(WhiteBalance.self, forKey: .whiteBalance)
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
        grading = try c.decodeIfPresent(ColorGrading.self, forKey: .grading) ?? d.grading
        film = try c.decodeIfPresent(Film.self, forKey: .film)
    }
}

/// Film rendering (Tonalité's `Film`, crates/color/src/params.rs): each of red, green and blue through the base
/// curve on its own, as a colour film's three emulsion layers each have their own characteristic curve, instead of
/// one curve on luminance with the hue held. Highlights fade toward white and midtones gain colour, as on film.
/// Before the curves, each layer's development holds its neighbours back (interlayer effects, from the inhibitors
/// couplers release), modelled as a spread in log exposure away from the pixel's mean: more separation, more
/// colour, greys untouched. A RAW only: a developed file was already rendered by whatever wrote it. Tonalité's
/// stocks (a film's datasheet, rendered spectrally) and halation are not here yet (docs/PORT.md).
public struct Film: Codable, Sendable, Hashable {
    /// 0–100: how far from the neutral rendering toward film's.
    public var amount: Double = 100
    /// 0–100: interlayer effects, at 100 a spread of `interlayerSpread` in log exposure.
    public var interlayer: Double = 45

    /// Interlayer 100 → each channel moves this far again from the mean of the three, in log exposure
    /// (`FILM_INTERLAYER`).
    public static let interlayerSpread = 0.6

    public init(amount: Double = 100, interlayer: Double = 45) {
        self.amount = amount
        self.interlayer = interlayer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 100
        interlayer = try c.decodeIfPresent(Double.self, forKey: .interlayer) ?? 45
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
