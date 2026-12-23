// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film negative's inversion and where one starts (tonality-editor, crates/color/src/params.rs's `Negative`,
// web/src/lib/modules/film/negative.ts).

import ColorScience
import Foundation
import Testing
@testable import Develop

struct NegativeTests {
    @Test func theBaseIsBlackAndDenserFilmIsBrighter() {
        let n = Negative(base: [0.8, 0.5, 0.3], gamma: 0.6)
        #expect(n.invert(SIMD3(0.8, 0.5, 0.3)) == SIMD3(repeating: 0))
        // Clearer than the base is still black.
        #expect(n.invert(SIMD3(0.9, 0.6, 0.4)) == SIMD3(repeating: 0))
        // A hundredth of the base's light, two decades denser: (100^(1/0.6) − 1) × 0.0018.
        let o = n.invert(SIMD3(0.008, 0.005, 0.003))
        let want = (pow(100, 1 / 0.6) - 1) * Negative.scale
        #expect(abs(o.x - want) < 1e-9 && abs(o.y - want) < 1e-9 && abs(o.z - want) < 1e-9)
        #expect(n.invert(SIMD3(0.08, 0.05, 0.03)).x < o.x)
        // The develop's own inversion is the same.
        let p = DevelopParameters(
            { var r = EditRecipe(); r.negative = n; return r }(), asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(Develop.invert(SIMD3(0.008, 0.005, 0.003), p.negative) == o)
        #expect(Develop.invert(SIMD3(0.2, 0.3, 0.4), DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: true).negative) == SIMD3(0.2, 0.3, 0.4))
        // A developed file is a picture already, never a negative to invert, as the server packs it.
        let developed = DevelopParameters(
            { var r = EditRecipe(); r.negative = n; return r }(), asShot: WhitePoint.d65, headroom: 1, isRAW: false)
        #expect(developed.negative == SIMD4(repeating: 0))
    }

    @Test func itStartsFromTheClearestFilm() {
        // An orange-masked negative: the rebate (clear film) in a few pixels, the picture denser.
        var pixels = (0..<1000).map { i -> SIMD3<Double> in
            let d = 0.05 + 0.4 * Double(i % 37) / 37
            return SIMD3(0.7, 0.4, 0.2) * d
        }
        pixels += Array(repeating: SIMD3(0.7, 0.4, 0.2), count: 10)
        let (n, mean) = Negative.start(pixels)
        #expect(n.base == [0.7, 0.4, 0.2])
        #expect(n.gamma == 0.6)
        // With the mask divided out, the picture's mean is grey.
        #expect(abs(mean.x - mean.y) < 1e-9 && abs(mean.y - mean.z) < 1e-9 && mean.x > 0)
    }

    @Test func recipeCarriesIt() throws {
        var r = EditRecipe()
        r.negative = Negative(base: [0.7, 0.4, 0.2], gamma: 0.55)
        #expect(try EditRecipe.decoded(JSONEncoder().encode(r)).negative == r.negative)
        let bare = try JSONDecoder().decode(Negative.self, from: Data("{}".utf8))
        #expect(bare == Negative())
    }
}

struct NeutralWhiteTests {
    /// The white an eyedropper sets makes the colour it read grey, whatever the white it was shot under.
    @Test func theColourComesOutGrey() {
        for asShot in [WhitePoint.d65, WhiteBalance(temperature: 3200, tint: 10).chromaticity] {
            let c = SIMD3(0.31, 0.22, 0.12)
            let target = ChromaticAdaptation.white(neutralising: c, in: .rec2020, asShot: asShot)
            let o = ChromaticAdaptation.rebalance(in: .rec2020, asShot: asShot, target: target) * c
            #expect(abs(o.x - o.y) < 1e-9 && abs(o.y - o.z) < 1e-9, "\(o)")
        }
    }
}
