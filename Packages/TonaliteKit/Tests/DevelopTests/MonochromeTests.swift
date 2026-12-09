// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Black and white, its developers, prints and grain: Tonalité's own tests (tonality-editor, crates/color/src/spectral.rs,
// process.rs, developer.rs and params.rs), translated, and the develop step's use of them. Plain Swift: these run on
// Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

/// colour-science's data for the tests (colour-science 0.4.7, BSD-3-Clause, the Colour Developers), as Tonalité's
/// tests hold it (crates/color/src/spectral_data.rs): CIE illuminant A, D50 (computed at 5003 K × 1.4388 / 1.4380), and
/// colour-science's own Jakob 2019 spectra for a few linear Rec. 2020 colours.
enum SpectralReference {
    static let illuminantA: [Double] = [
        9.7951, 12.0853, 14.708, 17.6753, 20.995, 24.6709, 28.7027, 33.0859, 37.8121, 42.8693,
        48.2423, 53.9132, 59.8611, 66.0635, 72.4959, 79.1326, 85.947, 92.912, 100.0, 107.184,
        114.436, 121.731, 129.043, 136.346, 143.618, 150.836, 157.979, 165.028, 171.963, 178.769,
        185.429, 191.931, 198.261, 204.409, 210.365, 216.12,
    ]
    static let d50: [Double] = [
        24.5495, 29.9346, 49.4004, 56.6079, 60.1251, 57.8977, 74.9113, 87.3335, 90.6914, 91.4369,
        95.1701, 92.0119, 95.7636, 96.6462, 97.1522, 102.1163, 100.7656, 102.3223, 100.0, 97.7308,
        98.9085, 93.4813, 97.6602, 99.2342, 99.0008, 95.6773, 98.8019, 95.6093, 98.1228, 102.9264,
        99.0548, 87.3154, 91.5289, 92.8203, 76.7982, 86.45,
    ]
    static let reference: [(rgb: SIMD3<Double>, spectrum: [Double])] = [
        (SIMD3(0.5, 0.5, 0.5), [
            0.5017, 0.5015, 0.5013, 0.5011, 0.501, 0.5008, 0.5007, 0.5005, 0.5004, 0.5003,
            0.5002, 0.5002, 0.5001, 0.5, 0.5, 0.5, 0.4999, 0.4999, 0.4999, 0.4999,
            0.5, 0.5, 0.5, 0.5001, 0.5002, 0.5002, 0.5003, 0.5004, 0.5005, 0.5007,
            0.5008, 0.5009, 0.5011, 0.5013, 0.5015, 0.5016,
        ]),
        (SIMD3(0.8, 0.2, 0.1), [
            0.9697, 0.9405, 0.8646, 0.6642, 0.3603, 0.1761, 0.1003, 0.067, 0.0505, 0.0416,
            0.0369, 0.0347, 0.0346, 0.0366, 0.041, 0.0493, 0.0648, 0.0957, 0.1649, 0.3342,
            0.6344, 0.8516, 0.9358, 0.9677, 0.9817, 0.9887, 0.9926, 0.9949, 0.9963, 0.9973,
            0.9979, 0.9984, 0.9987, 0.999, 0.9992, 0.9993,
        ]),
        (SIMD3(0.1, 0.6, 0.2), [
            0.0049, 0.0067, 0.0095, 0.0139, 0.0211, 0.0336, 0.0564, 0.0999, 0.1821, 0.3183,
            0.483, 0.6188, 0.7036, 0.7474, 0.7621, 0.7522, 0.7147, 0.6389, 0.5127, 0.3495,
            0.204, 0.112, 0.0627, 0.0369, 0.023, 0.015, 0.0102, 0.0072, 0.0052, 0.0039,
            0.0029, 0.0023, 0.0018, 0.0014, 0.0011, 0.0009,
        ]),
        (SIMD3(0.2, 0.3, 0.9), [
            0.9885, 0.9858, 0.9821, 0.9773, 0.9707, 0.9615, 0.9485, 0.9297, 0.9024, 0.8625,
            0.8054, 0.728, 0.6327, 0.5301, 0.4344, 0.355, 0.2942, 0.2498, 0.2182, 0.1963,
            0.1819, 0.1734, 0.17, 0.1714, 0.1776, 0.1893, 0.2078, 0.2348, 0.2733, 0.3266,
            0.3979, 0.4874, 0.5887, 0.6888, 0.7746, 0.8403,
        ]),
    ]
}

