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
    // The middle one of two sways' speeds, 0.03 and 0.021 at their fastest, over the second that ends before the finger lands.
    #expect(abs(hand.rate - 0.0265) < 0.003, "\(hand.rate)")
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
    #expect(LowLightPlan.hand(sway(0.03, from: 9.6), before: 10, focal: telephoto) == nil)
    #expect(LowLightPlan.hand(sway(0.03).map { Shake.Sample(t: $0.t, x: .nan, y: 0) }, before: 10, focal: telephoto) == nil)
    // What comes after the press is not the hand before it.
    let after = sway(0.001, to: 10) + sway(1, from: 10.01, to: 11)
    #expect(try #require(LowLightPlan.hand(after, before: 10, focal: telephoto)).rate < 0.002)
}

@Test func theFingerOnTheShutterIsNotTheHand() throws {
    // The owner's phone on a rest, 2026-12-30: 0.001 rad/s, and the finger's jolt from 0.2 s before the button answers.
    let rest = sway(0.001, to: 9.79) + stride(from: 9.8, to: 10.3, by: 0.01).map { t in
        Shake.Sample(t: t, x: 0.06 * exp(-8 * (t - 9.8)) * cos(60 * (t - 9.8)), y: 0.03 * exp(-8 * (t - 9.8)))
    }
    for (focal, film) in [(telephoto, 100.0), (main, 24)] {
        let hand = try #require(LowLightPlan.hand(rest, before: 10, focal: focal))
        #expect(hand.rate < 0.002)
        #expect(LowLightPlan.choose(hand: hand, focal35: film, own: (1.0 / 4, 1600), limits: limits).atRest)
    }
    // The first frame it caught is let go and another taken, twice at most; by hand every frame is kept, and the merge weighs it.
    let c = LowLightPlan.Choice(seconds: 1, iso: 400, frames: 4, wanted: 4, atRest: true, why: [])
    #expect(LowLightPlan.lets(go: 3.1, choice: c, taken: 0, gone: 0) && LowLightPlan.lets(go: 3.1, choice: c, taken: 0, gone: 1))
    #expect(!LowLightPlan.lets(go: 3.1, choice: c, taken: 0, gone: 2) && !LowLightPlan.lets(go: 3.1, choice: c, taken: 1, gone: 0))
    #expect(!LowLightPlan.lets(go: 1.2, choice: c, taken: 0, gone: 0) && !LowLightPlan.lets(go: nil, choice: c, taken: 0, gone: 0))
    var byHand = c
    byHand.atRest = false
    #expect(!LowLightPlan.lets(go: 9, choice: byHand, taken: 0, gone: 0))
    #expect(LowLightPlan.notes(hand: nil, choice: c, shakes: [0.1], stop: .frames, first: 1.2, all: 5.2, gone: [3.1])[3].hasSuffix(", 1 jolted by the finger let go (3.1 sensels)"))
}

@Test func theWhiteIsWaitedForUntilItStandsStill() {
    func at(_ t: Double, _ red: Double, _ blue: Double) -> WhiteTrace.Reading { WhiteTrace.Reading(t: t, red: red, green: 1, blue: blue) }
    var w = WhiteTrace()
    #expect(w.said(at: 1) == nil && !w.settled(at: 1))
    w.add(at(1, 1.0, 3.0))
    // Told only when it changes: still for as long as nothing more was said.
    #expect(!w.settled(at: 1.2) && w.settled(at: 1.5))
    #expect(w.said(at: 1.05) == "white: red 1.00, green 1.00, blue 3.00, not watched before")
    // On its way from one white to another, then there.
    for i in 1...10 { w.add(at(2 + 0.05 * Double(i), 1.0 + 0.05 * Double(i), 3.0 - 0.15 * Double(i))) }
    #expect(!w.settled(at: 2.5) && !w.settled(at: 2.8) && w.settled(at: 3))
    #expect(abs(w.moved(over: 1, before: 2.5)! - 1) < 1e-9)
    #expect(w.said(at: 3, waited: 0.5, kelvin: 4212.4) == "white: red 1.50, green 1.00, blue 1.50 (4212 K), moved by 100 % at most over the 2.0 s before; waited for 0.5 s")
    #expect(w.said(at: 2.6, waited: 1)?.hasSuffix("; waited for 1.0 s and not settled") == true)
    // Only so far back, with the white in force then.
    for i in 0..<40 { w.add(at(20 + Double(i), 1.5, 1.5)) }
    #expect(w.readings.count == 12 && w.moved(over: 10, before: 59) == 0)
}

