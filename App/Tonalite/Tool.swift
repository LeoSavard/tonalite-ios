// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor's tools as data, named, grouped and scaled as in Tonalité's editor (tonality-editor,
// web/src/lib/editor/catalog.ts and lib/ui/sections): groups in the tool strip, tools as tabs in a group, sliders in a
// tool. The recipe stores what the sliders show (Tonalité's units), so a slider reads and writes it directly. Only what
// the develop step can do yet is listed; the other groups come with their milestones.

import ColorScience
import Develop
import SwiftUI

/// One entry of the tool strip, in the order a photo is usually worked on (Tonalité's).
enum ToolGroup: String, CaseIterable, Identifiable {
    case crop, rendering, light, colour, effects, detail, lens, masks, history

    var id: Self { self }

    /// The tool last chosen in it while the app runs, which choosing the group opens (the web's 5980102: "groups open
    /// on their tool"; the web keeps it per device, the phone until the app is closed, so each launch starts as the
    /// tests know it); its first until one is chosen.
    @MainActor var lastTool: Tool {
        get { Self.last[self] ?? tools[0] }
        nonmutating set { if tools.contains(newValue) { Self.last[self] = newValue } }
    }
    @MainActor private static var last: [ToolGroup: Tool] = [:]

    /// The tool the group opens on: the last chosen in it, or, on a film's frame, the first of those a film has.
    @MainActor func opens(onFilm: Bool) -> Tool {
        let offered = tools(onFilm: onFilm)
        return offered.contains(lastTool) ? lastTool : offered.first ?? tools[0]
    }

    var label: String {
        switch self {
        case .crop: "Crop"
        case .rendering: "Rendering"
        case .light: "Light"
        case .colour: "Colour"
        case .effects: "Effects"
        case .detail: "Detail"
        case .lens: "Lens"
        case .masks: "Masks"
        case .history: "History"
        }
    }

    var symbol: String {
        switch self {
        case .crop: "crop"
        case .rendering: "square.grid.3x3.topleft.filled"
        case .light: "sun.max"
        case .colour: "circle.hexagongrid"
        case .effects: "sparkle"
        case .detail: "aqi.medium"
        case .lens: "camera.aperture"
        case .masks: "circle.lefthalf.filled"
        case .history: "clock.arrow.circlepath"
        }
    }

    /// What the group offers on a photo, or on a film's frame being graded.
    func tools(onFilm: Bool) -> [Tool] { onFilm ? tools.filter(\.onFilm) : tools }

    var tools: [Tool] {
        switch self {
        case .crop: [.crop]
        case .rendering: [.rendering]
        case .light: [.light, .presence, .curve]
        case .colour: [.whiteBalance, .mixer, .grading, .lut]
        case .effects: [.film, .depth, .channels]
        case .detail: [.detail, .retouch]
        case .lens: [.lens]
        case .masks: [.masks]
        case .history: [.history]
        }
    }
}

/// One tool: a tab of its group.
enum Tool: String, CaseIterable, Identifiable {
    case crop, rendering, light, presence, curve, whiteBalance, mixer, grading, lut, film, depth, channels, detail, retouch, lens, masks, history

    var id: Self { self }

    /// As Tonalité's phone tabs name them (its tools' `short`); the film tool is "B&W and film", as Tonalité names it
    /// with its film module (`FILM_LABEL`).
    var label: String {
        switch self {
        case .crop: "Crop and straighten"
        case .rendering: "Tone rendering"
        case .light: "Light"
        case .presence: "Texture, Clarity, Dehaze"
        case .curve: "Curve"
        case .whiteBalance: "White balance"
        case .mixer: "Mixer"
        case .grading: "Grading"
        case .lut: "LUT"
        case .film: "B&W and film"
        case .depth: "Depth"
        case .channels: "Channels"
        case .detail: "Sharpening and noise"
        case .retouch: "Retouch"
        case .lens: "Lens"
        case .masks: "Masks"
        case .history: "History"
        }
    }

    /// Whether a film's grade draws what it sets, on every frame of the film (Export's EditPasses.swift): one that does not is not
    /// offered while a film's frame is graded (the owner, 2026-12-29: "The editor allows all the tools that a photo editor
    /// features […] Obviously, many of those do not work"). Depth reads the map of one photo. So do the masks from models and the
    /// lens's profile, which Masks and Lens leave out by themselves: a film's frame has none (`EditorModel.askModelMasks`).
    var onFilm: Bool { self != .depth }

    var group: ToolGroup { ToolGroup.allCases.first { $0.tools.contains(self) }! }

