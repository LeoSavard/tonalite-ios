// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// An exposure set by hand stays (Sources/Still/ExposureByHand.swift): the owner's long exposures of 2026-12-29, their numbers.

import Testing

@testable import Still

@Suite("An exposure set by hand")
struct ExposureByHandTests {
    @Test func aTapLeavesWhatAHandSet() {
        #expect(ExposureByHand.tap(seconds: nil, iso: nil) == .camera)
        #expect(ExposureByHand.tap(seconds: 2, iso: 400) == .nothing)
        #expect(ExposureByHand.tap(seconds: 2, iso: nil) == .meters)
        #expect(ExposureByHand.tap(seconds: nil, iso: 400) == .meters)
    }

    /// 21:25:13: a frame of the camera's own exposure came first, after the time the camera gave for the change.
    @Test func aFrameOfAnotherExposureIsNotAdded() {
        func counts(_ seconds: Double?, _ iso: Double?, at t: Double, placed: Double? = 100.5) -> Bool {
            ExposureByHand.counts(seconds: seconds, iso: iso, at: t, asked: (1, 400), from: 100, placed: placed)
        }
        #expect(!counts(1.0 / 3, 5000, at: 102))
        #expect(!counts(1, 8000, at: 102))
        #expect(counts(1, 400, at: 102))
        // As the picture already was: the first frame after the press, not the one it fell in, and no wait for the camera's word.
        #expect(!counts(1, 400, at: 99.6))
        #expect(counts(1, 400, at: 100.2, placed: nil))
        // One that says nothing of itself: on the camera's word.
        #expect(!counts(nil, nil, at: 102, placed: nil))
        #expect(!counts(nil, nil, at: 100.2))
        #expect(counts(nil, nil, at: 100.6))
    }

    /// The two that stopped after one frame of 4 and of 8 held the phone still for 9 and 15 s.
    @Test func aCameraThatStoppedIsNotWaitedFor() {
        #expect(ExposureByHand.patience(frameSeconds: 1) == 5)
        #expect(ExposureByHand.patience(frameSeconds: 0.01) < 2.2)
        let note = ExposureByHand.stoppedNote(frames: 1, of: 8)
        #expect(ExposureByHand.words(ofNotes: ["depth: none", note]) == "The camera stopped after 1 of 8 frames. The photo has those; try again for all of it.")
        #expect(ExposureByHand.words(ofNotes: ["stopped short: 2 frames of 4"]) == nil)
    }
}
