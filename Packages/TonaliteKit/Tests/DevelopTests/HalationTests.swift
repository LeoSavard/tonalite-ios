// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Colour film's halation and grain per dye layer (tonality-editor, crates/color/src/params/pack.rs `film`, shaders/develop/film.wgsl
// `film_halation`, shaders/client/develop.wgsl, and crates/engine/src/develop.rs's
// `halation_glows_red_beside_bright_things`).

import ColorScience
import Develop
import Testing

@Suite("Halation")
struct HalationTests {
    static func parameters(_ r: EditRecipe, isRAW: Bool = true) -> DevelopParameters {
        DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: isRAW)
    }

    static func film(_ halation: Double) -> EditRecipe {
        var r = EditRecipe()
        r.film = Film(amount: 100, interlayer: 45, halation: halation)
        return r
    }

    @Test("Packed for a RAW in colour: its share, the map's reach; none for a developed file or black and white")
    func packs() {
        let p = Self.parameters(Self.film(100))
        #expect(p.halation == Film.halationMax && p.needsDensityMap)
        #expect(abs(p.developerReach - Film.halationMM * 1000 / Grain.frameMicrons) < 1e-15)
        #expect(Self.parameters(Self.film(50)).halation == Film.halationMax / 2)
        #expect(Self.parameters(Self.film(0)).halation == 0 && !Self.parameters(Self.film(0)).needsDensityMap)
        #expect(Self.parameters(Self.film(100), isRAW: false).halation == 0)
        var mono = Self.film(100)
        mono.monochrome = Monochrome()
        #expect(Self.parameters(mono).halation == 0 && !Self.parameters(mono).needsDensityMap)
    }

    @Test("A flat field is left as it was; a halo brighter than the pixel adds red, a little green, no blue")
    func glow() {
        let c = RGB(0.2, 0.2, 0.2)
        let flat = Develop.halation(c, halo: 0.2, share: 0.15)
        #expect(abs(flat.x - 0.2) < 1e-12 && abs(flat.y - 0.2) < 1e-12 && flat.z == 0.2)
        let lit = Develop.halation(c, halo: 4, share: 0.15)
        #expect(lit.x > 0.6 && lit.y > 0.2 && lit.y - 0.2 < (lit.x - 0.2) * 0.2 && lit.z == 0.2)
    }

    @Test("Around a bright square on a dark field, film with halation glows red just outside the square")
    func besideBrightThings() {
        // 300 pixels wide, halation spreads over a pixel (0.12 of 36 mm): the pixel just outside the square.
        let (w, h) = (300, 300)
        var rgb = [Float](repeating: 0.02, count: w * h * 3)
        for y in 120..<180 { for x in 120..<180 { for k in 0..<3 { rgb[3 * (y * w + x) + k] = 8 } } }
        func outside(_ halation: Double) -> RGB {
            let p = Self.parameters(Self.film(halation))
            let around = p.needsDensityMap ? DensityMap(rgb: rgb, width: w, height: h, parameters: p).around(x: 180, y: 150) : nil
            return Develop.apply(RGB(repeating: 0.02), p, around: around)
        }
        let none = outside(0), glow = outside(100)
        #expect(glow.x > none.x * 1.2, "no red glow: \(glow) against \(none)")
        #expect(glow.x - none.x > (glow.z - none.z) * 3, "the glow isn't red: \(glow) against \(none)")
    }

    @Test("Grain per dye layer: only for colour film from a RAW; each channel flickers on its own, keeping its mean")
    func dyeLayers() {
        var r = Self.film(0)
        var g = Grain(amount: 60, size: 30)
        g.layered = true
        r.grain = g
        #expect(Self.parameters(r).grainLayers)
        #expect(!Self.parameters(r, isRAW: false).grainLayers)
        var mono = r
        mono.monochrome = Monochrome()
        #expect(!Self.parameters(mono).grainLayers)
        var neutral = r
        neutral.film = nil
        #expect(!Self.parameters(neutral).grainLayers)
        // The three layers' noise differs, and none is the one grain's.
        let at = SIMD2<Int32>(100, 200)
        let n = (0...3).map { GrainNoise.noise(at, size: 3, layer: UInt32($0)) }
        #expect(Set(n).count == 4)
        // A grey develops to a grey with one grain, to colours with three.
        let p = Self.parameters(r)
        let place = FramePlace(x: 100, y: 200, longEdge: 6000)
        let layered = Develop.apply(RGB(repeating: 0.18), p, at: place)
        #expect(abs(layered.x - layered.y) > 1e-4 || abs(layered.y - layered.z) > 1e-4)
        r.grain?.layered = false
        let one = Develop.apply(RGB(repeating: 0.18), Self.parameters(r), at: place)
        #expect(abs(one.x - one.y) < 1e-3 && abs(one.y - one.z) < 1e-3)
    }
}

