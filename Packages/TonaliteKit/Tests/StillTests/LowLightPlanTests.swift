// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's low light (docs/PHOTO-MODE.md, "Low light"): the frame time from the hand, the lens and the light, how
// many frames, when it stops, and what the shot's notes say.

import Foundation
import Testing
@testable import Still

private let limits = Bracketing.Limits(iso: 50...12800, shortest: 1.0 / 8000, longest: 1)
private let (telephoto, main) = (12_400.0, 2_960.0)

/// A hand that trembles: `rate` radians a second at its fastest, to and fro `hertz` times a second, a hundred samples a second.
private func sway(_ rate: Double, hertz: Double = 5, from: Double = 8, to: Double = 10.2) -> [Shake.Sample] {
    stride(from: from, to: to, by: 0.01).map { t in
        Shake.Sample(t: t, x: rate * sin(2 * .pi * hertz * t), y: 0.7 * rate * cos(2 * .pi * 0.8 * hertz * t + 1))
    }
}

@Test func theHandIsReadOverTheSecondBeforeThePress() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.03), before: 10, focal: telephoto))
    // The root mean square of two sways, 0.03 and 0.021 at their fastest.
    #expect(abs(hand.rate - 0.0259) < 0.002)
    #expect(hand.seconds > 0.95 && hand.seconds <= 1)
    // Every time was heard; a frame shorter than the tremor's turn moves the picture less.
    let blur = hand.blur.compactMap { $0 }
    #expect(blur.count == LowLightPlan.times.count)
    #expect(blur[2] > blur[3] && blur[3] > blur[4] && blur[4] > 0)
    // A slow sway: the longer the frame, the further.
    let slow = try #require(LowLightPlan.hand(sway(0.03, hertz: 0.4), before: 10, focal: telephoto)).blur.compactMap { $0 }
    #expect(slow.count == 5 && zip(slow, slow.dropFirst()).allSatisfy { $0 > $1 })
    // Nothing heard, too little heard, or numbers that are none: no hand.
    #expect(LowLightPlan.hand([], before: 10, focal: telephoto) == nil)
    #expect(LowLightPlan.hand(sway(0.03, from: 9.9), before: 10, focal: telephoto) == nil)
    #expect(LowLightPlan.hand(sway(0.03).map { Shake.Sample(t: $0.t, x: .nan, y: 0) }, before: 10, focal: telephoto) == nil)
    // What comes after the press is not the hand before it.
    let after = sway(0.001, to: 10) + sway(1, from: 10.01, to: 11)
    #expect(try #require(LowLightPlan.hand(after, before: 10, focal: telephoto)).rate < 0.002)
}

@Test func theLensSetsTheLongestFrameByHand() {
    #expect(LowLightPlan.byHand(focal35: 100) == 0.25)
    #expect(LowLightPlan.byHand(focal35: 24) == 0.5)
    #expect(LowLightPlan.byHand(focal35: 13) == 0.5)
    #expect(LowLightPlan.byHand(focal35: 20) == 0.5)
    #expect(LowLightPlan.byHand(focal35: 200) == 0.125)
}

@Test func atRestFramesOfOneSecondAndFourOfThem() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.002), before: 10, focal: telephoto))
    let c = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 4, 1600), limits: limits)
    #expect(c.atRest && c.seconds == 1 && c.frames == 4 && c.wanted == 4)
    // As bright as the camera's own: the same light.
    #expect(abs(c.seconds * c.iso - 400) < 1e-6)
    // A camera whose frames go no longer than 1/2 s.
    let short = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 4, 1600), limits: Bracketing.Limits(iso: 50...12800, shortest: 1e-4, longest: 0.5))
    #expect(short.seconds == 0.5 && short.frames == 8)
}

@Test func byHandTheLensesTimeAndShorterWhenTheHandIsWorse() throws {
    // A steady hand: the telephoto's 1/4 s and sixteen, the main lens's 1/2 s and eight.
    let steady = sway(0.02)
    let t = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(steady, before: 10, focal: telephoto)), focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    #expect(!t.atRest && t.seconds == 0.25 && t.frames == 16)
    let m = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(steady, before: 10, focal: main)), focal35: 24, own: (1.0 / 15, 6400), limits: limits)
    #expect(m.seconds == 0.5 && m.frames == 8)
    // A worse hand: shorter, by steps; the worst still gets 1/15 s.
    var last = 0.25
    for rate in [0.05, 0.1, 0.2, 0.8] {
        let c = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(sway(rate), before: 10, focal: telephoto)), focal35: 100, own: (1.0 / 15, 6400), limits: limits)
        #expect(c.seconds <= last && c.seconds >= 1.0 / 15 - 1e-9 && c.frames == 16)
        last = c.seconds
    }
    #expect(abs(last - 1.0 / 15) < 1e-9)
    // No gyroscope: the lens's time.
    let none = LowLightPlan.choose(hand: nil, focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    #expect(none.seconds == 0.25 && none.why[0].hasPrefix("the hand was not read"))
}