@Test func theLensSetsTheLongestFrameByHand() {
    #expect(LowLightPlan.byHand(focal35: 100) == 0.125)
    #expect(LowLightPlan.byHand(focal35: 24) == 0.25)
    #expect(LowLightPlan.byHand(focal35: 13) == 0.25)
    #expect(LowLightPlan.byHand(focal35: 20) == 0.25)
    #expect(LowLightPlan.byHand(focal35: 200) == 1.0 / 15)
}

@Test func onARestAFrameIsNoLongerThanTheLightAsks() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.002), before: 10, focal: main))
    func at(_ iso: Double) -> LowLightPlan.Choice { LowLightPlan.choose(hand: hand, focal35: 24, own: (1.0 / 4, iso), limits: limits) }
    // The same 4 s of light, in frames of 1/4 s while their ISO stays at 800 or under, then 1/2, then 1 s.
    #expect(at(700).seconds == 0.25 && at(700).frames == 16 && at(700).atRest)
    #expect(at(1000).seconds == 0.5 && at(1000).frames == 8 && at(1000).iso == 500)
    #expect(at(4000).seconds == 1 && at(4000).frames == 4 && at(4000).iso == 1000)
}

@Test func theEndOfAnAimIsNotTheHand() throws {
    // Three tenths of a second of the phone being raised, then held: the hand is the holding.
    let aim = sway(0.5, from: 8, to: 9.04) + sway(0.02, from: 9.05, to: 10)
    let hand = try #require(LowLightPlan.hand(aim, before: 10, focal: main))
    #expect(hand.rate < 0.03 && hand.moved(1.0 / 8) < 2, "\(hand)")
    #expect(LowLightPlan.choose(hand: hand, focal35: 24, own: (1.0 / 4, 1600), limits: limits).seconds >= 1.0 / 8)
}

@Test func atRestFramesOfOneSecondAndFourOfThem() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.002), before: 10, focal: telephoto))
    let c = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 4, 3200), limits: limits)
    #expect(c.atRest && c.seconds == 1 && c.frames == 4 && c.wanted == 4)
    // As bright as the camera's own: the same light.
    #expect(abs(c.seconds * c.iso - 800) < 1e-6)
    // A camera whose frames go no longer than 1/2 s.
    let short = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 4, 3200), limits: Bracketing.Limits(iso: 50...12800, shortest: 1e-4, longest: 0.5))
    #expect(short.seconds == 0.5 && short.frames == 8)
}

@Test func byHandTheLensesTimeAndShorterWhenTheHandIsWorse() throws {
    // A steady hand: the telephoto's 1/8 s, the main lens's 1/4 s, sixteen of each.
    let steady = sway(0.012)
    let t = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(steady, before: 10, focal: telephoto)), focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    #expect(!t.atRest && t.seconds == 0.125 && t.frames == 16)
    let m = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(steady, before: 10, focal: main)), focal35: 24, own: (1.0 / 15, 6400), limits: limits)
    #expect(m.seconds == 0.25 && m.frames == 16)
    // A worse hand: shorter, by steps; the worst still gets 1/15 s.
    var last = 0.125
    for rate in [0.05, 0.1, 0.2, 0.8] {
        let c = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(sway(rate), before: 10, focal: telephoto)), focal35: 100, own: (1.0 / 15, 6400), limits: limits)
        #expect(c.seconds <= last && c.seconds >= 1.0 / 15 - 1e-9 && c.frames == 16)
        last = c.seconds
    }
    #expect(abs(last - 1.0 / 15) < 1e-9)
    // No gyroscope: the lens's time.
    let none = LowLightPlan.choose(hand: nil, focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    #expect(none.seconds == 0.125 && none.why[0].hasPrefix("the hand was not read"))
}