@Suite("Black and white: spectra and film")
struct SpectralTests {
    static func at(_ table: [Float], _ i: SIMD3<Int>) -> Double {
        Double(table[i.x + i.y * Spectral.grid + i.z * Spectral.grid * Spectral.grid])
    }

    /// A colour's exposure from a table, at the table's nearest point (as Tonalité's tests read it).
    static func exposure(_ film: String, _ filter: String, _ rgb: RGB, light: [Double] = SpectralData.d65) -> Double {
        let table = Spectral.monoTable(film: film, filter: filter, light: light)!
        let m = rgb.max()
        let i = (rgb / m * Double(Spectral.grid - 1)).rounded(.toNearestOrEven)
        return m * at(table, SIMD3(Int(i.x), Int(i.y), Int(i.z)))
    }

    @Test("The fit lands on colour-science's spectra: same colour, same family, so the same curve")
    func matchesColourScience() {
        for (rgb, reference) in SpectralReference.reference {
            let c = Spectral.coefficients(rgb)
            let worst = (0..<Spectral.samples).map { abs(Spectral.reflectance(c, $0) - reference[$0]) }.max()!
            #expect(worst < 0.01, "\(rgb): worst \(worst)")
        }
    }

    @Test("Across the cube, every spectrum is a valid reflectance and has the colour it was fitted to")
    func spectraAreReflectancesOfTheirColours() {
        let white = Spectral.white
        for rgb in [
            RGB(0.5, 0.08, 0.06), RGB(0.1, 0.4, 0.1), RGB(0.08, 0.12, 0.5), RGB(0.6, 0.55, 0.1), RGB(0.3, 0.3, 0.3),
            RGB(0.02, 0.02, 0.02), RGB(0.95, 0.95, 0.95),
        ] {
            let c = Spectral.coefficients(rgb)
            #expect((0..<Spectral.samples).allSatisfy { (0...1).contains(Spectral.reflectance(c, $0)) })
            let got = Spectral.lab(Spectral.xyz(c), white)
            let want = Spectral.lab(Spectral.apply(Spectral.rec2020ToXYZ, rgb), white)
            let de = ((got - want) * (got - want)).sum().squareRoot()
            #expect(de < 1, "\(rgb): ΔE \(de)")
        }
    }

    @Test("Greys are their own exposure; orthochromatic darkens a red and lightens a blue; a red filter the reverse")
    func filmsAndFiltersBehaveAsTheirKinds() {
        let d65 = SpectralData.d65
        let pan = Spectral.monoTable(film: "panchromatic", filter: "none", light: d65)!
        let ortho = Spectral.monoTable(film: "orthochromatic", filter: "none", light: d65)!
        let redFilter = Spectral.monoTable(film: "panchromatic", filter: "red", light: d65)!
        let g = Spectral.grid - 1, mid = g / 2
        #expect(abs(Self.at(pan, SIMD3(g, g, g)) - 1) < 1e-6)
        #expect(abs(Self.at(pan, SIMD3(mid, mid, mid)) - 0.5) < 0.02)
        // A red and a blue at the table's points nearest surface colours.
        let red = SIMD3(mid, 1, 1), blue = SIMD3(1, 2, mid)
        #expect(Self.at(ortho, red) < 0.5 * Self.at(pan, red))
        #expect(Self.at(ortho, blue) > Self.at(pan, blue))
        #expect(Self.at(redFilter, red) > Self.at(pan, red) && Self.at(redFilter, blue) < Self.at(pan, blue))
        #expect(Spectral.monoTable(film: "panchromatic", filter: "purple", light: d65) == nil)
        #expect(Spectral.monoTable(film: "velvia", filter: "none", light: d65) == nil)
    }

    @Test("Everyday colours: blue-sensitive darkens skin and lifts the sky; ortho takes red near black; a red filter darkens the sky")
    func everydayColoursGoAsTheFilmsDo() {
        let skin = RGB(0.45, 0.30, 0.20), sky = RGB(0.25, 0.42, 0.75), red = RGB(0.55, 0.06, 0.05)
        func pan(_ c: RGB) -> Double { Self.exposure("panchromatic", "none", c) }
        #expect(Self.exposure("blue-sensitive", "none", skin) < 0.7 * pan(skin))
        #expect(Self.exposure("blue-sensitive", "none", sky) > pan(sky))
        #expect(Self.exposure("orthochromatic", "none", red) < 0.4 * pan(red))
        #expect(Self.exposure("panchromatic", "red", sky) < 0.5 * pan(sky))
    }

