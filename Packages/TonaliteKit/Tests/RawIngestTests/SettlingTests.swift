// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the video camera shows and records after iOS has had the camera (Capture's Settling.swift; the owner, 2026-12-27):
// the frames at 60 a second and the times are those of the owner's phone as Control Centre came down and went.

@testable import Capture
import Testing

@Suite("After an interruption") struct SettlingTests {
    /// Frames from `t`, 60 a second, until one is shown: how many were let go, and when.
    private func letGo(_ s: inout Settling, from t: Double, settledAt: Double? = nil, most: Int = 200) -> (count: Int, shownAt: Double) {
        for n in 0..<most {
            let at = t + Double(n) / 60
            switch s.frame(at: at) {
            case .show: return (n, at)
            case .restore(let k): if let settledAt { s.settled(from: settledAt, for: k) }
            case .hold: break
            }
        }
        return (most, .infinity)
    }

    @Test("Nothing is let go without one") func none() {
        var s = Settling()
        #expect((0..<100).allSatisfy { s.frame(at: Double($0) / 60) == .show })
    }

    @Test("What was held is asked for once, on the first frame back, and frames are shown from the one that has it") func held() {
        var s = Settling()
        s.interrupted(at: 10)
        #expect(s.frame(at: 9.99) == .show, "a frame from before, still on its way, was let go")
        #expect(s.frame(at: 10.3) == .restore(1))
        #expect(s.frame(at: 10.32) == .hold)
        s.settled(from: 10.36, for: 1)
        #expect(s.frame(at: 10.34) == .hold)
        #expect(s.frame(at: 10.36) == .show && s.frame(at: 10.38) == .show)
    }

    @Test("Frames come back though the camera never says") func never() {
        var s = Settling()
        s.interrupted(at: 10)
        let (count, at) = letGo(&s, from: 10.3)
        #expect(count <= 37 && at < 10.3 + Settling.longest + 0.02, "\(count) frames let go")
    }

    @Test("Control Centre pulled again meanwhile: the first answer says nothing of the second") func again() {
        var s = Settling()
        s.interrupted(at: 10)
        #expect(s.frame(at: 10.3) == .restore(1))
        s.interrupted(at: 10.35)
        s.settled(from: 10.36, for: 1)
        #expect(s.frame(at: 10.7) == .restore(2))
        #expect(s.frame(at: 10.72) == .hold)
        s.settled(from: 10.74, for: 2)
        #expect(s.frame(at: 10.75) == .show)
    }

    /// iOS's own reading of the microphone's start on the owner's phone: −27 dB, falling over most of a second, its peak
    /// held for longer.
    @Test("The microphone's own start is not shown, nor its peak after") func sound() throws {
        var s = SoundSettling()
        func ios(_ t: Double) -> [(average: Float, peak: Float)] {
            let since = Float(t - 20.4)
            return [(max(-27 - 40 * since, -60), max(-25 - 6 * since, -58))]
        }
        #expect(s.shown([(-50, -40)], at: 19)?.first?.peak == -40)
        s.interrupted()
        #expect(s.shown(ios(20.2), at: 20.2) == nil)
        s.givenBack(at: 20.4)
        #expect(s.shown(ios(20.5), at: 20.5) == nil && s.shown(ios(21.3), at: 21.3) == nil)
        // A quiet room: the peak shown is the room's, not the start's, which iOS still holds.
        for n in 0..<20 { s.hear(peak: -57, at: 21.45 + Double(n) / 50) }
        let quiet = try #require(s.shown(ios(21.8), at: 21.8)?.first)
        #expect(ios(21.8)[0].peak > -40 && quiet.peak < -52, "the start's peak is shown: \(quiet)")
        // A real sound then shows at once.
        s.hear(peak: -12, at: 22)
        #expect(try #require(s.shown([(-20, -12)], at: 22.01)?.first).peak > -13)
        // And iOS's reading is trusted again.
        #expect(s.shown([(-50, -31)], at: 28)?.first?.peak == -31)
    }
}
