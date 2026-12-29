// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which paths of a finger go back (Sources/Capture/BackSwipe.swift): held to the ones recorded on the owner's phone.

import Testing

@testable import Capture

@Suite("The swipe from the edge that goes back")
struct BackSwipeTests {
    /// Where it came down from the left, how far right and down it went, in how many seconds.
    static let swipes: [(Double, Double, Double, Double)] = [
        (6, 154, 38, 0.12), (8, 92, 6, 0.14), (7, 149, 0, 0.16), (26, 368, -173, 0.47), (15, 198, -37, 0.15), (15, 128, -29, 0.10), (15, 236, -49, 0.10),
    ]

    @Test(arguments: swipes) func aRecordedSwipeGoesBack(_ s: (Double, Double, Double, Double)) {
        #expect(BackSwipe.isBack(from: s.0, right: s.1, down: s.2, seconds: s.3))
    }

    @Test func aSliderScrollOrTapDoesNot() {
        // The sliders moved from their left end: grain, lens blur.
        #expect(!BackSwipe.isBack(from: 24, right: 154, down: 2, seconds: 2.85))
        #expect(!BackSwipe.isBack(from: 32, right: 187, down: 13, seconds: 1.44))
        // A page scrolled by the left thumb, a tap that slipped, a swipe the other way or from the middle.
        #expect(!BackSwipe.isBack(from: 17, right: 20, down: 150, seconds: 0.14))
        #expect(!BackSwipe.isBack(from: 25, right: 12, down: 4, seconds: 0.05))
        #expect(!BackSwipe.isBack(from: 20, right: -120, down: 0, seconds: 0.1))
        #expect(!BackSwipe.isBack(from: 161, right: 85, down: 12, seconds: 0.09))
    }
}
