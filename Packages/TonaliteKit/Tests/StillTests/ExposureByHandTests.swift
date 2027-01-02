// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// An exposure set by hand stays (Sources/Still/ExposureByHand.swift): the owner's long exposures of 2026-12-29, their numbers.

import Foundation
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

/// A shot of a second is set up on frames of 1/30 or 1/15 s as bright as it will be (the owner, 2027-01-02).
@Test func aSlowShutterIsSetUpOnQuickFrames() {
    let isos = 50.0...5000.0
    for (seconds, iso) in [(1.0, 50.0), (0.5, 100), (2, 80), (0.25, 400), (4, 200), (8, 1600), (0.1, 50)] {
        let p = ExposureByHand.preview(light: seconds * iso, isos: isos)
        #expect(p.seconds <= ExposureByHand.smooth + 1e-9 && isos.contains(p.iso))
        // 8 s at ISO 1600 is further past the ISO than the picture is lifted.
        #expect(abs(log2(p.seconds * p.iso / (seconds * iso)) + p.lift) < 1e-6 || p.lift == 5, "\(seconds) s at \(iso)")
    }
    // As short as the ISO allows, and lifted only past it.
    #expect(ExposureByHand.preview(light: 50, isos: isos).seconds == 1.0 / 30)
    #expect(ExposureByHand.preview(light: 200, isos: isos).seconds == 1.0 / 15)
    #expect(ExposureByHand.preview(light: 1000, isos: isos).lift > 1.5)
    #expect(ExposureByHand.preview(light: 1e9, isos: isos).lift == 5)
}

@Test func aLowLightPictureIsShownAsBrightAsItsPhoto() {
    #expect(ExposureByHand.lowLightLift(offset: -1.2, atItsEnd: true) == 1.2)
    #expect(ExposureByHand.lowLightLift(offset: -6, atItsEnd: true) == 2)
    // The camera still finding its exposure, or over its aim: as it is.
    #expect(ExposureByHand.lowLightLift(offset: -1.2, atItsEnd: false) == 0)
    #expect(ExposureByHand.lowLightLift(offset: 0.5, atItsEnd: true) == 0 && ExposureByHand.lowLightLift(offset: .nan, atItsEnd: true) == 0)
}