    /// A tool that is only sliders: its sliders. The others draw their own panel (ToolPanels.swift).
    func sliders(developed: Bool) -> [Adjustment] {
        switch self {
        case .light: [.exposure(developed: developed), .contrast, .highlights, .shadows, .whites, .blacks]
        case .presence: [.texture, .clarity, .dehaze]
        case .whiteBalance: [.temperature, .tint]
        case .detail: [.sharpenAmount, .sharpenRadius, .denoiseLuminance, .denoiseChroma]
        default: []
        }
    }
}

/// One slider: its scale on screen, and how it reads and writes the recipe.
struct Adjustment: Identifiable {
    let id: String
    let label: String
    /// What VoiceOver says, where the label leans on what is drawn beside it ("Luminance" under a wheel's name).
    var spoken: String?
    var range: ClosedRange<Double> = -100...100
    var step = 1.0
    var bipolar = true
    /// Drawn on the track instead of its plain fill (white balance).
    var gradient: [Color]?
    var format: (Double) -> String = { signed($0, decimals: 0) }
    /// Where the detent is, and what a double tap goes back to.
    var defaultValue: (_ asShot: WhiteBalance) -> Double = { _ in 0 }
    let get: (_ recipe: EditRecipe, _ asShot: WhiteBalance) -> Double
    let set: (_ value: Double, _ recipe: inout EditRecipe, _ asShot: WhiteBalance) -> Void

    /// The glossary entry its ⓘ opens, as the web's slider of the same id names it (`term`).
    var term: String? { Self.terms[id] }

    /// The web's sliders' `term`s, by the slider's id.
    static let terms: [String: String] = [
        "exposure": "exposure", "contrast": "contrast", "highlights": "highlights-shadows", "whites": "whites-blacks",
        "texture": "texture", "clarity": "clarity", "dehaze": "dehaze", "gamut-map": "gamut-mapping",
        "sharpen-amount": "sharpening", "denoise-luminance": "noise-reduction",
        "lens-distortion": "lens-distortion", "lens-ca": "chromatic-aberration", "lens-vignetting": "vignetting",
        "saturation": "hue-chroma-luminance", "vibrance": "vibrance", "grade-blending": "colour-grading",
        "film-amount": "characteristic-curve", "film-interlayer": "interlayer-effects", "film-halation": "halation",
        "mono-development": "developer", "grain-amount": "grain", "temperature": "white-balance",
        "red-hue": "primaries", "red-strength": "primaries", "green-hue": "primaries", "green-strength": "primaries",
        "blue-hue": "primaries", "blue-strength": "primaries",
    ]

    /// A slider straight onto one of the recipe's numbers.
    init(
        _ id: String, _ label: String, _ path: WritableKeyPath<EditRecipe, Double>,
        range: ClosedRange<Double> = -100...100, step: Double = 1, bipolar: Bool = true, defaultValue: Double = 0,
        format: @escaping (Double) -> String = { signed($0, decimals: 0) }
    ) {
        self.id = id
        self.label = label
        self.range = range
        self.step = step
        self.bipolar = bipolar
        self.format = format
        self.defaultValue = { _ in defaultValue }
        get = { r, _ in r[keyPath: path] }
        set = { v, r, _ in r[keyPath: path] = v }
    }

    init(
        id: String, label: String, range: ClosedRange<Double>, step: Double, bipolar: Bool, gradient: [Color]?,
        format: @escaping (Double) -> String, defaultValue: @escaping (WhiteBalance) -> Double,
        get: @escaping (EditRecipe, WhiteBalance) -> Double, set: @escaping (Double, inout EditRecipe, WhiteBalance) -> Void
    ) {
        self.id = id
        self.label = label
        self.range = range
        self.step = step
        self.bipolar = bipolar
        self.gradient = gradient
        self.format = format
        self.defaultValue = defaultValue
        self.get = get
        self.set = set
    }

    func isDefault(_ recipe: EditRecipe, asShot: WhiteBalance) -> Bool {
        abs(get(recipe, asShot) - defaultValue(asShot)) < step / 2
    }

    // MARK: Light

    /// A developed file has no headroom past white to recover: ±2 EV is already most of what it holds.
    static func exposure(developed: Bool) -> Adjustment {
        Adjustment("exposure", "Exposure", \.exposure, range: developed ? -2...2 : -5...5, step: 0.01) {
            "\(signed($0, decimals: 2)) EV"
        }
    }

