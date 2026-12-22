// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline's level meter (Cut/Meter.swift; the web's meter.ts and its meter.test.mjs): a bar's peak held and
// falling, the clip mark, the words; and the timeline's sound added up from its pieces' peaks at their levels.

import Foundation
@testable import Cut
import Testing

@Test func aBarHoldsItsPeakThenLetsItFall() {
    var c = Meter.Channel()
    c.take(1, now: 0)
    #expect(c.level == 0 && c.held == 0 && c.clipped)
    // Quieter at once: the bar comes down at 40 dB a second, not at once; the peak is held 1.5 s.
    c.take(0.01, now: 0.5)
    #expect(c.level == -20 && c.held == 0)
    // After the hold, the peak falls at 20 dB a second.
    c.take(0.01, now: 2.5)
    #expect(abs(c.held - -20) < 1e-9)
    c.stop()
    #expect(c.level == -.infinity && c.clipped)
    c.clear()
    #expect(!c.clipped && c.held == -.infinity)
    #expect(Meter.words(-.infinity) == "−∞" && Meter.words(-6.4) == "−6" && Meter.words(0.2) == "0" && Meter.words(1.6) == "+2")
    #expect(Meter.share(-60) == 0 && Meter.share(-30) == 0.5 && Meter.share(3) == 1)
}

@Test func theTimelinesSoundIsItsPiecesPeaksAtTheirLevels() {
    var p = Project(id: "p", name: "M")
    p.add(key: "a", duration: 4)
    p.add(key: "a", duration: 4)
    p.items[1].gainDB = -20
    // A sound apart over the first clip, muted, and a lane clip at +6 dB from 1 s.
    p.sounds.append(Project.Sound(key: "a", inS: 0, outS: 2, atS: 0))
    p.sounds[0].muted = true
    p.addOverlay(.video, key: "b", inS: 0, outS: 1, at: 1, lane: 0)
    p.overlays[0].gainDB = 6
    let rate = 10.0
    let peaks: [String: Meter.Peaks] = [
        "a": .init(left: Array(repeating: 0.5, count: 40), right: Array(repeating: 0.25, count: 40)),
        "b": .init(left: Array(repeating: 0.1, count: 10), right: Array(repeating: 0, count: 10)),
    ]
    var edits = ["a": ClipEdit()]
    edits["a"]?.volumeDB = -6
    func at(_ t: Double) -> (Double, Double) {
        let v = Meter.peak(p, from: t - 0.05, to: t, edits: edits, peaks: { peaks[$0] }, rate: rate)
        return ((v.left * 1000).rounded() / 1000, (v.right * 1000).rounded() / 1000)
    }
    // The first clip alone at its clip's −6 dB.
    #expect(at(0.5) == (0.251, 0.125))
    // With the lane clip at +6 dB on top.
    #expect(at(1.5) == (0.45, 0.125))
    // The second at −6 − 20 dB.
    #expect(at(5) == (0.025, 0.013))
    // A clip whose peaks aren't read yet counts for nothing.
    #expect(Meter.peak(p, from: 0, to: 0.1, edits: edits, peaks: { _ in nil }, rate: rate) == (0, 0))
}
