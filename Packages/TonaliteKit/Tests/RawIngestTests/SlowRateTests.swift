// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How the camera is run for a take of a few frames a second, and which of its frames the take keeps (Sources/Capture/SlowRate.swift).

import Testing

@testable import Capture

@Suite("Takes of a few frames a second")
struct SlowRateTests {
    @Test(arguments: [(1, 24), (2, 24), (3, 24), (4, 24), (5, 25), (6, 24), (8, 24), (10, 30)])
    func theCameraRunsAtAnEvenMultiple(_ fps: Int, _ rate: Int) {
        #expect(SlowRate(fps: fps).camera(shutter: nil) == rate)
        // The owner's shutters of 2026-12-29, all shorter than its frame.
        for s in [1.0 / 1000, 1.0 / 500, 1.0 / 60] { #expect(SlowRate(fps: fps).camera(shutter: s) == rate) }
    }

    @Test(arguments: [12, 15, 18, 20, 24, 25, 30, 48, 50, 60]) func anyOtherTakeRunsAtItsOwn(_ fps: Int) {
        #expect(!SlowRate(fps: fps).applies)
        #expect(SlowRate(fps: fps).camera(shutter: nil) == fps && SlowRate(fps: fps).camera(shutter: 1 / Double(fps)) == fps)
    }

    @Test func aLongShutterHasItsTime() {
        #expect(SlowRate(fps: 1).camera(shutter: 1.0 / 8) == 8)
        #expect(SlowRate(fps: 1).camera(shutter: 0.5) == 2, "180° at 1 frame a second")
        #expect(SlowRate(fps: 1).camera(shutter: 1) == 1, "360°")
        #expect(SlowRate(fps: 4).camera(shutter: 1.0 / 8) == 8)
        #expect(SlowRate(fps: 5).camera(shutter: 1.0 / 8) == 5, "7.5 would be uneven")
        for fps in 1..<12 {
            for s in [1.0 / 1000, 1.0 / 48, 1.0 / 30, 1.0 / 8, 0.25, 0.5, 1] where s <= 1 / Double(fps) {
                let rate = SlowRate(fps: fps).camera(shutter: s)
                #expect(rate % fps == 0 && 1 / Double(rate) >= s - 1e-3, "\(fps) at \(s) s: \(rate)")
            }
        }
    }

    @Test func aFormatsLimitIsKept() {
        #expect(SlowRate(fps: 10, limit: 25).camera(shutter: nil) == 20)
        #expect(SlowRate(fps: 1, limit: 15).camera(shutter: nil) == 15)
    }

    /// A minute of the camera's frames, a little early or late as they come: one kept a step, on the step.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 8, 10]) func theTakeKeepsItsRate(_ fps: Int) {
        let rate = SlowRate(fps: fps).camera(shutter: nil)
        var picker = FramePicker(fps: fps), kept: [Double] = []
        for i in 0..<(60 * rate) {
            let t = 100 + Double(i) / Double(rate) + 0.004 * Double((i * 7) % 5 - 2) / 2
            if picker.takes(at: t, rate: rate) { kept.append(t) }
        }
        #expect(kept.count == 60 * fps)
        for (i, t) in kept.enumerated() { #expect(abs(t - kept[0] - Double(i) / Double(fps)) < 0.012, "frame \(i) at \(t - kept[0])") }
    }

    /// In the dark the camera's own exposure may take most of a second: every frame is kept, and none is waited for twice.
    @Test func inTheDarkTheFramesThereAreAreKept() {
        var picker = FramePicker(fps: 1), kept = 0
        for i in 0..<30 where picker.takes(at: Double(i) * 1.0, rate: 24) { kept += 1 }
        #expect(kept == 30)
    }

    @Test func afterAGapTheStepsBeginAgain() {
        var picker = FramePicker(fps: 1)
        // Control Centre from 0.5 s to 5.3: the seconds missed are not made up for.
        let kept = [0, 0.5, 5.3, 5.8, 6.3].filter { picker.takes(at: $0, rate: 24) }
        #expect(kept == [0, 5.3, 6.3])
    }
}