    static var contrast: Adjustment { Adjustment("contrast", "Contrast", \.contrast, range: -70...100) }
    static var highlights: Adjustment { Adjustment("highlights", "Highlights", \.highlights) }
    static var shadows: Adjustment { Adjustment("shadows", "Shadows", \.shadows) }
    static var whites: Adjustment { Adjustment("whites", "Whites", \.whites) }
    static var blacks: Adjustment { Adjustment("blacks", "Blacks", \.blacks) }

    // MARK: Rendering

    static var gamutMap: Adjustment { Adjustment(
        "gamut-map", "Out-of-gamut colour", \.gamutMap, range: 0...100, bipolar: false, defaultValue: 0
    ) { $0 < 0.5 ? "Clip" : "\(Int($0.rounded()))" } }

    // MARK: Texture, Clarity, Dehaze

    /// One of Presence's numbers; all three back at 0 leaves no `presence` in the recipe at all, as the web's section
    /// (web/src/lib/ui/sections/PresenceSection.svelte).
    static func presence(_ id: String, _ label: String, _ field: WritableKeyPath<Presence, Double>) -> Adjustment {
        Adjustment(
            id: id, label: label, range: -100...100, step: 1, bipolar: true, gradient: nil,
            format: { signed($0, decimals: 0) }, defaultValue: { _ in 0 },
            get: { r, _ in (r.presence ?? Presence())[keyPath: field] },
            set: { v, r, _ in
                var p = r.presence ?? Presence()
                p[keyPath: field] = v
                r.presence = p.isZero ? nil : p
            })
    }
    static var texture: Adjustment { presence("texture", "Texture", \.texture) }
    static var clarity: Adjustment { presence("clarity", "Clarity", \.clarity) }
    static var dehaze: Adjustment { presence("dehaze", "Dehaze", \.dehaze) }

    // MARK: Sharpening and noise

    /// One of Detail's numbers; nothing asked for leaves no `detail` in the recipe at all, as the web's section
    /// (web/src/lib/ui/sections/DetailSection.svelte).
    static func detail(
        _ id: String, _ label: String, _ field: WritableKeyPath<Detail, Double>, range: ClosedRange<Double> = 0...100,
        step: Double = 1, defaultValue: Double = 0, format: @escaping (Double) -> String = { "\(Int($0.rounded()))" }
    ) -> Adjustment {
        Adjustment(
            id: id, label: label, range: range, step: step, bipolar: false, gradient: nil,
            format: format, defaultValue: { _ in defaultValue },
            get: { r, _ in (r.detail ?? Detail())[keyPath: field] },
            set: { v, r, _ in
                var d = r.detail ?? Detail()
                d[keyPath: field] = v
                // Dropped only when every value is the default: a radius chosen before any sharpening does nothing
                // yet (`isNoop`), but it is the person's, and its slider has to move and keep it.
                r.detail = d == Detail() ? nil : d
            })
    }
    static var sharpenAmount: Adjustment { detail("sharpen-amount", "Sharpening", \.sharpenAmount) }
    static var sharpenRadius: Adjustment {
        detail("sharpen-radius", "Sharpening radius", \.sharpenRadius, range: 0.5...2, step: 0.1, defaultValue: 1) {
            String(format: "%.1f px", $0)
        }
    }
    static var denoiseLuminance: Adjustment { detail("denoise-luminance", "Noise reduction", \.denoiseLuminance) }
    static var denoiseChroma: Adjustment { detail("denoise-chroma", "Colour noise reduction", \.denoiseChroma) }

    // MARK: Lens

    /// One of the lens correction's strengths, 0…200 % of the profile's correction; shown while the correction is
    /// on, so the recipe's `lens` is there to write (web/src/lib/ui/sections/LensSection.svelte).
    static func lens(_ id: String, _ label: String, _ field: WritableKeyPath<Lens, Double>) -> Adjustment {
        Adjustment(
            id: id, label: label, range: 0...200, step: 1, bipolar: false, gradient: nil,
            format: { "\(Int($0.rounded())) %" }, defaultValue: { _ in 100 },
            get: { r, _ in (r.lens ?? Lens())[keyPath: field] },
            set: { v, r, _ in r.lens?[keyPath: field] = v })
    }
    static var lensDistortion: Adjustment { lens("lens-distortion", "Distortion", \.distortion) }
    static var lensChromatic: Adjustment { lens("lens-ca", "Chromatic aberration", \.lateralCa) }
    static var lensVignetting: Adjustment { lens("lens-vignetting", "Vignetting", \.vignetting) }