@Test func theLightSetsTheTimeWhereItIsOnlyDim() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.002), before: 10, focal: main))
    // A room: the camera's own is 1/30 s at ISO 200. At rest 1 s would want ISO 6.7; at the lowest ISO, 50, the
    // light gives 1/7.5 s, and the picture is no brighter than the camera's own.
    let c = LowLightPlan.choose(hand: hand, focal35: 24, own: (1.0 / 30, 200), limits: limits)
    #expect(c.iso == 50 && abs(c.seconds - 200.0 / 30 / 50) < 1e-9 && c.frames == 16)
    #expect(c.why.contains { $0.hasPrefix("not that dark") })
    // Darker than the highest ISO reaches by hand: that ISO, and said.
    let dark = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(sway(0.02), before: 10, focal: telephoto)), focal35: 100, own: (1, 12800), limits: limits)
    #expect(dark.seconds == 0.25 && dark.iso == 12800 && dark.why.contains { $0.hasPrefix("darker than the camera's own by 2.0 stops") })
}

@Test func aShutterOrAnISOSetByHandIsKept() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.02), before: 10, focal: telephoto))
    let s = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits, seconds: 1.0 / 30)
    #expect(s.seconds == 1.0 / 30 && abs(s.iso - 12800) < 1e-6 && s.frames == 16)
    let i = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits, iso: 800)
    #expect(i.iso == 800 && i.seconds == 0.25)
    // An ISO so high that the hand's time would be brighter than the camera's own: the time comes down.
    let high = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 1600), limits: limits, iso: 6400)
    #expect(high.iso == 6400 && abs(high.seconds - 1.0 / 60) < 1e-9)
    let both = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits, seconds: 0.5, iso: 400)
    #expect(both.seconds == 0.5 && both.iso == 400 && both.frames == 8)
}

@Test func itStopsAtItsLimitsATapOrACameraGoneQuiet() {
    let c = LowLightPlan.Choice(seconds: 0.25, iso: 1600, frames: 16, wanted: 16, atRest: false, why: [])
    // `elapsed` as the frame just in has it: its end, and a moment.
    func stop(_ n: Int, elapsed: Double = 0, tapped: Bool = false, silent: Double = 0, choice: LowLightPlan.Choice = c) -> LowLightPlan.Stop? {
        LowLightPlan.stop(shakes: [Double?](repeating: 1, count: n), choice: choice, ended: elapsed, elapsed: elapsed + 0.1, tapped: tapped, silent: silent)
    }
    #expect(stop(0) == nil && stop(5, elapsed: 1.25) == nil)
    #expect(stop(16, elapsed: 4) == .frames)
    #expect(stop(5, elapsed: 1.25, tapped: true) == .tapped && stop(0, tapped: true) == .tapped)
    // Frames missed: after 4.5 s from the first one's start no other is begun.
    #expect(stop(12, elapsed: 4.2) == nil && stop(12, elapsed: 4.3) == .time)
    // The frame being exposed is waited for: the fourth of 1 s, and the eighth of 1/2 s, come 0.07 s after they end.
    for (seconds, frames) in [(1.0, 4), (0.5, 8), (0.25, 16)] {
        var long = c
        (long.seconds, long.frames, long.wanted) = (seconds, frames, frames)
        for n in 1..<frames {
            for part in [0.0, 0.5, 0.999] {
                #expect(LowLightPlan.stop(shakes: [Double?](repeating: 1, count: n), choice: long, ended: Double(n) * seconds,
                                          elapsed: (Double(n) + part) * seconds + 0.07, tapped: false, silent: part * seconds) == nil, "\(n) of \(frames)")
            }
        }
        #expect(LowLightPlan.stop(shakes: [Double?](repeating: 1, count: frames - 1), choice: long, ended: 4, elapsed: 5.6, tapped: false, silent: 0) == .time)
    }
    // No frame of any exposure for three frames' time and 2 s.
    #expect(stop(3, elapsed: 2, silent: 2.7) == nil && stop(3, elapsed: 2, silent: 2.8) == .camera && stop(0, silent: 3) == .camera)
    // Fewer steady frames wanted than the limit: enough of them end it, shaken ones do not count, and a shake not
    // known waits for the limit.
    let few = LowLightPlan.Choice(seconds: 0.25, iso: 1600, frames: 16, wanted: 4, atRest: false, why: [])
    #expect(LowLightPlan.stop(shakes: [1, 1, 1, 1], choice: few, ended: 1, elapsed: 1, tapped: false, silent: 0) == .enough)
    #expect(LowLightPlan.stop(shakes: [1, 9, 9, 1, 1], choice: few, ended: 1, elapsed: 1, tapped: false, silent: 0) == nil)
    #expect(LowLightPlan.stop(shakes: [1, 1, nil, 1, 1], choice: few, ended: 1, elapsed: 1, tapped: false, silent: 0) == nil)
}