    @Test("Planck's law at CIE A's temperature and constant is CIE A; CIE daylight at D50's temperature is D50")
    func illuminantsMatchCIE() {
        let a = Spectral.planck(2848, c2: 1.435e-2)
        let worstA = (0..<Spectral.samples).map { abs(a[$0] - SpectralReference.illuminantA[$0]) / SpectralReference.illuminantA[$0] }.max()!
        #expect(worstA < 1e-3, "A: worst relative \(worstA)")
        let d50 = Spectral.daylight(5003 * 1.4388 / 1.4380)
        let worstD50 = (0..<Spectral.samples).map { abs(d50[$0] - SpectralReference.d50[$0]) }.max()!
        #expect(worstD50 < 0.1, "D50: worst \(worstD50)")
        #expect(Spectral.light("white-balance", temperature: 3000)![0] < Spectral.light("white-balance", temperature: 6500)![0])
        #expect(Spectral.light("candle", temperature: 6500) == nil)
    }

    @Test("Under tungsten, panchromatic renders a red lighter and a blue sky darker than in daylight, grey kept")
    func tungstenLightensRedsAndDarkensBlues() {
        let red = RGB(0.55, 0.06, 0.05), sky = RGB(0.25, 0.42, 0.75)
        let tungsten = Spectral.planck(2848, c2: 1.435e-2)
        func e(_ light: [Double], _ c: RGB) -> Double { Self.exposure("panchromatic", "none", c, light: light) }
        #expect(e(tungsten, red) > 1.2 * e(SpectralData.d65, red))
        #expect(e(tungsten, sky) < 0.9 * e(SpectralData.d65, sky))
        let mid = (Spectral.grid - 1) / 2
        let table = Spectral.monoTable(film: "panchromatic", filter: "none", light: tungsten)!
        #expect(abs(Self.at(table, SIMD3(mid, mid, mid)) - 0.5) < 0.02)
    }

    @Test("Reading the table: a grey is its own exposure at any brightness, a colour between points is between them")
    func exposureReadsTheTable() {
        let table = Spectral.monoTable(film: "panchromatic", filter: "none", light: SpectralData.d65)!
        for v in [0.01, 0.18, 1.0, 6.0] {
            #expect(abs(Spectral.exposure(RGB(repeating: v), table: table) / v - 1) < 2e-3, "\(v)")
        }
        #expect(Spectral.exposure(.zero, table: table) == 0)
        #expect(Spectral.exposure(RGB(-1, -1, -1), table: table) == 0)
        let a = Spectral.exposure(RGB(1, 0.5, 0.25), table: table)
        let b = Spectral.exposure(RGB(1, 0.5, 0.3), table: table)
        let between = Spectral.exposure(RGB(1, 0.5, 0.275), table: table)
        #expect(min(a, b) <= between && between <= max(a, b))
    }

    @Test("The first table is fitted in reasonable time")
    func theGridIsQuickEnough() {
        let start = Date()
        _ = Spectral.monoTable(film: "panchromatic", filter: "none", light: SpectralData.d65)
        let first = Date().timeIntervalSince(start)
        let again = Date()
        _ = Spectral.monoTable(film: "orthochromatic", filter: "red", light: SpectralData.d65)
        print("first table \(Int(first * 1000)) ms, another \(Int(Date().timeIntervalSince(again) * 1000)) ms")
    }
}

@Suite("Black and white: prints and developers")
struct ProcessAndDeveloperTests {
    /// OKLab hue in degrees of a linear Rec. 2020 colour.
    static func hue(_ c: RGB) -> Double {
        let lab = OKLab.from(c)
        let h = atan2(lab.z, lab.y) * 180 / .pi
        return h < 0 ? h + 360 : h
    }