    /// One of Defringe's numbers; both amounts at 0 leave no `defringe` in the recipe, as the web leaves it.
    static func defringe(
        _ id: String, _ label: String, _ field: WritableKeyPath<Defringe, Double>, range: ClosedRange<Double> = 0...100,
        defaultValue: Double = 0, format: @escaping (Double) -> String = { "\(Int($0.rounded()))" }
    ) -> Adjustment {
        Adjustment(
            id: id, label: label, range: range, step: 1, bipolar: false, gradient: nil,
            format: format, defaultValue: { _ in defaultValue },
            get: { r, _ in (r.defringe ?? Defringe())[keyPath: field] },
            set: { v, r, _ in
                var d = r.defringe ?? Defringe()
                d[keyPath: field] = v
                r.defringe = d.isZero ? nil : d
            })
    }
    static var defringePurple: Adjustment { defringe("defringe-purple", "Purple", \.purple) }
    static var defringeGreen: Adjustment { defringe("defringe-green", "Green", \.green) }
    static func defringeHue(_ id: String, _ label: String, _ field: WritableKeyPath<Defringe, Double>, defaultValue: Double) -> Adjustment {
        defringe(id, label, field, range: 0...360, defaultValue: defaultValue) { "\(Int($0.rounded()))°" }
    }

    // MARK: Colour

    static var saturation: Adjustment { Adjustment("saturation", "Saturation", \.saturation) }
    static var vibrance: Adjustment { Adjustment("vibrance", "Vibrance", \.vibrance) }

    static func band(_ index: Int, _ field: WritableKeyPath<MixerBand, Double>, name: String) -> Adjustment {
        let base: WritableKeyPath<EditRecipe, MixerBand> = \.mixer.bands[index]
        let fieldName = field == \.hue ? "hue" : field == \.saturation ? "saturation" : "luminance"
        return Adjustment(
            "mix-\(index)-\(fieldName)", "\(name) \(fieldName)", base.appending(path: field))
    }

    /// One of the six Primaries sliders (web/src/lib/ui/sections/ColorSection.svelte); all six back at 0 leaves no
    /// `primaries` in the recipe, as the web's.
    static func primary(_ id: String, _ label: String, _ field: WritableKeyPath<Primaries, Double>) -> Adjustment {
        Adjustment(
            id: id, label: label, range: -100...100, step: 1, bipolar: true, gradient: nil,
            format: { signed($0, decimals: 0) }, defaultValue: { _ in 0 },
            get: { r, _ in (r.primaries ?? Primaries())[keyPath: field] },
            set: { v, r, _ in
                var p = r.primaries ?? Primaries()
                p[keyPath: field] = v
                r.primaries = p.isZero ? nil : p
            })
    }
    static var primaries: [Adjustment] { [
        primary("red-hue", "Red hue", \.redHue), primary("red-strength", "Red strength", \.redSaturation),
        primary("green-hue", "Green hue", \.greenHue), primary("green-strength", "Green strength", \.greenSaturation),
        primary("blue-hue", "Blue hue", \.blueHue), primary("blue-strength", "Blue strength", \.blueSaturation),
    ] }

    static func gradeLuminance(_ wheel: WritableKeyPath<ColorGrading, GradeWheel>, name: String) -> Adjustment {
        let base: WritableKeyPath<EditRecipe, ColorGrading> = \.grading
        var a = Adjustment("grade-\(name)-luminance", "Luminance", base.appending(path: wheel.appending(path: \.luminance)))
        a.spoken = "\(name) luminance"
        return a
    }

    static var blending: Adjustment { Adjustment(
        "grade-blending", "Blending", \.grading.blending, range: 0...100, bipolar: false, defaultValue: 50
    ) { "\(Int($0.rounded()))" } }
    static var balance: Adjustment { Adjustment("grade-balance", "Balance", \.grading.balance) }

    // MARK: Film

    static var filmAmount: Adjustment { film("film-amount", "Amount", \.amount, defaultValue: 100) { "\(Int($0.rounded())) %" } }
    static var filmInterlayer: Adjustment {
        film("film-interlayer", "Interlayer effects", \.interlayer, defaultValue: 45) { "\(Int($0.rounded()))" }
    }
    static var filmHalation: Adjustment {
        film("film-halation", "Halation", \.halation, defaultValue: 0) { "\(Int($0.rounded()))" }
    }

    /// One of film rendering's numbers, shown while the edit has it (`EditRecipe.film`).
    private static func film(
        _ id: String, _ label: String, _ field: WritableKeyPath<Film, Double>, defaultValue: Double,
        format: @escaping (Double) -> String
    ) -> Adjustment {
        Adjustment(
            id: id, label: label, range: 0...100, step: 1, bipolar: false, gradient: nil, format: format,
            defaultValue: { _ in defaultValue },
            get: { r, _ in r.film?[keyPath: field] ?? defaultValue },
            set: { v, r, _ in r.film?[keyPath: field] = v })
    }