@Test func theNotesSayWhatWasReadChosenAndWhy() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.02), before: 10, focal: telephoto))
    let c = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    let notes = LowLightPlan.notes(hand: hand, choice: c, shakes: [2.1, 0.8, nil], stop: .tapped, first: 0.31, all: 1.06, passed: 2)
    #expect(notes.count == 4 && notes.allSatisfy { $0.hasPrefix("low light: ") })
    #expect(notes[0].contains("rad/s over the") && notes[0].contains("1/4 s ") && notes[0].contains("the stabiliser taken to leave 0.40"))
    #expect(notes[1].hasPrefix("low light: frames of 1/4 s at ISO 1707, 16 at most") && notes[1].contains("by hand: 1/4 s moves the picture"))
    #expect(notes[2] == "low light: each frame's shake, sensels: 2.1, 0.8, ? (a frame's time taken as the start of its exposure)")
    #expect(notes[3] == "low light: stopped at 3 frames, the shutter was tapped; the first began 0.31 s after the shutter, 1.06 s in all, 2 frames of another exposure let go")
    #expect(LowLightPlan.notes(hand: nil, choice: c, shakes: [], stop: .camera, first: 0, all: 0)[0] == "low light: the gyroscope said nothing before the shutter")
    // The shot's own frame until it is merged: the steadiest, or the first where one's shake is not known.
    #expect(LowLightPlan.reference([2.1, 0.8, 1.4]) == 1 && LowLightPlan.reference([2.1, 0.8, nil]) == 0 && LowLightPlan.reference([]) == 0)
}

@Test func aFramesTimeIsItsStartInOnePlace() {
    #expect(Shake.frameTimeIs == .start)
    #expect(Shake.exposed(time: 10, seconds: 0.5) == (10, 10.5))
    #expect(Shake.exposed(time: 10, seconds: 0.5, timeIs: .middle) == (9.75, 10.25))
}

@Test func theStandInTakesFourFramesAndStopsAtATap() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("low-light-plan-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let shot = try TestChart.series(.lowLight, into: folder.appendingPathComponent("a"), date: Date(timeIntervalSince1970: 1_800_000_000), width: 256, height: 192)
    #expect(shot.series == .lowLight && shot.frames?.count == 4 && shot.frames?.allSatisfy { $0.exposureSeconds == 1 } == true)
    #expect(shot.notes.contains { $0.contains("stopped at 4 frames, the frames' limit") })
    #expect(try Shot.read(folder.appendingPathComponent("a")) == shot)
    // The kind's name in the file.
    #expect(String(decoding: try Data(contentsOf: folder.appendingPathComponent("a/shot.json")), as: UTF8.self).contains("\"series\" : \"low-light\""))
    var asked = 0
    let two = try TestChart.series(.lowLight, into: folder.appendingPathComponent("b"), date: Date(timeIntervalSince1970: 1_800_000_000), width: 256, height: 192,
                                   stopped: { asked += 1; return asked > 4 })
    #expect(two.frames?.count == 2 && two.notes.contains { $0.contains("the shutter was tapped") })
    #expect(throws: (any Error).self) {
        try TestChart.series(.lowLight, into: folder.appendingPathComponent("c"), date: Date(), width: 256, height: 192, stopped: { true })
    }
}
