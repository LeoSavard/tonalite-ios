// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// When an exposure held by hand may be asked of the camera again (Sources/Capture/ExposurePace.swift).

import Testing

@testable import Capture

@Suite("An exposure held by hand, asked at the camera's pace")
struct ExposurePaceTests {
    @Test(arguments: [24, 25, 30, 48, 50, 60]) func atAFilmsRateEveryStepMayAsk(_ fps: Int) {
        var pace = ExposurePace(fps: fps)
        #expect(pace.mayAsk(at: 0))
        pace.ask(at: 0)
        #expect(pace.mayAsk(at: 0.001))
        // As it was tuned on the owner's phone, 2026-12-27.
        #expect(abs(pace.every - 1 / Double(fps)) < 1e-9 && abs(pace.gain - 3 / Double(fps)) < 1e-9 && pace.most == pace.gain)
    }

    /// The camera takes what it is asked two frames later, and begins again when asked before. Stepped as the app does, 24 times a
    /// second, it takes it at once at every rate; asked at every step, it never would.
    @Test(arguments: [1, 2, 3, 4, 8, 12, 20]) func aSlowCameraIsLeftToFinish(_ fps: Int) {
        var pace = ExposurePace(fps: fps)
        var askedAt: Double?, took: Double?, asks = 0, t = 0.2
        while took == nil, t < 20 {
            if let a = askedAt, t - a >= 2 / Double(fps) { took = t; pace.taken() }
            if took == nil, pace.mayAsk(at: t) {
                pace.ask(at: t)
                (askedAt, asks) = (t, asks + 1)
            }
            t += pace.every
        }
        #expect(asks == 1)
        #expect((took ?? 99) < 0.2 + 2 / Double(fps) + 0.1)
        #expect(pace.mayAsk(at: t), "taken: the next step may ask")
    }

    @Test func oneTheCameraLostIsAskedAgain() {
        var pace = ExposurePace(fps: 1)
        pace.ask(at: 0)
        #expect(!pace.mayAsk(at: 3.9))
        #expect(pace.mayAsk(at: 4.1))
    }
}