    // MARK: Black and white, and grain

    /// Development, N−2 … N+2 in half steps (Tonalité's `mono-development`), shown while the edit is black and white.
    static var development: Adjustment {
        Adjustment(
            id: "mono-development", label: "Development", range: -2...2, step: 0.5, bipolar: true, gradient: nil,
            format: { v in
                v == 0 ? "N (normal)" : "N\(v > 0 ? "+" : "−")\(abs(v).formatted(.number.precision(.fractionLength(1))))"
            },
            defaultValue: { _ in 0 },
            get: { r, _ in r.monochrome?.development ?? 0 },
            set: { v, r, _ in r.monochrome?.development = v })
    }

    static var grainAmount: Adjustment { grain("grain-amount", "Amount", spoken: "Grain amount", \.amount, default: 0) {
        "\(Int($0.rounded()))"
    } }
    static var grainSize: Adjustment { grain("grain-size", "Size", spoken: "Grain size", \.size, default: 50) {
        "\(Int(Grain.microns(size: $0).rounded())) µm"
    } }

    /// Grain's numbers (Tonalité's `setGrain`): kept while its size is set even at amount 0, so the size isn't lost on
    /// the way back up; none at amount 0 and size 50.
    private static func grain(
        _ id: String, _ label: String, spoken: String, _ field: WritableKeyPath<Grain, Double>, default d: Double,
        format: @escaping (Double) -> String
    ) -> Adjustment {
        var a = Adjustment(
            id: id, label: label, range: 0...100, step: 1, bipolar: false, gradient: nil, format: format,
            defaultValue: { _ in d },
            get: { r, _ in r.grain?[keyPath: field] ?? d },
            set: { v, r, _ in
                var g = r.grain ?? Grain(amount: 0, size: 50)
                g[keyPath: field] = v
                r.grain = g.amount == 0 && g.size == 50 && !g.layered ? nil : g
            })
        a.spoken = spoken
        return a
    }

    // MARK: White balance

    static var temperature: Adjustment { whiteBalance(
        "temperature", "Temperature", range: 2000...12000, step: 10,
        gradient: [Color(hex: 0x5F7FB6), Color(hex: 0x9AA0A6), Color(hex: 0xC9A15F)],
        format: { "\(Int($0.rounded())) K" }, field: \.temperature) }
    static var tint: Adjustment { whiteBalance(
        "tint", "Tint", range: -150...150, step: 1,
        gradient: [Color(hex: 0x6F9F6F), Color(hex: 0x9AA0A6), Color(hex: 0xB07AA6)],
        format: { signed($0, decimals: 0) }, field: \.tint) }

    /// The camera's white is the detent; back on both of its values is as shot: no white balance in the recipe.
    private static func whiteBalance(
        _ id: String, _ label: String, range: ClosedRange<Double>, step: Double, gradient: [Color],
        format: @escaping (Double) -> String, field: WritableKeyPath<WhiteBalance, Double>
    ) -> Adjustment {
        Adjustment(
            id: id, label: label, range: range, step: step, bipolar: field == \.tint, gradient: gradient,
            format: format, defaultValue: { $0[keyPath: field].rounded() },
            get: { r, asShot in
                r.whiteBalance?[keyPath: field] ?? asShot[keyPath: field].rounded()
            },
            set: { v, r, asShot in
                let camera = WhiteBalance(temperature: asShot.temperature.rounded(), tint: asShot.tint.rounded())
                var wb = r.whiteBalance ?? camera
                wb[keyPath: field] = v
                let atDefault = abs(wb.temperature - camera.temperature) < 0.5 && abs(wb.tint - camera.tint) < 0.5
                r.whiteBalance = atDefault ? nil : wb
            })
    }
}

/// The mixer's eight bands, as Tonalité names and shows them.
enum MixerBands {
    static let names = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    static var swatches: [Color] { [0xC0392B, 0xD9822B, 0xC9B52E, 0x3F9A4A, 0x2F9C9C, 0x3B62C4, 0x7B4BB8, 0xB8418F]
        .map { Color(hex: $0) } }
}

func signed(_ v: Double, decimals: Int) -> String {
    let r = v.rounded(toPlaces: decimals)
    let text = abs(r).formatted(.number.precision(.fractionLength(decimals)))
    // A minus sign, as typeset text has; a plus on positive values; zero bare.
    return r > 0 ? "+" + text : r < 0 ? "−" + text : text
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
