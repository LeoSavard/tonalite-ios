// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which matrix Present draws a source through (PresentKernel.swift's `PresentSource`): plain Swift, tested on Linux too.

import ColorScience
import Develop
import Render
import Testing

@Suite("Present's source")
struct PresentSourceTests {
    @Test("The develop's output is drawn as it is: it ends in the display's space")
    func developed() {
        #expect(PresentSource.developed.toDisplay.maxDifference(to: .identity) == 0)
    }

    @Test("An undeveloped Rec. 2020 picture is taken to the screen's space by the server's constant")
    func undeveloped() {
        #expect(PresentSource.rec2020().toDisplay.maxDifference(to: DisplayMatrices.rec2020ToP3) == 0)
        #expect(PresentSource.rec2020(display: .displayP3).toDisplay.maxDifference(to: DisplayMatrices.rec2020ToP3) == 0)
        #expect(PresentSource.rec2020(display: .srgb).toDisplay.maxDifference(to: DisplayMatrices.rec2020ToSRGB) == 0)
        #expect(PresentSource.rec2020(display: .rec2020).toDisplay.maxDifference(to: .identity) == 0)
        // Not the identity: a Rec. 2020 picture shown as P3 is off (skin and sky about ΔE 5).
        #expect(PresentSource.rec2020().toDisplay.maxDifference(to: .identity) > 0.2)
    }
}
