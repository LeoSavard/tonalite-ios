// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where Lock holds the lens (Sources/Capture/FocusLock.swift): where it stops, not where it was passing.

import Testing

@testable import Capture

@Suite("The focus locked where the camera found it")
@MainActor
struct FocusLockTests {
    @Test func aLensStillMovingIsWaitedFor() async {
        var looks = 0
        let at = await FocusLock.settled(pause: {}) {
            looks += 1
            return (Float(looks) / 10, looks < 4)
        }
        #expect(at == 0.4)
        #expect(looks == 4)
    }

    @Test func aLensAtRestIsHeldAtOnce() async {
        var waited = 0
        #expect(await FocusLock.settled(pause: { waited += 1 }) { (0.7, false) } == 0.7)
        #expect(waited == 0)
    }

    @Test func oneThatNeverStopsIsHeldWhereItIs() async {
        var waited = 0
        #expect(await FocusLock.settled(tries: 5, pause: { waited += 1 }) { (0.2, true) } == 0.2)
        #expect(waited == 5)
    }

    @Test func noLensNoLock() async {
        #expect(await FocusLock.settled(pause: {}) { nil } == nil)
    }

    @Test func calledOffItHoldsNothing() async {
        let task = Task { @MainActor in await FocusLock.settled { (0.2, true) } }
        task.cancel()
        #expect(await task.value == nil)
    }
}

@Test func theExposureAndTheFocusAreSaidHeldEachByItself() {
    #expect(FocusLock.held(exposure: false, focus: false) == nil)
    #expect(FocusLock.held(exposure: true, focus: false) == "AE held")
    #expect(FocusLock.held(exposure: false, focus: true) == "AF held")
    #expect(FocusLock.held(exposure: true, focus: true) == "AE, AF held")
}