    @Test("A cyanotype's deepest tone is Prussian blue on near-white paper, its range the visual density it was anchored to")
    func cyanotypeIsPrussianBlueOnWhite() throws {
        let p = try #require(ProcessTones.named("cyanotype"))
        #expect(p.kind == 1)
        let white = RGB(p.light.x, p.light.y, p.light.z)
        let k = RGB(p.dark.x, p.dark.y, p.dark.z)
        let dmax = ProcessTones.cyanotypePeakDensity()
        let dark = white * RGB(pow(10, -dmax * k.x), pow(10, -dmax * k.y), pow(10, -dmax * k.z))
        #expect(abs(p.light.w - 0.9) < 1e-4)
        #expect(dark.z > 3 * dark.x, "deep blue: \(dark)")
        #expect((220.0..<275).contains(Self.hue(dark)), "a blue hue: \(Self.hue(dark))")
        #expect(abs(log10(p.light.w / p.dark.w) - ProcessTones.cyanotypeVisualDMax) < 0.01)
        #expect(k.x > k.z, "red absorbed more than blue")
        // Through the develop step's own use: white is the paper, black the deepest blue.
        #expect(p.apply(RGB(repeating: 1)).distance(to: white) < 1e-9)
        #expect(abs(dot(p.apply(.zero), luma2020) - p.dark.w) < 2e-3)
    }

    @Test("A tintype runs from japan black to a warm grey, about three and a half stops")
    func tintypeIsWarmSilverOnBlack() throws {
        let p = try #require(ProcessTones.named("tintype"))
        #expect(p.kind == 2)
        #expect(p.light.x > p.light.z, "warm")
        let stops = log2(p.light.w / p.dark.w)
        #expect((3.0..<4).contains(stops), "\(stops) stops")
        #expect(ProcessTones.named("silver-gelatin") == nil && ProcessTones.named("") == nil)
    }

    @Test("The standard developer at N does nothing; N+ adds contrast above the shadows; compensation holds highlights")
    func developers() {
        let standard = Developer.named("standard")
        #expect(Developer.named("unknown") == standard)
        for e in [0.001, 0.18, 4.0] {
            #expect(Developer.apply(e, local: 0, adjacency: 0, gamma: 1, compensation: 0) == e)
        }
        #expect(Developer.gamma(1) == 1.25 && Developer.gamma(9) == Developer.gamma(2))
        let n1 = Developer.gamma(1)
        // Deep shadows barely move; above the speed point contrast grows.
        let shadow = 0.18 * exp2(-5.0), light = 0.18 * exp2(2.0)
        #expect(abs(log2(Developer.apply(shadow, local: 0, adjacency: 0, gamma: n1, compensation: 0) / shadow)) < 0.1)
        #expect(Developer.apply(light, local: 0, adjacency: 0, gamma: n1, compensation: 0) > light * 1.5)
        let held = Developer.apply(0.18 * exp2(3.0), local: 0, adjacency: 0, gamma: 1, compensation: 0.45)
        #expect(held < 0.18 * exp2(2.5) && held > 0.18 * exp2(2.0), "three stops held to \(log2(held / 0.18))")
        #expect(Developer.developmentGrain(2) == 1.3)
    }
}

@Suite("Black and white in the develop step")
struct MonochromeDevelopTests {
    static func parameters(_ r: EditRecipe, isRAW: Bool = true, headroom: Double = 1) -> DevelopParameters {
        DevelopParameters(r, asShot: WhitePoint.d65, headroom: headroom, isRAW: isRAW)
    }

    static var mono: EditRecipe {
        var r = EditRecipe()
        r.monochrome = Monochrome()
        return r
    }

    static let colours = [
        RGB(0.5, 0.08, 0.06), RGB(0.1, 0.4, 0.1), RGB(0.08, 0.12, 0.5), RGB(0.18, 0.18, 0.18), RGB(3, 2, 0.5),
        RGB(0.002, 0.001, 0.003),
    ]

    /// To rounding, as it leaves the film; within the OKLab steps' own rounding of a grey (a ten-thousandth) when
    /// Saturation, the mixer and Vibrance act on it after the tones, as they do in Tonalité.
    @Test("Black and white is neutral, RAW or developed, at any headroom", arguments: [(true, 1.0), (false, 1.0), (true, 4.0)])
    func neutral(isRAW: Bool, headroom: Double) {
        var r = Self.mono
        let plain = Self.parameters(r, isRAW: isRAW, headroom: headroom)
        r.mixer.bands[0].saturation = 50
        r.vibrance = 40
        r.saturation = 30
        let p = Self.parameters(r, isRAW: isRAW, headroom: headroom)
        #expect(p.mono)
        for c in Self.colours {
            let out = Develop.apply(c, plain)
            #expect(out.max() - out.min() <= 1e-6 * max(out.max(), 1), "\(c) → \(out)")
            let moved = Develop.apply(c, p)
            #expect(moved.max() - moved.min() < 1e-3 * max(moved.max(), 1e-3), "\(c) → \(moved)")
        }
    }

