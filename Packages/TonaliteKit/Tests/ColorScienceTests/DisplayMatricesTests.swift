// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The server's display matrices (DisplayMatrices.swift) against the phone's own derivation from chromaticities: the
// constants are what both pipelines multiply by; the derivation stays for the spaces the server has no constant for.

import Testing
@testable import ColorScience

@Suite("The server's display matrices")
struct DisplayMatricesTests {
    @Test("Derived from the chromaticities, Rec. 2020 → Display P3 and → sRGB are the server's constants to 1e-9")
    func derivedMatchesTheConstants() {
        #expect(RGBColorSpace.rec2020.conversion(to: .displayP3).maxDifference(to: DisplayMatrices.rec2020ToP3) < 1e-9)
        #expect(RGBColorSpace.rec2020.conversion(to: .sRGB).maxDifference(to: DisplayMatrices.rec2020ToSRGB) < 1e-9)
    }

    @Test("The constants are what a display space is reached by; Rec. 2020 is the identity")
    func fromRec2020() {
        #expect(DisplayMatrices.fromRec2020(to: .displayP3) == DisplayMatrices.rec2020ToP3)
        #expect(DisplayMatrices.fromRec2020(to: .sRGB) == DisplayMatrices.rec2020ToSRGB)
        #expect(DisplayMatrices.fromRec2020(to: .rec2020) == Matrix3.identity)
    }

    @Test("The server's inverse undoes the constants, and is the adjugate's inverse to 1e-14")
    func inverse() {
        for m in [DisplayMatrices.rec2020ToP3, DisplayMatrices.rec2020ToSRGB] {
            let back = DisplayMatrices.inverse(m)
            #expect((m * back).maxDifference(to: .identity) < 1e-12)
            #expect(back.maxDifference(to: m.inverse) < 1e-14)
        }
        #expect(DisplayMatrices.p3ToRec2020 == DisplayMatrices.inverse(DisplayMatrices.rec2020ToP3))
        #expect(DisplayMatrices.sRGBToRec2020 == DisplayMatrices.inverse(DisplayMatrices.rec2020ToSRGB))
        // White stays white through the constants and back.
        let white = DisplayMatrices.p3ToRec2020 * (DisplayMatrices.rec2020ToP3 * SIMD3(1, 1, 1))
        #expect(white.distance(to: SIMD3(1, 1, 1)) < 1e-12)
    }
}