@Test func theLightSetsTheTimeWhereItIsOnlyDim() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.002), before: 10, focal: main))
    // A room: the camera's own is 1/30 s at ISO 200. At rest 1 s would want ISO 6.7; at the lowest ISO, 50, the
    // light gives 1/7.5 s, and the picture is no brighter than the camera's own.
    let c = LowLightPlan.choose(hand: hand, focal35: 24, own: (1.0 / 30, 200), limits: limits)
    #expect(c.iso == 50 && abs(c.seconds - 200.0 / 30 / 50) < 1e-9 && c.frames == 16)
    #expect(c.why.contains { $0.hasPrefix("not that dark") })
    // Darker than the highest ISO reaches by hand: that ISO, and said.
    let dark = LowLightPlan.choose(hand: try #require(LowLightPlan.hand(sway(0.012), before: 10, focal: telephoto)), focal35: 100, own: (1, 12800), limits: limits)
    #expect(dark.seconds == 0.125 && dark.iso == 12800 && dark.why.contains { $0.hasPrefix("darker than the camera's own by 3.0 stops") })
}

@Test func aShutterOrAnISOSetByHandIsKept() throws {
    let hand = try #require(LowLightPlan.hand(sway(0.012), before: 10, focal: telephoto))
    let s = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits, seconds: 1.0 / 30)
    #expect(s.seconds == 1.0 / 30 && abs(s.iso - 12800) < 1e-6 && s.frames == 16)
    let i = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits, iso: 800)
    #expect(i.iso == 800 && i.seconds == 0.125)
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
    let hand = try #require(LowLightPlan.hand(sway(0.012), before: 10, focal: telephoto))
    let c = LowLightPlan.choose(hand: hand, focal35: 100, own: (1.0 / 15, 6400), limits: limits)
    let notes = LowLightPlan.notes(hand: hand, choice: c, shakes: [2.1, 0.8, nil], stop: .tapped, first: 0.31, all: 1.06, passed: 2)
    #expect(notes.count == 4 && notes.allSatisfy { $0.hasPrefix("low light: ") })
    #expect(notes[0].contains("rad/s over the") && notes[0].contains("1/4 s ") && notes[0].contains("0.85 of the turn taken to move the picture"))
    #expect(notes[1].hasPrefix("low light: frames of 1/8 s at ISO 3413, 16 at most") && notes[1].contains("by hand: 1/8 s moves the picture"))
    #expect(notes[2] == "low light: each frame's shake, sensels: 2.1, 0.8, ? (a frame's time taken as the end of its exposure)")
    #expect(notes[3] == "low light: stopped at 3 frames, the shutter was tapped; the first began 0.31 s after the shutter, 1.06 s in all, 2 frames of another exposure let go")
    #expect(LowLightPlan.notes(hand: nil, choice: c, shakes: [], stop: .camera, first: 0, all: 0)[0] == "low light: the gyroscope said nothing before the shutter")
    // The shot's own frame until it is merged: the first about as steady as the steadiest, or the first where one's shake is not known.
    #expect(LowLightPlan.reference([3, 1.1, 0.4, 0.2]) == 2 && LowLightPlan.reference([3, 1.0, 0.4, 0.2]) == 1)
    #expect(LowLightPlan.reference([2.1, 0.8, 1.4]) == 1 && LowLightPlan.reference([2.1, 0.8, nil]) == 0 && LowLightPlan.reference([]) == 0)
}

@Test func aFramesTimeIsItsEndInOnePlace() {
    #expect(Shake.frameTimeIs == .end)
    #expect(Shake.exposed(time: 10, seconds: 0.5) == (9.5, 10))
    #expect(Shake.exposed(time: 10, seconds: 0.5, timeIs: .start) == (10, 10.5))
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