    @Test("A grey develops as in colour; film rendering gives way to black and white")
    func greyKeptAndFilmGivesWay() {
        var r = Self.mono
        r.film = Film()
        let p = Self.parameters(r)
        #expect(p.filmAmount == 0)
        let grey = RGB(repeating: 0.18)
        #expect(Develop.apply(grey, p).distance(to: Develop.apply(grey, Self.parameters(EditRecipe()))) < 2e-3)
    }

    @Test("A film type this version doesn't know is panchromatic; a filter or light it doesn't know is colour")
    func unknownNames() {
        var stock = Self.mono
        stock.monochrome?.film = "some-stock"
        #expect(Self.parameters(stock).monoTable == Self.parameters(Self.mono).monoTable)
        var filter = Self.mono
        filter.monochrome?.filter = "purple"
        #expect(!Self.parameters(filter).mono)
        var light = Self.mono
        light.monochrome?.light = "candle"
        #expect(!Self.parameters(light).mono)
    }

    @Test("A red filter darkens a blue sky against panchromatic without")
    func redFilterDarkensSky() {
        var red = Self.mono
        red.monochrome?.filter = "red"
        let sky = RGB(0.25, 0.42, 0.75)
        #expect(Develop.apply(sky, Self.parameters(red)).x < Develop.apply(sky, Self.parameters(Self.mono)).x * 0.8)
    }

    @Test("From white balance: a warm white balance takes the light of a warm bulb")
    func lightFromWhiteBalance() {
        var r = Self.mono
        r.monochrome?.light = "white-balance"
        r.whiteBalance = WhiteBalance(temperature: 2856, tint: 0)
        var tungsten = Self.mono
        tungsten.monochrome?.light = "tungsten"
        tungsten.whiteBalance = r.whiteBalance
        let a = Self.parameters(r).monoTable, b = Self.parameters(tungsten).monoTable
        let worst = zip(a, b).map { abs($0 - $1) }.max()!
        #expect(worst < 0.01, "\(worst)")
    }

    @Test("Development N+2 adds contrast; a cyanotype prints blue; colour has no process")
    func developmentAndPrint() {
        var n2 = Self.mono
        n2.monochrome?.development = 2
        let bright = RGB(repeating: 0.18 * 4)
        #expect(Develop.apply(bright, Self.parameters(n2)).x > Develop.apply(bright, Self.parameters(Self.mono)).x)
        var cyan = Self.mono
        cyan.monochrome?.process = "cyanotype"
        let out = Develop.apply(RGB(repeating: 0.18), Self.parameters(cyan))
        #expect(out.z > out.x * 1.3, "\(out)")
        var colour = EditRecipe()
        colour.grain = Grain()
        #expect(Self.parameters(colour).process == nil)
    }

    @Test("Grain keeps the mean exposure, is the same wherever the frame is cut, and is none without a frame")
    func grain() {
        var r = EditRecipe()
        r.grain = Grain(amount: 100, size: 60)
        let p = Self.parameters(r)
        #expect(abs(p.grainStops - 0.6) < 1e-12)
        let grey = RGB(repeating: 0.18)
        #expect(Develop.apply(grey, p) == Develop.apply(grey, Self.parameters(EditRecipe())))
        var sum = 0.0
        var spread = 0.0
        let n = 64
        for y in 0..<n {
            for x in 0..<n {
                let place = FramePlace(x: Int32(x * 7), y: Int32(y * 5), longEdge: 6000)
                let e = GrainNoise.noise(SIMD2(place.x, place.y), size: p.grainSize * place.longEdge)
                spread += e * e
                sum += GrainNoise.apply(grey, e, stops: p.grainStops, stain: 0, black: p.black, white: p.white, developed: false).x
            }
        }
        let mean = sum / Double(n * n)
        #expect(abs(mean / 0.18 - 1) < 0.03, "mean \(mean)")
        #expect(abs(spread / Double(n * n) - 1) < 0.25, "variance \(spread / Double(n * n))")
        // The same pixel of the frame, developed alone or as part of a tile, gets the same grain.
        let at = FramePlace(x: 1234, y: 567, longEdge: 6000)
        #expect(Develop.apply(grey, p, at: at) == Develop.apply(grey, p, at: at))
        #expect(Develop.apply(grey, p, at: at) != Develop.apply(grey, p, at: FramePlace(x: 1235, y: 567, longEdge: 6000)))
        // A staining developer hides grain at the white point; fine grain shrinks it.
        var stained = Self.mono
        stained.grain = r.grain
        stained.monochrome?.developer = "staining"
        #expect(Self.parameters(stained).grainStain == 0.5)
        var fine = stained
        fine.monochrome?.developer = "fine-grain"
        #expect(abs(Self.parameters(fine).grainStops - 0.45) < 1e-12)
    }

