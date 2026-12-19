// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Primaries' matrix (tonality-editor, crates/color/src/jmh.rs's `primaries_keep_white_and_turn_their_primary`).

import ColorScience
import Foundation
import Testing
@testable import Develop

struct PrimariesTests {
    @Test func keepWhiteAndTurnTheirPrimary() {
        let id = Primaries().matrix
        for r in 0..<3 { for c in 0..<3 { #expect(abs(id[r, c] - (r == c ? 1 : 0)) < 1e-6) } }
        let m = Primaries(redHue: 100, blueSaturation: -100).matrix
        let white = m * RGB(1, 1, 1)
        #expect(abs(white.x - 1) < 1e-9 && abs(white.y - 1) < 1e-9 && abs(white.z - 1) < 1e-9)
        let h0 = JMh.from(RGB(1, 0, 0)).z, h1 = JMh.from(m * RGB(1, 0, 0)).z
        #expect(abs(h1 - h0) > 0.1)
        // Blue's strength halved: its colourfulness falls.
        #expect(JMh.from(m * RGB(0, 0, 1)).y < JMh.from(RGB(0, 0, 1)).y * 0.8)
    }

    @Test func theDevelopStepTakesThemAfterTheWhiteBalance() {
        var r = EditRecipe()
        r.primaries = Primaries(greenHue: 60)
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(p.primaries == r.primaries!.matrix)
        #expect(DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: true).primaries == .identity)
        let grey = RGB(0.18, 0.18, 0.18)
        let plain = DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        // Grey stays grey; green does not.
        #expect(Develop.apply(grey, p).distance(to: Develop.apply(grey, plain)) < 1e-6)
        let green = RGB(0.05, 0.3, 0.05)
        #expect(Develop.apply(green, p).distance(to: Develop.apply(green, plain)) > 1e-3)
    }
}