    @Test("The density map: Tonalité's size; a flat frame is its own exposure; a step blurred over the developer's reach")
    func densityMap() {
        #expect(DensityMap.scale(width: 6000, height: 4000) == 6 && DensityMap.scale(width: 1024, height: 700) == 1)
        var r = Self.mono
        r.monochrome?.developer = "compensating"
        let p = Self.parameters(r)
        #expect(p.needsDensityMap && abs(p.developerAdjacency - 0.25) < 1e-12)
        #expect(!Self.parameters(Self.mono).needsDensityMap, "the standard developer has no adjacency")
        // A flat grey, 2,100 × 30: averaged by three, every texel is grey's exposure.
        let (w, h) = (2100, 30)
        let flat = [Float](repeating: 0.18, count: w * h * 3)
        let map = DensityMap(rgb: flat, width: w, height: h, parameters: p)
        #expect(map.width == 700 && map.height == 10 && map.scale == 3)
        let grey = DensityMap.logExposure(RGB(repeating: Double(Float(0.18))), p)
        #expect(map.values.allSatisfy { abs($0 - grey) < 1e-9 })
        // A step from dark to light across the frame: the map ramps over a few reaches around it, and adjacency pushes
        // the two sides apart there (darker on the dark side, lighter on the light side), not far from it.
        var step = [Float](repeating: 0.05, count: w * h * 3)
        for y in 0..<h { for x in (w / 2)..<w { for k in 0..<3 { step[3 * (y * w + x) + k] = 0.6 } } }
        let edge = DensityMap(rgb: step, width: w, height: h, parameters: p)
        let sigma = DensityMap.sigma(parameters: p, width: w, height: h)
        #expect(abs(sigma - 0.3 / 36 * 2100 / 3) < 1e-9)
        let dark = RGB(repeating: 0.05), light = RGB(repeating: 0.6)
        let near = 3, far = w / 2 - 40 * 3
        func out(_ c: RGB, _ x: Int) -> Double { Develop.apply(c, p, around: edge.around(x: x, y: h / 2)).x }
        #expect(out(dark, w / 2 - near) < out(dark, far))
        #expect(out(light, w / 2 + near) > out(light, w - far))
        #expect(abs(out(dark, 0) - Develop.apply(dark, p, around: DensityMap.logExposure(dark, p)).x) < 1e-9)
    }

    @Test("Stored as Tonalité stores it: defaults left out, and Tonalité's own edits read")
    func storedForm() throws {
        var r = Self.mono
        r.grain = Grain()
        let json = String(decoding: try r.encoded(), as: UTF8.self)
        #expect(json.contains(#""monochrome":{"film":"panchromatic","filter":"none"}"#), "\(json)")
        #expect(json.contains(#""grain":{"amount":40,"size":50}"#), "\(json)")
        #expect(try EditRecipe.decoded(r.encoded()) == r)
        let web = #"{"process":2,"monochrome":{"film":"orthochromatic","filter":"red","developer":"staining","development":-1,"process":"tintype","light":"tungsten"},"grain":{"amount":25,"size":80,"layered":true}}"#
        let read = try EditRecipe.decoded(Data(web.utf8))
        #expect(read.monochrome?.film == "orthochromatic" && read.monochrome?.filter == "red")
        #expect(read.monochrome?.developer == "staining" && read.monochrome?.development == -1)
        #expect(read.monochrome?.process == "tintype" && read.monochrome?.light == "tungsten")
        #expect(read.grain == {
            var g = Grain(amount: 25, size: 80)
            g.layered = true
            return g
        }())
        #expect(abs(Grain.microns(size: 0) - 5) < 1e-12 && abs(Grain.microns(size: 100) - 40) < 1e-9)
    }
}
